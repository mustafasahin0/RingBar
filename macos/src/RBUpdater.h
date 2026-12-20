#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern const char * const kRBReleasesLatestURL;
extern const char * const kRBReleaseTagPrefix;

typedef NS_ENUM(NSInteger, RBUpdateState) {
    RBUpdateStateIdle = 0,
    RBUpdateStateChecking = 1,
    RBUpdateStateUpToDate = 2,
    RBUpdateStateAvailable = 3,
    RBUpdateStateOffline = 4
};

// Pure C testable helpers (zero CFNetwork / NSURLSession in RAM)
BOOL RBParseSemver(const char * _Nullable s, int *maj, int *min, int *pat);
BOOL RBIsVersionNewer(const char * _Nullable candidate, const char * _Nullable current);
BOOL RBExtractGitHubReleaseTag(const char * _Nullable headers, char outTag[_Nonnull 16]);
BOOL RBFetchLatestVersionSync(char outTag[_Nonnull 16]);

@interface RBUpdater : NSObject

@property (nonatomic, readonly, copy) NSString *currentVersion; // e.g. "v1.0.0"
@property (nonatomic, readonly, copy) NSString *latestVersion;  // e.g. "v1.1.0" or ""
@property (nonatomic, readonly) RBUpdateState state;

- (instancetype)initWithCurrentVersion:(nullable NSString *)versionString;

- (void)checkForUpdatesInteractive:(BOOL)interactive
                        completion:(void (^ _Nullable)(RBUpdateState state, NSString *latestVersion))completion;

- (void)openReleasesPage;

@end

NS_ASSUME_NONNULL_END
