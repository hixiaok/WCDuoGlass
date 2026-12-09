//
//  AppDiscovery.m
//  通用 App 发现层实现。只读扫描，不改任何文件。
//

#import "AppDiscovery.h"
#import "WCSandbox.h"

#import <Foundation/Foundation.h>

/// App 的 Data 容器根（系统级）。WQFiles 证明 worse_query 可以对这个根签发扩展，
/// 从而遍历所有 App 容器。这里沿用同样的做法。
static NSString *const kAppDataRoot = @"/private/var/mobile/Containers/Data/Application";

/// 容器元数据，MCMMetadataIdentifier 就是 bundle id。
static NSString *const kContainerMetadata = @".com.apple.mobile_container_manager.metadata.plist";

/// 每个容器的目录条目预算。重型目录（聊天记录、图片缓存）会吃掉大量条目，
/// 超预算就放弃这个容器，避免卡死。
static const NSUInteger kEntriesPerContainer = 120000;

#pragma mark - 记录对象

@implementation WCAppRecord
- (instancetype)init {
    if (self = [super init]) {
        _containerPath = @"";
        _bundleID = @"";
        _displayName = @"";
        _exptDirectories = @[];
        _status = @"";
    }
    return self;
}
@end

@implementation WCKeyEntry
- (instancetype)init {
    if (self = [super init]) {
        _key = @"";
        _exptId = @"";
        _sourceFile = @"";
    }
    return self;
}
@end

#pragma mark - 文件系统小工具

static NSArray<NSString *> *WCListDirectory(NSString *path) {
    NSError *error = nil;
    NSArray<NSString *> *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:path
                                                                                    error:&error];
    return items ?: @[];
}

static BOOL WCPathIsDirectory(NSString *path) {
    BOOL isDirectory = NO;
    BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDirectory];
    return exists && isDirectory;
}

/// 这些目录名下面不会放实验缓存，而且往往是万级条目，直接剪掉。
static BOOL WCShouldSkipDirectory(NSString *name) {
    static NSSet<NSString *> *skip = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        skip = [NSSet setWithArray:@[
            @"Documents", @"tmp", @"Temp", @"Media", @"PhotoData", @"DCIM",
            @"Logs", @"Snapshots", @".Trash", @"Saved Application State",
            @"Cookies", @"WebKit", @"com.apple",
        ]];
    });
    return [skip containsObject:name];
}

/// 形如 exptappkey.cache / exptkey.cache 的 key 映射文件。
static BOOL WCNameLooksLikeExptKeyFile(NSString *name) {
    return [name containsString:@"expt"] && [name containsString:@"key"];
}

#pragma mark - 目录遍历

/// 迭代式 DFS：找「目录名 mmexpt」或「目录下存在 expt*key*.cache」的目录。
/// 命中后不再往下挖（一个目录就够用，避免多账号缓存互相干扰时重复上报）。
static void WCWalkContainer(NSString *root,
                            NSUInteger maxDepth,
                            NSMutableArray<NSString *> *dirs,
                            NSDate *deadline,
                            NSUInteger *budget) {
    NSMutableArray *stack = [NSMutableArray array];
    [stack addObject:@[root, @(0)]];

    while (stack.count > 0) {
        if (*budget == 0) {
            return;
        }
        *budget -= 1;
        if ((*budget % 512) == 0 && [[NSDate date] compare:deadline] == NSOrderedDescending) {
            return;
        }

        NSArray *frame = stack.lastObject;
        [stack removeLastObject];
        NSString *path = (NSString *)frame[0];
        NSUInteger depth = [(NSNumber *)frame[1] unsignedIntegerValue];
        if (depth > maxDepth) {
            continue;
        }

        if ([path.lastPathComponent isEqualToString:@"mmexpt"]) {
            [dirs addObject:path];
            continue;
        }

        NSArray<NSString *> *items = WCListDirectory(path);

        BOOL hit = NO;
        for (NSString *name in items) {
            if (WCNameLooksLikeExptKeyFile(name)) {
                hit = YES;
                break;
            }
        }
        if (hit) {
            [dirs addObject:path];
            continue;
        }

        for (NSString *name in items) {
            if ([name hasPrefix:@"."]) {
                continue;
            }
            if (WCShouldSkipDirectory(name)) {
                continue;
            }
            NSString *child = [path stringByAppendingPathComponent:name];
            if (!WCPathIsDirectory(child)) {
                continue;
            }
            [stack addObject:@[child, @(depth + 1)]];
        }
    }
}

#pragma mark - 扫描

