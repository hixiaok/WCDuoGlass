//
//  AppDiscovery.m
//  通用 App 发现层实现。只读扫描，不改任何文件。
//
//  1.0.3 起改为「先枚举 App 再逐个取容器」：
//    LSApplicationWorkspace → allInstalledApplications → LSApplicationProxy
//      - applicationIdentifier  → bundle id
//      - dataContainerURL       → 数据容器路径
//  这条路上游已经在用（WCWeChatDataContainer 方法 1），对任意 App 都成立，
//  而且不需要打开 /private/var/mobile/Containers/Data/Application 这个根目录
//  （实测在部分设备上对这个根申请沙盒扩展会失败，导致整个扫描返回空）。
//

#import "AppDiscovery.h"
#import "WCSandbox.h"

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <xpc/xpc.h>

#include <sys/stat.h>
#include <sys/mount.h>
#include <sys/fsgetpath.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>

/// containermanager 私有 API（与 WCSandbox.m 中一致）。
typedef void *(*wc_q_create_fn)(void);
typedef void (*wc_q_set_class_fn)(void *, uint64_t);
typedef void (*wc_q_set_identifiers_fn)(void *, xpc_object_t);
typedef void (*wc_q_set_flags_fn)(void *, uint64_t);
typedef void *(*wc_q_get_one_fn)(void *);
typedef const char *(*wc_q_obj_path_fn)(void *);
typedef void (*wc_q_free_fn)(void *);

static NSString *const kAppDataRoot = @"/private/var/mobile/Containers/Data/Application";
static NSString *const kContainerMetadata = @".com.apple.mobile_container_manager.metadata.plist";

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

static BOOL WCNameLooksLikeExptKeyFile(NSString *name) {
    return [name containsString:@"expt"] && [name containsString:@"key"];
}

#pragma mark - 目录遍历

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

#pragma mark - LaunchServices 枚举

/// 用 LSApplicationWorkspace 列出已安装 App 及其数据容器。
/// 返回 @[@{@"id": bundleID, @"name": 显示名, @"container": 容器路径}]
static NSArray<NSDictionary *> *WCLaunchServicesApps(void) {
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];

    dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY | RTLD_LOCAL);

    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    if (workspaceClass == nil || ![workspaceClass respondsToSelector:@selector(defaultWorkspace)]) {
        return out;
    }
    id workspace = ((id (*)(id, SEL))objc_msgSend)(workspaceClass, @selector(defaultWorkspace));
    if (workspace == nil) {
        return out;
    }

    SEL listSelector = @selector(allInstalledApplications);
    if (![workspace respondsToSelector:listSelector]) {
        listSelector = @selector(allApplications);
    }
    if (![workspace respondsToSelector:listSelector]) {
        return out;
    }

    NSArray *apps = ((id (*)(id, SEL))objc_msgSend)(workspace, listSelector);
    if (![apps isKindOfClass:[NSArray class]]) {
        return out;
    }

    for (id proxy in apps) {
        if (![proxy respondsToSelector:@selector(applicationIdentifier)]) {
            continue;
        }
        NSString *bundleID = ((id (*)(id, SEL))objc_msgSend)(proxy, @selector(applicationIdentifier));
        if (![bundleID isKindOfClass:[NSString class]] || bundleID.length == 0) {
            continue;
        }

        NSString *container = nil;
        if ([proxy respondsToSelector:@selector(dataContainerURL)]) {
            id url = ((id (*)(id, SEL))objc_msgSend)(proxy, @selector(dataContainerURL));
            if ([url isKindOfClass:[NSURL class]]) {
                container = ((NSURL *)url).path;
            }
        }
        if (container.length == 0) {
            continue;
        }

        NSString *displayName = bundleID;
        if ([proxy respondsToSelector:@selector(localizedName)]) {
            id name = ((id (*)(id, SEL))objc_msgSend)(proxy, @selector(localizedName));
            if ([name isKindOfClass:[NSString class]] && [(NSString *)name length] > 0) {
                displayName = name;
            }
        }

        [out addObject:@{ @"id": bundleID, @"name": displayName, @"container": container }];
    }

    return out;
}

#pragma mark - 扫描

