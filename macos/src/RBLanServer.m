#import "RBLanServer.h"
#import "RBProtocol.h"
#import <Network/Network.h>
#import <ifaddrs.h>
#import <arpa/inet.h>
#import <net/if.h>

static const NSUInteger kRBMaxConcurrentClients = 4;

@interface RBLanClientState : NSObject
@property (nonatomic, strong) nw_connection_t connection;
@property (nonatomic, strong) RBTcpFrameDecoder *decoder;
@property (nonatomic) BOOL closed;
@end

@implementation RBLanClientState
@end

@implementation RBLanServer {
    RBEventRouter *_router;
    dispatch_queue_t _queue;
    nw_listener_t _listener;
    nw_path_monitor_t _pathMonitor;
    NSMutableArray<RBLanClientState *> *_clients;
    uint16_t _listeningPort;
    uint16_t _preferredPort;
    BOOL _advertiseBonjour;
    BOOL _allowEphemeralFallback;
    BOOL _stoppedByUser;
    BOOL _isListening;
}

- (instancetype)initWithRouter:(RBEventRouter *)router {
    self = [super init];
    if (self) {
        _router = router;
        _queue = dispatch_queue_create("com.ringbar.lan", DISPATCH_QUEUE_SERIAL);
        _clients = [NSMutableArray arrayWithCapacity:kRBMaxConcurrentClients];
    }
    return self;
}

- (void)dealloc {
    if (_pathMonitor) {
        nw_path_monitor_cancel(_pathMonitor);
        _pathMonitor = nil;
    }
}

- (uint16_t)listeningPort {
    @synchronized (self) { return _listeningPort; }
}

- (BOOL)isListening {
    @synchronized (self) { return _isListening; }
}

- (BOOL)startWithPort:(uint16_t)port advertiseBonjour:(BOOL)advertiseBonjour {
    return [self startInternalWithPort:port advertiseBonjour:advertiseBonjour allowFallback:NO];
}

- (BOOL)startWithPreferredPort:(uint16_t)preferredPort advertiseBonjour:(BOOL)advertiseBonjour {
    return [self startInternalWithPort:preferredPort advertiseBonjour:advertiseBonjour allowFallback:(preferredPort > 0)];
}

- (void)ensureListeningAfterWake {
    dispatch_async(_queue, ^{
        if (self->_stoppedByUser || self->_isListening) return;
        [self startListenerOnQueueWithPort:self->_preferredPort
                          advertiseBonjour:self->_advertiseBonjour
                             allowFallback:self->_allowEphemeralFallback];
    });
}

- (BOOL)startInternalWithPort:(uint16_t)port
             advertiseBonjour:(BOOL)advertiseBonjour
                allowFallback:(BOOL)allowFallback {
    [self stop];
    __block BOOL started = NO;
    dispatch_sync(_queue, ^{
        self->_preferredPort = port;
        self->_advertiseBonjour = advertiseBonjour;
        self->_allowEphemeralFallback = allowFallback;
        self->_stoppedByUser = NO;
        started = [self startListenerOnQueueWithPort:port
                                    advertiseBonjour:advertiseBonjour
                                       allowFallback:allowFallback];
        if (started && advertiseBonjour) {
            [self startPathMonitorOnQueue];
        }
    });
    return started;
}

- (void)startPathMonitorOnQueue {
    if (_pathMonitor) {
        nw_path_monitor_cancel(_pathMonitor);
        _pathMonitor = nil;
    }
    nw_path_monitor_t monitor = nw_path_monitor_create();
    if (!monitor) return;
    __weak typeof(self) weakSelf = self;
    nw_path_monitor_set_queue(monitor, _queue);
    nw_path_monitor_set_update_handler(monitor, ^(nw_path_t path) {
        __strong typeof(weakSelf) s = weakSelf;
        if (!s || s->_stoppedByUser) return;
        if (nw_path_get_status(path) == nw_path_status_satisfied && !s->_isListening) {
            [s startListenerOnQueueWithPort:s->_preferredPort
                           advertiseBonjour:s->_advertiseBonjour
                              allowFallback:s->_allowEphemeralFallback];
        }
    });
    _pathMonitor = monitor;
    nw_path_monitor_start(monitor);
}

