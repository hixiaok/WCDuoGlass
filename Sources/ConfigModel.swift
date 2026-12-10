import Foundation
import Combine

struct ConfigFileItem: Identifiable, Hashable {
    let relativePath: String
    let kind: String
    let matchCount: Int
    let preview: String

    var id: String { relativePath }
}

struct ConfigEntryItem: Identifiable, Hashable {
    let keyPath: String
    let value: String

    var id: String { keyPath }
}

@MainActor
final class ConfigModel: ObservableObject {
    @Published var files: [ConfigFileItem] = []
    @Published var entries: [ConfigEntryItem] = []
    @Published var needle = ""
    @Published var openedFile: String?
    @Published var log = ""
    @Published var busy = false
    @Published var lastError: String?

    @Published var writeKey = ""
    @Published var writeValue = "1"

    private func append(_ text: String) {
        guard !text.isEmpty else { return }
        log = log.isEmpty ? text : log + "\n" + text
    }

    func clear() {
        files = []
        entries = []
        openedFile = nil
        log = ""
        lastError = nil
    }

    /// 扫容器里的配置文件。
    func scan(container: String, needle: String) async {
        busy = true
        defer { busy = false }
        entries = []
        openedFile = nil

        let result: ([ConfigFileItem], String) = await Task.detached { () -> ([ConfigFileItem], String) in
            var diag: NSString?
            let hits = WCScanConfigFiles(container, needle, &diag)
            let items: [ConfigFileItem] = hits.map { hit in
                ConfigFileItem(relativePath: hit.relativePath,
                               kind: hit.kind,
                               matchCount: Int(hit.matchCount),
                               preview: hit.preview)
            }
            return (items, (diag as String?) ?? "")
        }.value

        files = result.0
        append(result.1)
        lastError = result.0.isEmpty ? "没有命中任何配置文件" : nil
    }

    /// 展开某个文件。
    func open(relativePath: String, container: String, needle: String) async {
        busy = true
        defer { busy = false }

        let absolute = (container as NSString).appendingPathComponent(relativePath)
        openedFile = relativePath

        let result: ([ConfigEntryItem], String) = await Task.detached { () -> ([ConfigEntryItem], String) in
            var diag: NSString?
            let list = WCReadConfigFile(absolute, needle, &diag)
            let items: [ConfigEntryItem] = list.map { entry in
                ConfigEntryItem(keyPath: entry.keyPath, value: entry.valueDescription)
            }
            return (items, (diag as String?) ?? "")
        }.value

        entries = result.0
        append(result.1)
        lastError = result.0.isEmpty ? "这个文件里没有命中项" : nil
    }

    static let xhsGlassKeys = [
        "ios_liquid_glass_enable",
        "ios_tabbar_adapt_liquid_glass",
        "ios_base_vc_liquid_glass_adapter_enable",
        "ios_note_liquid_glass_adapter_enable",
        "ios_live_liquid_glass_adapt_enable",
        "ios_dots_liquid_glass_enabled",
        "ios_live_enable_liquid_glass_opt",
    ]

    /// 不依赖「多 App」页的选择：自己找小红书容器，写完所有适配键。
    func oneKeyXHS() async {
        busy = true
        defer { busy = false }
        log = ""

        let keys = Self.xhsGlassKeys
        let result: (Bool, String) = await Task.detached { () -> (Bool, String) in
            var diag: NSString?
            let records = WCScanAppsByBundleIDs(["com.xingin.discover"], 20, &diag)
            var text = (diag as String?) ?? ""

            guard let record = records.first, record.containerPath.count > 0 else {
                return (false, text + "\n没找到小红书容器，先确认小红书装在本机。")
            }

            text += "\n容器：\(record.containerPath)\n"
            var okCount = 0
            for key in keys {
                var writeDiag: NSString?
                let ok = WCWritePreference(record.containerPath, "com.xingin.discover", key, "1", &writeDiag)
                if ok {
                    okCount += 1
                }
                text += "── \(key) ──\n" + ((writeDiag as String?) ?? "") + "\n"
            }

            // 调试覆盖开关：值不是 1/0，而是被强制打开的键名
            var debugDiag: NSString?
            let debugOK = WCWritePreference(record.containerPath,
                                            "com.xingin.discover",
                                            "ios_liquid_glass_debug_switch_flag_key",
                                            "ios_liquid_glass_enable",
                                            &debugDiag)
            if debugOK {
                okCount += 1
            }
            text += "── debug_switch_flag_key ──\n" + ((debugDiag as String?) ?? "") + "\n"

            // 顺手扫一遍容器：看 liquid_glass 实际存在哪些文件里
            var rawDiag: NSString?
            let raws = WCScanRawFiles(record.containerPath, "liquid_glass", 40, &rawDiag)
            text += "\n" + ((rawDiag as String?) ?? "") + "\n"
            for raw in raws {
                text += "· \(raw.relativePath) @\(raw.offset) [\(raw.encoding)]\n    \(raw.context)\n"
            }

            text += "\n成功 \(okCount)/\(keys.count + 1)"
            return (okCount == keys.count + 1, text)
        }.value

        append(result.1)
        lastError = result.0 ? nil : "有键没写成功，看日志"
    }

