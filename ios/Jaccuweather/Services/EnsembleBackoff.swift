import Foundation

/// Whether the optional ensemble forecast fed the screen that is showing.
enum EnsembleStatus: Equatable {
    case available
    case unavailable
}

/// Raised in place of an ensemble request that was skipped on purpose.
enum EnsembleSkipReason: Error, Equatable {
    case backoff
    case debugFailure
    case debugHang
    /// The ensemble had not finished when the first paint grace ended.
    case notReady
}

/// Persisted backoff for the Open-Meteo ensemble host. Foundation only, so a
/// standalone check can compile it. The deadline lives in UserDefaults so a
/// daily-cap 429 is not hit again on every launch.
struct EnsembleBackoff {
    static let hostName = "ensemble-api.open-meteo.com"
    /// Retry-After values up to this many seconds are honored for non-daily 429s.
    static let shortRetryLimit: TimeInterval = 600
    /// Added after UTC midnight so the new day's quota has reset.
    static let midnightBuffer: TimeInterval = 120
    /// Backoff for timeouts, decode failures, and server errors.
    static let transientBackoff: TimeInterval = 300

    let defaults: UserDefaults
    let host: String

    init(defaults: UserDefaults = .standard, host: String = EnsembleBackoff.hostName) {
        self.defaults = defaults
        self.host = host
    }

    private var key: String { "ensembleBackoffUntil.\(host)" }

    /// The stored deadline, if any.
    func deadline() -> Date? {
        guard let seconds = defaults.object(forKey: key) as? Double else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// True while the stored deadline is in the future.
    func shouldSkip(now: Date = Date()) -> Bool {
        guard let until = deadline() else { return false }
        return until > now
    }

    /// Records a 429. Returns the deadline that was stored.
    @discardableResult
    func recordRateLimit(body: String?, retryAfter: String?, now: Date = Date()) -> Date {
        let until = Self.rateLimitDeadline(body: body, retryAfter: retryAfter, now: now)
        store(until)
        return until
    }

    /// Records any other ensemble failure with a short backoff. Never shortens a stored 429 deadline.
    @discardableResult
    func recordFailure(now: Date = Date()) -> Date {
        let until = now.addingTimeInterval(Self.transientBackoff)
        if let existing = deadline(), existing > until { return existing }
        store(until)
        return until
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }

    private func store(_ date: Date) {
        defaults.set(date.timeIntervalSince1970, forKey: key)
    }

    static func isDailyCap(body: String?) -> Bool {
        guard let text = body?.lowercased() else { return false }
        return text.contains("tomorrow") || text.contains("daily")
    }

    static func nextUTCMidnight(after now: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? TimeZone(secondsFromGMT: 0)!
        let start = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(86_400)
    }

    /// A daily cap, or a 429 with a missing or long Retry-After, waits for the next UTC
    /// midnight. A short Retry-After on a non-daily 429 is honored as given.
    static func rateLimitDeadline(body: String?, retryAfter: String?, now: Date) -> Date {
        let midnight = nextUTCMidnight(after: now).addingTimeInterval(midnightBuffer)
        if isDailyCap(body: body) { return midnight }
        guard let raw = retryAfter?.trimmingCharacters(in: .whitespaces),
              let seconds = Double(raw), seconds.isFinite, seconds > 0,
              seconds <= shortRetryLimit else { return midnight }
        return now.addingTimeInterval(max(seconds, 1))
    }
}

/// Core forecast is required; the ensemble only improves it when it loads.
enum ForecastSelection {
    /// Picks the bundle to show. Prefers the ensemble when it loaded. Throws
    /// only when both the core forecast and the ensemble failed.
    static func choose<Value>(
        core: Result<Value, Error>,
        ensemble: Result<Value, Error>
    ) throws -> (bundle: Value, status: EnsembleStatus) {
        if case .success(let averaged) = ensemble {
            return (averaged, .available)
        }
        return (try core.get(), .unavailable)
    }
}

/// Lets the first screen paint without waiting for a slow ensemble. The ensemble
/// runs in an unstructured task that this code never cancels, so it can finish
/// later and upgrade the screen.
enum ForecastRace {
    /// How long the first paint waits for the ensemble once the core forecast is ready.
    static let defaultGrace: TimeInterval = 2

    /// Returns the ensemble result if it finishes within `grace`, otherwise nil.
    /// An already finished task returns at once. The task is left running when the
    /// grace expires.
    static func wait<Value: Sendable>(
        for task: Task<Result<Value, Error>, Never>,
        grace: TimeInterval
    ) async -> Result<Value, Error>? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<Value, Error>?, Never>) in
            let gate = Gate<Result<Value, Error>>(continuation)
            let timer = Task {
                let nanos = UInt64(max(grace, 0) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
                gate.finish(nil)
            }
            Task {
                let result = await task.value
                gate.finish(result)
                timer.cancel()
            }
        }
    }

    /// Picks the first-paint bundle. The core forecast is required. The ensemble gets
    /// `grace` to finish; `ensemblePending` is true when it did not and is still running.
    static func firstPaint<Value: Sendable>(
        core: Result<Value, Error>,
        ensemble: Task<Result<Value, Error>, Never>,
        grace: TimeInterval
    ) async throws -> (bundle: Value, status: EnsembleStatus, ensemblePending: Bool) {
        let early = await wait(for: ensemble, grace: grace)
        let result: Result<Value, Error> = early ?? .failure(EnsembleSkipReason.notReady)
        let picked = try ForecastSelection.choose(core: core, ensemble: result)
        return (picked.bundle, picked.status, early == nil)
    }

    /// Resumes its continuation exactly once, from whichever side finishes first.
    private final class Gate<Output>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Output?, Never>?

        init(_ continuation: CheckedContinuation<Output?, Never>) {
            self.continuation = continuation
        }

        func finish(_ value: Output?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
}