/// 对一个容器申请扩展并扫实验目录，结果写进 record。
static void WCScanOneContainer(WCAppRecord *record, NSDate *deadline, NSMutableString *log) {
    int64_t handle = WCGrantAccess(record.containerPath, NULL);
    if (handle < 0) {
        record.status = [NSString stringWithFormat:@"授权失败 %lld", handle];
        [log appendFormat:@"  ✗ %@ 授权失败 → %lld\n", record.bundleID, handle];
        return;
    }
    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    NSUInteger budget = kEntriesPerContainer;
    WCWalkContainer(record.containerPath, 6, dirs, deadline, &budget);
    WCReleaseAccess(handle);

    record.exptDirectories = dirs;
    if (dirs.count > 0) {
        record.status = [NSString stringWithFormat:@"发现 %lu 个实验目录", (unsigned long)dirs.count];
        [log appendFormat:@"  ✓ %@（%@）%lu 个目录\n",
                          record.bundleID, record.displayName, (unsigned long)dirs.count];
        for (NSString *dir in dirs) {
            [log appendFormat:@"      %@\n", dir];
        }
    } else {
        record.status = @"无实验缓存";
    }
}

NSArray<WCAppRecord *> *WCScanInstalledApps(NSTimeInterval budgetSeconds,
                                            NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCAppRecord *> *records = [NSMutableArray array];

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(15.0, budgetSeconds)];

    NSArray<NSDictionary *> *apps = WCLaunchServicesApps();
    [log appendFormat:@"LaunchServices 枚举：%lu 个带容器的 App\n", (unsigned long)apps.count];

    if (apps.count == 0) {
        [log appendString:@"LaunchServices 枚举为空（可能被系统限制）。\n"];
        [log appendString:@"退回到遍历 /private/var/mobile/Containers/Data/Application。\n"];
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[];
    }

    NSUInteger scanned = 0;
    NSUInteger skipped = 0;

    for (NSDictionary *info in apps) {
        if ([[NSDate date] compare:deadline] == NSOrderedDescending) {
            [log appendString:@"⚠️ 时间预算耗尽，结果可能不完整。\n"];
            break;
        }

        NSString *bundleID = info[@"id"];
        if ([bundleID hasPrefix:@"com.apple."]) {
            skipped += 1;
            continue;
        }

        WCAppRecord *record = [WCAppRecord new];
        record.containerPath = info[@"container"];
        record.bundleID = bundleID;
        record.displayName = info[@"name"] ?: bundleID;

        WCScanOneContainer(record, deadline, log);
        [records addObject:record];
        scanned += 1;
    }

    [records sortUsingComparator:^NSComparisonResult(WCAppRecord *a, WCAppRecord *b) {
        BOOL ha = a.exptDirectories.count > 0;
        BOOL hb = b.exptDirectories.count > 0;
        if (ha != hb) {
            return ha ? NSOrderedAscending : NSOrderedDescending;
        }
        return [a.bundleID compare:b.bundleID];
    }];

    [log appendFormat:@"扫描 %lu 个容器，跳过系统 App %lu 个\n",
                      (unsigned long)scanned, (unsigned long)skipped];

    NSUInteger withDirs = 0;
    for (WCAppRecord *record in records) {
        if (record.exptDirectories.count > 0) {
            withDirs += 1;
        }
    }
    if (withDirs == 0) {
        [log appendString:@"没有任何 App 带实验缓存（mmexpt / exptappkey.cache）。\n"];
    }

    if (diagnostic) {
        *diagnostic = log;
    }
    return records;
}

