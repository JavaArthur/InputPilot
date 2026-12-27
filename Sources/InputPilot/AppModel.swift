import AppKit
import Carbon
import Combine
import ServiceManagement
import InputPilotCore

// Query elapsed time only on a candidate late change. No event tap or key data.
private func lastInteractionAge() -> TimeInterval {
    let events: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .leftMouseUp]
    return events.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? .infinity
}

// The settings picker and status menu must use the same values and labels.
extension AppRule {
    static let policyOptions: [(key: String, name: String, policy: AppPolicy)] = [
        ("@automatic", "跟随通用设置", .automatic),
        ("@remember", "记住上次", .remember),
        ("@default", "使用默认输入法", .globalDefault)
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
    private let isSourceEnabled: (String) -> Bool
    private let recentInteractionAge: () -> TimeInterval
    private var savedSnapshot: ConfigurationFile.Snapshot?
    private var sleeping = false
    private var inactiveSession = false
    private var catalog = InputSources()
    private var sortedRules: [AppRule]?
    private var state = SwitchState()
    private var switchTask: Task<Void, Never>?
    private let ownID = Bundle.main.bundleIdentifier ?? "cn.aichanning.InputPilot"
    var onStatusChange: (() -> Void)?

    init(configurationURL: URL? = nil,
         frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
         isSourceEnabled: @escaping (String) -> Bool = InputSources.isEnabled,
         recentInteractionAge: @escaping () -> TimeInterval = lastInteractionAge) {
        self.frontmost = frontmost
        self.isSourceEnabled = isSourceEnabled
        self.recentInteractionAge = recentInteractionAge
        self.configurationURL = configurationURL ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("InputPilot/config.json")
        super.init()
        loadConfiguration()
        sources = catalog.available
        currentSourceID = InputSources.currentID()
    }

    private var currentSource: InputSource? { sources.first { $0.id == currentSourceID } }
    var availableIDs: Set<String> { catalog.ids }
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
        cancelSwitching()
        sleeping = false
        inactiveSession = false
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
    }

    @objc private func suspendSwitching(_ notification: Notification) {
        if notification.name == NSWorkspace.willSleepNotification { sleeping = true }
        if notification.name == NSWorkspace.sessionDidResignActiveNotification { inactiveSession = true }
        cancelSwitching()
    }

    private func cancelSwitching() {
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
        if notification.name == NSWorkspace.didWakeNotification { sleeping = false }
        if notification.name == NSWorkspace.sessionDidBecomeActiveNotification { inactiveSession = false }
        guard !sleeping, !inactiveSession else { return }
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
        guard !sleeping, !inactiveSession else { return }
        switchTask?.cancel()
        switchTask = nil
        if switchError != nil { switchError = nil }
        let app = frontmost()
        let eligible = app?.bundleIdentifier != ownID && app?.activationPolicy == .regular
        updateCurrentSource(InputSources.currentID())
        guard let request = state.activate(pid: eligible ? app?.processIdentifier : nil,
                                           bundleID: eligible ? app?.bundleIdentifier : nil,
                                           configuration: configuration, available: catalog.ids, now: now) else { return }
        scheduleSwitch(request)
    }

