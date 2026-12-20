#import "RBUpdater.h"
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <malloc/malloc.h>
#include <spawn.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

const char * const kRBReleasesLatestURL = "https://github.com/mustafasahin0/RingBar/releases/latest";
const char * const kRBReleaseTagPrefix  = "https://github.com/mustafasahin0/RingBar/releases/tag/";

BOOL RBParseSemver(const char *s, int *maj, int *min, int *pat) {
    if (!s || !maj || !min || !pat) return NO;
    if (*s == 'v' || *s == 'V') s++;
    char *e1 = NULL, *e2 = NULL, *e3 = NULL;
    long a = strtol(s, &e1, 10);
    if (e1 == s || *e1 != '.' || a < 0 || a > 999) return NO;
    long b = strtol(e1 + 1, &e2, 10);
    if (e2 == e1 + 1 || b < 0 || b > 999) return NO;
    long c = 0;
    if (*e2 == '.') {
        c = strtol(e2 + 1, &e3, 10);
        if (e3 == e2 + 1 || (*e3 != '\0' && *e3 != '\r' && *e3 != '\n') || c < 0 || c > 999) return NO;
    } else if (*e2 != '\0' && *e2 != '\r' && *e2 != '\n') {
        return NO;
    }
    *maj = (int)a;
    *min = (int)b;
    *pat = (int)c;
    return YES;
}

BOOL RBIsVersionNewer(const char *candidate, const char *current) {
    int c1 = 0, c2 = 0, c3 = 0, r1 = 0, r2 = 0, r3 = 0;
    if (!RBParseSemver(candidate, &c1, &c2, &c3) || !RBParseSemver(current, &r1, &r2, &r3)) return NO;
    if (c1 != r1) return c1 > r1;
    if (c2 != r2) return c2 > r2;
    return c3 > r3;
}

BOOL RBExtractGitHubReleaseTag(const char *headers, char outTag[16]) {
    if (!headers || !outTag) return NO;
    const size_t prefixLen = strlen(kRBReleaseTagPrefix);
    const char *p = headers;
    while (*p) {
        const char *lineEnd = strchr(p, '\n');
        size_t lineLen = lineEnd ? (size_t)(lineEnd - p) : strlen(p);
        if (lineLen > 9 && strncasecmp(p, "location:", 9) == 0) {
            const char *v = p + 9;
            const char *limit = p + lineLen;
            while (v < limit && (*v == ' ' || *v == '\t')) v++;
            if ((size_t)(limit - v) > prefixLen && strncmp(v, kRBReleaseTagPrefix, prefixLen) == 0) {
                const char *tagStart = v + prefixLen;
                size_t tagLen = 0;
                while (tagStart + tagLen < limit) {
                    char ch = tagStart[tagLen];
                    if (ch == '\r' || ch == '\n' || ch == ' ' || ch == '?' || ch == '#' || ch == '/') break;
                    tagLen++;
                }
                if (tagLen > 0 && tagLen < 16) {
                    char tmp[16];
                    memcpy(tmp, tagStart, tagLen);
                    tmp[tagLen] = '\0';
                    int a = 0, b = 0, c = 0;
                    if (RBParseSemver(tmp, &a, &b, &c)) {
                        snprintf(outTag, 16, "v%d.%d.%d", a, b, c);
                        return YES;
                    }
                }
            }
        }
        if (!lineEnd) break;
        p = lineEnd + 1;
    }
    return NO;
}

BOOL RBFetchLatestVersionSync(char outTag[16]) {
    int fds[2];
    if (pipe(fds) != 0) return NO;

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, fds[0]);
    posix_spawn_file_actions_addclose(&actions, fds[1]);

    char *const argv[] = {
        (char *)"curl",
        (char *)"--proto", (char *)"=https",
        (char *)"--max-redirs", (char *)"0",
        (char *)"--connect-timeout", (char *)"4",
        (char *)"--max-time", (char *)"6",
        (char *)"-sI",
        (char *)kRBReleasesLatestURL,
        NULL
    };

    pid_t pid = 0;
    int rc = posix_spawn(&pid, "/usr/bin/curl", &actions, NULL, argv, NULL);
    posix_spawn_file_actions_destroy(&actions);
    close(fds[1]);

    if (rc != 0) {
        close(fds[0]);
        return NO;
    }

    char buf[2048];
    size_t total = 0;
    while (total < sizeof(buf) - 1) {
        ssize_t n = read(fds[0], buf + total, sizeof(buf) - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
    }
    buf[total] = '\0';
    close(fds[0]);

    int status = 0;
    waitpid(pid, &status, 0);
    return RBExtractGitHubReleaseTag(buf, outTag);
}

@interface RBUpdater ()
@property (nonatomic, readwrite, copy) NSString *currentVersion;
@property (nonatomic, readwrite, copy) NSString *latestVersion;
@property (nonatomic, readwrite) RBUpdateState state;
@end

@implementation RBUpdater

- (instancetype)initWithCurrentVersion:(nullable NSString *)versionString {
    self = [super init];
    if (self) {
        NSString *ver = versionString;
        if (ver.length == 0) {
            ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        }
        if (ver.length == 0) {
            ver = @"1.0.0";
        }
        if (![ver hasPrefix:@"v"] && ![ver hasPrefix:@"V"]) {
            ver = [@"v" stringByAppendingString:ver];
        }
        _currentVersion = [ver copy];
        _latestVersion = @"";
        _state = RBUpdateStateIdle;
    }
    return self;
}

- (void)checkForUpdatesInteractive:(BOOL)interactive
                        completion:(void (^ _Nullable)(RBUpdateState state, NSString *latestVersion))completion {
    if (self.state == RBUpdateStateChecking) return;
    if (interactive) {
        self.state = RBUpdateStateChecking;
    }

    char curBuf[16] = {0};
    strlcpy(curBuf, self.currentVersion.UTF8String ?: "v1.0.0", sizeof(curBuf));
    NSString *curCopy = [NSString stringWithUTF8String:curBuf];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        char foundTag[16] = {0};
        BOOL ok = RBFetchLatestVersionSync(foundTag);
        BOOL newer = ok && RBIsVersionNewer(foundTag, curCopy.UTF8String);
        NSString *tagStr = (ok && foundTag[0]) ? [NSString stringWithUTF8String:foundTag] : @"";

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if (newer) {
                s.latestVersion = tagStr;
                s.state = RBUpdateStateAvailable;
            } else if (ok) {
                s.latestVersion = @"";
                s.state = interactive ? RBUpdateStateUpToDate : RBUpdateStateIdle;
            } else {
                s.state = interactive ? RBUpdateStateOffline : RBUpdateStateIdle;
            }
            if (completion) {
                completion(s.state, s.latestVersion);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(200 * NSEC_PER_MSEC)),
                           dispatch_get_main_queue(), ^{
                malloc_zone_pressure_relief(NULL, 0);
            });
        });
    });
}

- (void)openReleasesPage {
    NSURL *url = [NSURL URLWithString:[NSString stringWithUTF8String:kRBReleasesLatestURL]];
    if (url) {
        [[NSWorkspace sharedWorkspace] openURL:url];
    }
}

@end