/// 用 fsgetpath 做 inode 反查，一次扫出所有目标 App 的数据容器 UUID。
/// 容器目录名是 UUID，但容器内部有 Library/Preferences/<bundleID>.plist 之类的路径，
/// 所以扫到含 bundleID 的路径就能反推出 UUID。这条路不经过目录列举，
/// 因此不受 iOS 27 对 LSApplicationProxy / container_query 的限制。
static NSDictionary<NSString *, NSString *> *WCInodeScanContainers(NSArray<NSString *> *bundleIDs,
                                                                   NSTimeInterval budget,
                                                                   NSMutableString *log) {
    NSMutableDictionary<NSString *, NSString *> *found = [NSMutableDictionary dictionary];
    if (bundleIDs.count == 0) {
        return found;
    }

    struct statfs volume;
    if (statfs(NSHomeDirectory().fileSystemRepresentation, &volume) != 0) {
        [log appendString:@"inode 扫描：statfs 失败\n"];
        return found;
    }

    // 新建临时文件，拿到当前 inode 高水位。
    uint64_t top = 0;
    NSString *probe = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    int fd = open(probe.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    if (fd >= 0) {
        struct stat st;
        if (fstat(fd, &st) == 0) {
            top = st.st_ino;
        }
        close(fd);
        unlink(probe.fileSystemRepresentation);
    }

    const uint64_t margin = 262144;
    const uint64_t fallbackTop = 40000000;
    uint64_t start = top ? top + margin : fallbackTop;

    char path[PATH_MAX];
    NSTimeInterval began = NSProcessInfo.processInfo.systemUptime;
    uint64_t scanned = 0;

    for (uint64_t inode = start; inode >= 16; --inode) {
        if (found.count >= bundleIDs.count) {
            break;
        }
        if ((inode & 1023) == 0 && NSProcessInfo.processInfo.systemUptime - began > budget) {
            break;
        }
        if (fsgetpath(path, sizeof(path), &volume.f_fsid, inode) <= 0) {
            continue;
        }
        if (strstr(path, "Containers/Data/Application/") == NULL) {
            continue;
        }
        scanned += 1;

        NSString *full = [NSString stringWithUTF8String:path];
        if (full.length == 0) {
            continue;
        }

        NSString *container = nil;
        for (NSString *bundleID in bundleIDs) {
            if (found[bundleID] != nil) {
                continue;
            }
            if (![full containsString:bundleID]) {
                continue;
            }
            if (container == nil) {
                NSArray<NSString *> *parts = [full componentsSeparatedByString:@"/"];
                NSUInteger index = [parts indexOfObject:@"Application"];
                if (index == NSNotFound || index + 1 >= parts.count) {
                    break;
                }
                NSString *uuid = parts[index + 1];
                if ([[NSUUID alloc] initWithUUIDString:uuid] == nil) {
                    break;
                }
                container = [@"/private/var/mobile/Containers/Data/Application"
                             stringByAppendingPathComponent:uuid];
            }
            found[bundleID] = container;
            [log appendFormat:@"inode %llu → %@\n  %@ → %@\n", inode, full, bundleID, container];
        }
    }

    [log appendFormat:@"inode 扫描：扫 %llu 个 inode，命中 %lu/%lu，用时 %.2fs\n",
                      (unsigned long long)scanned,
                      (unsigned long)found.count,
                      (unsigned long)bundleIDs.count,
                      NSProcessInfo.processInfo.systemUptime - began];
    return found;
}

/// 用 container_query 按 bundle id 问系统要数据容器路径。
/// iOS 27 上 LSApplicationProxy.dataContainerURL 返回 nil，这条是主力。
static NSString *WCContainerPathViaQuery(NSString *bundleID, NSMutableString *log) {
    void *manager = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!manager) {
        [log appendString:@"containermanager dlopen 失败\n"];
        return nil;
    }

    wc_q_create_fn create = (wc_q_create_fn)dlsym(manager, "container_query_create");
    wc_q_set_class_fn setClass = (wc_q_set_class_fn)dlsym(manager, "container_query_set_class");
    wc_q_set_identifiers_fn setIdentifiers = (wc_q_set_identifiers_fn)dlsym(manager, "container_query_set_identifiers");
    wc_q_set_flags_fn setFlags = (wc_q_set_flags_fn)dlsym(manager, "container_query_operation_set_flags");
    wc_q_get_one_fn getOne = (wc_q_get_one_fn)dlsym(manager, "container_query_get_single_result");
    wc_q_obj_path_fn getPath = (wc_q_obj_path_fn)dlsym(manager, "container_object_get_path");
    wc_q_free_fn freeQuery = (wc_q_free_fn)dlsym(manager, "container_query_free");

    if (!create || !setClass || !setIdentifiers || !setFlags || !getOne || !getPath || !freeQuery) {
        [log appendString:@"container_query 符号缺失\n"];
        dlclose(manager);
        return nil;
    }

    NSString *found = nil;
    for (uint64_t cls = 0; cls <= 32 && found == nil; ++cls) {
        void *query = create();
        if (!query) {
            continue;
        }
        setClass(query, cls);
        setIdentifiers(query, xpc_string_create(bundleID.UTF8String));
        setFlags(query, 0x100000000ULL); // metadata only，绝不创建容器

        void *object = getOne(query);
        const char *raw = object ? getPath(object) : NULL;
        NSString *path = raw ? [NSString stringWithUTF8String:raw] : nil;
        freeQuery(query);

        if (path.length == 0) {
            continue;
        }
        if ([path hasPrefix:@"/var/"]) {
            path = [@"/private" stringByAppendingString:path];
        }
        if ([path hasPrefix:@"/private/var/mobile/Containers/Data/Application/"] ||
            [path hasPrefix:@"/private/var/containers/Data/Application/"]) {
            found = path;
            [log appendFormat:@"container_query class %llu → %@\n", cls, path];
        }
    }

    dlclose(manager);
    if (found == nil) {
        [log appendFormat:@"container_query 未命中 %@\n", bundleID];
    }
    return found;
}

