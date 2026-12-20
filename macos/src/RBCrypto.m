#import "RBCrypto.h"
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonHMAC.h>
#import <CommonCrypto/CommonRandom.h>
#import <string.h>

static NSString * const kRBCryptoErrorDomain = @"com.ringbar.crypto";
static const uint8_t kRBWireVersion = 0x01;
static const NSUInteger kRBHeaderLength = 10; // version(1) + msgType(1) + senderId(8)
static const NSUInteger kRBIVLength = 16;
static const NSUInteger kRBTagLength = 16;

@interface RBEphemeralKeyPair ()
@property (nonatomic, readwrite) SecKeyRef privateKey;
@property (nonatomic, readwrite) NSData *publicKeyX963;
@end

@implementation RBEphemeralKeyPair

- (instancetype)initWithPrivateKey:(SecKeyRef)privateKey publicKeyX963:(NSData *)publicKeyX963 {
    self = [super init];
    if (self) {
        CFRetain(privateKey);
        _privateKey = privateKey;
        _publicKeyX963 = [publicKeyX963 copy];
    }
    return self;
}

- (void)dealloc {
    if (_privateKey) {
        CFRelease(_privateKey);
        _privateKey = NULL;
    }
}

@end

@interface RBDerivedKeys ()
@property (nonatomic, readwrite) NSData *encKey;
@property (nonatomic, readwrite) NSData *macKey;
@property (nonatomic, readwrite) NSString *sasCode;
@end

@implementation RBDerivedKeys

- (instancetype)initWithEncKey:(NSData *)encKey macKey:(NSData *)macKey sasCode:(NSString *)sasCode {
    self = [super init];
    if (self) {
        _encKey = [encKey copy];
        _macKey = [macKey copy];
        _sasCode = [sasCode copy];
    }
    return self;
}

- (NSString *)formattedSasCode {
    if (self.sasCode.length == 6) {
        return [NSString stringWithFormat:@"%@ %@",
                [self.sasCode substringToIndex:3],
                [self.sasCode substringFromIndex:3]];
    }
    return self.sasCode;
}

@end

static NSError *RBCryptoError(NSInteger code, NSString *msg) {
    return [NSError errorWithDomain:kRBCryptoErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static void RBHmacSha256(const void *key, size_t keyLen, const void *data, size_t dataLen, uint8_t outMac[CC_SHA256_DIGEST_LENGTH]) {
    CCHmac(kCCHmacAlgSHA256, key, keyLen, data, dataLen, outMac);
}

@implementation RBCrypto

+ (nullable RBEphemeralKeyPair *)generateEphemeralKeyPair:(NSError * _Nullable * _Nullable)error {
    NSDictionary *attrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
        (__bridge id)kSecAttrKeySizeInBits: @256,
        (__bridge id)kSecAttrIsPermanent: @NO
    };
    CFErrorRef cfErr = NULL;
    SecKeyRef privKey = SecKeyCreateRandomKey((__bridge CFDictionaryRef)attrs, &cfErr);
    if (!privKey) {
        if (error) *error = cfErr ? CFBridgingRelease(cfErr) : RBCryptoError(1, @"Failed to generate P-256 key");
        else if (cfErr) CFRelease(cfErr);
        return nil;
    }
    SecKeyRef pubKey = SecKeyCopyPublicKey(privKey);
    if (!pubKey) {
        CFRelease(privKey);
        if (error) *error = RBCryptoError(2, @"Failed to extract P-256 public key");
        return nil;
    }
    NSData *pubData = CFBridgingRelease(SecKeyCopyExternalRepresentation(pubKey, &cfErr));
    CFRelease(pubKey);
    if (!pubData || pubData.length != 65) {
        CFRelease(privKey);
        if (error) *error = cfErr ? CFBridgingRelease(cfErr) : RBCryptoError(3, @"Invalid P-256 public key representation");
        else if (cfErr) CFRelease(cfErr);
        return nil;
    }
    RBEphemeralKeyPair *pair = [[RBEphemeralKeyPair alloc] initWithPrivateKey:privKey publicKeyX963:pubData];
    CFRelease(privKey);
    return pair;
}

+ (nullable RBEphemeralKeyPair *)importKeyPairWithPublicX963:(NSData *)publicX963
                                               privateScalar:(NSData *)privateScalar
                                                       error:(NSError * _Nullable * _Nullable)error {
    if (publicX963.length != 65 || privateScalar.length != 32) {
        if (error) *error = RBCryptoError(4, @"Invalid P-256 key material length");
        return nil;
    }
    NSMutableData *x963Priv = [NSMutableData dataWithCapacity:97];
    [x963Priv appendData:publicX963];
    [x963Priv appendData:privateScalar];

    NSDictionary *attrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
        (__bridge id)kSecAttrKeySizeInBits: @256
    };
    CFErrorRef cfErr = NULL;
    SecKeyRef privKey = SecKeyCreateWithData((__bridge CFDataRef)x963Priv, (__bridge CFDictionaryRef)attrs, &cfErr);
    memset(x963Priv.mutableBytes, 0, x963Priv.length);
    if (!privKey) {
        if (error) *error = cfErr ? CFBridgingRelease(cfErr) : RBCryptoError(5, @"Failed to import P-256 private key");
        else if (cfErr) CFRelease(cfErr);
        return nil;
    }
    RBEphemeralKeyPair *pair = [[RBEphemeralKeyPair alloc] initWithPrivateKey:privKey publicKeyX963:publicX963];
    CFRelease(privKey);
    return pair;
}

