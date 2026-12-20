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
@property (nonatomic, readwrite) int64_t pausedUntilMs;
@end

@implementation RBStore {
    BOOL _dndEnabled;
    BOOL _ringSoundEnabled;
    BOOL _notifSoundEnabled;
    BOOL _hidePreviewsEnabled;
    BOOL _autoCopyOtpEnabled;
    NSString *_ringSoundName;
    int64_t _pausedUntilMs;
}

+ (NSArray<NSString *> *)availableRingSoundNames {
    return @[@"Glass", @"Ping", @"Submarine", @"Tink", @"Pop", @"Hero"];
}

+ (NSString *)sanitizedRingSoundName:(nullable NSString *)name {
    if (name.length > 0 && [[self availableRingSoundNames] containsObject:name]) {
        return name;
    }
    return @"Glass";
}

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
        _notifSoundEnabled = YES;
        _hidePreviewsEnabled = NO;
        _autoCopyOtpEnabled = NO;
        _ringSoundName = @"Glass";
        _dndEnabled = NO;
        _pausedUntilMs = 0;
        [self loadOrInitialize];
    }
    return self;
}

- (BOOL)isPaired {
    @synchronized (self) {
        return self.pairedDeviceId.length == 16 && self.encKey.length == 32 && self.macKey.length == 32;
    }
}

- (NSString *)bleLocalName {
    NSString *prefix = self.macId.length >= 8 ? [self.macId substringToIndex:8] : self.macId;
    return [NSString stringWithFormat:@"RB-%@", prefix];
}

- (uint16_t)preferredLanPort {
    const char *s = self.macId.UTF8String;
    uint32_t hash = 2166136261u;
    if (s) {
        while (*s) {
            hash ^= (uint8_t)(*s++);
            hash *= 16777619u;
        }
    }
    return (uint16_t)(49152u + (hash % 10000u));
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
    if ([dict[@"notifSoundEnabled"] isKindOfClass:[NSNumber class]]) {
        _notifSoundEnabled = [dict[@"notifSoundEnabled"] boolValue];
    }
    if ([dict[@"hidePreviewsEnabled"] isKindOfClass:[NSNumber class]]) {
        _hidePreviewsEnabled = [dict[@"hidePreviewsEnabled"] boolValue];
    }
    if ([dict[@"autoCopyOtpEnabled"] isKindOfClass:[NSNumber class]]) {
        _autoCopyOtpEnabled = [dict[@"autoCopyOtpEnabled"] boolValue];
    }
    if ([dict[@"ringSoundName"] isKindOfClass:[NSString class]]) {
        _ringSoundName = [[RBStore sanitizedRingSoundName:dict[@"ringSoundName"]] copy];
    }
    if ([dict[@"pausedUntilMs"] isKindOfClass:[NSNumber class]]) {
        _pausedUntilMs = [dict[@"pausedUntilMs"] longLongValue];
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

- (BOOL)dndEnabled {
    @synchronized (self) { return _dndEnabled; }
}

- (void)setDndEnabled:(BOOL)dndEnabled {
    @synchronized (self) {
        _dndEnabled = dndEnabled;
        _pausedUntilMs = 0;
        [self save];
    }
}

- (BOOL)ringSoundEnabled {
    @synchronized (self) { return _ringSoundEnabled; }
}

- (void)setRingSoundEnabled:(BOOL)ringSoundEnabled {
    @synchronized (self) {
        _ringSoundEnabled = ringSoundEnabled;
        [self save];
    }
}

- (BOOL)notifSoundEnabled {
    @synchronized (self) { return _notifSoundEnabled; }
}

- (void)setNotifSoundEnabled:(BOOL)notifSoundEnabled {
    @synchronized (self) {
        _notifSoundEnabled = notifSoundEnabled;
        [self save];
    }
}

- (BOOL)hidePreviewsEnabled {
    @synchronized (self) { return _hidePreviewsEnabled; }
}

- (void)setHidePreviewsEnabled:(BOOL)hidePreviewsEnabled {
    @synchronized (self) {
        _hidePreviewsEnabled = hidePreviewsEnabled;
        [self save];
    }
}

- (BOOL)autoCopyOtpEnabled {
    @synchronized (self) { return _autoCopyOtpEnabled; }
}

- (void)setAutoCopyOtpEnabled:(BOOL)autoCopyOtpEnabled {
    @synchronized (self) {
        _autoCopyOtpEnabled = autoCopyOtpEnabled;
        [self save];
    }
}

- (NSString *)ringSoundName {
    @synchronized (self) { return _ringSoundName ?: @"Glass"; }
}

- (void)setRingSoundName:(NSString *)ringSoundName {
    @synchronized (self) {
        _ringSoundName = [[RBStore sanitizedRingSoundName:ringSoundName] copy];
        [self save];
    }
}

- (int64_t)pausedUntilMs {
    @synchronized (self) { return _pausedUntilMs; }
}

- (BOOL)isAlertsPausedAtMs:(int64_t)nowMs {
    @synchronized (self) {
        return _dndEnabled || (_pausedUntilMs > 0 && nowMs < _pausedUntilMs);
    }
}

- (int64_t)remainingPauseSecondsAtMs:(int64_t)nowMs {
    @synchronized (self) {
        if (_pausedUntilMs <= nowMs) return 0;
        return (_pausedUntilMs - nowMs + 999LL) / 1000LL;
    }
}

- (void)pauseForSeconds:(int64_t)seconds fromMs:(int64_t)nowMs {
    @synchronized (self) {
        _dndEnabled = NO;
        _pausedUntilMs = (seconds > 0) ? (nowMs + seconds * 1000LL) : 0;
        [self save];
    }
}

- (void)resumeAlerts {
    @synchronized (self) {
        _dndEnabled = NO;
        _pausedUntilMs = 0;
        [self save];
    }
}

- (BOOL)clearExpiredPauseAtMs:(int64_t)nowMs {
    @synchronized (self) {
        if (_pausedUntilMs > 0 && nowMs >= _pausedUntilMs) {
            _pausedUntilMs = 0;
            [self save];
            return YES;
        }
        return NO;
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
        dict[@"dndEnabled"] = @(_dndEnabled);
        dict[@"ringSoundEnabled"] = @(_ringSoundEnabled);
        dict[@"notifSoundEnabled"] = @(_notifSoundEnabled);
        dict[@"hidePreviewsEnabled"] = @(_hidePreviewsEnabled);
        dict[@"autoCopyOtpEnabled"] = @(_autoCopyOtpEnabled);
        dict[@"ringSoundName"] = _ringSoundName ?: @"Glass";
        if (_pausedUntilMs > 0) {
            dict[@"pausedUntilMs"] = @(_pausedUntilMs);
        }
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
