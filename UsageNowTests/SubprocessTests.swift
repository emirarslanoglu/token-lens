import Foundation
import Testing
@testable import UsageNow

struct SubprocessTests {
    @Test func returnsEverythingAToolPrints() {
        let output = Subprocess.output(executable: "/bin/sh", arguments: ["-c", "head -c 300000 /dev/zero | tr '\\0' x"])
        #expect(output.count == 300_000)
    }

    /// The tool is gone, but something it started holds the pipe open.
    @Test func doesNotWaitForWhatTheToolLeftRunning() {
        let start = ContinuousClock.now
        let output = Subprocess.output(executable: "/bin/sh", arguments: ["-c", "echo done; sleep 20 &"], timeout: 1)
        #expect(output == "done\n")
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func doesNotWaitForAToolThatIgnoresBeingStopped() {
        let start = ContinuousClock.now
        _ = Subprocess.output(executable: "/bin/sh", arguments: ["-c", "trap '' TERM; while :; do sleep 1; done"], timeout: 1)
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}
