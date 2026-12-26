import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement
import InputPilotCore

// Select the property wrapper on Command Line Tools builds without the SwiftUIMacros plug-in.
private typealias LocalState<Value> = SwiftUI.State<Value>

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @LocalState private var search = ""
    @LocalState private var showingApps = false
    @LocalState private var removal: AppRule?

    private var readOnly: Bool { model.configurationError != nil }
    private var paused: Bool { model.configuration.paused }

    var body: some View {
        let rules = model.rules
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = query.isEmpty ? rules : rules.filter {
            $0.name.localizedStandardContains(query) || $0.id.localizedStandardContains(query)
        }

        VStack(spacing: 14) {
            header
            if let error = model.configurationError ?? model.message {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).textSelection(.enabled).lineLimit(3).help(error)
                    Spacer()
                    if readOnly { Button("重新读取", action: model.reloadConfiguration) }
                }.font(.callout)
            }
            preferences.disabled(readOnly)
            HStack(spacing: 10) {
                Text("应用规则").font(.headline)
                Text(query.isEmpty ? "\(rules.count)" : "\(visible.count) / \(rules.count)")
                    .foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                AppSearch(text: $search).frame(width: 210)
                Button { showingApps = true } label: {
                    Label("添加应用", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(readOnly)
            }.padding(.top, 4)

            if visible.isEmpty {
                emptyState(searching: !query.isEmpty)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .settingsPanel()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { rule in
                            ruleRow(rule)
                            if rule.id != visible.last?.id { Divider().padding(.leading, 58) }
                        }
                    }
                }
                .settingsPanel()
                .disabled(readOnly)
            }
        }
        .padding(20)
        .frame(minWidth: 650, minHeight: 520)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: model.refreshLoginStatus)
        .sheet(isPresented: $showingApps) { AppChooser(model: model) }
        .onChange(of: rules.count) { _ in if showingApps { search = "" } }
        .alert("移除“\(removal?.name ?? "")”的规则？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { rule in
            Button("移除", role: .destructive) { model.removeApp(rule.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("这会一并清除输入法记忆。下次打开时，这个应用将使用未预设应用的设置。")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 48, height: 48).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("InputPilot").font(.title2.weight(.semibold))
                HStack(spacing: 6) {
                    Circle().fill(paused ? Color.orange : Color.green).frame(width: 7, height: 7)
                    Text(paused ? "已暂停" : "自动切换中")
                    Text("·  当前输入法  \(model.currentSourceName)").lineLimit(1)
                }.font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.setPaused(!paused) } label: {
                Label(paused ? "恢复切换" : "暂停切换", systemImage: paused ? "play.fill" : "pause.fill")
            }.controlSize(.large).disabled(readOnly)
        }
    }

    private var preferences: some View {
        VStack(spacing: 10) {
            HStack {
                Label("默认输入法", systemImage: "keyboard")
                Spacer()
                if unavailable(model.configuration.defaultSourceID) {
                    Text("不可用时保持当前输入法").font(.caption).foregroundStyle(.secondary)
                }
                Picker("默认输入法", selection: Binding(get: { model.configuration.defaultSourceID ?? "" },
                                                   set: model.setDefault)) {
                    Text("保持当前输入法").tag("")
                    sourceOptions(selectedID: model.configuration.defaultSourceID)
                }.labelsHidden().frame(width: 220)
            }
            Divider()
            HStack(spacing: 18) {
                Toggle("自动记忆未预设应用的输入法", isOn: Binding(
                    get: { model.configuration.rememberUnconfigured }, set: model.setRememberUnconfigured
                )).help("关闭后，未预设的应用使用全局默认。已有记忆会保留。")
                Spacer()
                Toggle("登录时启动", isOn: Binding(get: { model.loginEnabled }, set: model.setLoginEnabled))
            }.toggleStyle(.switch).controlSize(.small)
            if model.loginStatus == .requiresApproval {
                HStack {
                    Text("请在系统设置中允许 InputPilot 登录时启动。")
                    Spacer()
                    Button("打开登录项") { SMAppService.openSystemSettingsLoginItems() }
                }.font(.callout)
            }
        }.padding(.horizontal, 16).padding(.vertical, 12).settingsPanel()
    }

    private func emptyState(searching: Bool) -> some View {
        VStack(spacing: 10) {
            Image(systemName: readOnly ? "doc.badge.ellipsis" : searching ? "magnifyingglass" : "app.dashed")
                .font(.system(size: 32)).foregroundStyle(.secondary).accessibilityHidden(true)
            if readOnly {
                Text("配置未载入").font(.headline)
                Button("在访达中显示配置文件") {
                    NSWorkspace.shared.activateFileViewerSelecting([model.configurationURL])
                }
            } else if searching {
                Text("没有匹配的应用").font(.headline)
                Button("清除搜索") { search = "" }
            } else {
                Text("尚未添加应用").font(.headline)
                Text("为不同应用指定输入法，或记住上次的选择。").foregroundStyle(.secondary)
            }
        }
    }

    private func unavailable(_ id: String?) -> Bool {
        guard let id else { return false }
        return !model.sources.contains { $0.id == id }
    }

    @ViewBuilder
    private func sourceOptions(selectedID: String?) -> some View {
        ForEach(model.sources) { Text($0.name).tag($0.id) }
        if let id = selectedID, unavailable(id) { Text("输入法不可用").tag(id) }
    }

    private func ruleRow(_ rule: AppRule) -> some View {
        let memory = model.configuration.remembered[rule.id]
        return HStack(spacing: 12) {
            AppIcon(bundleID: rule.id, path: rule.path).frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(rule.name).font(.body.weight(.medium))
                ruleDetail(rule, memory: memory).font(.caption).foregroundStyle(.secondary)
            }
            .lineLimit(1).help(rule.id)
            .frame(maxWidth: .infinity, alignment: .leading)
            Picker("\(rule.name) 的输入法", selection: Binding(
                get: { rule.selection }, set: { model.setSelection($0, for: rule.id) }
            )) {
                ForEach(AppRule.policyOptions, id: \.key) { option in
                    Text(option.name).tag(option.key)
                }
                Divider()
                sourceOptions(selectedID: rule.inputSourceID)
            }.labelsHidden().frame(width: 220)
            Menu {
                if let memory {
                    Button("清除记忆（\(model.sourceName(memory))）") { model.forget(rule.id) }
                    Divider()
                }
                Button("移除规则…", role: .destructive) { removal = rule }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(rule.name) 的更多操作").help("更多操作")
        }.padding(.vertical, 11).padding(.horizontal, 16)
    }

    @ViewBuilder
    private func ruleDetail(_ rule: AppRule, memory: String?) -> some View {
        let defaultID = model.configuration.defaultSourceID
        let defaultName = defaultID == nil || unavailable(defaultID) ? "保持当前输入法" : model.sourceName(defaultID)
        if rule.policy == .fixed {
            if unavailable(rule.inputSourceID) {
                Label("输入法不可用，暂时保持当前输入法", systemImage: "exclamationmark.triangle")
                    .help(rule.inputSourceID ?? "")
            } else {
                Text(rule.id).truncationMode(.middle)
            }
        } else if !model.configuration.remembers(rule) {
            Text("全局默认 · \(defaultName)")
        } else if unavailable(memory) {
            Label("上次的输入法不可用，暂用全局默认", systemImage: "exclamationmark.triangle")
                .help(memory ?? "")
        } else {
            Text(memory == nil ? "尚无记忆 · \(defaultName)" : "上次使用 · \(model.sourceName(memory))")
        }
    }
}

