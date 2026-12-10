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
