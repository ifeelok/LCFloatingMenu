#import <Foundation/Foundation.h>
NS_ASSUME_NONNULL_BEGIN
@interface LCOrbitPluginUpdater : NSObject
// Host-only install to the known LC global Tweaks folder. A Guest may never
// silently replace another LC process's binary.
+ (BOOL)installDownloadedPlugin:(NSData *)binary
                expectedSHA256:(NSString *)digest
                          error:(NSError * _Nullable * _Nullable)error;
// Which file of this plugin is actually mapped into the process, from the symbol's
// own image header. This is the only answer that cannot drift from what loads:
// TweakLoader scans `<Tweaks>/global/`, so a copy in the folder root is invisible.
+ (nullable NSString *)loadedPluginPath;
// The file an update must replace: the loaded one when it lives under the host's
// Tweaks root, otherwise `<Tweaks>/global/LCFloatingMenu.dylib`, otherwise the
// legacy `<Tweaks>/LCFloatingMenu.dylib`. Nil when no candidate exists to replace.
+ (nullable NSString *)pluginDestinationPath;
// Both a loaded/`global/` copy and a legacy root copy present: updating one leaves
// the other behind as a stale version, so the UI has to say which one changed.
+ (BOOL)hasDuplicatePluginCopies;
// Host-only automatic signing after replacement. Uses the LC app's existing
// ZSign entry, verifies the resulting signature and rolls back on failure.
// Completion is delivered on the main queue only after signing finishes.
+ (void)installDownloadedPluginAndSign:(NSData *)binary
                      expectedSHA256:(NSString *)digest
                           completion:(void (^)(BOOL success,NSError * _Nullable error))completion;
// Request a real LC host process relaunch using LCSharedUtils' existing
// launcher. Host-only; never uses exit(0) or touches Guest processes.
// Returns NO with an actionable error if the launcher cannot start.
+ (BOOL)restartHostAfterSignedUpdate:(NSError * _Nullable * _Nullable)error;
// Separate, testable atomic replacement. The old dylib remains intact if
// validation or staging fails; no persistent backup files are created.
+ (BOOL)replacePluginData:(NSData *)binary
          expectedSHA256:(NSString *)digest
             destination:(NSString *)destination
                   error:(NSError * _Nullable * _Nullable)error;
@end
NS_ASSUME_NONNULL_END
