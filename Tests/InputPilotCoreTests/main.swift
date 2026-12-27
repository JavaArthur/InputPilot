import Foundation

var failures = 0
private struct MissingValue: Error {
    let file: StaticString
    let line: UInt
}
func require<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) throws -> T {
    guard let value else { throw MissingValue(file: file, line: line) }
    return value
}
func expect(_ expression: @autoclosure () -> Bool, file: StaticString = #file, line: UInt = #line) {
    if !expression() { failures += 1; print("FAIL \(file):\(line)") }
}
func expectFalse(_ expression: @autoclosure () -> Bool, file: StaticString = #file, line: UInt = #line) {
    expect(!expression(), file: file, line: line)
}
func expectEqual<T: Equatable>(_ left: @autoclosure () throws -> T, _ right: @autoclosure () throws -> T,
                               file: StaticString = #file, line: UInt = #line) rethrows {
    let first = try left(), second = try right()
    if first != second { failures += 1; print("FAIL \(file):\(line): \(first) != \(second)") }
}
func expectNil<T>(_ value: @autoclosure () -> T?, file: StaticString = #file, line: UInt = #line) {
    expect(value() == nil, file: file, line: line)
}
func expectThrows<T>(_ body: @autoclosure () throws -> T, file: StaticString = #file, line: UInt = #line) {
    do { _ = try body(); failures += 1; print("FAIL expected throw \(file):\(line)") } catch {}
}
let suite = RulesTests()
let checks: [(String, () throws -> Void)] = [
    ("fixed-rule-precedence", suite.testFixedRuleWinsOverRememberedAndDefault),
    ("remember-and-default", suite.testRememberAndDefaultPolicies),
    ("automatic-rules", suite.testAutomaticRulesFollowUnconfiguredPreference),
    ("remove-rule", suite.testRemoveRuleClearsOnlyItsMemory),
    ("forget-memory", suite.testForgetKeepsExplicitAndAutomaticRules),
    ("missing-source", suite.testMissingRememberedSourceUsesDefaultUntilAvailable),
    ("rapid-activation", suite.testRapidActivationCancelsOldRequest),
    ("programmatic-memory-isolation", suite.testProgrammaticChangeCannotBecomeMemory),
    ("pause-invalidation", suite.testPauseAndOwnWindowInvalidateWork),
    ("bounded-retry", suite.testRetryBudgetIsBoundedAndIndependentPerActivation),
    ("same-target-verification", suite.testSameTargetStillNeedsVerificationOnActivation),
    ("late-correction", suite.testLateCorrectionDoesNotExtendTheVerificationDeadline),
    ("quiet-late-restore", suite.testQuietRestoreCorrectsOnceAndExpires),
    ("late-confirmation-and-override", suite.testLateTargetConfirmedAndManualOverridePreserved),
    ("cancel-late-restore", suite.testSwitchingAppsCancelsLateRestore),
    ("delayed-verification-override", suite.testDelayedVerificationYieldsOnlyToPostDeadlineGestures),
    ("keep-current", suite.testKeepCurrentStillAllowsLearningAfterActivation),
    ("persistence-corruption", suite.testConfigurationRoundTripAndCorruptionPreserved),
    ("snapshot-conflicts", suite.testSnapshotTracksSuccessiveSavesAndExternalChanges),
    ("snapshot-read-errors", suite.testSnapshotPreservesReadErrors),
    ("empty-app-id", suite.testEmptyAppIDCannotBeRemembered),
    ("legacy-schema", suite.testLegacyRememberEntriesRemainExplicit),
    ("invalid-rules", suite.testInvalidRulesAreNotSilentlyOverwritten),
    ("future-schema", suite.testFutureSchemaIsNotSilentlyOverwritten)
]
for (name, check) in checks {
    let before = failures
    do { try check() } catch { failures += 1; print("FAIL \(name): \(error)") }
    print("\(failures == before ? "PASS" : "FAIL") \(name)")
}
print("\(checks.count) checks, \(failures) failures")
exit(failures == 0 ? 0 : 1)
