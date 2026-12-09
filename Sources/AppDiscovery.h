//
//  AppDiscovery.h
//  通用发现层：不预设「只有微信」。
//
//  原工程的 ExptStore / ExptInsert 全部按目录参数化（scanKey:inDirectory:、
//  writeKey:value:inDirectory:、stateForKey:inDirectory:），只有「找容器」和
//  「那一个 key」是写死的。这一层只做两件事：
//
//    1. 枚举所有已安装 App 的 Data 容器，找出里面的实验缓存目录
//       （目录名 mmexpt，或目录下存在形如 exptappkey.cache 的文件）。
//    2. 解析 exptappkey.cache 这个 PBCoder 字典容器，列出全部 key。
//
//  找到目录之后，直接把 dir 交给原工程的接口即可，写入/备份/校验全部复用。
//
//  格式依据（见 ExptInsert.h 顶部注释）：
//    文件 = [varint 容器长度头] + 若干 [varint klen][key][varint vsize][value]
//    头的值解码时被忽略，但必须存在；解析时两种形态（带头 / 无头）都试，
//    谁恰好用完所有字节谁算数。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 一个 App 的 Data 容器，以及在其中发现的实验缓存目录。
@interface WCAppRecord : NSObject
/// /private/var/mobile/Containers/Data/Application/<UUID>
@property (nonatomic, copy) NSString *containerPath;
/// 从 .com.apple.mobile_container_manager.metadata.plist 的
/// MCMMetadataIdentifier 读到；读不到时为 "(未知)"。
@property (nonatomic, copy) NSString *bundleID;
@property (nonatomic, copy) NSString *displayName;
/// 发现的实验缓存目录（可能多个，例如多账号 / 多套缓存）。
@property (nonatomic, strong) NSArray<NSString *> *exptDirectories;
/// 人读状态：发现几个目录 / 无实验缓存 / 权限不足。
@property (nonatomic, copy) NSString *status;
@end

/// exptappkey.cache 里的一条 key → exptId 映射。
@interface WCKeyEntry : NSObject
@property (nonatomic, copy) NSString *key;
/// 一般是十进制字符串形式的 exptId。
@property (nonatomic, copy) NSString *exptId;
/// 命中所在的文件名（exptappkey.cache / exptkey.cache …）。
@property (nonatomic, copy) NSString *sourceFile;
@end

/// 扫描所有已安装 App。整个过程在同一个沙盒扩展下完成，结束即释放。
/// - Parameter budgetSeconds: 总时间预算，超时提前返回并在 diagnostic 里写明不完整。
/// - Parameter diagnostic: 输出统计与失败原因，可为 NULL。
NSArray<WCAppRecord *> *WCScanInstalledApps(NSTimeInterval budgetSeconds,
                                            NSString *_Nullable *_Nullable diagnostic);

/// 只扫一个指定的 Data 容器（给「手动输入容器路径」用）。
NSArray<WCAppRecord *> *WCScanContainer(NSString *containerPath,
                                        NSUInteger maxDepth,
                                        NSString *_Nullable *_Nullable diagnostic);

/// 解析目录下 expt*key*.cache 的全量 key 列表。只读，不写任何数据。
NSArray<WCKeyEntry *> *WCEnumerateKeys(NSString *directory,
                                      NSString *_Nullable *_Nullable diagnostic);

/// 按 bundle id 直接取数据容器（LSApplicationProxy → dataContainerURL）。
/// iOS 27 上 allInstalledApplications 被系统限制，但按 id 单查可用。
NSString *_Nullable WCDataContainerForBundleID(NSString *bundleID,
                                               NSString *__autoreleasing _Nullable *_Nullable diagnostic);

/// 按给定的 bundle id 列表扫描。找不到的会在日志里注明。
NSArray<WCAppRecord *> *WCScanAppsByBundleIDs(NSArray<NSString *> *bundleIDs,
                                              NSTimeInterval budgetSeconds,
                                              NSString *_Nullable *_Nullable diagnostic);

NS_ASSUME_NONNULL_END
