#import "LCOrbitLog.h"
#import "LCOrbitStorage.h"
#import "LCOrbitHost.h"
#import <objc/message.h>
#import <sys/file.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>

// Plain-text, append-only logging.
//
// The previous implementation kept a JSON array and re-serialised the whole
// document on every single event. That was O(n) per write, and once the file
// crossed the size limit the reader refused it (`fileSize > LogLimit` -> nil), so
// the next append silently rebuilt the file from an empty list - the log lost all
// earlier history without any indication. Recorded lines could therefore never be
// compared against what the user actually did.
//
// Format (one event per line, grep friendly, fixed-width fields):
//
//   2026-12-29 17:00:02.123 +0800  INFO  pid=18734 ctx=lc-host  burst B1  fingers=1 ms=30
//   \___________________________/  \___/ \____________________/ \_______/  \_____________/
//    local wall clock, with offset  level process identity       event      payload
//
// Timestamps are local time **with an explicit UTC offset** (a bare trailing "Z"
// cost a debugging round because 05:00Z reads like 5am to a human).
@interface LCOrbitLog ()
@end

@implementation LCOrbitLog

// No rotation any more: the LC host process truncates the file once at startup so
// every session starts from zero, which also keeps exports small and unambiguous.
// The ceiling below is only a runaway guard for an LC instance left running for
// days; hitting it is announced in the log rather than silently dropping lines.
static const unsigned long long LogSessionLimit = 4 * 1024 * 1024;
static NSString *const LogSep = @"  ";

// The LiveProcess Guest is a separate sandbox whose LC_HOME_PATH still points at
// the host container, so it cannot write there: every guest-side event was silently
// dropped by the failed open(), which is why "the App buzzed but the log is empty".
// The App Group container is writable by both processes, so it is the primary home
// for logs; the per-container path stays as a fallback and as a legacy read source.
// The App Group is the single active location: a LiveProcess Guest is a separate
// sandbox that cannot write into the plugin's own container, so anything recorded
// there would only ever contain host-side lines. The container path is kept in the
// read list so logs written by earlier builds are still exported.
+ (NSArray<NSString *> *)candidateDirectories {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *group = [LCOrbitHost appGroupPath];
    if (group.length)
        [out addObject:[[group stringByAppendingPathComponent:@"LiveContainer"]
                            stringByAppendingPathComponent:@"logs"]];
    NSString *root = [LCOrbitStorage rootPath];
    if (root.length) [out addObject:[root stringByAppendingPathComponent:@"logs"]];
    return out;
}

+ (NSString *)directory {
    for (NSString *candidate in [self candidateDirectories]) {
        if ([self ensureDirectory:candidate]) return candidate;
    }
    return nil;
}

// Writable locations, best first. Only the first one is written (no duplicates);
// dataForKind: reads all of them so history from earlier locations is not lost.
+ (NSArray<NSString *> *)writablePathsForKind:(NSString *)kind {
    if (![kind isEqual:@"runtime"] && ![kind isEqual:@"tweaks"]) return @[];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *directory in [self candidateDirectories]) {
        if (![self ensureDirectory:directory]) continue;
        [out addObject:[directory stringByAppendingPathComponent:[kind stringByAppendingString:@".log"]]];
    }
    return out;
}

+ (NSString *)pathForKind:(NSString *)kind {
    if (![kind isEqual:@"runtime"] && ![kind isEqual:@"tweaks"]) return nil;
    NSString *directory = [self directory];
    return directory.length ? [directory stringByAppendingPathComponent:[kind stringByAppendingString:@".log"]] : nil;
}

// Every location that may hold a piece of the session (host container, App Group).
+ (NSArray<NSString *> *)pathsForKind:(NSString *)kind suffix:(NSString *)suffix {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *directory in [self candidateDirectories]) {
        NSString *file = [directory stringByAppendingPathComponent:[kind stringByAppendingString:@".log"]];
        if (suffix.length) file = [file stringByAppendingString:suffix];
        if ([NSFileManager.defaultManager fileExistsAtPath:file]) [out addObject:file];
    }
    return out;
}

+ (NSString *)rotatedPathForPath:(NSString *)path {
    return [path stringByAppendingString:@".1"];
}

// Local wall clock with explicit offset, e.g. "2026-12-29 17:00:02.123 +0800".
+ (NSString *)stamp {
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS Z";   // +0800, not "GMT+08:00"
    });
    return [formatter stringFromDate:NSDate.date];
}

