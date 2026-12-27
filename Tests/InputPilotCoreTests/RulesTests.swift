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
        expectFalse(state.isManualChange(from: "zh", to: "en", bundleID: "a", frontmostPID: 1, now: 1))
        state.finish(request, lastSelection: 1)
        expectFalse(state.isManualChange(from: "zh", to: "en", bundleID: "a", frontmostPID: 1, now: 1.1))
        expectFalse(state.isManualChange(from: "en", to: "en", bundleID: "a", frontmostPID: 1, now: 2))
        expectFalse(state.isManualChange(from: nil, to: "en", bundleID: "a", frontmostPID: 1, now: 2))
        expectFalse(state.isManualChange(from: "en", to: "zh", bundleID: "b", frontmostPID: 1, now: 2))
        expectFalse(state.isManualChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 2, now: 2))
        expect(state.isManualChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 2))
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
        expectEqual(second.verifyAt, 1.35)
        state.finish(second, lastSelection: nil)
        expectFalse(state.isManualChange(from: "en", to: "zh", bundleID: "b", frontmostPID: 2, now: 1.32))
        expect(state.isManualChange(from: "en", to: "zh", bundleID: "b", frontmostPID: 2, now: 1.4))
    }

    func testLateCorrectionDoesNotExtendTheVerificationDeadline() throws {
        var config = Configuration()
        config.defaultSourceID = "en"
        var state = SwitchState()
        let request = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 0))
        expectEqual(request.verifyAt, 0.35)
        let retry = try require(state.retry(request))
        expectEqual(retry.verifyAt, request.verifyAt)
        state.finish(retry, lastSelection: 0.35)
        expectFalse(state.isManualChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 0.55))
        expect(state.isManualChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 0.61))
        config.rules = [AppRule(id: "a", name: "A", policy: .fixed, inputSourceID: "en")]
        let fixed = try require(state.activate(pid: 1, bundleID: "a", configuration: config, now: 1))
        expectEqual(fixed.verifyAt, 1.45)
    }

    func testKeepCurrentStillAllowsLearningAfterActivation() {
        var state = SwitchState()
        expectNil(state.activate(pid: 1, bundleID: "a", configuration: Configuration(), now: 0))
        expectFalse(state.isManualChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 0.1))
        expect(state.isManualChange(from: "en", to: "zh", bundleID: "a", frontmostPID: 1, now: 1))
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

    func testLegacyRememberEntriesRemainExplicit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let legacy = Data("""
            {"schemaVersion":1,"paused":false,"rememberUnconfigured":false,"defaultSourceID":"en",
             "rules":[{"id":"a","name":"A","path":"/Applications/A.app","policy":"remember"}],
             "remembered":{"a":"zh"}}
            """.utf8)
        try legacy.write(to: url)
        let config = try ConfigurationFile.load(url)
        expectEqual(config.schemaVersion, Configuration.currentVersion)
        expectEqual(config.rules, [app])
        expectFalse(config.rememberUnconfigured)
        expectEqual(config.target(for: "a"), "zh")
        expectEqual(config.target(for: "b"), "en")
        try expectEqual(try Data(contentsOf: url), legacy)
        try ConfigurationFile.save(config, to: url)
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
