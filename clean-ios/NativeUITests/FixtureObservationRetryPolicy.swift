import Foundation

// Test-only policy for authenticated observations whose server handler only
// reads the active phase or a durably recorded cancellation. Never replay an
// ambiguous timeout for a command which releases bytes, arms, or completes.
struct FixtureObservationRetryPolicy {
    static let deadlineSeconds: TimeInterval = 18
    static let maximumTimeoutRetries = 2
    private static let observationPaths: Set<String> = Set(["full", "reduced"].flatMap { mode in
        [
            "/__native/motion/" + mode + "-complete/waiting",
            "/__native/motion/" + mode + "-stop/waiting",
            "/__native/motion/" + mode + "-stop/cancelled",
        ]
    })

    let path: String
    let deadline: TimeInterval
    private(set) var timeoutRetries = 0

    init(path: String, startedAt: TimeInterval) {
        self.path = path
        deadline = startedAt + Self.deadlineSeconds
    }

    func hasTime(at now: TimeInterval) -> Bool {
        now < deadline
    }

    mutating func shouldRetryTimeout(_ error: Error, at now: TimeInterval) -> Bool {
        guard Self.observationPaths.contains(path),
              (error as? URLError)?.code == .timedOut,
              hasTime(at: now),
              timeoutRetries < Self.maximumTimeoutRetries else { return false }
        timeoutRetries += 1
        return true
    }
}
