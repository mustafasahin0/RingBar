#import "RBBleServer.h"
#import "RBProtocol.h"
#import <CoreBluetooth/CoreBluetooth.h>

@interface RBBlePendingChunk : NSObject
@property (nonatomic, strong) CBCentral *central;
@property (nonatomic, strong) NSData *chunkData;
@end

@implementation RBBlePendingChunk
@end

@interface RBBleServer () <CBPeripheralManagerDelegate>
@end

@implementation RBBleServer {
    RBEventRouter *_router;
    dispatch_queue_t _queue;
    CBPeripheralManager *_peripheralManager;
    CBMutableCharacteristic *_rxChar;
    CBMutableCharacteristic *_txChar;
    NSMutableDictionary<NSUUID *, RBBleReassembler *> *_reassemblers;
    NSMutableArray<RBBlePendingChunk *> *_txQueue;
    uint8_t _txSeq;
    BOOL _serviceAdded;
    BOOL _isAdvertising;
}

- (instancetype)initWithRouter:(RBEventRouter *)router {
    self = [super init];
    if (self) {
        _router = router;
        _queue = dispatch_queue_create("com.ringbar.ble", DISPATCH_QUEUE_SERIAL);
        _reassemblers = [NSMutableDictionary dictionary];
        _txQueue = [NSMutableArray array];
    }
    return self;
}

- (BOOL)isAdvertising {
    @synchronized (self) { return _isAdvertising; }
}

- (void)start {
    dispatch_async(_queue, ^{
        if (self->_peripheralManager) return;
        self->_peripheralManager = [[CBPeripheralManager alloc] initWithDelegate:self
                                                                           queue:self->_queue
                                                                         options:@{CBPeripheralManagerOptionShowPowerAlertKey: @NO}];
    });
}

- (void)ensureAdvertisingAfterWake {
    dispatch_async(_queue, ^{
        if (!self->_peripheralManager) return;
        if (self->_peripheralManager.state == CBManagerStatePoweredOn && self->_serviceAdded && !self->_isAdvertising) {
            [self beginAdvertising];
        }
    });
}

- (void)stop {
    dispatch_async(_queue, ^{
        if (!self->_peripheralManager) return;
        [self->_peripheralManager stopAdvertising];
        [self->_peripheralManager removeAllServices];
        self->_peripheralManager.delegate = nil;
        self->_peripheralManager = nil;
        self->_serviceAdded = NO;
        [self->_reassemblers removeAllObjects];
        [self->_txQueue removeAllObjects];
        @synchronized (self) { self->_isAdvertising = NO; }
    });
}

- (void)notifyStateReady:(BOOL)ready text:(NSString *)text {
    void (^cb)(BOOL, NSString *) = self.onStateChangeBlock;
    if (cb) {
        dispatch_async(dispatch_get_main_queue(), ^{
            cb(ready, text);
        });
    }
}

- (void)peripheralManagerDidUpdateState:(CBPeripheralManager *)peripheral {
    if (peripheral.state == CBManagerStatePoweredOn) {
        if (!_serviceAdded) {
            CBUUID *serviceUUID = [CBUUID UUIDWithString:kRBBleServiceUUID];
            CBUUID *rxUUID = [CBUUID UUIDWithString:kRBBleRxCharUUID];
            CBUUID *txUUID = [CBUUID UUIDWithString:kRBBleTxCharUUID];

            _rxChar = [[CBMutableCharacteristic alloc] initWithType:rxUUID
                                                         properties:(CBCharacteristicPropertyWrite | CBCharacteristicPropertyWriteWithoutResponse)
                                                              value:nil
                                                        permissions:CBAttributePermissionsWriteable];
            _txChar = [[CBMutableCharacteristic alloc] initWithType:txUUID
                                                         properties:CBCharacteristicPropertyNotify
                                                              value:nil
                                                        permissions:CBAttributePermissionsReadable];

            CBMutableService *service = [[CBMutableService alloc] initWithType:serviceUUID primary:YES];
            service.characteristics = @[_rxChar, _txChar];
            [peripheral addService:service];
        } else {
            [self beginAdvertising];
        }
    } else {
        @synchronized (self) { _isAdvertising = NO; }
        NSString *status = @"Bluetooth Unavailable";
        if (peripheral.state == CBManagerStatePoweredOff) status = @"Bluetooth Off";
        else if (peripheral.state == CBManagerStateUnauthorized) status = @"Bluetooth Permission Needed";
        [self notifyStateReady:NO text:status];
    }
}

