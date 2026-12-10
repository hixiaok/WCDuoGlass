import SwiftUI

/// 「配置」标签页：在选中的 App 容器里搜 plist/json，看键和值。只读。
struct ConfigView: View {
    @ObservedObject var model: ConfigModel
    let container: String?
    let bundleID: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        Task { await model.applyXHSJSON() }
                    } label: {
                        Label("小红书：写实验配置（JSON）", systemImage: "sparkles.rectangle.stack")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.busy)

                    Button {
                        Task { await model.oneKeyXHS() }
                    } label: {
                        Label("小红书：一键开液态玻璃", systemImage: "sparkles")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.busy)

                    Button {
                        Task { await model.describeXHS() }
                    } label: {
                        Label("小红书：查看配置结构（只读）", systemImage: "list.bullet.rectangle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.busy)
                } header: {
                    Text("快捷操作")
                } footer: {
                    Text("不用选 App。点之前先把小红书从后台完全退出，写完再打开。会写入全部候选键，并扫描容器里 liquid_glass 的实际存储位置。")
                }

                if container == nil {
                    Section {
                        Text("先去「多 App」页选一个 App，这里会扫描它的容器。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section {
                        TextField("关键字，例如 adaptive_layout", text: $model.needle)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)

                        Button {
                            guard let container else { return }
                            Task { await model.scan(container: container, needle: model.needle) }
                        } label: {
                            Label("扫描配置文件", systemImage: "doc.text.magnifyingglass")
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
                        Text("在容器里搜 plist / json")
                    } footer: {
                        Text("只读：只解析和展示，不写任何文件。留空关键字会列出所有候选配置文件。")
                    }

                    if let error = model.lastError {
                        Section {
                            Text(error).font(.footnote).foregroundStyle(.red)
                        }
                    }

                    if !model.files.isEmpty {
                        Section {
                            ForEach(model.files) { file in
                                Button {
                                    guard let container else { return }
                                    Task {
                                        await model.open(relativePath: file.relativePath,
                                                         container: container,
                                                         needle: model.needle)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(file.relativePath)
                                            .font(.system(.caption, design: .monospaced))
                                        HStack(spacing: 6) {
                                            Text(file.kind).font(.caption2)
                                            Text("\(file.matchCount) 条").font(.caption2)
                                        }
                                        .foregroundStyle(.secondary)
                                        Text(file.preview)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .foregroundStyle(.primary)
                            }
                        } header: {
                            Text("命中的文件（\(model.files.count)）")
                        }
                    }

                    if !model.entries.isEmpty {
                        Section {
                            ForEach(model.entries.prefix(300)) { entry in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.keyPath)
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                    Text(entry.value)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        } header: {
                            Text("\(URL(fileURLWithPath: model.openedFile ?? "").lastPathComponent) 的键（\(model.entries.count)）")
                        }
                    }

                    if let container, let bundleID {
                        Section {
                            TextField("key，例如 qq_liquid_glass_enabled_key_switch", text: $model.writeKey)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                                .font(.system(.caption, design: .monospaced))
                            TextField("值：1 或 0", text: $model.writeValue)
                                .font(.system(.caption, design: .monospaced))

                            Button {
                                Task { await model.writePreference(container: container, bundleID: bundleID) }
                            } label: {
                                Label("写入 Preferences", systemImage: "square.and.arrow.down")
                            }
                            .disabled(model.busy)

                            HStack(spacing: 12) {
                                Button("QQ 键") {
                                    model.writeKey = "qq_liquid_glass_enabled_key_switch"
                                }
                                Button("微博 键 A") {
                                    model.writeKey = "p_current_liquidGlass_tab_enable"
                                }
                                Button("微博 键 B") {
                                    model.writeKey = "ios_liquid_glass_redesign_enabled"
                                }
                            }
                            .font(.caption)
                        } header: {
                            Text("写偏好（\(bundleID)）")
                        } footer: {
                            Text("写到 Library/Preferences/\(bundleID).plist。写之前先把目标 App 从后台完全退出。")
                        }
                    }

                    if !model.log.isEmpty {
                        Section("日志") {
                            ScrollView {
                                Text(model.log)
                                    .font(.system(.caption2, design: .monospaced))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                            .frame(minHeight: 100)
                        }
                    }
                }
            }
            .navigationTitle("配置")
        }
    }
}