private extension View {
    func settingsPanel() -> some View {
        let border = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return background(Color(nsColor: .controlBackgroundColor))
            .clipShape(border)
            .overlay(border.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5))
    }
}

private struct AppSearch: View {
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                .keyboardShortcut("f").accessibilityLabel("搜索应用")
            TextField("应用名或 Bundle ID", text: $text)
                .textFieldStyle(.plain).focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("清除搜索")
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 8).frame(height: 26)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
            focused ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: focused ? 1.5 : 0.5))
    }
}

private struct AppIcon: View {
    let bundleID: String
    let path: String?
    @LocalState private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable() }
            else { Image(systemName: "app").resizable().foregroundStyle(.secondary) }
        }
        .accessibilityHidden(true)
        .task {
            guard image == nil else { return }
            if let path = path ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)?.path {
                image = NSWorkspace.shared.icon(forFile: path)
            }
        }
    }
}

private struct AppChooser: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @LocalState private var search = ""
    @LocalState private var apps: [NSRunningApplication] = []

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = query.isEmpty ? apps : apps.filter {
            $0.localizedName?.localizedStandardContains(query) == true || $0.bundleIdentifier?.localizedStandardContains(query) == true
        }
        let added = Set(model.rules.map(\.id))

        VStack(alignment: .leading, spacing: 14) {
            Text("添加正在运行的应用").font(.title3.weight(.semibold))
            AppSearch(text: $search)
            List(visible, id: \.processIdentifier) { app in
                if let id = app.bundleIdentifier, let url = app.bundleURL {
                    HStack(spacing: 10) {
                        AppIcon(bundleID: id, path: url.path).frame(width: 26, height: 26)
                        Text(app.localizedName ?? id).lineLimit(1).help(id)
                        Spacer()
                        if added.contains(id) {
                            Label("已添加", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("添加") { model.addApps(urls: [url]) }
                                .accessibilityLabel("添加 \(app.localizedName ?? id)")
                        }
                    }.padding(.vertical, 4)
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden).settingsPanel()
            .overlay { if visible.isEmpty { Text("没有匹配的运行中应用").foregroundStyle(.secondary) } }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).lineLimit(3).help(message)
            }
            HStack {
                Button("从应用程序中选择…", action: browse)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 460, height: 460)
        .onAppear(perform: refreshApps)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshApps() }
    }

    private func refreshApps() {
        var seen = Set<String>()
        apps = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier, app.bundleURL != nil else { return false }
            return seen.insert(id).inserted
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "添加"
        if panel.runModal() == .OK { model.addApps(urls: panel.urls) }
    }
}
