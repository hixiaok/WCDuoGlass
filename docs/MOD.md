# WCDuoGlass 改造：多 App 扫描 + 全量实验项读写

这份改动**不重写原工程**，只在它上面加一层「发现」，因为原工程的引擎本来就是按目录参数化的：

```objc
+ (NSArray<WCExptHit *> *)scanKey:(NSString *)key inDirectory:(NSString *)dir;
+ (WCExptInsertResult *)writeKey:(NSString *)key value:(NSString *)value inDirectory:(NSString *)dir;
+ (WCExptKeyState *)stateForKey:(NSString *)key inDirectory:(NSString *)dir;
```

写死的地方只有两个：**只找微信容器**、**只处理一个 key**。改造就是把这两处打开。

---

## 一、新增了什么

| 文件 | 作用 |
|---|---|
| `Sources/AppDiscovery.h/.m` | 遍历所有 App 的 Data 容器，找带实验缓存（`mmexpt` 或 `exptappkey.cache`）的目录；解析 `exptappkey.cache` 列出全部 key。**纯只读** |
| `Sources/MultiAppModel.swift` | Swift 侧模型：扫描 / 选 App / 选目录 / 列 key / 任意读写 / 还原 |
| `Sources/MultiAppView.swift` | 新增「多 App」标签页：App 列表 + 可搜索的 key 列表 + 值编辑器 |
| `Sources/ConfigScanner.h/.m` | 扫容器里的 plist/json/文本配置，展开成 `keyPath = value`。**纯只读** |
| `Sources/ConfigModel.swift` | 配置扫描的 Swift 模型 |
| `Sources/ConfigView.swift` | 新增「配置」标签页：关键字搜索 + 文件列表 + 键值展开 |
| `Sources/Bridge.h` | 只是多加两行 `#import` |
| `.github/workflows/build.yml` | 用 GitHub 的 macOS runner 出未签名 ipa，**不需要自己有 Mac** |

写入、备份、回读校验、失败回滚、快照还原，全部复用原工程 `ExptInsert`，没有另写一套。

## 二、为什么这样才能「更多软件」

能不能支持一个 App，取决于它有没有**同构的 PBCoder 实验缓存**，跟代码无关：

```
<容器>/Library/.../mmexpt/
  exptappkey.cache    key → exptId      （[varint 头] + [varint klen][key][varint vsize][value] …）
  exptappitem.cache   exptId → item     （MMExptItem，值在 exptArgs）
```

- **有**：填进目录就能读写，不用重新编译。
- **没有**：代码改到天上去也没用，那个 App 的界面根本没走实验系统。

所以发现层是「扫出来看」，不是「保证扫得到」。

## 三、集成步骤（5 步）

```bash
# 1. fork 上游，然后 clone 你自己的 fork
git clone https://github.com/<你>/WCDuoGlass.git
cd WCDuoGlass
```

2. 把这七个文件拷进 `Sources/`：

```
AppDiscovery.h
AppDiscovery.m
MultiAppModel.swift
MultiAppView.swift
ConfigScanner.h
ConfigScanner.m
ConfigModel.swift
ConfigView.swift
```

3. **整个替换** `Sources/Bridge.h`（本目录 `Sources/Bridge.h` 是完整内容，就 7 行）。

4. 改 `Sources/ContentView.swift`，两处：

在
```swift
struct ContentView: View {
    @ObservedObject var model: AppModel
```
下面加两行：
```swift
    @StateObject private var multiApp = MultiAppModel()
    @StateObject private var config = ConfigModel()
```

在 TabView 里加两个标签（放在「备份」后面）：
```swift
        TabView {
            DiagnosticView(model: model)
                .tabItem { Label("诊断", systemImage: "stethoscope") }

            ToggleView(model: model)
                .tabItem { Label("开关", systemImage: "switch.2") }

            BackupView(model: model)
                .tabItem { Label("备份", systemImage: "externaldrive") }

            MultiAppView(model: multiApp)
                .tabItem { Label("多 App", systemImage: "square.grid.2x2") }

            ConfigView(model: config, container: multiApp.selectedApp?.containerPath)
                .tabItem { Label("配置", systemImage: "doc.text.magnifyingglass") }
        }
```

