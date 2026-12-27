import AppKit
import Carbon
import Combine
import ServiceManagement
import InputPilotCore

// The settings picker and status menu must use the same values and labels.
extension AppRule {
    static let policyOptions: [(key: String, name: String, policy: AppPolicy)] = [
        ("@automatic", "跟随未预设应用设置", .automatic),
        ("@remember", "记住上次输入法", .remember),
        ("@default", "使用全局默认", .globalDefault)
    ]

    var selection: String {
        Self.policyOptions.first { $0.policy == policy }?.key ?? inputSourceID ?? ""
    }
}

@MainActor
final class AppModel: NSObject, ObservableObject {
    @Published private(set) var configuration = Configuration()
    @Published private(set) var sources: [InputSource] = []
    @Published private(set) var currentSourceID: String?
    @Published private(set) var message: String?
    @Published private(set) var loginStatus: SMAppService.Status = .notRegistered
    @Published private(set) var configurationError: String?
    @Published private(set) var switchError: String?

    let configurationURL: URL
    private let frontmost: () -> NSRunningApplication?
    private var catalog = InputSources()
    private var sortedRules: [AppRule]?
    private var state = SwitchState()
    private var switchTask: Task<Void, Never>?
    private let ownID = Bundle.main.bundleIdentifier ?? "cn.aichanning.InputPilot"
    var onStatusChange: (() -> Void)?