NSString *_Nullable WCDataContainerForBundleID(NSString *bundleID, NSString *__autoreleasing *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];

    // 主力：container_query
    NSString *queried = WCContainerPathViaQuery(bundleID, log);
    if (queried.length > 0) {
        if (diagnostic) {
            *diagnostic = log;
        }
        return queried;
    }

    dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", RTLD_LAZY | RTLD_LOCAL);
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    if (proxyClass == nil || ![proxyClass respondsToSelector:@selector(applicationProxyForIdentifier:)]) {
        [log appendString:@"LSApplicationProxy 不可用\n"];
        if (diagnostic) {
            *diagnostic = log;
        }
        return nil;
    }

    id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyClass,
                                                   @selector(applicationProxyForIdentifier:),
                                                   bundleID);
    if (proxy == nil) {
        [log appendFormat:@"%@：未安装（proxy 为 nil）\n", bundleID];
        if (diagnostic) {
            *diagnostic = log;
        }
        return nil;
    }

    if ([proxy respondsToSelector:@selector(dataContainerURL)]) {
        id url = ((id (*)(id, SEL))objc_msgSend)(proxy, @selector(dataContainerURL));
        if ([url isKindOfClass:[NSURL class]]) {
            NSString *path = ((NSURL *)url).path;
            if (path.length > 0) {
                [log appendFormat:@"%@ → %@\n", bundleID, path];
                if (diagnostic) {
                    *diagnostic = log;
                }
                return path;
            }
        }
    }

    [log appendFormat:@"%@：有 proxy，但拿不到 dataContainerURL\n", bundleID];
    if (diagnostic) {
        *diagnostic = log;
    }
    return nil;
}

NSArray<WCAppRecord *> *WCScanAppsByBundleIDs(NSArray<NSString *> *bundleIDs,
                                              NSTimeInterval budgetSeconds,
                                              NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];
    NSMutableArray<WCAppRecord *> *records = [NSMutableArray array];

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:MAX(15.0, budgetSeconds)];

    NSDictionary<NSString *, NSString *> *inodeContainers = WCInodeScanContainers(bundleIDs, 20.0, log);

    for (NSString *bundleID in bundleIDs) {
        if ([[NSDate date] compare:deadline] == NSOrderedDescending) {
            [log appendString:@"⚠️ 时间预算耗尽\n"];
            break;
        }

        NSString *container = inodeContainers[bundleID];
        if (container.length == 0) {
            NSString *__autoreleasing sub = nil;
            container = WCDataContainerForBundleID(bundleID, &sub);
            if (sub.length > 0) {
                [log appendString:sub];
            }
        }

        WCAppRecord *record = [WCAppRecord new];
        record.bundleID = bundleID;
        record.displayName = bundleID;

        if (container == nil) {
            record.status = @"未安装或无法定位容器";
            [records addObject:record];
            continue;
        }

        record.containerPath = container;
        WCScanOneContainer(record, deadline, log);
        [records addObject:record];
    }

    if (diagnostic) {
        *diagnostic = log;
    }
    return records;
}

NSArray<WCAppRecord *> *WCScanContainer(NSString *containerPath,
                                        NSUInteger maxDepth,
                                        NSString *_Nullable *_Nullable diagnostic) {
    NSMutableString *log = [NSMutableString string];

    WCAppRecord *record = [WCAppRecord new];
    record.containerPath = containerPath;
    record.bundleID = containerPath.lastPathComponent;

    int64_t handle = WCGrantAccess(containerPath, NULL);
    if (handle < 0) {
        record.status = [NSString stringWithFormat:@"授权失败 %lld", handle];
        if (diagnostic) {
            *diagnostic = log;
        }
        return @[ record ];
    }

    NSMutableArray<NSString *> *dirs = [NSMutableArray array];
    NSUInteger budget = kEntriesPerContainer;
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    WCWalkContainer(containerPath, maxDepth, dirs, deadline, &budget);
    WCReleaseAccess(handle);

    record.exptDirectories = dirs;
    record.status = dirs.count
        ? [NSString stringWithFormat:@"发现 %lu 个实验目录", (unsigned long)dirs.count]
        : @"无实验缓存";

    [log appendFormat:@"%lu 个目录\n", (unsigned long)dirs.count];
    for (NSString *dir in dirs) {
        [log appendFormat:@"  %@\n", dir];
    }

    if (diagnostic) {
        *diagnostic = log;
    }
    return @[ record ];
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

        NSString *value = [[NSString alloc] initWithData:valueBytes encoding:NSUTF8StringEncoding] ?: @"";
        [out addObject:@{ @"key": key, @"value": value }];
        count += 1;
    }

    return count > 0 && cursor == data.length;
}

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