NSArray<WCAppRecord *> *WCScanContainer(NSString *containerPath,
                                        NSUInteger maxDepth,
                                        NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCAppRecord *> *records = [NSMutableArray array];

    int64_t handle = WCGrantAccess(containerPath, NULL);
    [log appendFormat:@"容器 %@ → handle %lld\n", containerPath, handle];
    if (handle < 0) {
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    WCAppRecord *record = [WCAppRecord new];
    record.containerPath = containerPath;
    NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:
                          [containerPath stringByAppendingPathComponent:kContainerMetadata]];
    record.bundleID = meta[@"MCMMetadataIdentifier"] ?: @"(未知)";
    record.displayName = record.bundleID;

    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    NSUInteger budget = kEntriesPerContainer;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    WCWalkContainer(containerPath, maxDepth, dirs, deadline, &budget);

    record.exptDirectories = dirs;
    record.status = dirs.count
        ? [NSString stringWithFormat:@"发现 %lu 个实验目录", (unsigned long)dirs.count]
        : @"无实验缓存";
    [records addObject:record];

    WCReleaseAccess(handle);
    [log appendFormat:@"%lu 个目录\n", (unsigned long)dirs.count];
    for (NSString *dir in dirs) {
        [log appendFormat:@"  %@\n", dir];
    }
    if (diagnostic) {
        *diagnostic = log;
    }
    return records;
}

NSArray<WCAppRecord *> *WCScanInstalledApps(NSTimeInterval budgetSeconds,
                                            NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCAppRecord *> *records = [NSMutableArray array];

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(10.0, budgetSeconds)];

    int64_t handle = WCGrantAccess(kAppDataRoot, NULL);
    [log appendFormat:@"沙盒扩展 %@ → handle %lld\n", kAppDataRoot, handle];
    if (handle < 0) {
        [log appendString:@"拿不到数据容器根目录的访问权，无法扫描。\n"];
        [log appendString:@"常见原因：iOS 27.3 beta 2 及以上（漏洞已修补），或签名没保留 App Group。\n"];
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    NSArray<NSString *> *uuids = WCListDirectory(kAppDataRoot);
    [log appendFormat:@"容器总数：%lu\n", (unsigned long)uuids.count];

    NSUInteger scanned = 0;
    NSUInteger skippedSystem = 0;
    NSUInteger timedOut = 0;

    for (NSString *uuid in uuids) {
        if ([[NSDate date] compare:deadline] == NSOrderedDescending) {
            timedOut = 1;
            break;
        }

        NSString *container = [kAppDataRoot stringByAppendingPathComponent:uuid];
        if (!WCPathIsDirectory(container)) {
            continue;
        }

        NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:
                              [container stringByAppendingPathComponent:kContainerMetadata]];
        NSString *bundleID = meta[@"MCMMetadataIdentifier"] ?: @"(未知)";

        // 系统 App 不会有 PBCoder 实验缓存，跳过能省掉大量遍历。
        if ([bundleID hasPrefix:@"com.apple."]) {
            skippedSystem += 1;
            continue;
        }

        WCAppRecord *record = [WCAppRecord new];
        record.containerPath = container;
        record.bundleID = bundleID;
        record.displayName = bundleID;

        NSMutableArray<NSString *> *dirs = [NSMutableArray array];
        NSUInteger budget = kEntriesPerContainer;
        WCWalkContainer(container, 6, dirs, deadline, &budget);

        record.exptDirectories = dirs;
        record.status = dirs.count
            ? [NSString stringWithFormat:@"发现 %lu 个实验目录", (unsigned long)dirs.count]
            : @"无实验缓存";
        [records addObject:record];
        scanned += 1;
    }

    WCReleaseAccess(handle);

    [log appendFormat:@"已扫描 %lu 个容器，跳过系统 App %lu 个\n",
                      (unsigned long)scanned, (unsigned long)skippedSystem];
    if (timedOut) {
        [log appendString:@"⚠️ 时间预算耗尽，结果可能不完整（可调大预算后重扫）。\n"];
    }

    NSUInteger withDirs = 0;
    for (WCAppRecord *record in records) {
        if (record.exptDirectories.count > 0) {
            withDirs += 1;
            [log appendFormat:@"✓ %@\n", record.bundleID];
            for (NSString *dir in record.exptDirectories) {
                [log appendFormat:@"    %@\n", dir];
            }
        }
    }
    if (withDirs == 0) {
        [log appendString:@"没有任何 App 被发现带实验缓存。\n"];
        [log appendString:@"可能原因：这些 App 没有 PBCoder 实验系统，或缓存尚未生成（App 需先运行一次）。\n"];
    }

    if (diagnostic) {
        *diagnostic = log;
    }
    return records;
}

#pragma mark - PBCoder 字典容器解析

