import AppKit
import Carbon

// Enabling sources changes the whole session. Never do this on a developer's Mac.
let env = ProcessInfo.processInfo.environment
guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_ENVIRONMENT"] == "github-hosted" else {
    print("Only run this on a disposable GitHub-hosted macOS runner.")
    exit(2)
}
// macOS requires the parent keyboard input method before enabling its Pinyin mode.
for id in ["com.apple.keylayout.ABC", "com.apple.inputmethod.SCIM", "com.apple.inputmethod.SCIM.ITABC"] {
    let filter = [kTISPropertyInputSourceID!: id] as CFDictionary
    guard let list = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource],
          let source = list.first else {
        print("Missing system input source: \(id)")
        exit(1)
    }
    let result = TISEnableInputSource(source)
    print("Enable \(id): \(result)")
    guard result == noErr else { exit(1) }
}
RunLoop.current.run(until: Date().addingTimeInterval(1))
print("Desktop focus:", NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "(none)")
