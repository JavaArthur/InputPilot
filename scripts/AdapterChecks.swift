import AppKit
import Carbon
import InputPilotCore

struct CheckFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main @MainActor
struct AdapterChecks {
    static var count = 0
    static func check(_ label: String, _ test: @autoclosure () throws -> Bool) throws {
        guard try test() else { throw CheckFailure(label) }
        count += 1
        print("PASS \(label)")
    }

    static func settle(_ seconds: Double = 0.65) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    static func main() {
        do {
            try run()
            print("\(count) adapter checks passed")
        } catch {
            print("FAIL \(error.localizedDescription)")
            exit(1)
        }
    }

    static func run() throws {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "cn.aichanning.InputPilot").isEmpty else {
            throw CheckFailure("Quit InputPilot before testing")
        }
        let catalog = InputSources()
        guard let original = InputSources.currentID(), catalog.ids.contains(original),
              let other = catalog.available.first(where: { $0.id != original })?.id else {
            throw CheckFailure("Need two enabled input sources")
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        // Only borrow app identities. Activation events stay in this process.
        var ids = Set<String>()
        let apps = NSWorkspace.shared.runningApplications.filter {
            guard $0.activationPolicy == .regular, let id = $0.bundleIdentifier else { return false }
            return ids.insert(id).inserted
        }
        guard apps.count >= 3, let a = apps[0].bundleIdentifier, let b = apps[1].bundleIdentifier,
              let c = apps[2].bundleIdentifier else { throw CheckFailure("Need three regular app identities") }
        let workspace = NSWorkspace.shared.notificationCenter
        var active: NSRunningApplication?
        func activate(_ app: NSRunningApplication) {
            active = app
            workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        }
        func focus(_ app: NSRunningApplication, wait: Double = 0.65) {
            activate(app)
            settle(wait)
        }
        func select(_ id: String, line: Int = #line) throws {
            let start = ProcessInfo.processInfo.systemUptime
            guard catalog.select(id) == noErr else { throw CheckFailure("TIS selection failed at line \(line)") }
            settle(0.5)
            let current = InputSources.currentID()
            guard current == id else {
                let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                throw CheckFailure("Line \(line): expected \(id), got \(current ?? "unknown") after \(elapsed) ms")
            }
        }

        // TIS calls here do not generate key or click events. Vary only the
        // elapsed interaction time to compare identical source changes.
        var interactionAge: TimeInterval = 0.05
        var model = AppModel(configurationURL: file, frontmost: { active },
                             recentInteractionAge: { interactionAge })
        defer {
            model.stop()
            if InputSources.currentID() != original {
                _ = catalog.select(original)
                settle()
            }
        }
        model.start()
        model.setDefault(original)
        model.setSelection(original, for: a, adding: AppRule(id: a, name: "A"))
        model.setSelection("@remember", for: b, adding: AppRule(id: b, name: "B"))
        try check("quick rules", try ConfigurationFile.load(file).rules.count == 2)
        func simulateDocumentRestore(in app: NSRunningApplication, after delay: TimeInterval = 0.15,
                                     from expected: String, to drift: String) throws {
            interactionAge = .infinity
            defer { interactionAge = 0.05 }
            focus(app, wait: delay)
            guard InputSources.currentID() == expected else { throw CheckFailure("Unexpected initial input") }
            // Pumping the run loop can also run the correction. Observe the intermediate
            // source immediately and via the same change callback used by the menu bar.
            var observed = false
            model.onStatusChange = { [weak model] in
                if model?.currentSourceID == drift { observed = true }
            }
            defer { model.onStatusChange = nil }
            guard catalog.select(drift) == noErr else { throw CheckFailure("Could not request drift") }
            let immediate = InputSources.currentID() == drift
            settle(0.9)
            print("Intermediate source \(drift) observed directly=\(immediate), menu=\(observed)")
            guard immediate || observed else { throw CheckFailure("Intermediate source never observed") }
        }
        try simulateDocumentRestore(in: apps[0], from: original, to: other)
        try check("matching source then late drift", InputSources.currentID() == original)
        try select(other)
        try check("fixed rule ignores temporary changes", model.configuration.remembered[a] == nil)
        let fileID = try fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        model.setSelection(original, for: a)
        settle(0.8)
        try check("repeat preset reapplied", InputSources.currentID() == original)
        try check("unchanged preset avoids rewrite", try fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber == fileID)
        try select(other)
        // Hold this test process's main thread across the 700 ms final check.
        // Simulate a user gesture after its deadline, before that check resumes.
        focus(apps[0], wait: 0.45)
        guard InputSources.currentID() == original else { throw CheckFailure("Preset not applied before stall") }
        Thread.sleep(forTimeInterval: 0.45)
        try select(other)
        try check("overdue verification preserves a manual override",
                  model.currentSourceID == other && model.configuration.remembered[a] == nil)
        focus(apps[1])
        try check("global fallback never learned", InputSources.currentID() == original && model.configuration.remembered[b] == nil)
        try simulateDocumentRestore(in: apps[1], from: original, to: other)
        try check("late drift corrected without learning", InputSources.currentID() == original && model.configuration.remembered[b] == nil)
        try select(other)
        try check("TIS notification persisted", try ConfigurationFile.load(file).remembered[b] == other)
        focus(apps[0])
        try check("fixed source restored", InputSources.currentID() == original)
        focus(apps[1])
        try check("explicit memory restored", InputSources.currentID() == other)
        let beforeDrift = try Data(contentsOf: file)
        try simulateDocumentRestore(in: apps[1], after: 1.944, from: other, to: original)
        try check("slow restore returned to remembered source", InputSources.currentID() == other)
        try check("slow restore preserved config bytes", try Data(contentsOf: file) == beforeDrift)
        focus(apps[1], wait: 0.761)
        try select(original)
        try check("recent interaction still updates memory", try ConfigurationFile.load(file).remembered[b] == original)
        try select(other)
        try check("second manual selection remains in control", try ConfigurationFile.load(file).remembered[b] == other)
        for _ in 0..<4 {
            focus(apps[0], wait: 0.02)
            focus(apps[1], wait: 0.02)
        }
        settle()
        try check("rapid activation discards stale request", InputSources.currentID() == other)
        focus(apps[2])
        try select(other)
        try check("implicit memory learned", model.configuration.remembered[c] == other)
        model.setRememberUnconfigured(false)
        settle()
        try check("implicit memory disabled", InputSources.currentID() == original)
        focus(apps[1])
        try check("explicit memory still enabled", InputSources.currentID() == other)
        model.setPaused(true)
        try select(original)
        try check("paused memory untouched", model.configuration.remembered[b] == other)
        model.setPaused(false)
        settle()
        try check("resume", InputSources.currentID() == other)
        // Post both events on the same main-actor turn. A timed run-loop spin
        // can overshoot the first selection and cancel an already completed switch.
        activate(apps[0])
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        settle(0.9)
        try check("sleep cancels request", InputSources.currentID() == other)
        focus(apps[0])
        try check("activation while sleeping stays suspended", InputSources.currentID() == other)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        settle()
        try check("wake waits for inactive session", InputSources.currentID() == other)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        settle()
        try check("wake reapplies target", InputSources.currentID() == original)
        // Also cancel after the initial read, while a fixed rule can still
        // correct drift. The inactive session must leave the new input alone.
        focus(apps[0], wait: 0.15)
        workspace.post(name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        try select(other)
        settle(0.4)
        try check("session exit cancels delayed verification", InputSources.currentID() == other)
        try select(original)
        focus(apps[1])
        try check("inactive session ignores activation", InputSources.currentID() == original)
        try select(other)
        try select(original)
        try check("inactive session did not learn", try ConfigurationFile.load(file).remembered[b] == other)
        workspace.post(name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        settle()
        try check("returning to session restores memory", InputSources.currentID() == other)
        model.stop()
        try select(original)
        // Simulate the previous source becoming disabled before its catalog notification.
        var disabled: String?
        model = AppModel(configurationURL: file, frontmost: { active }, isSourceEnabled: {
            $0 != disabled && InputSources.isEnabled($0)
        }, recentInteractionAge: { 0.05 })
        model.start()
        focus(apps[1])
        try check("restart restores memory", InputSources.currentID() == other)
        disabled = other
        var observedFallback = false
        model.onStatusChange = { [weak model] in
            if model?.currentSourceID == original { observedFallback = true }
        }
        guard catalog.select(original) == noErr else { throw CheckFailure("Could not select fallback") }
        settle()
        model.onStatusChange = nil
        try check("system selected fallback", observedFallback)
        try check("disabled source fallback not learned", try ConfigurationFile.load(file).remembered[b] == other)
        disabled = nil
        model.forget(b)
        settle()
        try check("clear memory only", InputSources.currentID() == original && model.configuration.remembered[b] == nil && model.rules.count == 3)
        let corrupt = Data("invalid".utf8)
        try corrupt.write(to: file)
        model.setPaused(true)
        try check("damage during use blocks a stale save",
                  try Data(contentsOf: file) == corrupt && model.configuration.paused && model.configurationError != nil)
        model.reloadConfiguration()
        model.setPaused(false)
        try check("read-only mode preserves damaged file", try Data(contentsOf: file) == corrupt && model.configuration.paused && model.configurationError != nil)
        try ConfigurationFile.save(Configuration(), to: file)
        model.reloadConfiguration()
        try check("reload after repair", model.configurationError == nil && !model.configuration.paused)
        guard let firstURL = apps[0].bundleURL, let secondURL = apps[1].bundleURL,
              let thirdURL = apps[2].bundleURL else { throw CheckFailure("Missing application URLs") }
        model.addApps(urls: [firstURL, secondURL, firstURL], selection: original)
        let batch = try ConfigurationFile.load(file)
        try check("batch applies one preset per app", Set(batch.rules.map(\.id)) == [a, b]
                  && batch.rules.count == 2 && batch.rules.allSatisfy { $0.policy == .fixed && $0.inputSourceID == original })
        model.addApps(urls: [firstURL], selection: other)
        try check("batch preserves existing rules", try model.message != nil && ConfigurationFile.load(file) == batch)
        model.addApps(urls: [thirdURL, directory], selection: other)
        try check("invalid batch saves no partial changes", try model.configuration == batch && ConfigurationFile.load(file) == batch)
        var restored = batch
        restored.rememberUnconfigured = false
        try ConfigurationFile.save(restored, to: file)
        model.removeApp(a)
        try check("restored backup survives a stale edit",
                  try ConfigurationFile.load(file) == restored && model.configurationError != nil && model.configuration.paused)
        model.reloadConfiguration()
        try check("reload reads restored backup", model.configuration == restored && model.configurationError == nil)
        try fm.removeItem(at: file)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        let previousMessage = model.message
        model.setPaused(true)
        try check("save failure keeps last good settings",
                  model.message != nil && model.message != previousMessage && !model.configuration.paused)
        try check("initial input restored", InputSources.currentID() == original)
    }
}
