import Foundation

public struct SwitchRequest: Equatable {
    fileprivate let generation: Int
    fileprivate let pid: Int32
    public let sourceID: String
    public let verifyAt: TimeInterval
    public fileprivate(set) var retriesLeft: Int
}

public struct SwitchState {
    public enum SourceChange: Equatable {
        case ignore
        case confirmed
        case manual
        case restore(SwitchRequest)
    }

    private static let selectionCooldown: TimeInterval = 0.25
    private var generation = 0
    private var activePID: Int32?
    private var activeBundleID: String?
    private var suppressMemoryUntil: TimeInterval = 0
    private var lateTarget: String?
    private var restoreUntil: TimeInterval = 0
    private var restored = false
    private var overrideAfter: TimeInterval?
    public private(set) var pending: SwitchRequest?
    public init() {}

    public mutating func activate(pid: Int32?, bundleID: String?, configuration: Configuration,
                                  available: Set<String>? = nil, now: TimeInterval) -> SwitchRequest? {
        generation += 1
        activePID = pid
        activeBundleID = bundleID
        pending = nil
        overrideAfter = nil
        lateTarget = nil
        restored = false
        suppressMemoryUntil = now + 0.35
        guard !configuration.paused, let pid, let bundleID, !bundleID.isEmpty else { return nil }
        let rule = configuration.rules.first { $0.id == bundleID }
        guard let target = configuration.target(for: bundleID, rule: rule, available: available) else { return nil }
        // Restore notifications have arrived nearly two seconds after activation.
        // Keep just the target and deadline, without extending the pending task.
        if available?.contains(target) != false {
            lateTarget = target
            restoreUntil = now + 2.5
        }
        // A slow input method finished restoring a document at 580 ms on Intel.
        // Only fixed rules get the longer check. Keep the learning window unchanged.
        let verificationDelay = rule?.policy == .fixed ? 0.7 : 0.5
        let request = SwitchRequest(generation: generation, pid: pid, sourceID: target,
                                    verifyAt: now + verificationDelay, retriesLeft: 3)
        pending = request
        return request
    }

    public func isCurrent(_ request: SwitchRequest, frontmostPID: Int32?) -> Bool {
        pending == request && frontmostPID == request.pid
    }

    public mutating func awaitVerification(_ request: SwitchRequest, lastSelection: TimeInterval?) {
        guard pending == request else { return }
        overrideAfter = max(request.verifyAt, lastSelection.map { $0 + Self.selectionCooldown } ?? 0)
    }

    public mutating func finish(_ request: SwitchRequest, lastSelection: TimeInterval?) {
        guard pending == request else { return }
        pending = nil
        overrideAfter = nil
        // Verification alone must not prolong suppression of genuine user changes.
        if let lastSelection {
            suppressMemoryUntil = max(suppressMemoryUntil, lastSelection + Self.selectionCooldown)
        }
    }

    public mutating func retry(_ request: SwitchRequest) -> SwitchRequest? {
        guard pending == request, request.retriesLeft > 0 else { return nil }
        var next = request
        next.retriesLeft -= 1
        overrideAfter = nil
        pending = next
        return next
    }

    public mutating func sourceChange(from previousID: String?, to sourceID: String, bundleID: String,
                                      frontmostPID: Int32, now: TimeInterval,
                                      interactionAge: @autoclosure () -> TimeInterval) -> SourceChange {
        guard let previousID, previousID != sourceID,
              bundleID == activeBundleID, frontmostPID == activePID else { return .ignore }
        if let pending {
            // A busy main actor can resume the final check after its deadline.
            // Only yield to a gesture after a confirmed match and its cooldown.
            guard let deadline = overrideAfter, now > deadline, previousID == pending.sourceID,
                  interactionAge() <= min(0.35, now - deadline) else { return .ignore }
            self.pending = nil
            overrideAfter = nil
            lateTarget = nil
            return .manual
        }
        // A successful but slow selection can be delivered after the last retry.
        if sourceID == lateTarget { return .confirmed }

        // TIS does not say who selected a source. A recent key or click lets
        // the user override immediately once normal verification is complete.
        guard let target = lateTarget, now < restoreUntil, interactionAge() > 0.35 else {
            // The post-selection cooldown blocks learning, not silent correction.
            guard now >= suppressMemoryUntil else { return .ignore }
            lateTarget = nil
            return .manual
        }
        // One correction per activation. The normal readback can retry once
        // if TIS accepted the request but the source still does not match.
        guard previousID == target, !restored else { return .ignore }
        restored = true
        let correction = SwitchRequest(generation: generation, pid: frontmostPID, sourceID: target,
                                       verifyAt: now, retriesLeft: 1)
        pending = correction
        return .restore(correction)
    }
}
