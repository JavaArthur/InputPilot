import AppKit
import SwiftUI
import ServiceManagement
import InputPilotCore

// Select the property wrapper on Command Line Tools builds without the SwiftUIMacros plug-in.
typealias LocalState<Value> = SwiftUI.State<Value>

private enum Section: String, CaseIterable {
    case all = "全部应用"
    case fixed = "固定输入法"
    case remember = "记住上次"
    case defaults = "使用默认"
    case general = "通用设置"

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .fixed: return "pin"
        case .remember: return "clock.arrow.circlepath"
        case .defaults: return "globe"
        case .general: return "gearshape"
        }
    }

    static func group(_ rule: AppRule, in config: Configuration) -> Section {
        if rule.policy == .fixed { return .fixed }
        return config.remembers(rule) ? .remember : .defaults
    }
}

struct SettingsView: View {
    // After an in-place upgrade AppKit can still return the previous application icon.
    @MainActor private static let sidebarIcon: NSImage = {
        let bundle = Bundle.main
        guard let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let url = bundle.url(forResource: (name as NSString).deletingPathExtension, withExtension: "icns"),
              let icon = NSImage(contentsOf: url) else { return NSApp.applicationIconImage }
        return icon
    }()

    @ObservedObject var model: AppModel
    @LocalState private var section = Section.all
    @LocalState private var search = ""
    @LocalState private var showingApps = false
    @LocalState private var removal: AppRule?

    private var readOnly: Bool { model.configurationError != nil }
    private var paused: Bool { model.configuration.paused }
    private var config: Configuration { model.configuration }