+ (nullable NSData *)computeECDHSharedSecretWithPrivateKey:(SecKeyRef)privateKey
                                            peerPublicX963:(NSData *)peerPublicX963
                                                     error:(NSError * _Nullable * _Nullable)error {
    if (!privateKey || peerPublicX963.length != 65 || ((const uint8_t *)peerPublicX963.bytes)[0] != 0x04) {
        if (error) *error = RBCryptoError(6, @"Invalid peer P-256 X9.63 public key");
        return nil;
    }
    NSDictionary *pubAttrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPublic,
        (__bridge id)kSecAttrKeySizeInBits: @256
    };
    CFErrorRef cfErr = NULL;
    SecKeyRef peerKey = SecKeyCreateWithData((__bridge CFDataRef)peerPublicX963, (__bridge CFDictionaryRef)pubAttrs, &cfErr);
    if (!peerKey) {
        if (error) *error = cfErr ? CFBridgingRelease(cfErr) : RBCryptoError(7, @"Failed to parse peer P-256 key");
        else if (cfErr) CFRelease(cfErr);
        return nil;
    }
    NSData *secret = CFBridgingRelease(SecKeyCopyKeyExchangeResult(
        privateKey,
        kSecKeyAlgorithmECDHKeyExchangeStandard,
        peerKey,
        (__bridge CFDictionaryRef)@{},
        &cfErr
    ));
    CFRelease(peerKey);
    if (!secret || secret.length != 32) {
        if (error) *error = cfErr ? CFBridgingRelease(cfErr) : RBCryptoError(8, @"ECDH key exchange failed");
        else if (cfErr) CFRelease(cfErr);
        return nil;
    }
    return secret;
}

+ (nullable RBDerivedKeys *)deriveKeysFromSharedSecret:(NSData *)sharedSecret
                                         macPublicX963:(NSData *)macPublicX963
                                     androidPublicX963:(NSData *)androidPublicX963
                                                 macId:(NSString *)macId
                                             androidId:(NSString *)androidId {
    if (sharedSecret.length != 32 || macPublicX963.length != 65 || androidPublicX963.length != 65) {
        return nil;
    }
    NSMutableData *salt = [NSMutableData dataWithCapacity:130];
    [salt appendData:macPublicX963];
    [salt appendData:androidPublicX963];

    NSString *infoStr = [NSString stringWithFormat:@"RingBar-v1|%@|%@",
                         [macId lowercaseString], [androidId lowercaseString]];
    NSData *infoData = [infoStr dataUsingEncoding:NSUTF8StringEncoding];

    // HKDF-Extract: PRK = HMAC-SHA256(salt, sharedSecret)
    uint8_t prk[CC_SHA256_DIGEST_LENGTH];
    RBHmacSha256(salt.bytes, salt.length, sharedSecret.bytes, sharedSecret.length, prk);

    // HKDF-Expand: 68 bytes (3 blocks of 32 bytes)
    uint8_t okm[96];
    uint8_t prevT[CC_SHA256_DIGEST_LENGTH];
    size_t prevLen = 0;

    NSMutableData *stepBuf = [NSMutableData dataWithCapacity:CC_SHA256_DIGEST_LENGTH + infoData.length + 1];
    for (uint8_t counter = 1; counter <= 3; counter++) {
        [stepBuf setLength:0];
        if (prevLen > 0) {
            [stepBuf appendBytes:prevT length:prevLen];
        }
        [stepBuf appendData:infoData];
        [stepBuf appendBytes:&counter length:1];
        RBHmacSha256(prk, sizeof(prk), stepBuf.bytes, stepBuf.length, prevT);
        memcpy(okm + (counter - 1) * CC_SHA256_DIGEST_LENGTH, prevT, CC_SHA256_DIGEST_LENGTH);
        prevLen = CC_SHA256_DIGEST_LENGTH;
    }

    NSData *encKey = [NSData dataWithBytes:okm length:32];
    NSData *macKey = [NSData dataWithBytes:okm + 32 length:32];
    uint32_t sasRaw = ((uint32_t)okm[64] << 24) |
                      ((uint32_t)okm[65] << 16) |
                      ((uint32_t)okm[66] << 8)  |
                      ((uint32_t)okm[67]);
    NSString *sasCode = [NSString stringWithFormat:@"%06u", (unsigned)(sasRaw % 1000000U)];

    memset(prk, 0, sizeof(prk));
    memset(okm, 0, sizeof(okm));
    memset(prevT, 0, sizeof(prevT));

    return [[RBDerivedKeys alloc] initWithEncKey:encKey macKey:macKey sasCode:sasCode];
}

