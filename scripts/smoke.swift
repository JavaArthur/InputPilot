import AppKit
import Carbon

guard CommandLine.arguments.count == 2 else {
    print("Usage: verification/smoke <project-root>")
    exit(2)
}
let root = URL(fileURLWithPath: CommandLine.arguments[1])
// LaunchServices starts the test app separately. A config on removable storage
// would prompt that process for volume access, blocking startup and focus checks.
let fixtures = FileManager.default.temporaryDirectory.appendingPathComponent("InputPilot-\(UUID().uuidString)")
let configURL = fixtures.appendingPathComponent("config.json")
let fixtureBinary = root.appendingPathComponent("verification/Fixture")
let pilotID = "cn.aichanning.InputPilot"
let prefix = pilotID + ".fixture."
let fm = FileManager.default
var running: [NSRunningApplication] = []
var pilot: NSRunningApplication?
var failures = 0

func failure(_ message: String) -> NSError {
    NSError(domain: "Smoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}
func sourceID(_ source: TISInputSource) -> String? {
    guard let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
    return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
}
func current() -> String? {
    guard let input = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
    return sourceID(input)
}
func wait(_ seconds: Double) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}
func requestSource(_ id: String) throws {
    let filter = [kTISPropertyInputSourceID!: id] as CFDictionary
    guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource],
          let input = list.first, TISSelectInputSource(input) == noErr else {
        throw failure("Cannot select \(id)")
    }
}
func select(_ id: String) throws {
    let start = ProcessInfo.processInfo.systemUptime
    try requestSource(id)
    wait(0.8)
    guard current() == id else {
        let elapsed = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        throw failure("Expected \(id), got \(current() ?? "unknown") after \(elapsed) ms")
    }
}
func check(_ name: String, _ app: NSRunningApplication, _ condition: @autoclosure () throws -> Bool) throws {
    guard pilot?.isTerminated == false, app.isActive else { throw failure("Lost pilot or focus during \(name)") }
    let success = try condition()
    if !success { failures += 1 }
    print("\(success ? "PASS" : "FAIL") \(name); current=\(current() ?? "unavailable")")
}
func requireStopped(_ id: String) throws {
    guard NSRunningApplication.runningApplications(withBundleIdentifier: id).allSatisfy(\.isTerminated) else {
        throw failure("\(id) is already running. Quit it before testing.")
    }
}
func open(_ url: URL, id: String, arguments: [String] = []) throws -> NSRunningApplication {
    try requireStopped(id)
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    configuration.arguments = arguments
    configuration.activates = false
    configuration.addsToRecentItems = false
    configuration.promptsUserIfNeeded = false
    var result: NSRunningApplication?
    var openError: Error?
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
        DispatchQueue.main.async {
            result = app
            openError = error
        }
    }
    let deadline = Date().addingTimeInterval(10)
    while result == nil && openError == nil && Date() < deadline { wait(0.05) }
    if let openError { throw openError }
    guard let result, result.bundleIdentifier == id,
          result.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path else {
        throw failure("Could not launch isolated \(id)")
    }
    return result
}
func startPilot() throws {
    pilot = try open(root.appendingPathComponent("dist/InputPilot.app"), id: pilotID,
                     arguments: ["--config", configURL.path])
    wait(0.8)
    guard pilot?.isTerminated == false else { throw failure("InputPilot exited on startup") }
}
func stopPilot() throws {
    guard let app = pilot else { return }
    app.terminate()
    let deadline = Date().addingTimeInterval(3)
    while !app.isTerminated && Date() < deadline { wait(0.05) }
    guard app.isTerminated else {
        app.forceTerminate()
        throw failure("Test InputPilot did not terminate normally")
    }
    pilot = nil
}
func focus(_ app: NSRunningApplication, settle: Double = 0.9) throws {
    if #available(macOS 14.0, *) { app.activate(options: []) }
    else { app.activate(options: [.activateIgnoringOtherApps]) }
    let deadline = Date().addingTimeInterval(2)
    while !app.isActive && Date() < deadline { wait(0.01) }
    wait(settle)
    guard app.isActive else { throw failure("Cannot focus \(app.bundleIdentifier ?? "application")") }
}
func readConfig() throws -> [String: Any] {
    guard let value = try JSONSerialization.jsonObject(with: Data(contentsOf: configURL)) as? [String: Any] else {
        throw failure("Invalid test configuration")
    }
    return value
}
func writeConfig(_ config: [String: Any]) throws {
    try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
        .write(to: configURL, options: .atomic)
}
func remembered(_ name: String) throws -> String? {
    guard let values = try readConfig()["remembered"] as? [String: String] else {
        throw failure("Missing test memory")
    }
    return values[prefix + name]
}

