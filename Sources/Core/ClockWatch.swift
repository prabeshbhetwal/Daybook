import Foundation

/// The Mac's clocks, read together. Sessions are written in wall time, which
/// the person, the network or a flat battery can move. The other two only run
/// forward, and one of them stops while the Mac sleeps.
struct ClockReading: Equatable {
    var wall: Date
    /// Seconds that also pass while the Mac sleeps.
    var steady: TimeInterval
    /// Seconds that stop while the Mac sleeps.
    var awake: TimeInterval

    static func current(wall: Date) -> ClockReading {
        ClockReading(wall: wall,
                     steady: TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9,
                     awake: TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1e9)
    }
}

/// Compares each tick's clocks with the last one's, and finds the two things no
/// notice is sure to say: the wall clock was changed, or the Mac slept.
struct ClockWatch {
    struct Jump: Equatable {
        /// How far the wall clock was moved; 0 when it was not.
        var moved: TimeInterval
        /// The last tick, in the wall clock's present terms.
        var lastSeen: Date
        var slept: Bool
    }

    /// Smaller steps are the network keeping the clock right.
    static let smallestMove: TimeInterval = 30
    static let smallestSleep: TimeInterval = 60

    private var last: ClockReading?

    /// A notice has already told of the absence, so the next reading starts
    /// afresh and never tells of it twice.
    mutating func forget() { last = nil }

    mutating func read(_ reading: ClockReading) -> Jump? {
        defer { last = reading }
        guard let last else { return nil }
        let passed = reading.steady - last.steady
        let off = reading.wall.timeIntervalSince(last.wall) - passed
        let moved = abs(off) >= Self.smallestMove ? off : 0
        let slept = passed - (reading.awake - last.awake) >= Self.smallestSleep
        guard moved != 0 || slept else { return nil }
        return Jump(moved: moved, lastSeen: last.wall.addingTimeInterval(moved), slept: slept)
    }
}
