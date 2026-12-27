import AppKit
import Carbon

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 420, height: 180),
                      styleMask: [.titled, .closable], backing: .buffered, defer: false)
window.title = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "InputPilot Test"
let field = NSTextField(frame: NSRect(x: 30, y: 60, width: 360, height: 28))
field.placeholderString = "InputPilot integration fixture"
window.contentView?.addSubview(field)
window.initialFirstResponder = field
window.makeKeyAndOrderFront(nil)
window.makeFirstResponder(field)
// TISSelectInputSource may block the caller until InputPilot has already corrected
// the drift. Let the focused window independently confirm the intermediate source.
if let i = CommandLine.arguments.firstIndex(of: "--observe-source"), i + 2 < CommandLine.arguments.count {
    let expected = CommandLine.arguments[i + 1]
    let marker = URL(fileURLWithPath: CommandLine.arguments[i + 2])
    let center = DistributedNotificationCenter.default()
    let name = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
    _ = center.addObserver(forName: name, object: nil, queue: .main) { _ in
        guard NSApp.isActive, let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
              Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String == expected else { return }
        do { try Data(expected.utf8).write(to: marker, options: .atomic) }
        catch { print("Could not record source: \(error)") }
    }
}
app.run()
