import Carbon
import Foundation

struct InputSource: Identifiable, Equatable {
    let id: String
    let name: String
    let language: String

    var shortName: String {
        if language.hasPrefix("zh") { return "中" }
        if language.hasPrefix("ja") { return "日" }
        if language.hasPrefix("ko") { return "韩" }
        if language.hasPrefix("en") || id.hasSuffix(".ABC") || id.hasSuffix(".US") { return "EN" }
        return String(name.prefix(2))
    }
}

// Replace the entire snapshot when the system's enabled inputs change.
struct InputSources {
    let available: [InputSource]
    let ids: Set<String>
    private let handles: [String: TISInputSource]

    init() {
        let filter = [kTISPropertyInputSourceCategory!: kTISCategoryKeyboardInputSource!,
                      kTISPropertyInputSourceIsSelectCapable!: kCFBooleanTrue!,
                      kTISPropertyInputSourceIsEnabled!: kCFBooleanTrue!] as CFDictionary
        let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] ?? []
        var byID: [String: TISInputSource] = [:]
        var sources: [InputSource] = []
        for source in list {
            guard let id = Self.string(source, kTISPropertyInputSourceID), byID[id] == nil else { continue }
            byID[id] = source
            var language = ""
            if let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceLanguages) {
                language = (Unmanaged<CFArray>.fromOpaque(pointer).takeUnretainedValue() as? [String])?.first ?? ""
            }
            let name = Self.string(source, kTISPropertyLocalizedName) ?? id
            sources.append(InputSource(id: id, name: name, language: language))
        }
        handles = byID
        ids = Set(byID.keys)
        available = sources.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let pointer = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
    }

    static func isEnabled(_ id: String) -> Bool {
        let filter = [kTISPropertyInputSourceID!: id, kTISPropertyInputSourceIsEnabled!: kCFBooleanTrue!] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() else { return false }
        return CFArrayGetCount(list) > 0
    }

    static func currentID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return string(source, kTISPropertyInputSourceID)
    }

    func select(_ id: String) -> OSStatus {
        guard let source = handles[id] else { return OSStatus(paramErr) }
        return TISSelectInputSource(source)
    }
}