    /// 直接改小红书的实验 / 配置中心 JSON。
    func applyXHSJSON() async {
        busy = true
        defer { busy = false }
        log = ""

        let result: String = await Task.detached { () -> String in
            var diag: NSString?
            let records = WCScanAppsByBundleIDs(["com.xingin.discover"], 20, &diag)
            guard let record = records.first, record.containerPath.count > 0 else {
                return "没找到小红书容器"
            }

            let glass: [String: Any] = [
                "ios_liquid_glass_enable": true,
                "ios_tabbar_adapt_liquid_glass": true,
                "ios_base_vc_liquid_glass_adapter_enable": true,
                "ios_note_liquid_glass_adapter_enable": true,
                "ios_live_liquid_glass_adapt_enable": true,
                "ios_dots_liquid_glass_enabled": true,
                "ios_live_enable_liquid_glass_opt": true,
                "ios_hybrid_liquid_glass_adapt_enable": true,
                "ios_applet_liquid_glass_adapter": true,
            ]

            var text = "容器：\(record.containerPath)\n\n"
            let paths = [
                "Documents/XYStorageCoreRoot/Infra/storage.infra.experiment/Files/storage.infra.experiment.representation",
                "Documents/XYStorageCoreRoot/Infra/storage.infra.configCenter/Files/storage.infra.configCenter.representation",
            ]
            for path in paths {
                var writeDiag: NSString?
                let ok = WCWriteJSONKeys(record.containerPath, path, glass, &writeDiag)
                text += "===== \(ok ? "成功" : "失败")：\(path) =====\n"
                text += ((writeDiag as String?) ?? "") + "\n"
            }
            return text
        }.value

        append(result)
        lastError = nil
    }

    /// 只读体检：列出小红书的 XYStorageCore 目录结构与文件头。
    func describeXHS() async {
        busy = true
        defer { busy = false }
        log = ""

        let result: String = await Task.detached { () -> String in
            var diag: NSString?
            let records = WCScanAppsByBundleIDs(["com.xingin.discover"], 20, &diag)
            guard let record = records.first, record.containerPath.count > 0 else {
                return "没找到小红书容器"
            }
            var text = "容器：\(record.containerPath)\n\n"
            for root in ["Documents/XYStorageCoreRoot/Infra", "Library/Preferences"] {
                text += "===== \(root) =====\n"
                var treeDiag: NSString?
                text += WCDescribeTree(record.containerPath, root, 120, &treeDiag)
                text += "\n"
            }
            return text
        }.value

        append(result)
        lastError = nil
    }

    /// 写目标 App 的 NSUserDefaults（Library/Preferences/<bundleID>.plist）。
    func writePreference(container: String, bundleID: String) async {
        busy = true
        defer { busy = false }

        let key = writeKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = writeValue
        guard !key.isEmpty else {
            lastError = "先填 key"
            return
        }

        let result: (Bool, String) = await Task.detached { () -> (Bool, String) in
            var diag: NSString?
            let ok = WCWritePreference(container, bundleID, key, value, &diag)
            return (ok, (diag as String?) ?? "")
        }.value

        append(result.1)
        lastError = result.0 ? nil : "写入失败"
    }
}
