//
//  ConfigScanner.m
//  只读扫描 App 容器里的 plist / json / 文本配置。
//

#import "ConfigScanner.h"
#import "WCSandbox.h"

#import <Foundation/Foundation.h>

static const NSUInteger kMaxFileBytes = 4 * 1024 * 1024;   // 超过 4MB 的配置文件不读
static const NSUInteger kMaxEntries = 20000;               // 单个文件展开上限
static const NSUInteger kMaxVisited = 300000;              // 遍历条目上限

@implementation WCConfigHit
- (instancetype)init {
    if (self = [super init]) {
        _relativePath = @"";
        _kind = @"";
        _preview = @"";
    }
    return self;
}
@end

@implementation WCConfigEntry
- (instancetype)init {
    if (self = [super init]) {
        _keyPath = @"";
        _valueDescription = @"";
    }
    return self;
}
@end

/// 这些目录里不会有配置，而且动辄万级条目。
static BOOL WCHeavyDirectory(NSString *name) {
    static NSSet<NSString *> *set = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [NSSet setWithArray:@[
            @"Img", @"img", @"Image", @"images", @"Pic", @"Photo", @"PhotoData",
            @"DCIM", @"Media", @"Video", @"video", @"Audio", @"audio",
            @"Snapshots", @"tmp", @"Logs", @"AV", @"av", @"image_cache",
            @"avatar", @"Avatar", @"emoticon", @"Emoticon", @"danmaku", @"Danmaku",
        ]];
    });
    return [set containsObject:name];
}

static NSString *WCKindForExtension(NSString *ext) {
    NSString *lower = ext.lowercaseString;
    if ([lower isEqualToString:@"plist"]) {
        return @"plist";
    }
    if ([lower isEqualToString:@"json"]) {
        return @"json";
    }
    if ([lower isEqualToString:@"conf"] || [lower isEqualToString:@"cfg"]
        || [lower isEqualToString:@"txt"] || [lower isEqualToString:@"ini"]) {
        return @"text";
    }
    return nil;
}

static NSString *WCLimit(NSString *text, NSUInteger limit) {
    if (text.length <= limit) {
        return text;
    }
    return [[text substringToIndex:limit] stringByAppendingString:@" …"];
}

/// 把 plist 对象摊平成 keyPath = value 列表。
static void WCFlatten(id object, NSString *prefix, NSUInteger depth, NSMutableArray<NSArray *> *out) {
    if (out.count >= kMaxEntries || depth > 8) {
        return;
    }
    if ([object isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dict = (NSDictionary *)object;
        for (id key in dict) {
            NSString *name = [key description];
            NSString *path = prefix.length ? [NSString stringWithFormat:@"%@.%@", prefix, name] : name;
            WCFlatten(dict[key], path, depth + 1, out);
        }
        return;
    }
    if ([object isKindOfClass:[NSArray class]]) {
        NSArray *array = (NSArray *)object;
        NSUInteger count = MIN(array.count, (NSUInteger)200);
        for (NSUInteger i = 0; i < count; i++) {
            NSString *path = [NSString stringWithFormat:@"%@[%lu]", prefix ?: @"", (unsigned long)i];
            WCFlatten(array[i], path, depth + 1, out);
        }
        return;
    }

    NSString *value = nil;
    if ([object isKindOfClass:[NSData class]]) {
        value = [NSString stringWithFormat:@"<data %lu bytes>", (unsigned long)[(NSData *)object length]];
    } else if (object != nil) {
        value = [object description];
    } else {
        value = @"(nil)";
    }
    [out addObject:@[ prefix ?: @"", WCLimit(value, 400) ]];
}

static id WCParseStructured(NSString *path, NSString *kind) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (data.length == 0) {
        return nil;
    }
    if ([kind isEqualToString:@"plist"]) {
        return [NSPropertyListSerialization propertyListWithData:data
                                                         options:0
                                                          format:NULL
                                                           error:NULL];
    }
    if ([kind isEqualToString:@"json"]) {
        return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    }
    return nil;
}

static BOOL WCMatches(NSString *haystack, NSString *loweredNeedle) {
    if (loweredNeedle.length == 0) {
        return YES;
    }
    return [haystack.lowercaseString containsString:loweredNeedle] ? YES : NO;
}