    init(configurationURL: URL? = nil,
         frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication }) {
        self.frontmost = frontmost
        self.configurationURL = configurationURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("InputPilot/config.json")
        super.init()
        loadConfiguration()
        sources = catalog.available
        currentSourceID = InputSources.currentID()
    }

    private var currentSource: InputSource? { sources.first { $0.id == currentSourceID } }
    var currentSourceName: String { currentSource?.name ?? "未知输入法" }
    var menuTitle: String { configuration.paused ? "Ⅱ" : (currentSource?.shortName ?? "键") }
    var rules: [AppRule] {
        if let sortedRules { return sortedRules }
        let sorted = configuration.rules.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        sortedRules = sorted
        return sorted
    }
    var loginEnabled: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    func start() {
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(self, selector: #selector(activateFrontmost(_:)), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(refreshAndActivate(_:)), name: name, object: nil)
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(self, selector: #selector(suspendSwitching(_:)), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(settingsActivated(_:)),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        let distributed = DistributedNotificationCenter.default()
        distributed.addObserver(self, selector: #selector(sourceChanged(_:)),
                                name: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                                object: nil, suspensionBehavior: .deliverImmediately)
        distributed.addObserver(self, selector: #selector(refreshAndActivate(_:)),
                                name: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String),
                                object: nil, suspensionBehavior: .deliverImmediately)
        activateFrontmost()
    }

    func stop() {
        suspendSwitching()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func suspendSwitching(_ notification: Notification? = nil) {
        switchTask?.cancel()
        switchTask = nil
        _ = state.activate(pid: nil, bundleID: nil, configuration: configuration, now: now)
    }

    @objc private func settingsActivated(_ notification: Notification) {
        refreshSources()
        updateCurrentSource(InputSources.currentID())
        refreshLoginStatus()
    }

    func refreshLoginStatus() {
        let status = SMAppService.mainApp.status
        if loginStatus != status { loginStatus = status }
    }

    @objc private func refreshAndActivate(_ notification: Notification) {
        refreshSources()
        activateFrontmost()
    }

    private func refreshSources() {
        catalog = InputSources()
        if sources != catalog.available {
            sources = catalog.available
            onStatusChange?()
        }
    }

    private func updateCurrentSource(_ id: String?) {
        guard let id, currentSourceID != id else { return }
        currentSourceID = id
        onStatusChange?()
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    @objc private func activateFrontmost(_ notification: Notification? = nil) {
        switchTask?.cancel()
        switchTask = nil
        if switchError != nil { switchError = nil }
        let app = frontmost()
        let eligible = app?.bundleIdentifier != ownID && app?.activationPolicy == .regular
        updateCurrentSource(InputSources.currentID())
        guard let request = state.activate(pid: eligible ? app?.processIdentifier : nil,
                                           bundleID: eligible ? app?.bundleIdentifier : nil,
                                           configuration: configuration, available: catalog.ids, now: now) else { return }
        switchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            await self?.performSwitch(request)
        }
    }

    private func performSwitch(_ first: SwitchRequest) async {
        var request = first
        defer { state.finish(request, now: now) }
        var lastStatus: OSStatus?
        while !Task.isCancelled, state.isCurrent(request, frontmostPID: frontmost()?.processIdentifier) {
            // Even an initially matching source can change while the new app restores its document.
            let current = InputSources.currentID()
            updateCurrentSource(current)
            if current == request.sourceID { return }
            guard catalog.ids.contains(request.sourceID) else {
                switchError = "预设输入法已不可用，请重新选择。"
                return
            }
            if let lastStatus {
                guard let retry = state.retry(request) else {
                    switchError = lastStatus == noErr
                        ? "切换未生效，请检查系统的“自动切换到文稿的输入法”设置。"
                        : "输入法切换失败（\(lastStatus)）。"
                    return
                }
                request = retry
            }
            lastStatus = catalog.select(request.sourceID)
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    @objc private func sourceChanged(_ notification: Notification) {
        let previousID = currentSourceID
        guard let sourceID = InputSources.currentID(), previousID != sourceID else { return }
        if !catalog.ids.contains(sourceID) { refreshSources() }
        updateCurrentSource(sourceID)
        guard !configuration.paused, catalog.ids.contains(sourceID),
              let app = frontmost(), let bundleID = app.bundleIdentifier,
              state.isManualChange(from: previousID, to: sourceID, bundleID: bundleID,
                                   frontmostPID: app.processIdentifier, now: now) else { return }
        persist(reapply: false) {
            $0.remember(sourceID, for: AppRule(id: bundleID, name: app.localizedName ?? bundleID, path: app.bundleURL?.path))
        }
    }

    private func loadConfiguration() {
        do {
            configuration = try ConfigurationFile.load(configurationURL)
            configurationError = nil
            message = nil
        } catch {
            configuration = Configuration()
            configuration.paused = true
            configurationError = "无法读取配置，已暂停并保留原文件。\(error.localizedDescription)"
        }
        sortedRules = nil
    }

    func reloadConfiguration() {
        loadConfiguration()
        activateFrontmost()
        onStatusChange?()
    }

    private func persist(reapply: Bool = true, _ edit: (inout Configuration) -> Void) {
        guard configurationError == nil else { return }
        var next = configuration
        edit(&next)
        guard next != configuration else { return }
        do {
            try ConfigurationFile.save(next, to: configurationURL)
        } catch {
            message = "配置保存失败。\(error.localizedDescription)"
            return
        }
        let pauseChanged = next.paused != configuration.paused
        if next.rules != configuration.rules { sortedRules = nil }
        configuration = next
        if message != nil { message = nil }
        if pauseChanged { onStatusChange?() }
        if reapply { activateFrontmost() }
    }

    func setPaused(_ value: Bool) {
        persist { $0.paused = value }
    }
    func setRememberUnconfigured(_ value: Bool) {
        persist { $0.rememberUnconfigured = value }
    }
    func setDefault(_ value: String) {
        persist { $0.defaultSourceID = value.isEmpty ? nil : value }
    }

    func setSelection(_ selection: String, for id: String, adding app: AppRule? = nil) {
        let index = configuration.rules.firstIndex { $0.id == id }
        guard var rule = index.map({ configuration.rules[$0] }) ?? app, rule.id == id else { return }
        if index != nil && rule.selection == selection {
            // Selecting the checked menu item reapplies a preset after a temporary override.
            activateFrontmost()
            return
        }
        persist { config in
            if let option = AppRule.policyOptions.first(where: { $0.key == selection }) {
                rule.policy = option.policy
                rule.inputSourceID = nil
            } else {
                guard catalog.ids.contains(selection) else { return }
                rule.policy = .fixed
                rule.inputSourceID = selection
            }
            if let index { config.rules[index] = rule }
            else { config.rules.append(rule) }
        }
    }

    func addApps(urls: [URL]) {
        var invalid = false
        persist(reapply: false) { config in
            var existing = Set(config.rules.map(\.id))
            for url in urls {
                guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty, id != ownID else {
                    invalid = true
                    continue
                }
                guard existing.insert(id).inserted else { continue }
                let name = FileManager.default.displayName(atPath: url.path)
                config.rules.append(AppRule(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name,
                                            path: url.path, policy: config.rememberUnconfigured ? .remember : .globalDefault))
            }
        }
        if invalid && message == nil { message = "已跳过 InputPilot 或无效的应用程序。" }
    }

    func removeApp(_ id: String) {
        persist { $0.removeRule(for: id) }
    }
    func forget(_ id: String) {
        persist { $0.forget(for: id) }
    }
    func sourceName(_ id: String?) -> String {
        guard let id else { return "尚无记录" }
        return sources.first { $0.id == id }?.name ?? "输入法不可用"
    }
    func setLoginEnabled(_ enabled: Bool) {
        defer { refreshLoginStatus() }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            message = nil
        } catch {
            message = "登录时启动设置失败。\(error.localizedDescription)"
        }
    }
}