- (void)peripheralManager:(CBPeripheralManager *)peripheral didAddService:(CBService *)service error:(nullable NSError *)error {
    (void)peripheral; (void)service;
    if (error) {
        [self notifyStateReady:NO text:@"Bluetooth Service Error"];
        return;
    }
    _serviceAdded = YES;
    [self beginAdvertising];
}

- (void)beginAdvertising {
    if (!_peripheralManager || _peripheralManager.state != CBManagerStatePoweredOn) return;
    CBUUID *serviceUUID = [CBUUID UUIDWithString:kRBBleServiceUUID];
    [_peripheralManager startAdvertising:@{
        CBAdvertisementDataServiceUUIDsKey: @[serviceUUID],
        CBAdvertisementDataLocalNameKey: _router.store.bleLocalName
    }];
}

- (void)peripheralManagerDidStartAdvertising:(CBPeripheralManager *)peripheral error:(nullable NSError *)error {
    (void)peripheral;
    BOOL ok = (error == nil);
    @synchronized (self) { _isAdvertising = ok; }
    [self notifyStateReady:ok text:(ok ? @"Bluetooth Ready" : @"Bluetooth Advertising Failed")];
}

- (void)peripheralManager:(CBPeripheralManager *)peripheral
                  central:(CBCentral *)central
didUnsubscribeFromCharacteristic:(CBCharacteristic *)characteristic {
    (void)peripheral; (void)characteristic;
    [_reassemblers removeObjectForKey:central.identifier];
    // Drop queued chunks for disconnected central
    NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _txQueue.count; i++) {
        if ([_txQueue[i].central.identifier isEqual:central.identifier]) {
            [toRemove addIndex:i];
        }
    }
    [_txQueue removeObjectsAtIndexes:toRemove];
}

- (void)peripheralManager:(CBPeripheralManager *)peripheral didReceiveWriteRequests:(NSArray<CBATTRequest *> *)requests {
    if (requests.count == 0) return;

    // Respond promptly once for the write batch
    [peripheral respondToRequest:requests.firstObject withResult:CBATTErrorSuccess];

    for (CBATTRequest *req in requests) {
        if (![req.characteristic.UUID isEqual:_rxChar.UUID] || req.value.length == 0) {
            continue;
        }
        CBCentral *central = req.central;
        RBBleReassembler *reassembler = _reassemblers[central.identifier];
        if (!reassembler) {
            if (_reassemblers.count >= 4) {
                [_reassemblers removeAllObjects];
            }
            reassembler = [[RBBleReassembler alloc] init];
            _reassemblers[central.identifier] = reassembler;
        }

        NSData *fullPacket = [reassembler ingestChunk:req.value];
        if (fullPacket) {
            __weak typeof(self) weakSelf = self;
            [_router handleIncomingPacket:fullPacket
                                transport:RBTransportKindBluetooth
                               replyBlock:^(NSData *replyPacket) {
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (strongSelf) {
                    [strongSelf enqueueReplyPacket:replyPacket forCentral:central];
                }
            }];
        }
    }
}

- (void)enqueueReplyPacket:(NSData *)packet forCentral:(CBCentral *)central {
    dispatch_async(_queue, ^{
        if (!self->_txChar || !self->_peripheralManager) return;
        NSUInteger maxUpdate = central.maximumUpdateValueLength;
        NSUInteger effectiveMtu = (maxUpdate >= 20) ? (maxUpdate + 3) : 23;
        uint8_t seq = self->_txSeq++;
        NSArray<NSData *> *chunks = [RBProtocol chunkPacketForBle:packet msgSeq:seq mtu:effectiveMtu];
        for (NSData *chunk in chunks) {
            RBBlePendingChunk *item = [[RBBlePendingChunk alloc] init];
            item.central = central;
            item.chunkData = chunk;
            [self->_txQueue addObject:item];
        }
        [self flushTxQueue];
    });
}

- (void)flushTxQueue {
    while (_txQueue.count > 0 && _peripheralManager && _txChar) {
        RBBlePendingChunk *next = _txQueue.firstObject;
        BOOL sent = [_peripheralManager updateValue:next.chunkData
                                  forCharacteristic:_txChar
                               onSubscribedCentrals:@[next.central]];
        if (sent) {
            [_txQueue removeObjectAtIndex:0];
        } else {
            break; // CoreBluetooth will invoke peripheralManagerIsReadyToUpdateSubscribers:
        }
    }
}

- (void)peripheralManagerIsReadyToUpdateSubscribers:(CBPeripheralManager *)peripheral {
    (void)peripheral;
    [self flushTxQueue];
}

@end
