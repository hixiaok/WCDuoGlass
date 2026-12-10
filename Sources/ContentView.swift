import SwiftUI

struct ContentView: View {
    @ObservedObject var model: AppModel
    @StateObject private var multiApp = MultiAppModel()
    @StateObject private var config = ConfigModel()

    var body: some View {
        TabView {
            DiagnosticView(model: model)
                .tabItem { Label("璇婃柇", systemImage: "stethoscope") }

            ToggleView(model: model)
                .tabItem { Label("寮€鍏?, systemImage: "switch.2") }

            BackupView(model: model)
                .tabItem { Label("澶囦唤", systemImage: "externaldrive") }

            MultiAppView(model: multiApp)
                .tabItem { Label("澶?App", systemImage: "square.grid.2x2") }

            ConfigView(model: config, container: multiApp.selectedApp?.containerPath, bundleID: multiApp.selectedApp?.bundleID)
                .tabItem { Label("閰嶇疆", systemImage: "doc.text.magnifyingglass") }
        }
    }
}

// MARK: - 鍏辩敤缁勪欢

private struct SectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.headline)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct LogPanel: View {
    let text: String
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("鏃ュ織", systemImage: "text.alignleft")
                    .font(.headline)
                Spacer()
                if !text.isEmpty {
                    ShareLink(item: text) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .accessibilityLabel("瀵煎嚭鏃ュ織")
                    Button("娓呯┖", action: onClear)
                        .font(.footnote)
                        .accessibilityLabel("娓呯┖鏃ュ織")
                }
            }
            ScrollView {
                Text(text.isEmpty ? "杩樻病鏈夎緭鍑恒€? : text)
                    .font(.system(.footnote, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
            }
            .frame(minHeight: 160)
            .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct WarningBanner: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .combine)
    }
}

private struct BusyRow: View {
    let busy: Bool

    var body: some View {
        if busy {
            HStack(spacing: 8) {
                ProgressView()
                Text("澶勭悊涓€?)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("澶勭悊涓?)
        }
    }
}

// MARK: - 璇婃柇

private struct DiagnosticView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    SectionCard(title: "璁惧", systemImage: "iphone") {
                        Text(model.systemDescription)
                            .font(.body)
                        if let error = model.lastError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }

                    SectionCard(title: "娌欑洅鑳藉姏", systemImage: "lock.open") {
                        Text("鏈伐鍏蜂緷璧?worse_query 娌欑洅鎵╁睍锛屽彧鍦?iOS 27.3 beta 1 鍙婁互涓嬪彲鐢ㄣ€?)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await model.probeSandbox() }
                        } label: {
                            Label("妫€娴嬫矙鐩掕兘鍔?, systemImage: "bolt.horizontal.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy)
                        .accessibilityLabel("妫€娴嬫矙鐩掕兘鍔?)

                        if model.sandboxReady {
                            Label("娌欑洅鎵╁睍鍙敤", systemImage: "checkmark.seal.fill")
                                .font(.footnote)
                                .foregroundStyle(.green)
                        }
                    }

                    SectionCard(title: "寰俊瀹為獙鐩綍", systemImage: "folder") {
                        Text("鐩爣璺緞锛?寰俊 Data 瀹瑰櫒>/Library/WechatPrivate/<MD5(鐢ㄦ埛鍚?>/mmexpt/")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await model.locateDirectories() }
                        } label: {
                            Label("瀹氫綅瀹為獙鐩綍", systemImage: "magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.busy)
                        .accessibilityLabel("瀹氫綅寰俊瀹為獙鐩綍")

                        if model.exptDirectories.isEmpty {
                            Text("灏氭湭瀹氫綅銆傚井淇￠渶瑕佽嚦灏戠櫥褰曡繃涓€娆°€?)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("璐﹀彿鐩綍", selection: $model.selectedDirectory) {
                                ForEach(model.exptDirectories, id: \.self) { dir in
                                    Text(dir.split(separator: "/").suffix(2).joined(separator: "/"))
                                        .tag(Optional(dir))
                                }
                            }
                            .pickerStyle(.menu)
                            .accessibilityLabel("閫夋嫨瑕佹搷浣滅殑璐﹀彿鐩綍")
                        }
                    }

                    BusyRow(busy: model.busy)

                    SectionCard(title: "杈撳嚭", systemImage: "doc.text") {
                        LogPanel(text: model.log) { model.clearLog() }
                    }
                }
                .padding(16)
            }
            .navigationTitle("璇婃柇")
        }
    }
}

