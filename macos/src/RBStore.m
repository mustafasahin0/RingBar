#import "RBStore.h"
#import "RBCrypto.h"
#import <sys/stat.h>

@interface RBStore ()
@property (nonatomic, copy) NSString *filePath;
@property (nonatomic, readwrite, copy) NSString *macId;
@property (nonatomic, readwrite, copy) NSString *macName;
@property (nonatomic, readwrite, nullable, copy) NSString *pairedDeviceId;
@property (nonatomic, readwrite, nullable, copy) NSString *pairedDeviceName;
@property (nonatomic, readwrite, nullable, copy) NSData *encKey;
@property (nonatomic, readwrite, nullable, copy) NSData *macKey;
@end

@implementation RBStore

+ (NSString *)defaultStateFilePath {
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES);
    NSString *base = paths.firstObject ?: NSTemporaryDirectory();
    return [[base stringByAppendingPathComponent:@"RingBar"] stringByAppendingPathComponent:@"state.json"];
}

+ (NSString *)defaultComputerName {
    NSString *host = [[NSProcessInfo processInfo] hostName];
    if ([host hasSuffix:@".local"]) {
        host = [host substringToIndex:host.length - 6];
    }
    host = [host stringByReplacingOccurrencesOfString:@"-" withString:@" "];
    return host.length > 0 ? host : @"Mac";
}

- (instancetype)initWithFilePath:(NSString *)filePath {
    self = [super init];
    if (self) {
        _filePath = [filePath copy];
        _ringSoundEnabled = YES;
        _dndEnabled = NO;
        [self loadOrInitialize];
    }
    return self;
}

- (BOOL)isPaired {
    return self.pairedDeviceId.length == 16 && self.encKey.length == 32 && self.macKey.length == 32;
}

- (NSString *)bleLocalName {
    NSString *prefix = self.macId.length >= 8 ? [self.macId substringToIndex:8] : self.macId;
    return [NSString stringWithFormat:@"RB-%@", prefix];
}

- (void)loadOrInitialize {
    NSData *data = [NSData dataWithContentsOfFile:self.filePath];
    NSDictionary *dict = nil;
    if (data.length > 0) {
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([parsed isKindOfClass:[NSDictionary class]]) {
            dict = (NSDictionary *)parsed;
        }
    }

    NSString *savedMacId = [dict[@"macId"] isKindOfClass:[NSString class]] ? dict[@"macId"] : nil;
    if (savedMacId.length == 16 && [RBCrypto dataFromHexString:savedMacId].length == 8) {
        self.macId = [savedMacId lowercaseString];
    } else {
        self.macId = [RBCrypto randomHexId:8];
    }

    NSString *savedName = [dict[@"macName"] isKindOfClass:[NSString class]] ? dict[@"macName"] : nil;
    self.macName = savedName.length > 0 ? savedName : [RBStore defaultComputerName];

    NSString *devId = [dict[@"pairedDeviceId"] isKindOfClass:[NSString class]] ? dict[@"pairedDeviceId"] : nil;
    NSString *devName = [dict[@"pairedDeviceName"] isKindOfClass:[NSString class]] ? dict[@"pairedDeviceName"] : nil;
    NSString *encHex = [dict[@"encKeyHex"] isKindOfClass:[NSString class]] ? dict[@"encKeyHex"] : nil;
    NSString *macHex = [dict[@"macKeyHex"] isKindOfClass:[NSString class]] ? dict[@"macKeyHex"] : nil;
    NSData *enc = encHex ? [RBCrypto dataFromHexString:encHex] : nil;
    NSData *mac = macHex ? [RBCrypto dataFromHexString:macHex] : nil;

    if (devId.length == 16 && enc.length == 32 && mac.length == 32) {
        self.pairedDeviceId = [devId lowercaseString];
        self.pairedDeviceName = devName.length > 0 ? devName : @"Android Phone";
        self.encKey = enc;
        self.macKey = mac;
    }

    if ([dict[@"dndEnabled"] isKindOfClass:[NSNumber class]]) {
        _dndEnabled = [dict[@"dndEnabled"] boolValue];
    }
    if ([dict[@"ringSoundEnabled"] isKindOfClass:[NSNumber class]]) {
        _ringSoundEnabled = [dict[@"ringSoundEnabled"] boolValue];
    }

    if (!dict) {
        [self save];
    }
}

- (void)savePairedDeviceId:(NSString *)deviceId
                deviceName:(NSString *)deviceName
                    encKey:(NSData *)encKey
                    macKey:(NSData *)macKey {
    @synchronized (self) {
        self.pairedDeviceId = [deviceId lowercaseString];
        self.pairedDeviceName = deviceName.length > 0 ? deviceName : @"Android Phone";
        self.encKey = encKey;
        self.macKey = macKey;
        [self save];
    }
}

- (void)clearPairing {
    @synchronized (self) {
        self.pairedDeviceId = nil;
        self.pairedDeviceName = nil;
        self.encKey = nil;
        self.macKey = nil;
        [self save];
    }
}

- (void)setDndEnabled:(BOOL)dndEnabled {
    @synchronized (self) {
        _dndEnabled = dndEnabled;
        [self save];
    }
}

- (void)setRingSoundEnabled:(BOOL)ringSoundEnabled {
    @synchronized (self) {
        _ringSoundEnabled = ringSoundEnabled;
        [self save];
    }
}

- (BOOL)save {
    @synchronized (self) {
        NSString *dir = [self.filePath stringByDeletingLastPathComponent];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:dir]) {
            [fm createDirectoryAtPath:dir
          withIntermediateDirectories:YES
                           attributes:@{NSFilePosixPermissions: @0700}
                                error:nil];
        }

        NSMutableDictionary *dict = [NSMutableDictionary dictionary];
        dict[@"macId"] = self.macId;
        dict[@"macName"] = self.macName;
        dict[@"dndEnabled"] = @(self.dndEnabled);
        dict[@"ringSoundEnabled"] = @(self.ringSoundEnabled);
        if (self.isPaired) {
            dict[@"pairedDeviceId"] = self.pairedDeviceId;
            dict[@"pairedDeviceName"] = self.pairedDeviceName ?: @"Android Phone";
            dict[@"encKeyHex"] = [RBCrypto hexStringFromData:self.encKey];
            dict[@"macKeyHex"] = [RBCrypto hexStringFromData:self.macKey];
        }

        NSData *json = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:nil];
        if (!json) return NO;

        NSString *tmpPath = [self.filePath stringByAppendingString:@".tmp"];
        int fd = open(tmpPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (fd < 0) return NO;
        ssize_t written = write(fd, json.bytes, json.length);
        close(fd);
        if (written != (ssize_t)json.length) {
            unlink(tmpPath.fileSystemRepresentation);
            return NO;
        }
        chmod(tmpPath.fileSystemRepresentation, 0600);
        if (rename(tmpPath.fileSystemRepresentation, self.filePath.fileSystemRepresentation) != 0) {
            unlink(tmpPath.fileSystemRepresentation);
            return NO;
        }
        return YES;
    }
}

@end