- (BOOL)startListenerOnQueueWithPort:(uint16_t)port
                    advertiseBonjour:(BOOL)advertiseBonjour
                       allowFallback:(BOOL)allowFallback {
    if (_listener) {
        nw_listener_cancel(_listener);
        _listener = nil;
    }

    nw_parameters_t params = nw_parameters_create_secure_tcp(
        NW_PARAMETERS_DISABLE_PROTOCOL,
        ^(nw_protocol_options_t tcpOpts) {
            nw_tcp_options_set_enable_keepalive(tcpOpts, true);
            nw_tcp_options_set_keepalive_idle_time(tcpOpts, 30);
            nw_tcp_options_set_keepalive_interval(tcpOpts, 10);
            nw_tcp_options_set_keepalive_count(tcpOpts, 3);
        }
    );
    if (!params) return NO;
    nw_parameters_set_reuse_local_address(params, true);

    nw_listener_t listener = nil;
    if (port > 0) {
        char portStr[8];
        snprintf(portStr, sizeof(portStr), "%u", (unsigned)port);
        listener = nw_listener_create_with_port(portStr, params);
    } else {
        listener = nw_listener_create(params);
    }
    if (!listener) return NO;

    if (advertiseBonjour) {
        NSString *macName = _router.store.macName ?: @"Mac";
        NSString *serviceName = [NSString stringWithFormat:@"RingBar-%@",
                                 [_router.store.macId substringToIndex:MIN(8U, _router.store.macId.length)]];
        nw_advertise_descriptor_t ad = nw_advertise_descriptor_create_bonjour_service(
            serviceName.UTF8String,
            kRBBonjourServiceType.UTF8String,
            NULL
        );
        if (ad) {
            nw_txt_record_t txt = nw_txt_record_create_dictionary();
            if (txt) {
                nw_txt_record_set_key(txt, "v", (const uint8_t *)"1", 1);
                const char *idStr = _router.store.macId.UTF8String;
                if (idStr) {
                    nw_txt_record_set_key(txt, "id", (const uint8_t *)idStr, strlen(idStr));
                }
                NSData *nameUtf8 = [macName dataUsingEncoding:NSUTF8StringEncoding];
                if (nameUtf8.length > 0) {
                    size_t nLen = MIN((size_t)nameUtf8.length, (size_t)48);
                    nw_txt_record_set_key(txt, "name", (const uint8_t *)nameUtf8.bytes, nLen);
                }
                nw_advertise_descriptor_set_txt_record_object(ad, txt);
            }
            nw_listener_set_advertise_descriptor(listener, ad);
        }
    }

    __weak typeof(self) weakSelf = self;
    nw_listener_set_queue(listener, _queue);
    nw_listener_set_state_changed_handler(listener, ^(nw_listener_state_t state, nw_error_t _Nullable error) {
        (void)error;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_listener != listener) return;

        if (state == nw_listener_state_ready) {
            uint16_t boundPort = nw_listener_get_port(listener);
            @synchronized (strongSelf) {
                strongSelf->_listeningPort = boundPort;
                strongSelf->_isListening = YES;
            }
            void (^cb)(uint16_t) = strongSelf.onReadyBlock;
            if (cb) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    cb(boundPort);
                });
            }
        } else if (state == nw_listener_state_failed || state == nw_listener_state_cancelled) {
            @synchronized (strongSelf) {
                strongSelf->_isListening = NO;
                strongSelf->_listeningPort = 0;
            }
            if (state == nw_listener_state_failed && !strongSelf->_stoppedByUser && allowFallback && port > 0) {
                nw_listener_cancel(listener);
                strongSelf->_listener = nil;
                [strongSelf startListenerOnQueueWithPort:0
                                        advertiseBonjour:advertiseBonjour
                                           allowFallback:NO];
            }
        }
    });

    nw_listener_set_new_connection_handler(listener, ^(nw_connection_t connection) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_listener != listener) {
            nw_connection_cancel(connection);
            return;
        }
        [strongSelf acceptConnection:connection];
    });

    _listener = listener;
    nw_listener_start(listener);
    return YES;
}