    private func scheduleSwitch(_ request: SwitchRequest) {
        // Let the application finish its own TIS selection before reading back
        // and correcting it. The frontmost PID and generation are checked again.
        switchTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            await self?.performSwitch(request)
        }
    }

    private func performSwitch(_ first: SwitchRequest) async {
        var request = first
        var lastSelection: TimeInterval?
        defer { state.finish(request, lastSelection: lastSelection) }
        var lastStatus: OSStatus?
        while !Task.isCancelled, state.isCurrent(request, frontmostPID: frontmost()?.processIdentifier) {
            // Even an initially matching source can change while the new app restores its document.
            let current = InputSources.currentID()
            if let current, currentSourceID == request.sourceID, current != request.sourceID {
                // The verification read can see a manual change before TIS delivers its notification.
                observeSource(current)
                guard state.isCurrent(request, frontmostPID: frontmost()?.processIdentifier) else { return }
            } else {
                updateCurrentSource(current)
            }
            if current == request.sourceID {
                // One final read at the activation deadline catches late document restores.
                let remaining = request.verifyAt - now
                guard remaining > 0 else { return }
                state.awaitVerification(request, lastSelection: lastSelection)
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                continue
            }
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
            // A cold input method can block TIS. Measure the quiet period from its return.
            lastSelection = now
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    @objc private func sourceChanged(_ notification: Notification) {
        if let sourceID = InputSources.currentID() { observeSource(sourceID) }
    }

    private func observeSource(_ sourceID: String) {
        let previousID = currentSourceID
        guard previousID != sourceID else { return }
        if !catalog.ids.contains(sourceID) { refreshSources() }
        updateCurrentSource(sourceID)
        guard !sleeping, !inactiveSession, !configuration.paused, let previousID, catalog.ids.contains(sourceID),
              let app = frontmost(), let bundleID = app.bundleIdentifier, !bundleID.isEmpty else { return }
        let change = state.sourceChange(from: previousID, to: sourceID, bundleID: bundleID,
                                        frontmostPID: app.processIdentifier, now: now,
                                        interactionAge: recentInteractionAge())
        if change == .ignore { return }
        if change == .confirmed {
            if switchError != nil { switchError = nil }
            return
        }
        // A forced fallback can be reported before the enabled-source list changes.
        guard isSourceEnabled(previousID) else {
            refreshSources()
            activateFrontmost()
            return
        }
        if case .restore(let request) = change {
            scheduleSwitch(request)
            return
        }
        persist(reapply: false) {
            $0.remember(sourceID, for: AppRule(id: bundleID, name: app.localizedName ?? bundleID, path: app.bundleURL?.path))
        }
    }

    private func loadConfiguration() {
        do {
            let snapshot = try ConfigurationFile.read(configurationURL)
            savedSnapshot = snapshot
            configuration = snapshot.configuration
            configurationError = nil
            message = nil
        } catch {
            savedSnapshot = nil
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
        guard configurationError == nil, let savedSnapshot else { return }
        var next = configuration
        edit(&next)
        guard next != configuration else { return }
        do {
            self.savedSnapshot = try ConfigurationFile.save(next, to: configurationURL, replacing: savedSnapshot)
        } catch ConfigurationError.changedOnDisk {
            cancelSwitching()
            configuration.paused = true
            configurationError = "配置文件已在其他位置更改，已暂停并保留磁盘文件。请重新读取。"
            onStatusChange?()
            return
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
        guard apply(selection, to: &rule) else { return }
        persist { config in
            if let index { config.rules[index] = rule }
            else { config.rules.append(rule) }
        }
    }

    private func apply(_ selection: String, to rule: inout AppRule) -> Bool {
        if let option = AppRule.policyOptions.first(where: { $0.key == selection }) {
            rule.policy = option.policy
            rule.inputSourceID = nil
        } else {
            guard catalog.ids.contains(selection) else {
                message = "输入法已停用，请选择其他输入法。"
                return false
            }
            rule.policy = .fixed
            rule.inputSourceID = selection
        }
        return true
    }

    func addApps(urls: [URL], selection: String) {
        var existing = Set(configuration.rules.map(\.id))
        var additions = [AppRule]()
        for url in urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty, id != ownID else {
                message = "请选择 InputPilot 以外的有效应用。"
                return
            }
            guard existing.insert(id).inserted else { continue }
            let name = FileManager.default.displayName(atPath: url.path)
            var rule = AppRule(id: id, name: name.hasSuffix(".app") ? String(name.dropLast(4)) : name, path: url.path)
            guard apply(selection, to: &rule) else { return }
            additions.append(rule)
        }
        guard !additions.isEmpty else {
            message = "所选应用已有规则，可在“全部应用”中修改。"
            return
        }
        persist(reapply: false) { $0.rules.append(contentsOf: additions) }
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
