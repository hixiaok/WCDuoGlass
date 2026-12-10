//
//  ConfigScanner.m
//  只读扫描 App 容器里的 plist / json / 文本配置。
//

#import "ConfigScanner.h"
#import "WCSandbox.h"
#import "ExptStore.h"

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

#pragma mark - 写 NSUserDefaults

BOOL WCWritePreference(NSString *containerPath,
                       NSString *bundleID,
                       NSString *key,
                       NSString *value,
                       NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];

    if (bundleID.length == 0 || key.length == 0) {
        [log appendString:@"bundle id 或 key 为空\n"];
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    int64_t handle = WCGrantAccess(containerPath, NULL);
    if (handle < 0) {
        [log appendFormat:@"授权失败 %lld\n", handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    NSString *prefsDir = [containerPath stringByAppendingPathComponent:@"Library/Preferences"];
    NSString *path = [prefsDir stringByAppendingPathComponent:
                      [bundleID stringByAppendingString:@".plist"]];

    BOOL isDirectory = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:prefsDir isDirectory:&isDirectory]) {
        [log appendFormat:@"目录不存在：%@\n", prefsDir];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    [log appendFormat:@"目标：%@\n", path];

    NSData *original = [NSData dataWithContentsOfFile:path];
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];

    if (original.length > 0) {
        id plist = [NSPropertyListSerialization propertyListWithData:original
                                                             options:NSPropertyListMutableContainers
                                                              format:NULL
                                                               error:NULL];
        if (![plist isKindOfClass:[NSDictionary class]]) {
            [log appendString:@"原文件不是字典，拒绝写入\n"];
            WCReleaseAccess(handle);
            if (diagnostic) {
                *diagnostic = log;
            }
            return NO;
        }
        dict = [plist mutableCopy];

        NSString *stamp = [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                        dateStyle:NSDateFormatterShortStyle
                                                        timeStyle:NSDateFormatterMediumStyle];
        NSString *safeStamp = [stamp stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        NSString *backupDir = [[WCExptStore backupRoot]
                               stringByAppendingPathComponent:
                               [NSString stringWithFormat:@"Prefs/%@", safeStamp]];
        [[NSFileManager defaultManager] createDirectoryAtPath:backupDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:NULL];
        [original writeToFile:[backupDir stringByAppendingPathComponent:path.lastPathComponent]
                   atomically:YES];
        [log appendFormat:@"已备份到 %@\n", backupDir];
    } else {
        [log appendString:@"原文件不存在，将新建\n"];
    }

    id newValue = nil;
    NSString *lowered = value.lowercaseString;
    if ([lowered isEqualToString:@"1"] || [lowered isEqualToString:@"true"]
        || [lowered isEqualToString:@"yes"]) {
        newValue = @YES;
    } else if ([lowered isEqualToString:@"0"] || [lowered isEqualToString:@"false"]
               || [lowered isEqualToString:@"no"]) {
        newValue = @NO;
    } else {
        newValue = value ?: @"";
    }
    dict[key] = newValue;

    NSData *output = [NSPropertyListSerialization dataWithPropertyList:dict
                                                                format:NSPropertyListBinaryFormat_v1_0
                                                               options:0
                                                                 error:NULL];
    if (output.length == 0) {
        [log appendString:@"序列化失败\n"];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    if (![output writeToFile:path atomically:YES]) {
        [log appendString:@"写入失败\n"];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    NSData *check = [NSData dataWithContentsOfFile:path];
    id after = [NSPropertyListSerialization propertyListWithData:check
                                                         options:0
                                                          format:NULL
                                                           error:NULL];
    BOOL ok = [after isKindOfClass:[NSDictionary class]] && [after objectForKey:key] != nil;
    [log appendFormat:@"写入 %@ = %@ → %@\n", key, value, ok ? @"回读一致" : @"回读失败"];
    if (ok) {
        [log appendString:@"请先完全退出目标 App 再打开；仍不生效就重启一次设备。\n"];
    }

    WCReleaseAccess(handle);
    if (diagnostic) {
        *diagnostic = log;
    }
    return ok;
}

#pragma mark - 原始字节扫描（MMKV / JSON / sqlite）

@implementation WCRawHit
- (instancetype)init {
    if (self = [super init]) {
        _relativePath = @"";
        _encoding = @"";
        _context = @"";
    }
    return self;
}
@end

static NSString *WCRawContext(NSData *data, NSUInteger location, NSUInteger length) {
    NSUInteger start = location > 60 ? location - 60 : 0;
    NSUInteger end = MIN(data.length, location + length + 60);
    NSData *slice = [data subdataWithRange:NSMakeRange(start, end - start)];
    NSMutableString *text = [NSMutableString string];
    const uint8_t *bytes = slice.bytes;
    for (NSUInteger i = 0; i < slice.length; i++) {
        uint8_t b = bytes[i];
        if (b >= 0x20 && b < 0x7F) {
            [text appendFormat:@"%c", b];
        } else if (b == '\n' || b == '\r') {
            [text appendString:@" "];
        } else {
            [text appendString:@"·"];
        }
    }
    return text;
}

NSArray<WCRawHit *> *WCScanRawFiles(NSString *containerPath,
                                    NSString *needle,
                                    NSUInteger maxHits,
                                    NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCRawHit *> *hits = [NSMutableArray array];

    if (needle.length == 0) {
        if (diagnostic) {
            *diagnostic = log;
        }
        return hits;
    }

    int64_t handle = WCGrantAccess(containerPath, NULL);
    if (handle < 0) {
        [log appendFormat:@"授权失败 %lld\n", handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return hits;
    }

    NSData *utf8 = [needle dataUsingEncoding:NSUTF8StringEncoding];
    NSData *utf16 = [needle dataUsingEncoding:NSUTF16LittleEndianStringEncoding];

    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator<NSString *> *enumerator = [fm enumeratorAtPath:containerPath];

    NSUInteger visited = 0;
    NSUInteger scanned = 0;
    NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 25.0;

    for (NSString *relative in enumerator) {
        if (hits.count >= maxHits) {
            [log appendString:@"达到命中上限，提前结束。\n"];
            break;
        }
        if (++visited > 400000) {
            break;
        }
        if ((visited & 255) == 0 && NSProcessInfo.processInfo.systemUptime > deadline) {
            [log appendString:@"时间预算耗尽，结果可能不完整。\n"];
            break;
        }

        BOOL isDirectory = NO;
        NSString *full = [containerPath stringByAppendingPathComponent:relative];
        [fm fileExistsAtPath:full isDirectory:&isDirectory];
        if (isDirectory) {
            NSString *name = relative.lastPathComponent;
            if (WCHeavyDirectory(name)) {
                [enumerator skipDescendants];
            }
            continue;
        }

        NSDictionary *attributes = [fm attributesOfItemAtPath:full error:NULL];
        unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
        if (size == 0 || size > 8 * 1024 * 1024) {
            continue;
        }

        NSData *data = [NSData dataWithContentsOfFile:full options:NSDataReadingMappedIfSafe error:NULL];
        if (data.length == 0) {
            continue;
        }
        scanned += 1;

        NSRange u8range = [data rangeOfData:utf8 options:0 range:NSMakeRange(0, data.length)];
        if (u8range.location != NSNotFound) {
            WCRawHit *hit = [WCRawHit new];
            hit.relativePath = relative;
            hit.offset = u8range.location;
            hit.encoding = @"utf8";
            hit.context = WCRawContext(data, u8range.location, u8range.length);
            [hits addObject:hit];
            continue;
        }

        NSRange u16range = [data rangeOfData:utf16 options:0 range:NSMakeRange(0, data.length)];
        if (u16range.location != NSNotFound) {
            WCRawHit *hit = [WCRawHit new];
            hit.relativePath = relative;
            hit.offset = u16range.location;
            hit.encoding = @"utf16";
            hit.context = WCRawContext(data, u16range.location, u16range.length);
            [hits addObject:hit];
        }
    }

    WCReleaseAccess(handle);
    [log appendFormat:@"原始扫描：遍历 %lu 项，读取 %lu 个文件，命中 %lu 个。\n",
                      (unsigned long)visited, (unsigned long)scanned, (unsigned long)hits.count];
    if (diagnostic) {
        *diagnostic = log;
    }
    return hits;
}

#pragma mark - 目录体检（只读）

NSString *WCDescribeTree(NSString *containerPath,
                         NSString *relativeRoot,
                         NSUInteger maxEntries,
                         NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];

    NSString *root = relativeRoot.length > 0
        ? [containerPath stringByAppendingPathComponent:relativeRoot]
        : containerPath;

    int64_t handle = WCGrantAccess(containerPath, NULL);
    if (handle < 0) {
        [log appendFormat:@"授权失败 %lld\n", handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return log;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSDirectoryEnumerator<NSString *> *enumerator = [fm enumeratorAtPath:root];
    NSUInteger count = 0;

    for (NSString *relative in enumerator) {
        if (++count > maxEntries) {
            [log appendString:@"……（条目过多，已截断）\n"];
            break;
        }
        NSString *full = [root stringByAppendingPathComponent:relative];
        BOOL isDirectory = NO;
        [fm fileExistsAtPath:full isDirectory:&isDirectory];
        NSDictionary *attributes = [fm attributesOfItemAtPath:full error:NULL];
        unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];

        if (isDirectory) {
            [log appendFormat:@"[D] %@/\n", relative];
            continue;
        }
        [log appendFormat:@"[F] %@  (%llu B)\n", relative, size];

        if (size > 0 && size <= 2 * 1024 * 1024) {
            NSData *head = [NSData dataWithContentsOfFile:full
                                                  options:NSDataReadingMappedIfSafe
                                                    error:NULL];
            NSUInteger length = MIN(head.length, (NSUInteger)200);
            const uint8_t *bytes = head.bytes;
            NSMutableString *preview = [NSMutableString string];
            for (NSUInteger i = 0; i < length; i++) {
                uint8_t c = bytes[i];
                [preview appendFormat:@"%c", (c >= 0x20 && c < 0x7F) ? c : '.'];
            }
            [log appendFormat:@"    %@\n", preview];
        }
    }

    WCReleaseAccess(handle);
    [log appendFormat:@"共列出 %lu 项\n", (unsigned long)count];
    if (diagnostic) {
        *diagnostic = log;
    }
    return log;
}

#pragma mark - 写 JSON 配置

BOOL WCWriteJSONKeys(NSString *containerPath,
                     NSString *relativePath,
                     NSDictionary<NSString *, id> *values,
                     NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];

    int64_t handle = WCGrantAccess(containerPath, NULL);
    if (handle < 0) {
        [log appendFormat:@"授权失败 %lld\n", handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    NSString *path = [containerPath stringByAppendingPathComponent:relativePath];
    NSData *original = [NSData dataWithContentsOfFile:path];
    if (original.length == 0) {
        [log appendFormat:@"读不到：%@\n", relativePath];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    id root = [NSJSONSerialization JSONObjectWithData:original
                                              options:NSJSONReadingMutableContainers
                                                error:NULL];
    if (![root isKindOfClass:[NSDictionary class]]) {
        [log appendFormat:@"%@ 不是 JSON 字典\n", relativePath];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    NSMutableDictionary *dict = (NSMutableDictionary *)root;

    // 备份
    NSString *stamp = [NSDateFormatter localizedStringFromDate:[NSDate date]
                                                    dateStyle:NSDateFormatterShortStyle
                                                    timeStyle:NSDateFormatterMediumStyle];
    NSString *safeStamp = [[stamp stringByReplacingOccurrencesOfString:@"/" withString:@"-"]
                           stringByReplacingOccurrencesOfString:@":" withString:@"-"];
    NSString *backupDir = [[WCExptStore backupRoot]
                           stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"JSON/%@", safeStamp]];
    [[NSFileManager defaultManager] createDirectoryAtPath:backupDir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    [original writeToFile:[backupDir stringByAppendingPathComponent:path.lastPathComponent]
               atomically:YES];

    [log appendFormat:@"%@\n  备份：%@\n", relativePath, backupDir];

    for (NSString *key in values) {
        id before = dict[key];
        dict[key] = values[key];
        [log appendFormat:@"  %@：%@ → %@\n", key,
                          before ? [before description] : @"(不存在)", values[key]];
    }

    NSData *output = [NSJSONSerialization dataWithJSONObject:dict options:0 error:NULL];
    if (output.length == 0) {
        [log appendString:@"  序列化失败\n"];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    if (![output writeToFile:path atomically:YES]) {
        [log appendString:@"  写入失败\n"];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return NO;
    }

    // 回读校验
    NSData *check = [NSData dataWithContentsOfFile:path];
    id after = [NSJSONSerialization JSONObjectWithData:check options:0 error:NULL];
    BOOL ok = [after isKindOfClass:[NSDictionary class]];
    if (ok) {
        for (NSString *key in values) {
            if ([after objectForKey:key] == nil) {
                ok = NO;
                break;
            }
        }
    }
    [log appendFormat:@"  回读校验：%@（%lu 字节）\n", ok ? @"通过" : @"失败", (unsigned long)output.length];

    WCReleaseAccess(handle);
    if (diagnostic) {
        *diagnostic = log;
    }
    return ok;
}