+ (nullable NSData *)aesCtrTransform:(NSData *)input
                                 key:(NSData *)key
                                  iv:(NSData *)iv
                               error:(NSError * _Nullable * _Nullable)error {
    if (key.length != 32 || iv.length != kRBIVLength) {
        if (error) *error = RBCryptoError(9, @"Invalid AES-256-CTR key or IV length");
        return nil;
    }
    if (input.length == 0) {
        return [NSData data];
    }
    CCCryptorRef cryptor = NULL;
    CCCryptorStatus status = CCCryptorCreateWithMode(
        kCCEncrypt,
        kCCModeCTR,
        kCCAlgorithmAES,
        ccNoPadding,
        iv.bytes,
        key.bytes,
        key.length,
        NULL,
        0,
        0,
        kCCModeOptionCTR_BE,
        &cryptor
    );
    if (status != kCCSuccess || !cryptor) {
        if (error) *error = RBCryptoError(10, @"Failed to initialize AES-256-CTR cryptor");
        return nil;
    }
    NSMutableData *outData = [NSMutableData dataWithLength:input.length];
    size_t moved = 0;
    status = CCCryptorUpdate(cryptor, input.bytes, input.length, outData.mutableBytes, outData.length, &moved);
    CCCryptorRelease(cryptor);
    if (status != kCCSuccess || moved != input.length) {
        if (error) *error = RBCryptoError(11, @"AES-256-CTR transform failed");
        return nil;
    }
    return outData;
}

+ (nullable NSData *)sealEnvelopeWithMsgType:(uint8_t)msgType
                                 senderIdHex:(NSString *)senderIdHex
                                   plaintext:(NSData *)plaintext
                                      encKey:(NSData *)encKey
                                      macKey:(NSData *)macKey
                                  explicitIV:(nullable NSData *)explicitIV
                                       error:(NSError * _Nullable * _Nullable)error {
    NSData *senderBytes = [self dataFromHexString:senderIdHex];
    if (senderBytes.length != 8 || encKey.length != 32 || macKey.length != 32) {
        if (error) *error = RBCryptoError(12, @"Invalid senderId or key lengths");
        return nil;
    }
    NSData *iv = explicitIV ?: [self randomBytes:kRBIVLength];
    if (iv.length != kRBIVLength) {
        if (error) *error = RBCryptoError(13, @"Invalid IV length");
        return nil;
    }
    NSData *ciphertext = [self aesCtrTransform:plaintext key:encKey iv:iv error:error];
    if (!ciphertext) {
        return nil;
    }
    NSMutableData *packet = [NSMutableData dataWithCapacity:kRBHeaderLength + kRBIVLength + ciphertext.length + kRBTagLength];
    uint8_t prefix[2] = { kRBWireVersion, msgType };
    [packet appendBytes:prefix length:2];
    [packet appendData:senderBytes];
    [packet appendData:iv];
    [packet appendData:ciphertext];

    uint8_t fullMac[CC_SHA256_DIGEST_LENGTH];
    RBHmacSha256(macKey.bytes, macKey.length, packet.bytes, packet.length, fullMac);
    [packet appendBytes:fullMac length:kRBTagLength];
    memset(fullMac, 0, sizeof(fullMac));
    return packet;
}

