import AgentStudioInfrastructure
import Foundation

/// Authorization uses monotonic deadlines. Wall time supplies presentation dates only.
struct IPCApprovalClock: Sendable {
    private let currentOffset: @Sendable () -> Duration
    private let sleepUntilOffset: @Sendable (Duration) async throws -> Void

    init(_ clock: (any Clock<Duration>)?) {
        if let clock {
            self.init(source: clock)
        } else {
            let clock = ContinuousClock()
            let origin = clock.now
            self.init(
                currentOffset: { origin.duration(to: clock.now) },
                sleepUntilOffset: { deadline in
                    let remaining = max(.zero, deadline - origin.duration(to: clock.now))
                    try await AsyncDelay.taskSleep.wait(remaining)
                })
        }
    }

    private init(
        currentOffset: @escaping @Sendable () -> Duration,
        sleepUntilOffset: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.currentOffset = currentOffset
        self.sleepUntilOffset = sleepUntilOffset
    }

    private init<Source: Clock>(source: Source) where Source.Duration == Duration {
        let origin = source.now
        currentOffset = { origin.duration(to: source.now) }
        sleepUntilOffset = { deadline in
            try await source.sleep(until: origin.advanced(by: deadline), tolerance: nil)
        }
    }

    var now: Duration { currentOffset() }

    func sleep(until deadline: Duration) async throws {
        try await sleepUntilOffset(deadline)
    }
}
