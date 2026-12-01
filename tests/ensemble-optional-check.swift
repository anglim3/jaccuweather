import Foundation

struct CoreDown: Error {}
struct EnsembleDown: Error {}

@main
struct EnsembleOptionalCheck {
    static func main() async {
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

        await firstPaintChecks(check: check)
        print("ok")
    }

    typealias Check = @MainActor (Bool, String) -> Void

    static func sleeper(_ seconds: Double, then result: Result<String, Error>) -> Task<Result<String, Error>, Never> {
        Task.detached {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            return result
        }
    }

    static func elapsed(_ body: () async -> Void) async -> TimeInterval {
        let start = Date()
        await body()
        return Date().timeIntervalSince(start)
    }

    @MainActor static func firstPaintChecks(check: Check) async {
        let grace = 0.15
        let core = Result<String, Error>.success("core")

        // Hung ensemble: the core bundle shows after about the grace, not the hang.
        let hung = sleeper(30, then: .success("ensemble"))
        var picked: (bundle: String, status: EnsembleStatus, ensemblePending: Bool)?
        let hungTime = await elapsed {
            picked = try? await ForecastRace.firstPaint(core: core, ensemble: hung, grace: grace)
        }
        check(picked?.bundle == "core" && picked?.status == .unavailable, "hung ensemble paints the core forecast")
        check(picked?.ensemblePending == true, "hung ensemble is reported as pending")
        check(hungTime >= grace * 0.8, "grace is honored before giving up")
        check(hungTime < 1.0, "hung ensemble does not hold the first paint (\(hungTime)s)")
        // The task is left running, not cancelled, when the grace expires.
        check(!hung.isCancelled, "ensemble task is not cancelled when grace expires")

        // A late success is still readable from the same task.
        let late = sleeper(0.4, then: .success("ensemble"))
        let lateFirst = try? await ForecastRace.firstPaint(core: core, ensemble: late, grace: grace)
        check(lateFirst?.bundle == "core" && lateFirst?.ensemblePending == true, "slow ensemble misses the grace")
        if case .success(let value) = await late.value { check(value == "ensemble", "late ensemble still completes") }
        else { check(false, "late ensemble must complete") }

        // Ensemble inside the grace: preferred.
        let quick = sleeper(0.03, then: .success("ensemble"))
        let quickPick = try? await ForecastRace.firstPaint(core: core, ensemble: quick, grace: 1.0)
        check(quickPick?.bundle == "ensemble" && quickPick?.status == .available, "ensemble inside grace is preferred")
        check(quickPick?.ensemblePending == false, "nothing pending after an in-grace ensemble")

        // Ensemble inside the grace but failed: core, unavailable, not pending.
        let failing = sleeper(0.03, then: .failure(EnsembleDown()))
        let failPick = try? await ForecastRace.firstPaint(core: core, ensemble: failing, grace: 1.0)
        check(failPick?.bundle == "core" && failPick?.status == .unavailable && failPick?.ensemblePending == false,
              "fast ensemble failure uses core without waiting")

        // Already completed ensemble: no added grace delay.
        let done = sleeper(0, then: .success("ensemble"))
        _ = await done.value
        var donePick: (bundle: String, status: EnsembleStatus, ensemblePending: Bool)?
        let doneTime = await elapsed {
            donePick = try? await ForecastRace.firstPaint(core: core, ensemble: done, grace: 5.0)
        }
        check(donePick?.bundle == "ensemble" && donePick?.status == .available, "finished ensemble is preferred")
        check(doneTime < 0.5, "finished ensemble adds no grace delay (\(doneTime)s)")

        // Core failure + hung ensemble: throws after about the grace, not the hang.
        let hung2 = sleeper(30, then: .success("ensemble"))
        var threw = false
        var coreFailPicked: String?
        let failTime = await elapsed {
            do {
                coreFailPicked = try await ForecastRace.firstPaint(
                    core: Result<String, Error>.failure(CoreDown()), ensemble: hung2, grace: grace).bundle
            } catch { threw = error is CoreDown }
        }
        check(threw && coreFailPicked == nil, "core failure with no ensemble in hand throws the core error")
        check(failTime < 1.0, "core failure does not wait out a hung ensemble (\(failTime)s)")

        // Core failure + ensemble inside the grace: the ensemble is a complete forecast.
        let rescue = sleeper(0.03, then: .success("ensemble"))
        let rescued = try? await ForecastRace.firstPaint(
            core: Result<String, Error>.failure(CoreDown()), ensemble: rescue, grace: 1.0)
        check(rescued?.bundle == "ensemble", "ensemble inside grace covers a core failure")

        // wait() on a hung task returns nil; zero grace on a pending task returns nil quickly.
        let pending = sleeper(30, then: .success("ensemble"))
        let none = await ForecastRace.wait(for: pending, grace: 0.05)
        check(none == nil, "wait returns nil when the grace expires")
        check(ForecastRace.defaultGrace == 2, "default grace is two seconds")
    }
}
