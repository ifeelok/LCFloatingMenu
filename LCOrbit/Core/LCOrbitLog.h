#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
// One event per line, plain text, append-only, size-rotated:
//   2026-12-29 17:00:02.123 +0800  INFO  pid=18734 ctx=lc-host  burst B1  fingers=1 ms=30
// Callers only provide an event name plus a payload (string or dictionary, which is
// flattened to key=value). dataForKind: returns the rotated file followed by the
// current one, so an export always contains the whole session.
@interface LCOrbitLog : NSObject
+ (nullable NSString *)pathForKind:(NSString *)kind;
+ (void)appendEvent:(NSString *)event details:(nullable id)details kind:(NSString *)kind;
+ (NSData *)dataForKind:(NSString *)kind;
+ (void)clearKind:(NSString *)kind;
@end
NS_ASSUME_NONNULL_END