func run() throws {
    try requireStopped(pilotID)
    let english = "com.apple.keylayout.ABC"
    let filter = [kTISPropertyInputSourceIsEnabled!: kCFBooleanTrue!, kTISPropertyInputSourceIsSelectCapable!: kCFBooleanTrue!] as CFDictionary
    let sources = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
    let ids = sources.compactMap(sourceID)
    guard ids.contains(english), let chinese = ids.first(where: { $0.lowercased().contains("wetype") })
            ?? ids.first(where: { $0.contains("SCIM") || $0.lowercased().contains("pinyin") }) else {
        throw failure("Need enabled ABC and Chinese sources")
    }
    guard let initialApp = NSWorkspace.shared.frontmostApplication, initialApp.activationPolicy == .regular,
          let initialSource = current(),
          ids.contains(initialSource) else { throw failure("Cannot capture initial app and input") }
    try fm.createDirectory(at: fixtures, withIntermediateDirectories: true)
    defer {
        do { try stopPilot() } catch { failures += 1; print("FAIL \(error.localizedDescription)") }
        running.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(3)
        while !running.allSatisfy(\.isTerminated) && Date() < deadline { wait(0.05) }
        do {
            guard running.allSatisfy(\.isTerminated) else { throw failure("Fixtures did not terminate") }
            try fm.removeItem(at: fixtures)
        } catch { failures += 1; print("FAIL cleanup: \(error.localizedDescription)") }
        do {
            try focus(initialApp, settle: 0.3)
        } catch { failures += 1; print("FAIL focus restoration: \(error.localizedDescription)") }
        do {
            if current() != initialSource { try select(initialSource) }
        } catch { failures += 1; print("FAIL restore: \(error.localizedDescription)") }
    }
    try writeConfig(["schemaVersion": 1, "paused": false, "rememberUnconfigured": true,
        "defaultSourceID": english,
        "rules": [["id": prefix + "A", "name": "Test A", "policy": "fixed", "inputSourceID": english],
                  ["id": prefix + "B", "name": "Test B", "policy": "fixed", "inputSourceID": chinese],
                  ["id": prefix + "C", "name": "Test C", "policy": "remember"]],
        "remembered": [prefix + "C": chinese]])
    let marker = fixtures.appendingPathComponent("observed-source")
    for name in ["A", "B", "C", "D"] {
        let bundle = fixtures.appendingPathComponent("Fixture\(name).app")
        let macOS = bundle.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        try fm.copyItem(at: fixtureBinary, to: macOS.appendingPathComponent("Fixture"))
        let plist = ["CFBundleExecutable": "Fixture", "CFBundleIdentifier": prefix + name,
                     "CFBundleName": "InputPilot Test \(name)", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        let arguments = name == "A" || name == "D" ? ["--observe-source", chinese, marker.path] : []
        running.append(try open(bundle, id: prefix + name, arguments: arguments))
    }
    let (a, b, c, d) = (running[0], running[1], running[2], running[3])
    try focus(a)
    try startPilot()
    try focus(b)
    try check("B fixed Chinese", b, current() == chinese)
    try focus(a)
    try check("A fixed ABC", a, current() == english)
    try focus(b)
    try focus(d)
    try check("unconfigured global default", d, current() == english)
    try check("automatic switch did not write memory", d, try remembered("D") == nil)

    // Both D and A start on ABC. Simulate a document restoring a different input after activation.
    func checkDocumentRestore(in app: NSRunningApplication, after delay: Double,
                              fromRequest: Bool = false, name: String) throws {
        let start = ProcessInfo.processInfo.systemUptime
        try focus(app, settle: 0)
        let remaining = fromRequest ? start + delay - ProcessInfo.processInfo.systemUptime : delay
        if remaining > 0 { wait(remaining) }
        guard current() == english else { throw failure("Expected ABC before document restore") }
        if fm.fileExists(atPath: marker.path) { try fm.removeItem(at: marker) }
        let requested = ProcessInfo.processInfo.systemUptime
        try requestSource(chinese)
        let elapsed = ProcessInfo.processInfo.systemUptime - requested
        let seenInCaller = current() == chinese
        wait(0.8)
        let seenInWindow = fm.fileExists(atPath: marker.path) && (try? Data(contentsOf: marker)) == Data(chinese.utf8)
        print("Source drift at \(Int((requested - start) * 1000)) ms, TIS call \(Int(elapsed * 1000)) ms, observed by caller=\(seenInCaller), window=\(seenInWindow)")
        guard seenInCaller || seenInWindow else { throw failure("Did not observe the intermediate Chinese source") }
        let restored = current() == english
        try check(name, app, restored)
        if !restored {
            // Keep the 800 ms assertion. Collect later observations only on failure.
            for offset in [1.2, 2.0] {
                let remaining = requested + elapsed + offset - ProcessInfo.processInfo.systemUptime
                if remaining > 0 { wait(remaining) }
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
                print("After \(offset)s PID=\(pid), source=\(current() ?? "unknown"), D memory=\(try remembered("D") ?? "none")")
            }
        }
    }
    try checkDocumentRestore(in: a, after: 0.06, name: "late source drift corrected")
    try checkDocumentRestore(in: d, after: 0.20, name: "default restored after document drift")
    try check("document drift did not create memory", d, try remembered("D") == nil)
    try checkDocumentRestore(in: a, after: 0.20, name: "document restore after 200 ms corrected")
    try checkDocumentRestore(in: d, after: 0.761, name: "late default restore corrected")
    try check("late restore did not create memory", d, try remembered("D") == nil)
    try focus(a)
    try checkDocumentRestore(in: d, after: 1.944, fromRequest: true, name: "slow default restore corrected")
    try check("slow restore did not create memory", d, try remembered("D") == nil)
    for round in 1...2 {
        try focus(a)
        try checkDocumentRestore(in: d, after: 0.90, name: "repeated default restore \(round)")
        try check("repeated restore kept memory empty \(round)", d, try remembered("D") == nil)
    }
    try checkDocumentRestore(in: a, after: 0.58, fromRequest: true, name: "slow fixed rule restore corrected")
    // Programmatic selections do not include a physical gesture. Test them
    // outside the quiet-restore window. AdapterChecks covers earlier gestures.
    wait(2.6)
    try select(chinese)
    try check("manual override after stabilization preserved", a, current() == chinese)
    try focus(c, settle: 2.7)
    try check("C restores previous source", c, current() == chinese)
    try select(english)
    try check("manual change persisted", c, try remembered("C") == english)
    try focus(b)
    try focus(c)
    try check("C restores new memory", c, current() == english)
    try focus(a, settle: 2.7)
    try select(chinese)
    try check("fixed rule did not learn manual source", a, try remembered("A") == nil)
    try focus(b)
    try focus(a)
    try check("A preset still wins", a, current() == english)
    for _ in 0..<5 {
        try focus(b, settle: 0.03)
        try focus(a, settle: 0.03)
    }
    wait(0.9)
    try check("rapid switch finishes on A", a, current() == english)

    try focus(d, settle: 2.7)
    try select(chinese)
    try check("D learned manual input", d, try remembered("D") == chinese)
    try stopPilot()
    try startPilot()
    try focus(b)
    try focus(c)
    try check("memory survives restart", c, current() == english)
    try focus(d)
    try check("D restores learned input", d, current() == chinese)
    try focus(c, settle: 2.7)
    try select(chinese)
    try stopPilot()
    var config = try readConfig()
    config["rememberUnconfigured"] = false
    try writeConfig(config)
    try startPilot()
    try focus(b)
    try focus(d)
    try check("disabled implicit memory uses default", d, current() == english)
    try focus(c)
    try check("explicit memory remains active", c, current() == chinese)

    try focus(a)
    try stopPilot()
    config = try readConfig()
    config["paused"] = true
    try writeConfig(config)
    try startPilot()
    try focus(b)
    try check("paused does not switch B", b, current() == english)
    try focus(c)
    try select(chinese)
    try select(english)
    try check("paused does not learn", c, try remembered("C") == chinese)
    try stopPilot()
    config = try readConfig()
    config["paused"] = false
    try writeConfig(config)
    try startPilot()
    try focus(a)
    try focus(b)
    try check("resume restores switching", b, current() == chinese)
}
do { try run() } catch { failures += 1; print("FAIL \(error.localizedDescription)") }
print("Native integration failures: \(failures)")
exit(failures == 0 ? 0 : 1)