static BOOL WCReadVarint(NSData *data, NSUInteger *cursor, uint64_t *value) {
    const uint8_t *bytes = data.bytes;
    NSUInteger position = *cursor;
    uint64_t result = 0;
    uint32_t shift = 0;

    while (position < data.length && shift < 64) {
        uint8_t byte = bytes[position];
        position += 1;
        result |= ((uint64_t)(byte & 0x7F)) << shift;
        if ((byte & 0x80) == 0) {
            *cursor = position;
            *value = result;
            return YES;
        }
        shift += 7;
    }
    return NO;
}

/// 从 start 开始按 [varint klen][key][varint vsize][value] 走到底。
/// 必须恰好用完所有字节，且至少一对。
static BOOL WCParsePairs(NSData *data, NSUInteger start, NSMutableArray<NSDictionary *> *out) {
    NSUInteger cursor = start;
    NSUInteger count = 0;

    while (cursor < data.length) {
        uint64_t keyLength = 0;
        if (!WCReadVarint(data, &cursor, &keyLength)) {
            return NO;
        }
        if (keyLength == 0 || keyLength > data.length - cursor) {
            return NO;
        }
        NSData *keyBytes = [data subdataWithRange:NSMakeRange(cursor, (NSUInteger)keyLength)];
        NSString *key = [[NSString alloc] initWithData:keyBytes encoding:NSUTF8StringEncoding];
        if (key.length == 0) {
            return NO;
        }
        cursor += (NSUInteger)keyLength;

        uint64_t valueLength = 0;
        if (!WCReadVarint(data, &cursor, &valueLength)) {
            return NO;
        }
        if (valueLength > data.length - cursor) {
            return NO;
        }
        NSData *valueBytes = [data subdataWithRange:NSMakeRange(cursor, (NSUInteger)valueLength)];
        cursor += (NSUInteger)valueLength;

        NSString *value = [[NSString alloc] initWithData:valueBytes encoding:NSUTF8StringEncoding]
                          ?: @"";
        [out addObject:@{ @"key": key, @"value": value }];
        count += 1;
    }

    return count > 0 && cursor == data.length;
}

/// 两种形态都试：带头 / 无头。谁恰好用完所有字节谁算数。
static BOOL WCDecodeContainer(NSData *data, NSMutableArray<NSDictionary *> *out) {
    if (data.length == 0) {
        return NO;
    }

    NSUInteger cursor = 0;
    uint64_t header = 0;
    if (WCReadVarint(data, &cursor, &header) && cursor <= data.length) {
        NSMutableArray<NSDictionary *> *withHeader = [NSMutableArray array];
        if (WCParsePairs(data, cursor, withHeader)) {
            [out addObjectsFromArray:withHeader];
            return YES;
        }
    }

    NSMutableArray<NSDictionary *> *withoutHeader = [NSMutableArray array];
    if (WCParsePairs(data, 0, withoutHeader)) {
        [out addObjectsFromArray:withoutHeader];
        return YES;
    }
    return NO;
}

NSArray<WCKeyEntry *> *WCEnumerateKeys(NSString *directory,
                                       NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCKeyEntry *> *entries = [NSMutableArray array];

    int64_t handle = WCGrantAccess(directory, NULL);
    if (handle < 0) {
        [log appendFormat:@"为 %@ 申请扩展失败 → %lld\n", directory, handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    NSArray<NSString *> *files = WCListDirectory(directory);
    [log appendFormat:@"%@：%lu 个文件\n", directory, (unsigned long)files.count];

    NSString *keyFileName = nil;
    for (NSString *name in files) {
        if (WCNameLooksLikeExptKeyFile(name)) {
            keyFileName = name;
            break;
        }
    }

    if (keyFileName == nil) {
        [log appendString:@"没有形如 exptappkey.cache 的文件，无法枚举 key。\n"];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    NSString *path = [directory stringByAppendingPathComponent:keyFileName];
    NSData *data = [NSData dataWithContentsOfFile:path];
    [log appendFormat:@"%@：%lu 字节\n", keyFileName, (unsigned long)data.length];

    NSMutableArray<NSDictionary *> *pairs = [NSMutableArray array];
    if (!WCDecodeContainer(data, pairs)) {
        [log appendString:@"容器解析失败：两种形态都没能恰好读完所有字节。\n"];
        [log appendString:@"说明这个文件不是 PBCoder 字典容器，或结构有变。\n"];
        WCReleaseAccess(handle);
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    for (NSDictionary *pair in pairs) {
        WCKeyEntry *entry = [WCKeyEntry new];
        entry.key = pair[@"key"];
        entry.exptId = pair[@"value"] ?: @"";
        entry.sourceFile = keyFileName;
        [entries addObject:entry];
    }

    [log appendFormat:@"解析到 %lu 个 key\n", (unsigned long)entries.count];
    WCReleaseAccess(handle);

    if (diagnostic) {
        *diagnostic = log;
    }
    return entries;
}
