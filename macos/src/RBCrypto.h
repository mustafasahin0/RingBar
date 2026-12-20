#import <Foundation/Foundation.h>
#import <Security/Security.h>

NS_ASSUME_NONNULL_BEGIN

@interface RBEphemeralKeyPair : NSObject
@property (nonatomic, readonly) SecKeyRef privateKey;
@property (nonatomic, readonly) NSData *publicKeyX963; // 65 bytes: 0x04 || X(32) || Y(32)
@end

@interface RBDerivedKeys : NSObject
@property (nonatomic, readonly) NSData *encKey;       // 32 bytes (AES-256-CTR)
@property (nonatomic, readonly) NSData *macKey;       // 32 bytes (HMAC-SHA256)
@property (nonatomic, readonly) NSString *sasCode;    // 6 digits, e.g. "021050"
@property (nonatomic, readonly) NSString *formattedSasCode; // e.g. "021 050"
@end

@interface RBCrypto : NSObject

+ (nullable RBEphemeralKeyPair *)generateEphemeralKeyPair:(NSError * _Nullable * _Nullable)error;

+ (nullable RBEphemeralKeyPair *)importKeyPairWithPublicX963:(NSData *)publicX963
                                               privateScalar:(NSData *)privateScalar
                                                       error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSData *)computeECDHSharedSecretWithPrivateKey:(SecKeyRef)privateKey
                                            peerPublicX963:(NSData *)peerPublicX963
                                                     error:(NSError * _Nullable * _Nullable)error;

+ (nullable RBDerivedKeys *)deriveKeysFromSharedSecret:(NSData *)sharedSecret
                                         macPublicX963:(NSData *)macPublicX963
                                     androidPublicX963:(NSData *)androidPublicX963
                                                 macId:(NSString *)macId
                                             androidId:(NSString *)androidId;

+ (nullable NSData *)sealEnvelopeWithMsgType:(uint8_t)msgType
                                 senderIdHex:(NSString *)senderIdHex
                                   plaintext:(NSData *)plaintext
                                      encKey:(NSData *)encKey
                                      macKey:(NSData *)macKey
                                  explicitIV:(nullable NSData *)explicitIV
                                       error:(NSError * _Nullable * _Nullable)error;

+ (nullable NSData *)openEnvelope:(NSData *)wirePacket
                  expectedMsgType:(uint8_t)expectedMsgType
                           encKey:(NSData *)encKey
                           macKey:(NSData *)macKey
                      senderIdOut:(NSString * _Nullable * _Nullable)senderIdOut
                            error:(NSError * _Nullable * _Nullable)error;

+ (NSData *)randomBytes:(NSUInteger)length;
+ (NSString *)randomHexId:(NSUInteger)byteLength;
+ (NSString *)hexStringFromData:(NSData *)data;
+ (nullable NSData *)dataFromHexString:(NSString *)hex;

@end

NS_ASSUME_NONNULL_END