    var body: some View {
        let rules = model.rules
        let groups = Dictionary(grouping: rules) { Section.group($0, in: config) }
        HStack(spacing: 0) {
            sidebar(total: rules.count, groups: groups)
            Color.primary.opacity(0.09).frame(width: 1)
            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Text(section.rawValue).font(.system(size: 23, weight: .bold))
                    Spacer()
                    if section != .general && !readOnly && !rules.isEmpty {
                        Button { showingApps = true } label: {
                            Label("添加应用", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("n")
                    }
                }
                if let error = model.configurationError ?? model.message ?? model.switchError {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text(error).textSelection(.enabled).lineLimit(3).help(error)
                        Spacer()
                        if readOnly { Button("重新读取", action: model.reloadConfiguration) }
                    }.font(.callout)
                }
                if readOnly {
                    emptyState(icon: "doc.badge.ellipsis", title: "配置未载入",
                               detail: "请确认磁盘上的配置文件，再点“重新读取”。") {
                        Button("在访达中显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.configurationURL])
                        }
                    }
                } else if section == .general {
                    preferences
                } else {
                    applicationList(section == .all ? rules : groups[section, default: []])
                }
            }
            .padding(.horizontal, 26).padding(.top, 34).padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .frame(minWidth: 680, minHeight: 480)
        .background(Color(nsColor: .textBackgroundColor))
        .ignoresSafeArea(.container, edges: .top)
        .onAppear(perform: model.refreshLoginStatus)
        .sheet(isPresented: $showingApps) {
            AppChooser(model: model) {
                section = .all
                search = ""
            }
        }
        .alert("移除“\(removal?.name ?? "")”的规则？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { rule in
            Button("移除", role: .destructive) { model.removeApp(rule.id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("同时清除这款应用的输入法记忆。下次打开时，将按通用设置处理。")
        }
    }

    private func sidebar(total: Int, groups: [Section: [AppRule]]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(nsImage: Self.sidebarIcon)
                    .resizable().frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("InputPilot").font(.system(size: 17, weight: .semibold))
                    Text(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.leading, 4).padding(.bottom, 23)

            Text("应用规则").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 10).padding(.bottom, 3)
            ForEach(Section.allCases, id: \.self) { page in
                if page == .general { Divider().padding(.vertical, 9).padding(.horizontal, 8) }
                let selected = section == page
                Button {
                    section = page
                    search = ""
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: page.icon).frame(width: 17)
                            .foregroundStyle(selected ? Color.white : Color.accentColor)
                        Text(page.rawValue).fontWeight(selected ? .semibold : .regular)
                        Spacer(minLength: 2)
                        if page != .general && total > 0 {
                            Text("\(page == .all ? total : groups[page, default: []].count)")
                                .monospacedDigit().font(.callout)
                                .foregroundStyle(selected ? Color.white : Color.secondary)
                        }
                    }
                    .padding(.horizontal, 10).frame(height: 33)
                    .foregroundStyle(selected ? Color.white : Color.primary)
                    .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer(minLength: 14)
            Divider().padding(.horizontal, 8)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("自动切换").font(.body.weight(.medium))
                    Spacer()
                    Toggle("自动切换", isOn: Binding(get: { !paused }, set: { model.setPaused(!$0) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(readOnly)
                }
                Label(paused ? "已暂停切换和记忆" : model.currentSourceName,
                      systemImage: paused ? "pause.circle" : "keyboard")
                    .font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .help("当前输入法 · \(model.currentSourceName)")
            }.padding(.horizontal, 10).padding(.top, 12)
        }
        .padding(.horizontal, 12).padding(.top, 36).padding(.bottom, 20)
        .frame(width: 192)
        .background(Color.primary.opacity(0.045))
    }

    @ViewBuilder
    private func applicationList(_ rules: [AppRule]) -> some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = query.isEmpty ? rules : rules.filter {
            $0.name.localizedStandardContains(query) || $0.id.localizedStandardContains(query)
        }
        if !rules.isEmpty || !search.isEmpty {
            AppSearch(text: $search)
        }
        if !visible.isEmpty {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(visible) { rule in
                        ruleRow(rule)
                        if rule.id != visible.last?.id { Divider().padding(.leading, 52) }
                    }
                }
            }
            .id(section)
        } else if !query.isEmpty {
            emptyState(icon: "magnifyingglass", title: "没有匹配的应用", detail: "试试其他应用名或 Bundle ID。") {
                Button("清除搜索") { search = "" }
            }
        } else if section == .all {
            emptyState(icon: "keyboard", title: "为常用应用指定输入法",
                       detail: "比如，终端固定用 ABC，备忘录记住上次的选择。") {
                Button("添加应用…") { showingApps = true }
                    .keyboardShortcut("n").buttonStyle(.borderedProminent).controlSize(.large)
            }
        } else {
            emptyState(icon: section.icon, title: "暂无此类规则", detail: "在全部应用中选择一款应用，更改它的切换方式。") {
                Button("查看全部应用") { section = .all }
            }
        }
    }

    private func emptyState<Actions: View>(icon: String, title: String, detail: String,
                                           @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 38, weight: .light)).foregroundStyle(Color.accentColor)
                .padding(.bottom, 5).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
            actions().padding(.top, 6)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func ruleRow(_ rule: AppRule) -> some View {
        let memory = config.remembered[rule.id]
        let group = Section.group(rule, in: config)
        let target = config.target(for: rule, available: model.availableIDs)
        let missing = group == .remember && unavailable(memory) || unavailable(target)
        let source = target.map { model.sourceName($0) } ?? "保持当前"
        let subtitle = rule.policy == .automatic ? (group == .remember ? "自动记忆" : "跟随通用设置") : group.rawValue
        return HStack(spacing: 12) {
            AppIcon(bundleID: rule.id, path: rule.path).frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(rule.name).font(.body.weight(.semibold))
                if missing {
                    Label(group == .remember && unavailable(memory) ? "上次输入法不可用" : "输入法不可用",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else {
                    Text(group == .remember && memory == nil ? "\(subtitle) · 暂无记录" : subtitle)
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).help(rule.id)
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Picker("切换方式", selection: Binding(
                    get: { rule.selection }, set: { model.setSelection($0, for: rule.id) }
                )) {
                    RuleOptions(sources: model.sources)
                    if rule.policy == .fixed, let id = rule.inputSourceID, unavailable(id) {
                        Text("已停用 · \(id)").tag(id).disabled(true)
                    }
                }.pickerStyle(.inline).labelsHidden()
            } label: {
                Text(unavailable(target) ? "保持当前" : source).lineLimit(1).truncationMode(.middle)
            }
            .menuStyle(.borderlessButton).menuIndicator(.visible)
            .padding(.horizontal, 9).frame(width: 140, height: 29)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
            .help("更改 \(rule.name) 的切换方式").accessibilityLabel("\(rule.name)，\(subtitle)，\(source)")
            Menu {
                if let memory {
                    Button("清除记忆（\(model.sourceName(memory))）") { model.forget(rule.id) }
                    Divider()
                }
                Button("移除规则…", role: .destructive) { removal = rule }
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("\(rule.name) 的更多操作").help("更多操作")
        }.padding(.vertical, 12).padding(.horizontal, 2)
    }

    private func unavailable(_ id: String?) -> Bool {
        guard let id else { return false }
        return !model.availableIDs.contains(id)
    }

    private var preferences: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                preference("默认输入法", icon: "keyboard",
                           detail: unavailable(config.defaultSourceID) ? "所选输入法不可用，将保持当前输入法。" : "没有指定规则或输入法记忆时使用。") {
                    Picker("默认输入法", selection: Binding(get: { config.defaultSourceID ?? "" }, set: model.setDefault)) {
                        Text("保持当前输入法").tag("")
                        ForEach(model.sources) { Text($0.name).tag($0.id) }
                        if let id = config.defaultSourceID, unavailable(id) { Text("输入法不可用").tag(id) }
                    }.labelsHidden().frame(width: 164)
                }
                Divider()
                preference("自动记忆", icon: "clock.arrow.circlepath", detail: "未设规则时，恢复上次手动选择的输入法。关闭后使用默认输入法，保留已有记忆。") {
                    Toggle("自动记忆", isOn: Binding(get: { config.rememberUnconfigured }, set: model.setRememberUnconfigured))
                        .labelsHidden()
                }
                Divider()
                preference("登录时启动", icon: "power", detail: "登录 Mac 后自动在菜单栏运行。") {
                    Toggle("登录时启动", isOn: Binding(get: { model.loginEnabled }, set: model.setLoginEnabled))
                        .labelsHidden()
                }
                if model.loginStatus == .requiresApproval {
                    HStack {
                        Text("请在系统设置中允许 InputPilot 登录时启动。")
                        Spacer()
                        Button("打开登录项") { SMAppService.openSystemSettingsLoginItems() }
                    }.font(.callout)
                }
            }.toggleStyle(.switch).padding(.vertical, 10)
        }
    }

    private func preference<Control: View>(_ title: String, icon: String, detail: String,
                                            @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).foregroundStyle(Color.accentColor).font(.title3).frame(width: 22)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            control()
        }
    }
}
