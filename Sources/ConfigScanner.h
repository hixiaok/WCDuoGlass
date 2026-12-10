//
//  ConfigScanner.h
//  容器内配置文件扫描（只读）。
//
//  用途：微信那套走的是 exptappkey.cache（PBCoder 私有格式），但 B 站这类 App
//  的开关更可能在普通的 .plist / .json / .conf 里，键名形如
//    adaptive_layout.ios_models
//    ios.adaptive_layout.is_iphone_ultra
//    device.fix_duo_rotate
//  这些键名是从 IPA 里抽出来的，值只在设备上。先用这一层把「键在哪个文件、值是什么」
//  找出来，再决定能不能改。
//
//  全程只读：grant → 遍历 → 解析 → 释放，不写任何字节。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 一个包含命中项的配置文件。
@interface WCConfigHit : NSObject
/// 相对容器根的路径。
@property (nonatomic, copy) NSString *relativePath;
/// plist / json / text
@property (nonatomic, copy) NSString *kind;
@property (nonatomic) NSUInteger matchCount;
/// 第一条命中（keyPath 或文本行），用于列表预览。
@property (nonatomic, copy) NSString *preview;
@end

/// 展开后的一条 keyPath = value。
@interface WCConfigEntry : NSObject
@property (nonatomic, copy) NSString *keyPath;
@property (nonatomic, copy) NSString *valueDescription;
@end

/// 遍历容器找配置文件。
/// - Parameter needle: 关键字，大小写不敏感。传空串则列出全部候选文件。
NSArray<WCConfigHit *> *WCScanConfigFiles(NSString *containerPath,
                                          NSString *_Nullable needle,
                                          NSString *_Nullable *_Nullable diagnostic);

/// 读一个配置文件并展开成 keyPath = value。needle 非空时只返回匹配项。
NSArray<WCConfigEntry *> *WCReadConfigFile(NSString *absolutePath,
                                           NSString *_Nullable needle,
                                           NSString *_Nullable *_Nullable diagnostic);

/// 直接写目标 App 的 NSUserDefaults：
/// <容器>/Library/Preferences/<bundleID>.plist 里的 key = value。
/// value 传 "1"/"0"/"true"/"false" 会写成布尔，其它按字符串写。
/// 会先备份原文件到本 App 的 Documents/Backups，写完回读校验。
/// 目标 App 必须已经完全退出，否则 cfprefsd 会把它内存里的旧值写回去。
BOOL WCWritePreference(NSString *containerPath,
                       NSString *bundleID,
                       NSString *key,
                       NSString *value,
                       NSString *_Nullable *_Nullable diagnostic);

NS_ASSUME_NONNULL_END
