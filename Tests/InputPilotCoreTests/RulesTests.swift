import Foundation
import InputPilotCore

final class RulesTests {
    private let app = AppRule(id: "a", name: "A", path: "/Applications/A.app")

    func testFixedRuleWinsOverRememberedAndDefault() {
        var config = Configuration()
        config.defaultSourceID = "default"
        config.remembered["a"] = "remembered"
        config.rules = [AppRule(id: "a", name: "A", policy: .fixed, inputSourceID: "fixed")]
        config.remember("temporary", for: app)
        expectEqual(config.remembered["a"], "remembered")
        expectEqual(config.target(for: "a"), "fixed")
        expectEqual(config.target(for: "a", available: ["default", "remembered"]), "fixed")
    }

    func testRememberAndDefaultPolicies() {
        var config = Configuration()
        config.defaultSourceID = "default"
        config.remembered["a"] = "previous"
        expectEqual(config.target(for: "a"), "previous")
        expectEqual(config.target(for: "b"), "default")
        config.rememberUnconfigured = false
        expectEqual(config.target(for: "a"), "default")
        config.rules = [app]
        config.remember("explicit", for: app)
        expectEqual(config.target(for: "a"), "explicit")
        config.rules[0].policy = .globalDefault
        config.rememberUnconfigured = true
        config.remember("temporary", for: app)
        expectEqual(config.remembered["a"], "explicit")
        expectEqual(config.target(for: "a"), "default")
        config.defaultSourceID = nil
        expectNil(config.target(for: "a"))
    }

    func testAutomaticRulesFollowUnconfiguredPreference() {
        var config = Configuration()
        config.defaultSourceID = "en"
        config.remember("zh", for: app)
        expectEqual(config.rules, [AppRule(id: "a", name: "A", path: app.path, policy: .automatic)])
        expectEqual(config.target(for: "a"), "zh")
        config.rememberUnconfigured = false
        config.remember("ja", for: app)
        config.remember("ja", for: AppRule(id: "b", name: "B"))
        expectEqual(config.target(for: "a"), "en")
        expectEqual(config.remembered, ["a": "zh"])
        expectEqual(config.rules.count, 1)
        config.rememberUnconfigured = true
        expectEqual(config.target(for: "a"), "zh")
        config.remember("ja", for: app)
        expectEqual(config.target(for: "a"), "ja")
        expectEqual(config.rules.count, 1)
    }

    func testRemoveRuleClearsOnlyItsMemory() {
        var config = Configuration()
        config.rules = [app]
        config.remember("zh", for: app)
        config.remember("en", for: AppRule(id: "b", name: "B"))
        config.removeRule(for: "a")
        expectEqual(config.rules.map(\.id), ["b"])
        expectEqual(config.remembered, ["b": "en"])
        expectNil(config.target(for: "a"))
    }

    func testForgetKeepsExplicitAndAutomaticRules() {
        var config = Configuration()
        config.defaultSourceID = "default"
        config.rules = [app]
        config.remember("zh", for: app)
        config.remember("en", for: AppRule(id: "b", name: "B"))
        let originalRules = config.rules
        config.forget(for: "a")
        expectEqual(config.target(for: "a"), "default")
        expectEqual(config.remembered, ["b": "en"])
        config.forget(for: "b")
        expectEqual(config.rules, originalRules)
        expect(config.remembered.isEmpty)
    }

    func testMissingRememberedSourceUsesDefaultUntilAvailable() {
        var config = Configuration()
        config.remember("zh", for: app)
        expectNil(config.target(for: "a", available: ["en"]))
        config.defaultSourceID = "en"
        var state = SwitchState()
        let fallback = state.activate(pid: 1, bundleID: "a", configuration: config, available: ["en"], now: 0)
        expectEqual(fallback?.sourceID, "en")
        let restored = state.activate(pid: 1, bundleID: "a", configuration: config, available: ["zh", "en"], now: 1)
        expectEqual(restored?.sourceID, "zh")
    }