5. 把 `.github/workflows/build.yml` 拷进去，push：

```bash
git add .
git commit -m "add multi-app discovery + full expt key editor"
git push
```

Actions 里会跑 `xcodegen generate` → `xcodebuild`（`CODE_SIGNING_ALLOWED=NO`），
产物在 Artifacts 里的 `WCDuoGlass-unsigned`，下载后解压得到 `.ipa`，
交给 AltStore / SideStore / Sideloadly 重签安装。

## 四、用起来是这样

1. 「多 App」页 → **扫描全部 App**。
2. 列表里带 ✓ 的 App 就是发现了实验目录的，点它。
3. 下面列出该目录下 `exptappkey.cache` 里的**全部 key**，可以直接搜。
4. 点任意一条 → 读当前值 / 写 1 / 写 0 / 写任意值 / 还原。

微信这边你能看到的不止 `clicfg_ios26_redesign_enabled` 一条，
凡是 `clicfg_*`、带 `ui` / `redesign` / `dark` / `font` 字样的都值得试——
这是「改界面」在数据层唯一能做的事：换开关，不是换样式。

## 五、现实预期，别抱错希望

- **QQ / 小红书大概率扫不出东西。** 它们未必用腾讯那套 PBCoder 实验系统。
  扫不到 = 没有，不是你没操作对。
- **扫到了也未必有 UI 相关的 key。** 有别的 key 不代表有界面开关。
- **改不了样式本身。** 颜色、圆角、透明度这些是编译进包里的；
  数据层只能翻布尔开关。真要改样式只能注入 dylib 重签（WCDuoStyle 那条路），
  风险和成本完全不是一个量级。
- **签名要保留 App Group 能力**，否则 `worse_query` 拿不到令牌，
  扫描会直接返回空并在日志里写明「拿不到数据容器根目录的访问权」。

## 六、我没法验证的部分

这台机器是 Windows，装不了 Xcode，所以**这份代码没有编译过**。
我按原工程已有的调用方式写（`WCExptInsert.state(forKey:inDirectory:)`、
`writeKey(_:value:inDirectory:)`、`restoreKey(_:exptId:itemBytes:inDirectory:)`），
但 Swift 桥接和 ObjC 的细节仍可能在 CI 首跑时报错。

把 Actions 的编译日志贴回来，我按报错修。

## 六点五、B 站这条路怎么用

B 站的液态玻璃不是实验缓存，也不是 `UIDesignRequiresCompatibility`，而是它自己按设备分流的布局：

```
isIPhoneDuo / HingeObserver / _usesDuoPresentation / isWideScreenLayout
```

配合一批配置键（从 IPA 里抽出来的真名）：

```
adaptive_layout.ios_models
dd.adaptive_layout.enabled
ios.adaptive_layout.is_iphone_ultra
device.fix_duo_rotate
dd.live_wide_screen_enable
```

这些键的**值只在设备上**，所以要按这个顺序走：

1. 「多 App」页 → 扫描全部 App → 选 B 站（`tv.danmaku.bilianime`）
2. 「配置」页 → 关键字填 `adaptive_layout` → 扫描配置文件
3. 看命中的是哪个 plist/json，点进去看 `ios_models` 里有没有机型白名单、`enabled` 是什么值
4. 有值才有得谈：改值需要再加一层写入（当前这版**只有读**）

预期管理：直板机强行套 Duo 布局大概率错位，因为宽屏布局的尺寸假设和外屏不同。这一步的价值是**先确认有没有可改的值**，而不是直接出效果。

## 七、许可

上游因原样引用 GPL-3.0 的 `worse_query` 而整体 GPL-3.0。
这份改造是在上游基础上写的，**同样受 GPL-3.0 约束**：
自己用、改、分发都可以，但分发时必须开源且保持 GPL。
