#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RBStore : NSObject

@property (nonatomic, readonly, copy) NSString *macId;
@property (nonatomic, readonly, copy) NSString *macName;
@property (nonatomic, readonly, copy) NSString *bleLocalName;
@property (nonatomic, readonly) uint16_t preferredLanPort;

@property (nonatomic, readonly, nullable, copy) NSString *pairedDeviceId;
@property (nonatomic, readonly, nullable, copy) NSString *pairedDeviceName;
@property (nonatomic, readonly, nullable, copy) NSData *encKey;
@property (nonatomic, readonly, nullable, copy) NSData *macKey;
@property (nonatomic, readonly) BOOL isPaired;

@property (nonatomic) BOOL dndEnabled;
@property (nonatomic) BOOL ringSoundEnabled;
@property (nonatomic) BOOL notifSoundEnabled;
@property (nonatomic) BOOL hidePreviewsEnabled;
@property (nonatomic) BOOL autoCopyOtpEnabled;
@property (nonatomic, copy) NSString *ringSoundName;
@property (nonatomic, readonly) int64_t pausedUntilMs;

+ (NSString *)defaultStateFilePath;
+ (NSArray<NSString *> *)availableRingSoundNames;
- (instancetype)initWithFilePath:(NSString *)filePath;

- (BOOL)isAlertsPausedAtMs:(int64_t)nowMs;
- (int64_t)remainingPauseSecondsAtMs:(int64_t)nowMs;
- (void)pauseForSeconds:(int64_t)seconds fromMs:(int64_t)nowMs;
- (void)resumeAlerts;
- (BOOL)clearExpiredPauseAtMs:(int64_t)nowMs;

- (void)savePairedDeviceId:(NSString *)deviceId
                deviceName:(NSString *)deviceName
                    encKey:(NSData *)encKey
                    macKey:(NSData *)macKey;

- (void)clearPairing;
- (BOOL)save;

@end

NS_ASSUME_NONNULL_END