    func testRapidActivationCancelsOldRequest() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        var state = SwitchState()
        let a = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        let b = try require(state.activate(pid: 2, bundleID: "b", configuration: config, now: 0.1))
        expectFalse(state.isCurrent(a, frontmostPID: 1))
        expectFalse(state.isCurrent(b, frontmostPID: 1))
        expect(state.isCurrent(b, frontmostPID: 2))
        let nextA = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0.2))
        expectFalse(state.isCurrent(a, frontmostPID: 1))
        expectNil(state.retry(a))
        state.finish(a, lastSelection: 1)
        state.finish(b, lastSelection: 1)
        expect(state.isCurrent(nextA, frontmostPID: 1))
    }

    func testProgrammaticChangeCannotBecomeMemory() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        var state = SwitchState()
        let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        expectEqual(state.sourceChange(from: "zh", to: "en", bundleID: "a", frontmostPID: 1, now: 1, interactionAge: 0.05), .ignore)
        state.finish(request, lastSelection: 1)
        expectEqual(state.sourceChange(from: "zh", to: "en", bundleID: "a", frontmostPID: 1, now: 1.1, interactionAge: 0.05), .confirmed)
        expectEqual(state.sourceChange(from: "en", to: "en", bundleID: "a", frontmostPID: 1, now: 2, interactionAge: 0.05), .ignore)
        expectEqual(state.sourceChange(from: nil, to: "en", bundleID: "a", frontmostPID: 1, now: 2, interactionAge: 0.05), .ignore)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "b", frontmostPID: 1, now: 2, interactionAge: 0.05), .ignore)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 2, now: 2, interactionAge: 0.05), .ignore)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 2, interactionAge: 0.05), .manual)
    }

    func testPauseAndOwnWindowInvalidateWork() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        config.remember("zh", for: app)
        var state = SwitchState()
        let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        config.paused = true
        expectNil(state.activate(pid: 1, bundleID: "a", configuration: config, now: 1))
        expectFalse(state.isCurrent(request, frontmostPID: 1))
        let paused = config
        config.remember("en", for: app)
        config.remember("en", for: AppRule(id: "b", name: "B"))
        expectEqual(config, paused)
        config.paused = false
        let resumed = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 2))
        expectEqual(resumed.sourceID, "zh")
        expectNil(state.activate(pid: nil, bundleID: nil, configuration: config, now: 3))
        expectFalse(state.isCurrent(resumed, frontmostPID: 1))
    }

    func testRetryBudgetIsBoundedAndIndependentPerActivation() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        var state = SwitchState()
        var request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        for expected in [2, 1, 0] {
            let previous = request
            request = try require(state.retry(previous))
            expectEqual(request.retriesLeft, expected)
            expectNil(state.retry(previous))
            state.finish(previous, lastSelection: 0.1)
            expect(state.isCurrent(request, frontmostPID: 1))
        }
        expectNil(state.retry(request))
        expectEqual(state.activate(pid: 2, bundleID: "b", configuration: config, now: 1)?.retriesLeft, 3)
    }

    func testSameTargetStillNeedsVerificationOnActivation() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        var state = SwitchState()
        let first = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        state.finish(first, lastSelection: 0.15)
        let second = try require(state.activate(pid: 2, bundleID: "b", configuration: config, now: 1))
        expectEqual(second.sourceID, first.sourceID)
        expect(state.isCurrent(second, frontmostPID: 2))
        expectEqual(second.verifyAt, 1.5)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "b", frontmostPID: 2, now: 1.42, interactionAge: 0.05), .ignore)
        state.finish(second, lastSelection: nil)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "b", frontmostPID: 2, now: 1.51, interactionAge: 0.05), .manual)
    }

    func testLateCorrectionDoesNotExtendTheVerificationDeadline() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        var state = SwitchState()
        let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        expectEqual(request.verifyAt, 0.5)
        let retry = try require(state.retry(request))
        expectEqual(retry.verifyAt, request.verifyAt)
        state.finish(retry, lastSelection: 0.5)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 0.70, interactionAge: 0.05), .ignore)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 0.76, interactionAge: 0.05), .manual)
        config.rules = [AppRule(id: "a", name: "A", policy: .fixed, inputSourceID: "en")]
        let fixed = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 1))
        expectEqual(fixed.verifyAt, 1.7)
    }

    func testDelayedVerificationYieldsOnlyToPostDeadlineGestures() throws {
        var config = Configuration()
        config.rules = [AppRule(id: "a", name: "A", policy: .fixed, inputSourceID: "en")]
        var state = SwitchState()
        let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        func change(_ now: TimeInterval, age: TimeInterval) -> SwitchState.SourceChange {
            state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: now, interactionAge: age)
        }
        expectEqual(change(0.8, age: 0.02), .ignore)
        state.awaitVerification(request, lastSelection: 0.61)
        expectEqual(change(0.83, age: 0.02), .ignore)
        expectEqual(change(0.91, age: 0.20), .ignore)
        expectEqual(change(0.91, age: .infinity), .ignore)
        expect(state.isCurrent(request, frontmostPID: 1))
        expectEqual(change(0.91, age: 0.02), .manual)
        expectFalse(state.isCurrent(request, frontmostPID: 1))
        expectNil(state.retry(request))
    }

    func testKeepCurrentStillAllowsLearningAfterActivation() {
        var state = SwitchState()
        expectNil(state.activate(pid: 1, bundleID: "a", configuration: Configuration(), now: 0))
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 0.1, interactionAge: 0.05), .ignore)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 1, interactionAge: 0.05), .manual)
    }

    func testQuietRestoreCorrectsOnceAndExpires() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        // At 700 ms the last selection's 250 ms memory cooldown still applies.
        for time in [0.700, 0.761, 1.944] {
            var state = SwitchState()
            let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
            state.finish(request, lastSelection: 0.5)
            let action = state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1,
                                            now: time, interactionAge: .infinity)
            guard case .restore(let correction) = action else { expect(false); return }
            expectEqual(correction.sourceID, "en")
            expect(state.isCurrent(correction, frontmostPID: 1))
            let retry = try require(state.retry(correction))
            expectFalse(state.isCurrent(correction, frontmostPID: 1))
            expectEqual(retry.sourceID, correction.sourceID)
            expectEqual(retry.verifyAt, correction.verifyAt)
            expectNil(state.retry(retry))
            state.finish(retry, lastSelection: time + 0.2)
            expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1,
                                           now: time + 0.5, interactionAge: .infinity), .ignore)
            expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1,
                                           now: 2.5, interactionAge: .infinity), .manual)
        }
    }

    func testLateTargetConfirmedAndManualOverridePreserved() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        var state = SwitchState()
        let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        state.finish(request, lastSelection: 0.4)
        expectEqual(state.sourceChange(from: "zh", to: "en", bundleID: "a", frontmostPID: 1,
                                       now: 1.944, interactionAge: 0.02), .confirmed)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1,
                                       now: 2, interactionAge: 0.05), .manual)
        expectEqual(state.sourceChange(from: "zh", to: "en", bundleID: "a", frontmostPID: 1,
                                       now: 2.4, interactionAge: .infinity), .manual)
    }

    func testSwitchingAppsCancelsLateRestore() throws {
        var config = Configuration()
        config.remember("en", for: app)
        var state = SwitchState()
        let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        state.finish(request, lastSelection: nil)
        let action = state.sourceChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1,
                                        now: 0.9, interactionAge: 0.9)
        guard case .restore(let correction) = action else { expect(false); return }
        expectNil(state.activate(pid: 2, bundleID: "b", configuration: config, now: 1))
        expectFalse(state.isCurrent(correction, frontmostPID: 1))
        state.finish(correction, lastSelection: 2)
        expectEqual(state.sourceChange(from: "en", to: "zh", bundleID: "b", frontmostPID: 2,
                                       now: 1.4, interactionAge: .infinity), .manual)
    }

    func testConfigurationRoundTripAndCorruptionPreserved() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = folder.appendingPathComponent("config.json")
        defer { try? FileManager.default.removeItem(at: folder) }
        try expectEqual(try ConfigurationFile.load(url), Configuration())
        var config = Configuration()
        config.defaultSourceID = "en"
        config.remember("zh", for: app)
        try ConfigurationFile.save(config, to: url)
        try expectEqual(try ConfigurationFile.load(url), config)
        let broken = Data("not json".utf8)
        try broken.write(to: url)
        expectThrows(try ConfigurationFile.load(url))
        try expectEqual(try Data(contentsOf: url), broken)
    }

    func testSnapshotTracksSuccessiveSavesAndExternalChanges() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let missing = try ConfigurationFile.read(url)
        var config = missing.configuration
        config.remember("zh", for: app)
        let first = try ConfigurationFile.save(config, to: url, replacing: missing)
        expectEqual(first.configuration, config)
        config.paused = true
        let second = try ConfigurationFile.save(config, to: url, replacing: first)
        try expectEqual(try ConfigurationFile.load(url), config)

        func expectConflict(_ snapshot: ConfigurationFile.Snapshot) throws {
            do {
                try ConfigurationFile.save(Configuration(), to: url, replacing: snapshot)
                expect(false)
            } catch ConfigurationError.changedOnDisk {}
        }

        let saved = try Data(contentsOf: url)
        try expectConflict(missing)
        try expectConflict(first)
        try expectEqual(try Data(contentsOf: url), saved)
        for external in [try JSONEncoder().encode(first.configuration), saved + Data([0x0A]), Data()] {
            try external.write(to: url)
            try expectConflict(second)
            try expectEqual(try Data(contentsOf: url), external)
        }
        try FileManager.default.removeItem(at: url)
        try expectConflict(second)
        expectFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testSnapshotPreservesReadErrors() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let missing = try ConfigurationFile.read(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        do {
            try ConfigurationFile.save(Configuration(), to: url, replacing: missing)
            expect(false)
        } catch is CocoaError {}
    }

    func testEmptyAppIDCannotBeRemembered() {
        var config = Configuration()
        config.remember("zh", for: AppRule(id: "", name: "A"))
        expectEqual(config, Configuration())
    }

    func testLegacyRememberEntriesRemainExplicit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let legacy = Data("""
            {"schemaVersion":1,"paused":false,"rememberUnconfigured":false,"defaultSourceID":"en",
             "rules":[{"id":"a","name":"A","path":"/Applications/A.app","policy":"remember"}],
             "remembered":{"a":"zh"}}
            """.utf8)
        try legacy.write(to: url)
        let original = try ConfigurationFile.read(url)
        let config = original.configuration
        expectEqual(config.schemaVersion, Configuration.currentVersion)
        expectEqual(config.rules, [app])
        expectFalse(config.rememberUnconfigured)
        expectEqual(config.target(for: "a"), "zh")
        expectEqual(config.target(for: "b"), "en")
        try expectEqual(try Data(contentsOf: url), legacy)
        try ConfigurationFile.save(config, to: url, replacing: original)
        let saved = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: url))
        expectEqual(saved, config)
    }

    func testInvalidRulesAreNotSilentlyOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        for rules in [[app, app], [AppRule(id: "", name: "A")],
                      [AppRule(id: "a", name: "A", policy: .fixed)],
                      [AppRule(id: "a", name: "A", policy: .fixed, inputSourceID: "")]] {
            var config = Configuration()
            config.rules = rules
            try ConfigurationFile.save(Configuration(), to: url)
            expectThrows(try ConfigurationFile.save(config, to: url))
            try expectEqual(try ConfigurationFile.load(url), Configuration())
            let data = try JSONEncoder().encode(config)
            try data.write(to: url)
            expectThrows(try ConfigurationFile.load(url))
            try expectEqual(try Data(contentsOf: url), data)
        }
    }

    func testFutureSchemaIsNotSilentlyOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let future = Data("""
            {"schemaVersion":\(Configuration.currentVersion + 1),"paused":false,
             "rememberUnconfigured":true,"rules":[],"remembered":{}}
            """.utf8)
        try future.write(to: url)
        expectThrows(try ConfigurationFile.load(url))
        try expectEqual(try Data(contentsOf: url), future)
    }
}
