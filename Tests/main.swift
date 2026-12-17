// Runs every test and exits non-zero when any check fails.

import Foundation

logSink = { Harness.logged.append($0) }

runMatchingTests()
runStorageTests()
runRoutingTests()
runReactionTests()
runWatchdogTests()
runMuteTests()
runBluetoothBatteryTests()
runArtTests()
runFallbackTests()
runScenarioTests()
runSettingsTests()
runLarkTests()
runHeadsetTests()
runControlsTests()

if Harness.failedTests == 0 {
    print("\(Harness.tests) tests, \(Harness.checks) checks, all passed")
    exit(0)
}
print("\(Harness.failedTests) of \(Harness.tests) tests failed")
exit(1)
