import AppKit
import SwiftUI

// Launch twice so even a static image cached on the first read is covered.
@main @MainActor
struct SettingsChecks {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let stale = CommandLine.arguments[2] == "stale"
        guard let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: iconURL) else { fatalError("Missing bundled icon") }
        app.applicationIconImage = stale ? NSImage(named: NSImage.cautionName) : icon

        // Don't start the input-switching service or read the user's configuration.
        let model = AppModel(configurationURL: output.appendingPathComponent("sample.json"), frontmost: { nil })
        let bounds = NSRect(x: 0, y: 0, width: 680, height: 480)
        let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        let view = NSHostingView(rootView: SettingsView(model: model))
        view.frame = bounds
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let corner = NSRect(x: 0, y: view.isFlipped ? 0 : bounds.height - 96, width: 80, height: 96)
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: corner) else { fatalError("No sidebar bitmap") }
        view.cacheDisplay(in: corner, to: bitmap)
        guard !window.isVisible, let png = bitmap.representation(using: .png, properties: [:]) else {
            fatalError("Offscreen rendering failed")
        }
        try png.write(to: output.appendingPathComponent(stale ? "stale.png" : "current.png"))
    }
}
