import Foundation
import Combine

/// 一个带实验缓存的 App。
struct AppItem: Identifiable, Hashable {
    let id: String            // 容器路径
    let bundleID: String
    let containerPath: String
    let dirs: [String]
    let status: String
}

/// exptappkey.cache 里的一条 key。
struct KeyItem: Identifiable, Hashable {
    let key: String
    let exptId: String
    let sourceFile: String

    var id: String { "\(sourceFile)#\(key)" }
}

/// 某个 key 第一次被写入前的状态，用于「还原」。
struct KeySnapshot: Codable {
    var existed: Bool
    var exptId: String
    var itemBase64: String?
}

@MainActor
final class MultiAppModel: ObservableObject {
    @Published var apps: [AppItem] = []
    @Published var selectedAppID: String?
    @Published var selectedDir: String?
    @Published var customBundleID = ""
    @Published var keys: [KeyItem] = []
    @Published var filter = ""
    @Published var log = ""
    @Published var busy = false
    @Published var lastError: String?

    @Published var editing: KeyItem?
    @Published var editingValue = ""
    @Published var editingStatus = ""

    var selectedApp: AppItem? {
        apps.first { $0.id == selectedAppID }
    }

    var visibleKeys: [KeyItem] {
        guard !filter.isEmpty else { return keys }
        return keys.filter { $0.key.localizedCaseInsensitiveContains(filter) }
    }

    /// iOS 27 上 allInstalledApplications 被系统限制，只能按 bundle id 逐个查。
    static let presetBundleIDs = [
        "tv.danmaku.bilianime",   // 哔哩哔哩
        "com.tencent.mqq",        // QQ
        "com.tencent.xin",        // 微信
        "com.sina.weibo",         // 微博
        "com.xingin.discover",    // 小红书
        "com.zhihu.ios",          // 知乎
        "com.atebits.Tweetie2",   // X
    ]

    // MARK: - 日志

    private func append(_ text: String) {
        guard !text.isEmpty else { return }
        log = log.isEmpty ? text : log + "\n" + text
    }

    func clearLog() {
        log = ""
        lastError = nil
    }

    // MARK: - 发现

    func discover() async {
        busy = true
        defer { busy = false }
        log = ""

        var bundleIDs = Self.presetBundleIDs
        let custom = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            bundleIDs.insert(custom, at: 0)
        }

        let result: ([AppItem], String) = await Task.detached { () -> ([AppItem], String) in
            var diag: NSString?
            let records = WCScanAppsByBundleIDs(bundleIDs, 60, &diag)
            let items: [AppItem] = records.map { record in
                AppItem(id: record.containerPath.isEmpty ? record.bundleID : record.containerPath,
                        bundleID: record.bundleID,
                        containerPath: record.containerPath,
                        dirs: record.exptDirectories,
                        status: record.status)
            }
            return (items, (diag as String?) ?? "")
        }.value

        apps = result.0.sorted { lhs, rhs in
            if lhs.dirs.isEmpty != rhs.dirs.isEmpty {
                return !lhs.dirs.isEmpty
            }
            return lhs.bundleID < rhs.bundleID
        }
        append(result.1)
        lastError = apps.allSatisfy { $0.dirs.isEmpty } ? "没有 App 带实验缓存（看下面的日志）" : nil

        if let first = apps.first(where: { !$0.dirs.isEmpty }) {
            await select(first)
        }
    }

    func select(_ app: AppItem) async {
        selectedAppID = app.id
        selectedDir = app.dirs.first
        keys = []
        editing = nil
        guard selectedDir != nil else {
            lastError = "这个 App 没有发现实验目录"
            return
        }
        await loadKeys()
    }

    func selectDirectory(_ dir: String) async {
        selectedDir = dir
        keys = []
        editing = nil
        await loadKeys()
    }

    func loadKeys() async {
        guard let dir = selectedDir else { return }
        busy = true
        defer { busy = false }

        let result: ([KeyItem], String) = await Task.detached { () -> ([KeyItem], String) in
            var diag: NSString?
            let entries = WCEnumerateKeys(dir, &diag)
            let items: [KeyItem] = entries.map { entry in
                KeyItem(key: entry.key, exptId: entry.exptId, sourceFile: entry.sourceFile)
            }
            return (items, (diag as String?) ?? "")
        }.value

        keys = result.0
        append(result.1)
        lastError = result.0.isEmpty ? "没解析到 key（这个目录的结构可能不是 PBCoder 字典容器）" : nil
    }

    // MARK: - 读写单个 key

    func begin(_ item: KeyItem) async {
        guard let dir = selectedDir else { return }
        editing = item
        editingValue = ""
        editingStatus = "读取中…"
        busy = true
        defer { busy = false }

        let state: (Bool, String?, String) = await Task.detached { () -> (Bool, String?, String) in
            let s = WCExptInsert.state(forKey: item.key, inDirectory: dir)
            return (s.exists, s.value, s.log)
        }.value

        editingValue = state.1 ?? ""
        editingStatus = state.0
            ? "缓存里已有这个 key，当前值 \(state.1 ?? "(空)")"
            : "缓存里没有这个 key（写入等于插入新条目）"
        append(state.2)
    }

    /// 写入任意字符串值。第一次写入前先存快照，供还原使用。
    func apply(_ value: String) async {
        guard let dir = selectedDir, let item = editing else { return }
        busy = true
        defer { busy = false }

        let key = item.key
        let recordKey = snapshotKey(key, dir)

        if UserDefaults.standard.data(forKey: recordKey) == nil {
            let state = await Task.detached { () -> (Bool, String?, Data?) in
                let s = WCExptInsert.state(forKey: key, inDirectory: dir)
                return (s.exists, s.exptId, s.itemBytes)
            }.value
            let snapshot = KeySnapshot(existed: state.0,
                                       exptId: state.1 ?? WCExptInsert.defaultExptId(),
                                       itemBase64: state.2?.base64EncodedString())
            if let data = try? JSONEncoder().encode(snapshot) {
                UserDefaults.standard.set(data, forKey: recordKey)
            }
            append("已记录修改前状态：\(state.0 ? "原本存在" : "原本不存在")")
        }

        let result: (Bool, String) = await Task.detached { () -> (Bool, String) in
            let r = WCExptInsert.writeKey(key, value: value, inDirectory: dir)
            return (r.ok, r.log)
        }.value

        append(result.1)
        lastError = result.0 ? nil : "写入失败"
        await begin(item)
    }

    /// 还原到第一次修改前的状态。
    func restoreOriginal() async {
        guard let dir = selectedDir, let item = editing else { return }
        busy = true
        defer { busy = false }

        let key = item.key
        let recordKey = snapshotKey(key, dir)

        guard let data = UserDefaults.standard.data(forKey: recordKey),
              let snapshot = try? JSONDecoder().decode(KeySnapshot.self, from: data) else {
            lastError = "没有原始快照，无法还原"
            return
        }

        let itemBytes = snapshot.itemBase64.flatMap { Data(base64Encoded: $0) }
        let result: (Bool, String) = await Task.detached { () -> (Bool, String) in
            let r = WCExptInsert.restoreKey(key,
                                            exptId: snapshot.exptId,
                                            itemBytes: itemBytes,
                                            inDirectory: dir)
            return (r.ok, r.log)
        }.value

        append(result.1)
        if result.0 {
            UserDefaults.standard.removeObject(forKey: recordKey)
            lastError = nil
        } else {
            lastError = "还原失败"
        }
        await begin(item)
    }

    private func snapshotKey(_ key: String, _ dir: String) -> String {
        "wcduoglass.multi.\(dir).\(key)"
    }
}
