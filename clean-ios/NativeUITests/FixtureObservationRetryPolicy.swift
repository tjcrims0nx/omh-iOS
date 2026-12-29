import Foundation

// Test-only policy for authenticated observations whose server handler only
// reads the active phase or a durably recorded cancellation. Never replay an
// ambiguous timeout for a command which releases bytes, arms, or completes.
struct FixtureObservationRetryPolicy {
    static let deadlineSeconds: TimeInterval = 18
    static let maximumTimeoutRetries = 2
    // Keep the exact read-only routes explicit. Swift 6.4.3 can exhaust
    // its type-checking budget inferring a Set from nested flatMap and +.
    private static let observationPaths: Set<String> = [
        "/__native/motion/full-complete/waiting",
        "/__native/motion/full-stop/waiting",
        "/__native/motion/full-stop/cancelled",
        "/__native/motion/reduced-complete/waiting",
        "/__native/motion/reduced-stop/waiting",
        "/__native/motion/reduced-stop/cancelled",
    ]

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