// MARK: - 寮€鍏?
private struct ToggleView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    WarningBanner(message: "鏀瑰啓鍓嶅繀椤绘妸寰俊瀹屽叏閫€鍑猴紙涓婃粦娓呮帀鍚庡彴锛夈€?
                                          + "寰俊杩愯鏃朵細鎶婂唴瀛橀噷鐨勫疄楠岃〃鍐欏洖纾佺洏锛岃鐩栦綘鐨勪慨鏀广€?)

                    SectionCard(title: "瀹為獙寮€鍏?, systemImage: "switch.2") {
                        Text(model.target.title)
                            .font(.subheadline)
                        Text(model.target.key)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                        Text(model.target.note)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        Divider()

                        Toggle(isOn: Binding(
                            get: { model.switchOn },
                            set: { newValue in
                                model.switchOn = newValue
                                Task { await model.setSwitch(newValue) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(model.switchOn ? "宸插紑鍚? : "宸插叧闂?)
                                    .font(.body)
                                Text(model.switchStatus)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(model.busy || model.selectedDirectory == nil)
                        .accessibilityLabel(model.target.title)

                        Text("寮€锛氭妸杩欎釜瀹為獙鍐欏叆缂撳瓨骞惰涓?1锛堝凡瀛樺湪鍒欒鐩栵級銆?
                             + "鍏筹細杩樺師鍒扮涓€娆′慨鏀瑰墠鐨勭姸鎬佲€斺€斿師鏈笉瀛樺湪鐨勬潯鐩細琚垹闄わ紝"
                             + "鍘熸湰瀛樺湪鐨勪細鎭㈠鍘熷€笺€?)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        Button {
                            Task { await model.refreshSwitchState() }
                        } label: {
                            Label("璇诲彇褰撳墠鐘舵€?, systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.busy || model.selectedDirectory == nil)
                        .accessibilityLabel("璇诲彇褰撳墠鐘舵€?)
                    }

                    SectionCard(title: "缁撴瀯鏌ョ湅锛堝彧璇伙級", systemImage: "list.bullet") {
                        Text("鍙敤浜庣‘璁ょ紦瀛樼粨鏋勶紝涓嶄細鍐欏叆浠讳綍鏁版嵁銆?)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        Button {
                            Task { await model.scan() }
                        } label: {
                            Label("鎵弿", systemImage: "magnifyingglass.circle")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.busy || model.selectedDirectory == nil)
                        .accessibilityLabel("鎵弿瀹為獙缂撳瓨")

                        Button {
                            Task { await model.diagnose(maxDumpBytes: 2048) }
                        } label: {
                            Label("瀛楄妭绾ц瘖鏂紙hexdump锛?, systemImage: "doc.text.magnifyingglass")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.busy || model.selectedDirectory == nil)
                        .accessibilityLabel("瀵逛袱涓紦瀛樺仛 hexdump 涓庣粨鏋勬帰娴?)

                        Text("鍐欏叆琚嫆鏃剁敤瀹冨彇璇侊細杈撳嚭瀹屾暣 hexdump銆佸紑澶?varint 瑙ｈ銆?
                             + "閫愬亸绉昏瘯瑙ｆ瀽缁撴灉銆備笉浼氫慨鏀逛换浣曟枃浠躲€?)
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                        if model.hits.isEmpty {
                            Text("杩樻病鏈夋壂鎻忕粨鏋溿€?)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(model.hits) { hit in
                                HitCard(model: model, hit: hit)
                            }
                        }
                    }

                    BusyRow(busy: model.busy)

                    SectionCard(title: "杈撳嚭", systemImage: "doc.text") {
                        LogPanel(text: model.log) { model.clearLog() }
                    }
                }
                .padding(16)
            }
            .navigationTitle("寮€鍏?)
            .task { await model.refreshSwitchState() }
            .onChange(of: model.target) { _, _ in
                Task { await model.refreshSwitchState() }
            }
            .onChange(of: model.selectedDirectory) { _, _ in
                Task { await model.refreshSwitchState() }
            }
        }
    }
}

private struct HitCard: View {
    @ObservedObject var model: AppModel
    let hit: HitInfo
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(hit.fileName, systemImage: "doc.badge.gearshape")
                .font(.subheadline)
            LabeledContent("鍋忕Щ") { Text("\(hit.keyOffset)") }
                .font(.footnote)
            LabeledContent("褰撳墠鍊?) {
                Text(hit.currentValue ?? "(鏈瘑鍒?")
                    .font(.system(.footnote, design: .monospaced))
            }
            .font(.footnote)
            LabeledContent("鍊欓€夊€煎瓧娈?) { Text("\(hit.candidateCount)") }
                .font(.footnote)

            Button {
                expanded.toggle()
            } label: {
                Label(expanded ? "鏀惰捣缁撴瀯" : "鏌ョ湅缁撴瀯", systemImage: expanded ? "chevron.up" : "chevron.down")
                    .font(.footnote)
            }
            .accessibilityLabel(expanded ? "鏀惰捣缁撴瀯璇︽儏" : "鏌ョ湅缁撴瀯璇︽儏")

            if expanded {
                ScrollView(.horizontal) {
                    Text(hit.context ?? "(鏃犱笂涓嬫枃)")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                }
                .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 8))

                Button {
                    Task { await model.dump(fileName: hit.fileName) }
                } label: {
                    Label("瀵煎嚭鏁翠釜鏂囦欢缁撴瀯鍒版棩蹇?, systemImage: "arrow.down.doc")
                        .font(.footnote)
                }
                .accessibilityLabel("瀵煎嚭鏁翠釜鏂囦欢鐨勭粨鏋?)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.tertiarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}

// MARK: - 澶囦唤

private struct BackupView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    SectionCard(title: "澶囦唤浣嶇疆", systemImage: "folder.badge.gearshape") {
                        Text(WCExptStore.backupRoot())
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Text("姣忔鏀瑰啓鍓嶈嚜鍔ㄥ浠藉師鏂囦欢锛屾渶澶氫繚鐣?10 浠姐€?
                             + "鍙互鐢ㄣ€屾枃浠躲€岮pp 鎴?Finder/iTunes 鎶?Documents/Backups 瀵煎嚭鍒扮數鑴戙€?)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }

                    SectionCard(title: "宸叉湁澶囦唤", systemImage: "clock.arrow.circlepath") {
                        if model.backups.isEmpty {
                            Text("杩樻病鏈夊浠姐€?)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(model.backups, id: \.self) { name in
                                HStack {
                                    Text(name)
                                        .font(.system(.footnote, design: .monospaced))
                                    Spacer()
                                    Button("杩樺師") {
                                        Task { await model.restore(backup: name) }
                                    }
                                    .font(.footnote)
                                    .disabled(model.busy || model.selectedDirectory == nil)
                                    .accessibilityLabel("浠庡浠?\(name) 杩樺師")
                                }
                                if name != model.backups.last {
                                    Divider()
                                }
                            }
                        }
                        Button {
                            model.refreshBackups()
                        } label: {
                            Label("鍒锋柊", systemImage: "arrow.clockwise")
                                .font(.footnote)
                        }
                        .accessibilityLabel("鍒锋柊澶囦唤鍒楄〃")
                    }

                    BusyRow(busy: model.busy)

                    SectionCard(title: "杈撳嚭", systemImage: "doc.text") {
                        LogPanel(text: model.log) { model.clearLog() }
                    }
                }
                .padding(16)
            }
            .navigationTitle("澶囦唤")
        }
    }
}