- (void)acceptConnection:(nw_connection_t)connection {
    while (_clients.count >= kRBMaxConcurrentClients) {
        RBLanClientState *oldest = _clients.firstObject;
        if (!oldest) break;
        oldest.closed = YES;
        nw_connection_cancel(oldest.connection);
        [_clients removeObjectAtIndex:0];
    }

    RBLanClientState *client = [[RBLanClientState alloc] init];
    client.connection = connection;
    client.decoder = [[RBTcpFrameDecoder alloc] init];
    [_clients addObject:client];

    __weak typeof(self) weakSelf = self;
    nw_connection_set_queue(connection, _queue);
    nw_connection_set_state_changed_handler(connection, ^(nw_connection_state_t state, nw_error_t _Nullable error) {
        (void)error;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;

        if (state == nw_connection_state_ready) {
            [strongSelf readNextFromClient:client];
        } else if (state == nw_connection_state_failed || state == nw_connection_state_cancelled) {
            client.closed = YES;
            [strongSelf->_clients removeObject:client];
        }
    });
    nw_connection_start(connection);
}

- (void)readNextFromClient:(RBLanClientState *)client {
    if (client.closed) return;

    __weak typeof(self) weakSelf = self;
    nw_connection_receive(client.connection, 1, 65536, ^(dispatch_data_t _Nullable content,
                                                       nw_content_context_t _Nullable context,
                                                       bool is_complete,
                                                       nw_error_t _Nullable error) {
        (void)context;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || client.closed) return;

        if (content) {
            dispatch_data_apply(content, ^bool(dispatch_data_t region, size_t offset, const void *buffer, size_t size) {
                (void)region; (void)offset;
                [client.decoder appendData:[NSData dataWithBytes:buffer length:size]];
                return true;
            });

            NSError *frameErr = nil;
            NSArray<NSData *> *packets = [client.decoder drainPacketsWithError:&frameErr];
            if (frameErr) {
                client.closed = YES;
                nw_connection_cancel(client.connection);
                [strongSelf->_clients removeObject:client];
                return;
            }

            for (NSData *packet in packets) {
                [strongSelf->_router handleIncomingPacket:packet
                                                transport:RBTransportKindWiFi
                                               replyBlock:^(NSData *replyPacket) {
                    [strongSelf sendPacket:replyPacket toClient:client];
                }];
            }
        }

        if (is_complete || error) {
            client.closed = YES;
            nw_connection_cancel(client.connection);
            [strongSelf->_clients removeObject:client];
            return;
        }

        [strongSelf readNextFromClient:client];
    });
}

- (void)sendPacket:(NSData *)packet toClient:(RBLanClientState *)client {
    NSData *frame = [RBProtocol encodeTcpFrame:packet];
    if (!frame) return;

    dispatch_async(_queue, ^{
        if (client.closed) return;
        dispatch_data_t dd = dispatch_data_create(frame.bytes, frame.length, self->_queue, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        nw_connection_send(client.connection, dd, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t _Nullable error) {
            if (error) {
                client.closed = YES;
                nw_connection_cancel(client.connection);
                [self->_clients removeObject:client];
            }
        });
    });
}

- (void)stop {
    dispatch_sync(_queue, ^{
        self->_stoppedByUser = YES;
        if (self->_pathMonitor) {
            nw_path_monitor_cancel(self->_pathMonitor);
            self->_pathMonitor = nil;
        }
        if (self->_listener) {
            nw_listener_cancel(self->_listener);
            self->_listener = nil;
        }
        for (RBLanClientState *c in self->_clients) {
            c.closed = YES;
            nw_connection_cancel(c.connection);
        }
        [self->_clients removeAllObjects];
        @synchronized (self) {
            self->_isListening = NO;
            self->_listeningPort = 0;
        }
    });
}

+ (nullable NSString *)localIPv4Address {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0) return nil;

    NSString *preferred = nil;
    NSString *fallback = nil;
    for (struct ifaddrs *ifa = interfaces; ifa != NULL; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
        if (!(ifa->ifa_flags & IFF_UP) || (ifa->ifa_flags & IFF_LOOPBACK)) continue;

        char addrBuf[INET_ADDRSTRLEN];
        struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
        if (!inet_ntop(AF_INET, &sin->sin_addr, addrBuf, sizeof(addrBuf))) continue;

        NSString *ip = [NSString stringWithUTF8String:addrBuf];
        if ([ip hasPrefix:@"169.254."]) continue; // skip link-local

        NSString *name = [NSString stringWithUTF8String:ifa->ifa_name];
        if ([name isEqualToString:@"en0"]) {
            preferred = ip;
            break;
        } else if (!fallback && [name hasPrefix:@"en"]) {
            fallback = ip;
        }
    }
    freeifaddrs(interfaces);
    return preferred ?: fallback;
}

@end
