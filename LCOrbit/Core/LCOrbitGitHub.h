#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// The single source of truth for where updates come from. Owner/name only: every
// URL below is derived from it so the check, the download allow-list and the
// validation in LCOrbitUpdateRelease can never drift apart and silently reject
// our own release. Adjacent literals concatenate at compile time.
#define LCOrbitReleaseRepo @"ifeelok/LCFloatingMenu"
#define LCOrbitReleaseDownloadPrefix \
    @"https://github.com/" LCOrbitReleaseRepo @"/releases/download/"
#define LCOrbitAPIRepoPrefix \
    @"https://api.github.com/repos/" LCOrbitReleaseRepo

/// Credentials are host-only Keychain items, never ordinary preferences/logs.
@interface LCOrbitGitHub : NSObject
+ (nullable NSString *)accountWithError:(NSError * _Nullable * _Nullable)error;
+ (BOOL)hasTokenWithError:(NSError * _Nullable * _Nullable)error;
/// An empty token keeps the saved token. Clear explicitly with clearCredentials.
+ (BOOL)saveAccount:(NSString *)account token:(NSString *)token error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)clearCredentialsWithError:(NSError * _Nullable * _Nullable)error;
+ (nullable NSMutableURLRequest *)requestForURL:(NSURL *)url timeout:(NSTimeInterval)timeout
                                        error:(NSError * _Nullable * _Nullable)error;
+ (void)performRequest:(NSURLRequest *)request
           completion:(void (^)(NSData * _Nullable, NSHTTPURLResponse * _Nullable, NSError * _Nullable))completion;
/// Downloads only the official plugin release; progress is delivered on the session queue.
+ (void)downloadReleaseAsset:(NSURL *)browserURL
                    progress:(void (^)(int64_t received, int64_t expected))progress
                  completion:(void (^)(NSData * _Nullable, NSHTTPURLResponse * _Nullable, NSError * _Nullable))completion;
/// Always returns local, bounded messages, never GitHub bodies or credentials.
+ (NSString *)messageForStatusCode:(NSInteger)status;
/// GitHub answers a rejected Token and an exhausted quota with the same 403, but the
/// remedy is the opposite (remove the Token vs. add one). The headers decide.
+ (BOOL)responseIndicatesRateLimit:(nullable NSHTTPURLResponse *)response;
+ (NSString *)messageForStatusCode:(NSInteger)status response:(nullable NSHTTPURLResponse *)response;
@end
NS_ASSUME_NONNULL_END
