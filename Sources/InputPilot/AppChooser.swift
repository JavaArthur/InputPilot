import AppKit
import SwiftUI
import UniformTypeIdentifiers
import InputPilotCore

struct AppSearch: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        let highlighted = focused && activeState != .inactive
        HStack(spacing: 6) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                .keyboardShortcut("f").accessibilityLabel("搜索应用")
            TextField("搜索应用名称或 Bundle ID", text: $text)
                .textFieldStyle(.plain).focused($focused)
            if text.isEmpty && !highlighted {
                Text("⌘F").font(.caption).foregroundStyle(.secondary)
            } else if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .accessibilityLabel("清除搜索")
            }
        }
        .buttonStyle(.plain).padding(.horizontal, 8).frame(height: 32)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(
            highlighted ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: highlighted ? 1.5 : 0.5))
    }
}

struct AppIcon: View {
    let bundleID: String
    let path: String?
    @LocalState private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable() }
            else { Image(systemName: "app").resizable().foregroundStyle(.secondary) }
        }
        .accessibilityHidden(true)
        .task(id: path) {
            let workspace = NSWorkspace.shared
            if let path, FileManager.default.fileExists(atPath: path) {
                image = workspace.icon(forFile: path)
            } else {
                // The app may have moved since its rule was saved.
                image = workspace.urlForApplication(withBundleIdentifier: bundleID)
                    .map { workspace.icon(forFile: $0.path) }
            }
        }
    }
}

struct RuleOptions: View {
    let sources: [InputSource]

    var body: some View {
        ForEach(AppRule.policyOptions, id: \.key) { option in
            Text(option.name).tag(option.key)
        }
        Divider()
        ForEach(sources) { Text($0.name).tag($0.id) }
    }
}

struct AppChooser: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @LocalState private var search = ""
    @LocalState private var apps: [NSRunningApplication] = []
    @LocalState private var selected = Set<String>()
    @LocalState private var selection: String

    private let onAdded: () -> Void

    init(model: AppModel, onAdded: @escaping () -> Void) {
        self.onAdded = onAdded
        self.model = model
        _selection = LocalState(initialValue: model.configuration.rememberUnconfigured ? "@remember" : "@default")
    }

    var body: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = query.isEmpty ? apps : apps.filter {
            $0.localizedName?.localizedStandardContains(query) == true || $0.bundleIdentifier?.localizedStandardContains(query) == true
        }
        let added = Set(model.rules.map(\.id))
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("添加应用").font(.title2.weight(.semibold))
                Spacer()
                Button("浏览其他应用…", action: browse)
            }
            AppSearch(text: $search)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visible, id: \.processIdentifier) { app in
                        if let id = app.bundleIdentifier, let url = app.bundleURL {
                            let existing = added.contains(id)
                            Toggle(isOn: Binding(get: { selected.contains(id) || existing }, set: { checked in
                                if checked { selected.insert(id) } else { selected.remove(id) }
                            })) {
                                HStack(spacing: 10) {
                                    AppIcon(bundleID: id, path: url.path).frame(width: 28, height: 28)
                                    Text(app.localizedName ?? id).lineLimit(1).help(id)
                                    Spacer()
                                    if existing { Text("已添加").font(.caption).foregroundStyle(.secondary) }
                                }.contentShape(Rectangle())
                            }
                            .toggleStyle(.checkbox).disabled(existing)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                        }
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay { if visible.isEmpty { Text("没有匹配的运行中应用").foregroundStyle(.secondary) } }
            HStack {
                Text("切换方式")
                Spacer()
                Picker("切换方式", selection: $selection) {
                    RuleOptions(sources: model.sources)
                }.labelsHidden().frame(width: 190)
            }
            if let message = model.message {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).lineLimit(3).help(message)
            }
            Divider()
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selected.isEmpty ? "添加" : "添加 \(selected.count) 个应用") {
                    add()
                }.keyboardShortcut(.defaultAction).disabled(selected.isEmpty)
            }
        }
        .padding(22).frame(width: 470, height: 510)
        .onAppear(perform: refreshApps)
        .onChange(of: added) { selected.subtract($0) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshApps() }
    }

    private func refreshApps() {
        var seen = Set<String>()
        apps = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                  id != Bundle.main.bundleIdentifier, app.bundleURL != nil else { return false }
            return seen.insert(id).inserted
        }.sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
        selected.formIntersection(seen)
    }

    private func add(including browsed: [URL] = []) {
        let checked = apps.compactMap { app -> URL? in
            guard let id = app.bundleIdentifier, selected.contains(id) else { return nil }
            return app.bundleURL
        }
        model.addApps(urls: checked + browsed, selection: selection)
        if model.configurationError != nil {
            dismiss()
        } else if model.message == nil {
            onAdded()
            dismiss()
        }
    }

    private func browse() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = selected.isEmpty ? "添加" : "一起添加"
        if !selected.isEmpty { panel.message = "已勾选的 \(selected.count) 个应用也会一起添加。" }
        if panel.runModal() == .OK { add(including: panel.urls) }
    }
}