NSArray<WCConfigHit *> *WCScanConfigFiles(NSString *containerPath,
                                          NSString *_Nullable needle,
                                          NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCConfigHit *> *hits = [NSMutableArray array];

    NSString *loweredNeedle = needle ? needle.lowercaseString : @"";

    int64_t handle = WCGrantAccess(containerPath, NULL);
    if (handle < 0) {
        [log appendFormat:@"为 %@ 申请扩展失败 → %lld\n", containerPath, handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator<NSString *> *enumerator = [fm enumeratorAtPath:containerPath];

    NSUInteger visited = 0;
    NSUInteger candidates = 0;
    NSUInteger parsed = 0;

    for (NSString *relative in enumerator) {
        if (++visited > kMaxVisited) {
            [log appendString:@"遍历条目超限，提前结束（结果可能不完整）。\n"];
            break;
        }

        BOOL isDirectory = NO;
        NSString *full = [containerPath stringByAppendingPathComponent:relative];
        [fm fileExistsAtPath:full isDirectory:&isDirectory];

        if (isDirectory) {
            if (WCHeavyDirectory(relative.lastPathComponent)) {
                [enumerator skipDescendants];
            }
            continue;
        }

        NSString *kind = WCKindForExtension(relative.pathExtension);
        if (kind == nil) {
            continue;
        }

        NSDictionary *attributes = [fm attributesOfItemAtPath:full error:NULL];
        unsigned long long fileSize = [attributes[NSFileSize] unsignedLongLongValue];
        if (fileSize > kMaxFileBytes) {
            continue;
        }
        candidates += 1;

        NSUInteger matchCount = 0;
        NSString *preview = @"";

        if ([kind isEqualToString:@"text"]) {
            if (loweredNeedle.length == 0) {
                continue;   // 没有关键字时，纯文本文件太吵，跳过
            }
            NSString *text = [NSString stringWithContentsOfFile:full
                                                       encoding:NSUTF8StringEncoding
                                                          error:NULL];
            if (text == nil) {
                continue;
            }
            NSRange range = [text.lowercaseString rangeOfString:loweredNeedle];
            if (range.location == NSNotFound) {
                continue;
            }
            matchCount = 1;
            NSUInteger start = range.location > 60 ? range.location - 60 : 0;
            NSRange window = NSMakeRange(start, MIN(text.length - start, (NSUInteger)200));
            preview = [[text substringWithRange:window]
                       stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        } else {
            id root = WCParseStructured(full, kind);
            if (root == nil) {
                continue;
            }
            parsed += 1;
            NSMutableArray<NSArray *> *flat = [NSMutableArray array];
            WCFlatten(root, nil, 0, flat);
            for (NSArray *pair in flat) {
                NSString *keyPath = pair[0];
                NSString *value = pair[1];
                if (WCMatches(keyPath, loweredNeedle) || WCMatches(value, loweredNeedle)) {
                    if (matchCount == 0) {
                        preview = WCLimit([NSString stringWithFormat:@"%@ = %@", keyPath, value], 160);
                    }
                    matchCount += 1;
                }
            }
            if (matchCount == 0) {
                continue;
            }
        }

        WCConfigHit *hit = [WCConfigHit new];
        hit.relativePath = relative;
        hit.kind = kind;
        hit.matchCount = matchCount;
        hit.preview = preview;
        [hits addObject:hit];
    }

    WCReleaseAccess(handle);

    [hits sortUsingComparator:^NSComparisonResult(WCConfigHit *a, WCConfigHit *b) {
        if (a.matchCount != b.matchCount) {
            return a.matchCount > b.matchCount ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.relativePath compare:b.relativePath];
    }];

    [log appendFormat:@"遍历 %lu 条，候选文件 %lu 个，成功解析 %lu 个，命中 %lu 个。\n",
                      (unsigned long)visited, (unsigned long)candidates,
                      (unsigned long)parsed, (unsigned long)hits.count];
    if (hits.count == 0 && loweredNeedle.length > 0) {
        [log appendString:@"没有文件命中。可能键不在本地、或存在私有二进制格式里。\n"];
    }

    if (diagnostic) {
        *diagnostic = log;
    }
    return hits;
}

NSArray<WCConfigEntry *> *WCReadConfigFile(NSString *absolutePath,
                                           NSString *_Nullable needle,
                                           NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCConfigEntry *> *entries = [NSMutableArray array];

    NSString *directory = [absolutePath stringByDeletingLastPathComponent];
    NSString *kind = WCKindForExtension(absolutePath.pathExtension);

    int64_t handle = WCGrantAccess(directory, NULL);
    if (handle < 0) {
        [log appendFormat:@"为 %@ 申请扩展失败 → %lld\n", directory, handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    if (kind == nil || [kind isEqualToString:@"text"]) {
        [log appendString:@"这个文件不是 plist/json，展开成 key 列表没有意义。\n"];
        if (diagnostic) {
            *diagnostic = log;
        }
        WCReleaseAccess(handle);
        return @[];
    }

    id root = WCParseStructured(absolutePath, kind);
    WCReleaseAccess(handle);

    if (root == nil) {
        [log appendFormat:@"%@ 解析失败（可能不是合法的 %@）。\n", absolutePath.lastPathComponent, kind];
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    NSMutableArray<NSArray *> *flat = [NSMutableArray array];
    WCFlatten(root, nil, 0, flat);

    NSString *loweredNeedle = needle ? needle.lowercaseString : @"";
    NSUInteger total = flat.count;
    for (NSArray *pair in flat) {
        NSString *keyPath = pair[0];
        NSString *value = pair[1];
        if (WCMatches(keyPath, loweredNeedle) || WCMatches(value, loweredNeedle)) {
            WCConfigEntry *entry = [WCConfigEntry new];
            entry.keyPath = keyPath;
            entry.valueDescription = value;
            [entries addObject:entry];
        }
        if (entries.count >= 3000) {
            [log appendString:@"命中超过 3000 条，已截断。\n"];
            break;
        }
    }

    [log appendFormat:@"%@（%@）：共 %lu 条，命中 %lu 条。\n",
                      absolutePath.lastPathComponent, kind, (unsigned long)total,
                      (unsigned long)entries.count];

    if (diagnostic) {
        *diagnostic = log;
    }
    return entries;
}