// Levels are derived from the event name so every existing call site keeps
// working unchanged, while `grep ' ERROR '` becomes possible.
+ (NSString *)levelForEvent:(NSString *)event {
    NSString *name = event.lowercaseString ?: @"";
    static NSArray<NSString *> *errors;
    static NSArray<NSString *> *warnings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        errors = @[@"error", @"failed", @"crash", @"exception"];
        warnings = @[@"skip", @"reject", @"abort", @"blocked", @"warn", @"not-found", @"none",
                     @"cooldown", @"dedup", @"cap-reached", @"miss"];
    });
    for (NSString *needle in errors) if ([name containsString:needle]) return @"ERROR";
    for (NSString *needle in warnings) if ([name containsString:needle]) return @"WARN ";
    return @"INFO ";
}

+ (int)openForAppend:(NSString *)path {
    return open(path.fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT, 0644);
}
// Once per process. The LC host owns the file's lifecycle: truncating on its first
// write makes every LC launch start from zero. A LiveProcess Guest must never
// truncate, or entering an App would erase the session being recorded.
+ (void)beginSessionIfNeeded:(NSString *)path descriptor:(int)descriptor {
    static BOOL done = NO;
    if (done) return;
    done = YES;
    if (![LCOrbitHost isHostUI]) return;
    if (flock(descriptor, LOCK_EX) != 0) return;
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *directory in [self candidateDirectories]) {
        NSString *rotated = [[directory stringByAppendingPathComponent:path.lastPathComponent]
                                stringByAppendingString:@".1"];
        [fm removeItemAtPath:rotated error:nil];
    }
    if (ftruncate(descriptor, 0) != 0) return;
    const char *header = [NSString stringWithFormat:
        @"# LCOrbit log - new host session, previous content cleared at startup\n"].UTF8String;
    write(descriptor, header, strlen(header));
}

+ (BOOL)ensureDirectory:(NSString *)directory {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil]) return NO;
    struct stat info;
    return lstat(directory.fileSystemRepresentation, &info) == 0 && S_ISDIR(info.st_mode);
}

+ (void)appendEvent:(NSString *)event details:(id)details kind:(NSString *)kind {
    @try { @synchronized(self) {
        NSString *path = [self pathForKind:kind];
        if (!path) return;

        NSString *name = [event isKindOfClass:NSString.class] ? event : @"unknown";
        NSString *payload;
        if ([details isKindOfClass:NSString.class]) payload = details;
        else if ([details isKindOfClass:NSDictionary.class]) {
            // Dictionaries stay readable on one line: key=value pairs.
            NSMutableArray<NSString *> *parts = [NSMutableArray array];
            [(NSDictionary *)details enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
                NSString *rendered;
                if ([value isKindOfClass:NSString.class]) rendered = value;
                else if ([value isKindOfClass:NSArray.class]) {
                    NSMutableArray<NSString *> *items = [NSMutableArray array];
                    for (id item in (NSArray *)value)
                        [items addObject:[item isKindOfClass:NSString.class] ? item : [item description]];
                    rendered = [items componentsJoinedByString:@"; "];
                } else rendered = [value description];
                [parts addObject:[NSString stringWithFormat:@"%@=%@", key, rendered]];
            }];
            payload = [parts componentsJoinedByString:LogSep];
        } else if ([details isKindOfClass:NSArray.class]) {
            NSMutableArray<NSString *> *items = [NSMutableArray array];
            for (id value in (NSArray *)details)
                [items addObject:[value isKindOfClass:NSString.class] ? value : [value description]];
            payload = [items componentsJoinedByString:@"; "];
        } else payload = details ? [details description] : @"";

        payload = [payload stringByReplacingOccurrencesOfString:@"\n" withString:@" | "];
        if (payload.length > 4000) payload = [[payload substringToIndex:4000] stringByAppendingString:@"…"];

        NSString *line = [NSString stringWithFormat:@"%@ %@pid=%d %@  %@  %@\n",
            [self stamp], [self levelForEvent:name], (int)getpid(),
            [LCOrbitHost isHostUI] ? @"ctx=lc-host" : @"ctx=guest",
            name, payload];

        const char *utf8 = line.UTF8String;
        size_t length = strlen(utf8);
        int descriptor = [self openForAppend:path];
        if (descriptor < 0) return;
        [self beginSessionIfNeeded:path descriptor:descriptor];
        @try {
            if (flock(descriptor, LOCK_EX) != 0) return;
            struct stat info;
            if (fstat(descriptor, &info) != 0) return;
            static BOOL saturated = NO;
            if ((unsigned long long)info.st_size > LogSessionLimit) {
                if (saturated) return;
                saturated = YES;   // say it once, then stop rather than grow forever
                const char *note = [NSString stringWithFormat:
                    @"%@ WARN pid=%d %@  log-ceiling  session exceeded %lluMB; later events are dropped\n",
                    [self stamp], (int)getpid(),
                    [LCOrbitHost isHostUI] ? @"ctx=lc-host" : @"ctx=guest",
                    LogSessionLimit / (1024 * 1024)].UTF8String;
                write(descriptor, note, strlen(note));
                return;
            }
            write(descriptor, utf8, length);
        } @finally {
            if (descriptor >= 0) close(descriptor);
        }
    } } @catch(NSException *exception) {
        // Logging must never break the guest.
    }
}

