import SwiftUI

/// 「多 App」标签页：扫全部 App → 选实验目录 → 列出全部 key → 任意读写。
struct MultiAppView: View {
    @ObservedObject var model: MultiAppModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("自定义 bundle id（可选，例如 com.tencent.mqq）", text: $model.customBundleID)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .font(.system(.caption, design: .monospaced))

                    Button {
                        Task { await model.discover() }
                    } label: {
                        Label("扫描 App", systemImage: "magnifyingglass.circle")
                    }
                    .disabled(model.busy)

                    if model.busy {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("处理中…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("发现")
                } footer: {
                    Text("按 bundle id 逐个定位容器，找带实验缓存（mmexpt 或 exptappkey.cache）的目录，全程只读。"
                         + "iOS 27 不允许列出全部已安装 App，所以只扫常用包名——想扫别的 App 就把包名填进上面的输入框。")
                }

                if let error = model.lastError {
                    Section {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if !model.apps.isEmpty {
                    Section {
                        ForEach(model.apps) { app in
                            Button {
                                Task { await model.select(app) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(app.bundleID)
                                            .font(.body)
                                        Text(app.status)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if app.id == model.selectedAppID {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    } header: {
                        Text("App（\(model.apps.count)）")
                    }
                }

                if let app = model.selectedApp, app.dirs.count > 1 {
                    Section("实验目录（\(app.dirs.count)）") {
                        ForEach(app.dirs, id: \.self) { dir in
                            Button {
                                Task { await model.selectDirectory(dir) }
                            } label: {
                                HStack {
                                    Text(dir.split(separator: "/").suffix(3).joined(separator: "/"))
                                        .font(.system(.footnote, design: .monospaced))
                                    Spacer()
                                    if dir == model.selectedDir {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    }
                }

                if !model.keys.isEmpty {
                    Section {
                        ForEach(model.visibleKeys.prefix(500)) { item in
                            Button {
                                Task { await model.begin(item) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.key)
                                        .font(.system(.footnote, design: .monospaced))
                                    Text("exptId \(item.exptId)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                    } header: {
                        Text("实验 key（\(model.visibleKeys.count)\(model.visibleKeys.count > 500 ? "，只显示前 500" : "")）")
                    }
                }

                Section("日志") {
                    ScrollView {
                        Text(model.log.isEmpty ? "还没有输出。" : model.log)
                            .font(.system(.caption2, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(minHeight: 120)
                }
            }
            .searchable(text: $model.filter, prompt: "过滤 key")
            .navigationTitle("多 App")
            .sheet(item: $model.editing) { item in
                KeyEditorSheet(model: model, item: item)
            }
        }
    }
}

private struct KeyEditorSheet: View {
    @ObservedObject var model: MultiAppModel
    let item: KeyItem

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("key") {
                    Text(item.key)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                    LabeledContent("exptId", value: item.exptId)
                    Text(model.editingStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section {
                    TextField("值，例如 1", text: $model.editingValue)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("写 1") { Task { await model.apply("1") } }
                            .buttonStyle(.bordered)
                        Button("写 0") { Task { await model.apply("0") } }
                            .buttonStyle(.bordered)
                        Button("写入上面的值") { Task { await model.apply(model.editingValue) } }
                            .buttonStyle(.bordered)
                    }
                    .disabled(model.busy)
                } header: {
                    Text("值")
                } footer: {
                    Text("写 1 = 打开这个实验开关，写 0 = 关闭。写入前会自动备份原文件。")
                }

                Section {
                    Button("还原到修改前", role: .destructive) {
                        Task { await model.restoreOriginal() }
                    }
                    .disabled(model.busy)
                } footer: {
                    Text("还原依赖第一次写入前记录的快照（存在本 App 的 UserDefaults 里）。")
                }

                Section("日志") {
                    ScrollView {
                        Text(model.log.isEmpty ? "还没有输出。" : model.log)
                            .font(.system(.caption, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(minHeight: 120)
                }
            }
            .navigationTitle("编辑实验项")
            .onDisappear {
                // sheet 绑定的是 model.editing，不清空会导致下次重建时立刻又弹出来。
                model.editing = nil
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