+ (nullable NSData *)openEnvelope:(NSData *)wirePacket
                  expectedMsgType:(uint8_t)expectedMsgType
                           encKey:(NSData *)encKey
                           macKey:(NSData *)macKey
                      senderIdOut:(NSString * _Nullable * _Nullable)senderIdOut
                            error:(NSError * _Nullable * _Nullable)error {
    if (wirePacket.length < kRBHeaderLength + kRBIVLength + kRBTagLength) {
        if (error) *error = RBCryptoError(14, @"Packet too short");
        return nil;
    }
    if (encKey.length != 32 || macKey.length != 32) {
        if (error) *error = RBCryptoError(15, @"Invalid key lengths");
        return nil;
    }
    const uint8_t *bytes = (const uint8_t *)wirePacket.bytes;
    if (bytes[0] != kRBWireVersion) {
        if (error) *error = RBCryptoError(16, @"Unsupported protocol version");
        return nil;
    }
    if (expectedMsgType != 0 && bytes[1] != expectedMsgType) {
        if (error) *error = RBCryptoError(17, @"Unexpected message type");
        return nil;
    }

    NSUInteger authLen = wirePacket.length - kRBTagLength;
    const uint8_t *receivedTag = bytes + authLen;

    uint8_t computedMac[CC_SHA256_DIGEST_LENGTH];
    RBHmacSha256(macKey.bytes, macKey.length, bytes, authLen, computedMac);
    int diff = timingsafe_bcmp(computedMac, receivedTag, kRBTagLength);
    memset(computedMac, 0, sizeof(computedMac));
    if (diff != 0) {
        if (error) *error = RBCryptoError(18, @"MAC verification failed");
        return nil;
    }

    if (senderIdOut) {
        NSData *senderBytes = [NSData dataWithBytes:bytes + 2 length:8];
        *senderIdOut = [self hexStringFromData:senderBytes];
    }

    NSData *iv = [NSData dataWithBytes:bytes + kRBHeaderLength length:kRBIVLength];
    NSUInteger ctLen = authLen - (kRBHeaderLength + kRBIVLength);
    NSData *ciphertext = [NSData dataWithBytes:bytes + kRBHeaderLength + kRBIVLength length:ctLen];
    return [self aesCtrTransform:ciphertext key:encKey iv:iv error:error];
}

+ (NSData *)randomBytes:(NSUInteger)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    CCRNGStatus st = CCRandomGenerateBytes(data.mutableBytes, length);
    if (st != kCCSuccess) {
        arc4random_buf(data.mutableBytes, length);
    }
    return data;
}

+ (NSString *)randomHexId:(NSUInteger)byteLength {
    return [self hexStringFromData:[self randomBytes:byteLength]];
}

+ (NSString *)hexStringFromData:(NSData *)data {
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger len = data.length;
    char *buf = malloc(len * 2 + 1);
    static const char hex[] = "0123456789abcdef";
    for (NSUInteger i = 0; i < len; i++) {
        buf[i * 2] = hex[(bytes[i] >> 4) & 0x0F];
        buf[i * 2 + 1] = hex[bytes[i] & 0x0F];
    }
    buf[len * 2] = '\0';
    NSString *str = [[NSString alloc] initWithBytesNoCopy:buf
                                                   length:len * 2
                                                 encoding:NSASCIIStringEncoding
                                             freeWhenDone:YES];
    return str;
}

+ (nullable NSData *)dataFromHexString:(NSString *)hex {
    if (!hex || (hex.length % 2) != 0) return nil;
    NSUInteger len = hex.length / 2;
    NSMutableData *data = [NSMutableData dataWithLength:len];
    uint8_t *outBytes = (uint8_t *)data.mutableBytes;
    const char *cstr = [hex UTF8String];
    if (!cstr) return nil;
    for (NSUInteger i = 0; i < len; i++) {
        uint8_t hi, lo;
        char c1 = cstr[i * 2];
        char c2 = cstr[i * 2 + 1];
        if (c1 >= '0' && c1 <= '9') hi = (uint8_t)(c1 - '0');
        else if (c1 >= 'a' && c1 <= 'f') hi = (uint8_t)(c1 - 'a' + 10);
        else if (c1 >= 'A' && c1 <= 'F') hi = (uint8_t)(c1 - 'A' + 10);
        else return nil;

        if (c2 >= '0' && c2 <= '9') lo = (uint8_t)(c2 - '0');
        else if (c2 >= 'a' && c2 <= 'f') lo = (uint8_t)(c2 - 'a' + 10);
        else if (c2 >= 'A' && c2 <= 'F') lo = (uint8_t)(c2 - 'A' + 10);
        else return nil;

        outBytes[i] = (uint8_t)((hi << 4) | lo);
    }
    return data;
}

@end
