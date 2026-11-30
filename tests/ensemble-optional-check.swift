import Foundation

struct CoreDown: Error {}
struct EnsembleDown: Error {}

@main
struct EnsembleOptionalCheck {
    static func main() {
        func check(_ condition: Bool, _ message: String) {
            if !condition {
                fputs("FAIL \(message)\n", stderr)
                exit(1)
            }
        }
        let suite = "ensemble-optional-check"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let backoff = EnsembleBackoff(defaults: defaults)
        let now = Date(timeIntervalSince1970: 1_750_000_000) // 2025-06-15 15:06:40 UTC

        // Selection: core ok + ensemble failed => core bundle, unavailable, no throw.
        do {
            let r = try ForecastSelection.choose(
                core: Result<String, Error>.success("core"),
                ensemble: Result<String, Error>.failure(EnsembleDown())
            )
            check(r.bundle == "core" && r.status == .unavailable, "core used when ensemble fails")
        } catch { check(false, "ensemble failure must not throw") }

        // Core ok + ensemble skipped (backoff) => same degraded path.
        do {
            let r = try ForecastSelection.choose(
                core: Result<String, Error>.success("core"),
                ensemble: Result<String, Error>.failure(EnsembleSkipReason.backoff)
            )
            check(r.status == .unavailable, "skipped ensemble is unavailable")
        } catch { check(false, "skipped ensemble must not throw") }

        // Core failed + ensemble ok => use the ensemble. It is a complete forecast.
        do {
            let r = try ForecastSelection.choose(
                core: Result<String, Error>.failure(CoreDown()),
                ensemble: Result<String, Error>.success("ensemble")
            )
            check(r.bundle == "ensemble" && r.status == .available, "ensemble used when core fails")
        } catch { check(false, "ensemble success must not throw when core failed") }

        // Both failed => throws the core error.
        do {
            _ = try ForecastSelection.choose(
                core: Result<String, Error>.failure(CoreDown()),
                ensemble: Result<String, Error>.failure(EnsembleDown())
            )
            check(false, "both failed must throw")
        } catch { check(error is CoreDown, "core error is propagated when both fail") }

        // Both ok => ensemble bundle.
        do {
            let r = try ForecastSelection.choose(
                core: Result<String, Error>.success("core"),
                ensemble: Result<String, Error>.success("ensemble")
            )
            check(r.bundle == "ensemble" && r.status == .available, "ensemble preferred")
        } catch { check(false, "both ok must not throw") }

        // Backoff: nothing stored => not skipped.
        check(!backoff.shouldSkip(now: now), "fresh store does not skip")

        // Daily-cap 429 => next UTC midnight (+ buffer), not a minute.
        let until = backoff.recordRateLimit(body: "Daily API request limit exceeded. Please try again tomorrow.", retryAfter: "60", now: now)
        let midnight = Date(timeIntervalSince1970: 1_750_032_000) // 2025-06-16 00:00:00 UTC
        check(until == midnight.addingTimeInterval(EnsembleBackoff.midnightBuffer), "daily cap waits for UTC midnight")
        check(until.timeIntervalSince(now) > 3600, "daily cap is not a short retry")
        check(backoff.shouldSkip(now: now), "skip right after 429")
        check(backoff.shouldSkip(now: until.addingTimeInterval(-1)), "skip until the deadline")
        check(!backoff.shouldSkip(now: until), "no skip at the deadline")
        check(!backoff.shouldSkip(now: until.addingTimeInterval(10)), "no skip after expiry")

        // The deadline persists across instances (a relaunch reads the same store).
        let relaunched = EnsembleBackoff(defaults: defaults)
        check(relaunched.shouldSkip(now: now), "deadline survives a new instance")
        // Another host keeps its own deadline.
        check(!EnsembleBackoff(defaults: defaults, host: "api.open-meteo.com").shouldSkip(now: now), "other hosts are unaffected")

        // A transient failure never shortens a stored daily-cap deadline.
        backoff.recordFailure(now: now)
        check(backoff.deadline() == until, "transient failure keeps the longer deadline")

        backoff.clear()
        check(!backoff.shouldSkip(now: now), "clear removes the deadline")

        // Transient failure => short backoff.
        let short = backoff.recordFailure(now: now)
        check(short.timeIntervalSince(now) == EnsembleBackoff.transientBackoff, "transient backoff is short")

        // Short Retry-After without a daily-cap body is honored.
        let honored = EnsembleBackoff.rateLimitDeadline(body: "Too many requests", retryAfter: "30", now: now)
        check(honored == now.addingTimeInterval(30), "short Retry-After honored")
        // Missing or long Retry-After => UTC midnight.
        let missing = EnsembleBackoff.rateLimitDeadline(body: "Too many requests", retryAfter: nil, now: now)
        check(missing == midnight.addingTimeInterval(EnsembleBackoff.midnightBuffer), "missing Retry-After waits for midnight")
        let long = EnsembleBackoff.rateLimitDeadline(body: nil, retryAfter: "7200", now: now)
        check(long == missing, "long Retry-After waits for midnight")
        // Exactly at midnight rolls to the following day.
        check(EnsembleBackoff.nextUTCMidnight(after: midnight) == midnight.addingTimeInterval(86_400), "midnight rolls forward")

        defaults.removePersistentDomain(forName: suite)
        print("ok")
    }
}
