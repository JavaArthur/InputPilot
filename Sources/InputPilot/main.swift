import AppKit
import SwiftUI
import InputPilotCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var model: AppModel!
    private var item: NSStatusItem!
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let ownID = Bundle.main.bundleIdentifier ?? "cn.aichanning.InputPilot"
        if let existing = NSRunningApplication.runningApplications(withBundleIdentifier: ownID)
            .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            if !CommandLine.arguments.contains("--config") {
                NSWorkspace.shared.open(existing.bundleURL ?? Bundle.main.bundleURL)
            }
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        var configURL: URL?
        if let index = CommandLine.arguments.firstIndex(of: "--config") {
            guard index + 1 < CommandLine.arguments.count, CommandLine.arguments[index + 1].hasPrefix("/") else {
                FileHandle.standardError.write(Data("Expected --config /absolute/path.json\n".utf8))
                exit(2)
            }
            configURL = URL(fileURLWithPath: CommandLine.arguments[index + 1])
        }
        model = AppModel(configurationURL: configURL)
        item = NSStatusBar.system.statusItem(withLength: 32)
        item.button?.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        item.menu = NSMenu()
        item.menu?.delegate = self
        model.onStatusChange = { [weak self] in self?.updateStatus() }
        model.start()
        updateStatus()
        installMainMenu()
        if (configURL == nil && !UserDefaults.standard.bool(forKey: "hasOpenedSettings")) || CommandLine.arguments.contains("--settings") {
            showSettings()
            if configURL == nil { UserDefaults.standard.set(true, forKey: "hasOpenedSettings") }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) { model?.stop() }

    private func updateStatus() {
        item.button?.title = model.menuTitle
        item.button?.toolTip = "应用输入法 · \(model.currentSourceName)\(model.configuration.paused ? " · 已暂停" : "")"
        item.button?.setAccessibilityLabel(item.button?.toolTip)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let current = NSMenuItem(title: model.currentSourceName, action: nil, keyEquivalent: "")
        current.image = NSImage(systemSymbolName: "keyboard", accessibilityDescription: "当前输入法")
        current.isEnabled = false
        menu.addItem(current)
        menu.addItem(.separator())
        if let error = model.configurationError ?? model.message ?? model.switchError {
            let warning = NSMenuItem(title: error, action: nil, keyEquivalent: "")
            warning.toolTip = error
            menu.addItem(warning)
        }
        if model.configurationError == nil {
            if let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier,
               id != Bundle.main.bundleIdentifier, app.activationPolicy == .regular {
                let rule = AppRule(id: id, name: app.localizedName ?? id, path: app.bundleURL?.path)
                let preset = ruleMenu(for: rule)
                if let icon = app.icon?.copy() as? NSImage {
                    icon.size = NSSize(width: 16, height: 16)
                    preset.image = icon
                }
                menu.addItem(preset)
            }
            let pause = NSMenuItem(title: model.configuration.paused ? "恢复自动切换" : "暂停自动切换",
                                   action: #selector(togglePause), keyEquivalent: "")
            pause.image = NSImage(systemSymbolName: model.configuration.paused ? "play" : "pause", accessibilityDescription: nil)
            pause.target = self
            menu.addItem(pause)
        }
        let settings = NSMenuItem(title: "应用规则与设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: nil)
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出应用输入法", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.image = NSImage(systemSymbolName: "power", accessibilityDescription: nil)
        menu.addItem(quit)
    }

    private struct QuickRule {
        let app: AppRule
        let selection: String
    }

    private func ruleMenu(for app: AppRule) -> NSMenuItem {
        let item = NSMenuItem(title: "为 \(app.name) 预设", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let selected = model.configuration.rules.first { $0.id == app.id }?.selection ?? "@automatic"
        func add(_ name: String, _ selection: String) {
            let choice = NSMenuItem(title: name, action: #selector(quickRule(_:)), keyEquivalent: "")
            choice.target = self
            choice.representedObject = QuickRule(app: app, selection: selection)
            if selected == selection { choice.state = .on }
            submenu.addItem(choice)
        }
        for option in AppRule.policyOptions { add(option.name, option.key) }
        submenu.addItem(.separator())
        let fixed = NSMenuItem(title: "固定输入法", action: nil, keyEquivalent: "")
        fixed.isEnabled = false
        submenu.addItem(fixed)
        for source in model.sources { add(source.name, source.id) }
        item.submenu = submenu
        return item
    }

    @objc private func quickRule(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? QuickRule else { return }
        model.setSelection(choice.selection, for: choice.app.id, adding: choice.app)
    }

    @objc private func togglePause() { model.setPaused(!model.configuration.paused) }

    @objc func showSettings() {
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 560),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.title = "应用输入法"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.contentView = NSHostingView(rootView: SettingsView(model: model))
            window.contentMinSize = NSSize(width: 680, height: 480)
            window.delegate = self
            window.isReleasedWhenClosed = false
            window.center()
            if !CommandLine.arguments.contains("--config") { window.setFrameAutosaveName("InputPilotSettings") }
            self.window = window
        }
        if #available(macOS 14, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
    }

    private func installMainMenu() {
        let menu = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(withTitle: "退出应用输入法", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu?.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(appItem)
        let editItem = NSMenuItem()
        editItem.submenu = NSMenu(title: "编辑")
        for (name, selector, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"),
                                      ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            editItem.submenu?.addItem(withTitle: name, action: Selector(selector), keyEquivalent: key)
        }
        menu.addItem(editItem)
        NSApp.mainMenu = menu
    }
}

if CommandLine.arguments.contains("--list-inputs") {
    let value: [String: Any] = ["current": InputSources.currentID() ?? "", "sources": InputSources().available.map {
        ["id": $0.id, "name": $0.name, "language": $0.language]
    }]
    let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
} else {
    MainActor.assumeIsolated {
        let delegate = AppDelegate()
        NSApplication.shared.delegate = delegate
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }
}
