#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface RBStore : NSObject

@property (nonatomic, readonly, copy) NSString *macId;
@property (nonatomic, readonly, copy) NSString *macName;
@property (nonatomic, readonly, copy) NSString *bleLocalName;

@property (nonatomic, readonly, nullable, copy) NSString *pairedDeviceId;
@property (nonatomic, readonly, nullable, copy) NSString *pairedDeviceName;
@property (nonatomic, readonly, nullable, copy) NSData *encKey;
@property (nonatomic, readonly, nullable, copy) NSData *macKey;
@property (nonatomic, readonly) BOOL isPaired;

@property (nonatomic) BOOL dndEnabled;
@property (nonatomic) BOOL ringSoundEnabled;

+ (NSString *)defaultStateFilePath;
- (instancetype)initWithFilePath:(NSString *)filePath;

- (void)savePairedDeviceId:(NSString *)deviceId
                deviceName:(NSString *)deviceName
                    encKey:(NSData *)encKey
                    macKey:(NSData *)macKey;

- (void)clearPairing;
- (BOOL)save;

@end

NS_ASSUME_NONNULL_END