// Export = rotated file followed by the current one, chronological, so a single
// share sheet gives the whole session instead of whatever survived rotation.
+ (NSData *)dataForKind:(NSString *)kind {
    @try {
        // Read every location: the App Group file holds the Guest process lines, the
        // container file holds lines written before the group path was available.
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        for (NSString *base in [self pathsForKind:kind suffix:nil]) {
            for (NSString *file in @[[self rotatedPathForPath:base], base]) {
                NSString *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil];
                [lines addObjectsFromArray:[text componentsSeparatedByString:@"\n"]];
            }
        }
        // De-duplicate exact lines (the fallback location may mirror the group one),
        // then restore chronological order, which the leading timestamp makes trivial.
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSMutableArray<NSString *> *unique = [NSMutableArray array];
        for (NSString *line in lines) {
            if (!line.length) continue;
            if ([seen containsObject:line]) continue;
            [seen addObject:line];
            [unique addObject:line];
        }
        [unique sortUsingSelector:@selector(compare:)];
        NSMutableString *merged0 = [[unique componentsJoinedByString:@"\n"] mutableCopy];
        if (merged0.length) [merged0 appendString:@"\n"];
        NSMutableData *out = [[merged0 dataUsingEncoding:NSUTF8StringEncoding] mutableCopy] ?: [NSMutableData data];
        // Read-only Guest measurements recorded through the diagnostics bridge are
        // appended as normal lines; many Apps never load shared tweaks, so their
        // absence is not an error.
        if ([kind isEqualToString:@"runtime"] && [LCOrbitHost isHostUI]) {
            Class diagnostics = NSClassFromString(@"LCOrbitGuestUIKitDiagnostics");
            SEL selector = NSSelectorFromString(@"events");
            if (diagnostics && [diagnostics respondsToSelector:selector]) {
                id guestEvents = ((id(*)(id, SEL))objc_msgSend)(diagnostics, selector);
                if ([guestEvents isKindOfClass:NSArray.class]) {
                    // initWithData: returns nil on failure; the previous fallback handed an
                    // immutable NSString to a NSMutableString variable and appendFormat:
                    // would then throw.
                    NSMutableString *merged = [NSMutableString stringWithString:
                        [[NSString alloc] initWithData:out encoding:NSUTF8StringEncoding] ?: @""];
                    NSMutableArray<NSString *> *extra = [NSMutableArray array];
                    for (NSDictionary *record in (NSArray *)guestEvents) {
                        if (![record isKindOfClass:NSDictionary.class]) continue;
                        [extra addObject:[NSString stringWithFormat:@"%@ %@pid=%@ ctx=%@  %@  %@",
                            record[@"timestamp"] ?: @"-", [self levelForEvent:record[@"event"] ?: @""],
                            record[@"pid"] ?: @"-", record[@"context"] ?: @"guest",
                            record[@"event"] ?: @"unknown", record[@"details"] ?: @""]];
                    }
                    // Only same-format lines are sorted together: the bridge records
                    // carry ISO8601 "Z" timestamps, which would interleave wrongly.
                    NSMutableArray<NSString *> *all = [[merged componentsSeparatedByString:@"\n"] mutableCopy];
                    [all sortUsingSelector:@selector(compare:)];
                    if (extra.count) {
                        [all addObject:@"# ---- GuestUIKit bridge records (separate clock format) ----"];
                        [all addObjectsFromArray:extra];
                    }
                    NSString *joined = [all componentsJoinedByString:@"\n"];
                    return [joined dataUsingEncoding:NSUTF8StringEncoding] ?: out;
                }
            }
        }
        return out;
    } @catch(NSException *exception) { return [NSData data]; }
}

+ (void)clearKind:(NSString *)kind {
    @try { @synchronized(self) {
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSString *base in [self candidateDirectories]) {
            NSString *file = [base stringByAppendingPathComponent:[kind stringByAppendingString:@".log"]];
            int descriptor = open(file.fileSystemRepresentation, O_WRONLY | O_TRUNC | O_CREAT, 0644);
            if (descriptor >= 0) close(descriptor);
            [fm removeItemAtPath:[self rotatedPathForPath:file] error:nil];
        }
    } } @catch(NSException *exception) { }
}

@end
