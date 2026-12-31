import Foundation

/// A clock the checks move by hand, so no check depends on the build Mac's time.
final class TestClock {
    var value: Date
    init(_ start: Date) { value = start }
    func advance(_ seconds: TimeInterval) { value = value.addingTimeInterval(seconds) }
}

/// Shared assertions for self-test suites. A suite adopts it to call `expect`
/// unqualified; a suite that declares its own `expect` keeps its own.
protocol CheckSuite {}

extension CheckSuite {
    /// A synchronous check can spend its first run-loop turn processing work
    /// queued by earlier checks. Wait for a marker before starting the fixture
    /// so that work does not consume the operation's own timeout.
    @MainActor static func mainQueueReady(_ problems: inout [String]) -> Bool {
        var ready = false
        // A queued observer can post a follow-up behind the first marker.
        DispatchQueue.main.async {
            DispatchQueue.main.async { ready = true }
        }
        guard InstalledAppCatalog.turnRunLoop(until: { ready }, timeout: 30) else {
            problems.append("the main queue did not deliver the fixture's readiness marker within 30 seconds")
            return false
        }
        return true
    }

    static func expect(_ condition: @autoclosure () -> Bool,
                       _ message: @autoclosure () -> String,
                       _ problems: inout [String]) {
        if !condition() { problems.append(message()) }
    }
}
