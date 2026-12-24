import Foundation
import Testing
import notify
@testable import HeadroomCLI

/// What `headroom wait --run` and `headroom tasks --watch` sleep in.
@Suite struct WaitForChangeTests {
    static let name = "com.scalexy.headroom.tests.wait"
    nonisolated(unsafe) static var broken: Int32 = 0

    /// A notification posted just as a wait ends used to reach a closed pipe, and the SIGPIPE ended the command.
    @Test func aNotificationAsTheWaitEndsIsHarmless() {
        let before = signal(SIGPIPE) { _ in WaitForChangeTests.broken += 1 }
        defer { signal(SIGPIPE, before) }
        DispatchQueue.concurrentPerform(iterations: 6) { _ in
            for pause in 0..<1500 {
                waitForChange([], notification: Self.name, timeout: 1) {
                    notify_post(Self.name)
                    usleep(UInt32(pause % 60))
                    return true
                }
            }
        }
        usleep(200_000)
        #expect(Self.broken == 0)
    }

    @Test func aNotificationEndsTheWait() async {
        func seconds(_ name: String, timeout: TimeInterval) async -> TimeInterval {
            await offPool {
                let started = Date()
                waitForChange([], notification: name, timeout: timeout)
                return Date().timeIntervalSince(started)
            }
        }
        after(0.1) { notify_post(Self.name + ".wake") }
        #expect(await seconds(Self.name + ".wake", timeout: 20) < 10)
        // Nothing posted: the whole timeout.
        #expect(await seconds(Self.name + ".idle", timeout: 0.2) >= 0.19)
    }
}
