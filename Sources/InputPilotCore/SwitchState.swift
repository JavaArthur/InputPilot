import Foundation

public struct SwitchRequest: Equatable {
    fileprivate let generation: Int
    fileprivate let pid: Int32
    public let sourceID: String
    public let verifyAt: TimeInterval
    public fileprivate(set) var retriesLeft: Int
}

public struct SwitchState {
    private var generation = 0
    private var activePID: Int32?
    private var activeBundleID: String?
    private var suppressMemoryUntil: TimeInterval = 0
    public private(set) var pending: SwitchRequest?
    public init() {}

    public mutating func activate(pid: Int32?, bundleID: String?, configuration: Configuration,
                                  available: Set<String>? = nil, now: TimeInterval) -> SwitchRequest? {
        generation += 1
        activePID = pid
        activeBundleID = bundleID
        pending = nil
        // macOS can restore a document's input source shortly after the app comes forward.
        suppressMemoryUntil = now + 0.35
        guard !configuration.paused, let pid, let bundleID else { return nil }
        let rule = configuration.rules.first { $0.id == bundleID }
        guard let target = configuration.target(for: bundleID, rule: rule, available: available) else { return nil }
        // A restored input method can still be starting 300 ms after activation.
        // Give fixed rules one extra readback interval without slowing manual learning.
        let fixed = rule?.policy == .fixed
        let request = SwitchRequest(generation: generation, pid: pid, sourceID: target,
                                    verifyAt: fixed ? now + 0.45 : suppressMemoryUntil, retriesLeft: 3)
        pending = request
        return request
    }

    public func isCurrent(_ request: SwitchRequest, frontmostPID: Int32?) -> Bool {
        pending == request && frontmostPID == request.pid
    }

    public mutating func finish(_ request: SwitchRequest, lastSelection: TimeInterval?) {
        guard pending == request else { return }
        pending = nil
        // Verification alone must not prolong suppression of genuine user changes.
        if let lastSelection {
            suppressMemoryUntil = max(suppressMemoryUntil, lastSelection + 0.25)
        }
    }

    public mutating func retry(_ request: SwitchRequest) -> SwitchRequest? {
        guard pending == request, request.retriesLeft > 0 else { return nil }
        var next = request
        next.retriesLeft -= 1
        pending = next
        return next
    }

    public func isManualChange(from previousID: String?, to sourceID: String, bundleID: String,
                               frontmostPID: Int32, now: TimeInterval) -> Bool {
        // A late TIS notification may report a value already observed during automatic switching.
        previousID != nil && previousID != sourceID && pending == nil && now >= suppressMemoryUntil
            && bundleID == activeBundleID && frontmostPID == activePID
    }
}
