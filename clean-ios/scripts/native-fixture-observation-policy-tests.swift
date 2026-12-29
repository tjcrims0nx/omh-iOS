import Foundation

// Standalone host regression executable; it neither runs XCTest nor replaces
// the real simulator gate. Compile the same policy source used by the UI test.
@main
struct FixtureObservationPolicyTests {
    static func main() {
        let timeout = URLError(.timedOut)
        let base: TimeInterval = 100
        var count = 0
        func require(_ condition: Bool, _ name: String) {
            count += 1
            guard condition else { fatalError("Fixture observation policy failed: " + name) }
        }

        for mode in ["full", "reduced"] {
            for suffix in ["-complete/waiting", "-stop/waiting", "-stop/cancelled"] {
                let path = "/__native/motion/" + mode + suffix
                var policy = FixtureObservationRetryPolicy(path: path, startedAt: base)
                require(policy.deadline == base + 18, path + " unchanged deadline")
                // Replay the observed 5s resource timeout, then a second
                // timeout; neither may extend the original 18s budget.
                require(policy.shouldRetryTimeout(timeout, at: base + 5), path + " first timeout")
                require(policy.shouldRetryTimeout(timeout, at: base + 10), path + " second timeout")
                require(!policy.shouldRetryTimeout(timeout, at: base + 11), path + " retry cap")
                require(policy.timeoutRetries == 2, path + " exact retry count")
                require(!policy.hasTime(at: base + 18), path + " no late acknowledgement")
            }
            for suffix in ["-complete/first", "-complete/finish", "-stop/first",
                           "-stop/arm", "-stop/finish", "-complete/cancelled"] {
                let path = "/__native/motion/" + mode + suffix
                var policy = FixtureObservationRetryPolicy(path: path, startedAt: base)
                require(!policy.shouldRetryTimeout(timeout, at: base + 1), path + " no replay")
                require(policy.timeoutRetries == 0, path + " no retry consumed")
            }
        }

        for path in ["/__native/release", "/__native/card/finish",
                     "/__native/motion/full-complete/waiting?extra",
                     "/__native/motion/full-stop/cancelled/",
                     "/__native/motion/other-stop/waiting",
                     "/__native/motion/full-stop/waiting/first", ""] {
            var policy = FixtureObservationRetryPolicy(path: path, startedAt: base)
            require(!policy.shouldRetryTimeout(timeout, at: base + 1), path + " exact path only")
        }

        let path = "/__native/motion/full-complete/waiting"
        var boundary = FixtureObservationRetryPolicy(path: path, startedAt: base)
        require(!boundary.shouldRetryTimeout(timeout, at: base + 18), "timeout at deadline")
        require(!boundary.shouldRetryTimeout(timeout, at: base + 19), "timeout after deadline")
        require(boundary.shouldRetryTimeout(timeout, at: base + 17.5), "timeout before deadline")
        require(!boundary.hasTime(at: base + 18), "backoff cannot start another request at the deadline")
        require(boundary.timeoutRetries == 1, "late timeouts not counted")

        let otherErrors: [URLError.Code] = [.notConnectedToInternet, .cancelled, .secureConnectionFailed,
                                             .userAuthenticationRequired, .networkConnectionLost]
        for code in otherErrors {
            var policy = FixtureObservationRetryPolicy(path: path, startedAt: base)
            require(!policy.shouldRetryTimeout(URLError(code), at: base + 1), "other transport error is terminal")
            require(policy.timeoutRetries == 0, "other error does not consume retry")
        }
        print("Fixture observation policy: \(count)/\(count) checks passed")
    }
}
