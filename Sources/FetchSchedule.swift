import Foundation

/// When Burndown may ask Claude's usage service for fresh numbers. Foundation-pure, so
/// `run-fetchschedule-tests.sh` compiles the real rule.
///
/// The rule used to be spread over three places that did not know about each other: the live loop
/// in main.swift (which ticks every 2 seconds while tokens flow), a fixed 20 second floor in the
/// engine, and the 429 retry. The floor was the only thing between the 2 second tick and the
/// service, so a user who chose "Refresh every 1m" was polling every 20 seconds whenever a chat was
/// burning, and about one request in seven came back 429. The retry then went out on top of the
/// ordinary ticks rather than in place of one.
///
/// One rule now: an automatic fetch goes out no sooner than the user's own interval after the
/// previous fetch, and no sooner than the end of a 429 backoff. Only a fetch the user asked for
/// by hand (`force`) skips it.
enum FetchSchedule {
    /// The service rate-limits hard, so nothing automatic goes faster than this, whatever the
    /// setting says. "Refresh every 2s / 5s / 10s" still speeds up the local readings.
    static let hardFloor: TimeInterval = 20
    /// A remembered 429 is only worth resuming while it is recent. A quiet gap this long starts
    /// the ladder over instead of making the first fresh 429 cost minutes.
    static let rateLimitMemory: TimeInterval = 900
    static let maxBackoffStep = 3

    /// Seconds that must pass between two automatic fetches, for a "Refresh every" setting.
    static func minInterval(refreshSeconds: Int) -> TimeInterval {
        max(hardFloor, TimeInterval(refreshSeconds))
    }

    /// The wait that applies after the previous fetch, given how it ended.
    ///
    /// A fetch that FAILED for a reason other than a rate limit (no network, a timeout, a server
    /// error) brought nothing back, so making the reader wait out a whole "5m" interval for the
    /// next try would leave the card on "offline" for five minutes after a blip. Such a failure is
    /// retried at the floor, which is what every fetch used to wait before this file existed. A
    /// rate limit is not that case: it has its own ladder, and the full interval still applies.
    static func wait(after lastFailed: Bool, interval: TimeInterval) -> TimeInterval {
        lastFailed ? min(interval, hardFloor) : interval
    }

    /// The earliest moment an automatic fetch may go out.
    static func nextAllowed(lastFetch: Date, interval: TimeInterval, backoffUntil: Date?) -> Date {
        let byInterval = lastFetch.addingTimeInterval(interval)
        guard let backoffUntil else { return byInterval }
        return max(byInterval, backoffUntil)
    }

    /// Whether a fetch may go out now. `force` is a fetch the user asked for by hand.
    static func mayFetch(now: Date, lastFetch: Date, interval: TimeInterval,
                         backoffUntil: Date?, force: Bool) -> Bool {
        force || now >= nextAllowed(lastFetch: lastFetch, interval: interval, backoffUntil: backoffUntil)
    }

    /// How long the live loop should wait before a tick can fetch again; 0 when it already can.
    /// A backoff is left out on purpose: the engine books its own retry for the moment one ends.
    static func waitForInterval(now: Date, lastFetch: Date, interval: TimeInterval) -> TimeInterval {
        max(0, lastFetch.addingTimeInterval(interval).timeIntervalSince(now))
    }

    /// The backoff step for a 429 arriving at `now`: one up from the previous step while the last
    /// 429 is recent, back to the bottom of the ladder otherwise.
    static func backoffStep(previous: Int, lastRateLimitAt: Date?, now: Date) -> Int {
        let recent = lastRateLimitAt.map { now.timeIntervalSince($0) <= rateLimitMemory } ?? false
        return recent ? min(previous + 1, maxBackoffStep) : 1
    }

    /// The ladder: 30, 60, 120 seconds.
    static func backoffDelay(step: Int) -> TimeInterval {
        30.0 * pow(2.0, Double(min(max(step, 1), maxBackoffStep) - 1))
    }

    /// When to try again after a 429 that arrived at `now`, for a fetch that went out at
    /// `lastFetch`. The retry REPLACES the next scheduled fetch: it waits out the ladder, and it
    /// also never comes sooner than the user's interval would have allowed the next fetch anyway.
    static func retryAt(now: Date, lastFetch: Date, interval: TimeInterval, step: Int) -> Date {
        max(now.addingTimeInterval(backoffDelay(step: step)), lastFetch.addingTimeInterval(interval))
    }

    // MARK: Sign-ins that cannot work

    // A fetch with no usable sign-in fails, and a failed fetch is retried at the floor, every 20
    // seconds. Each retry used to go through the whole sign-in ladder again: post the saved refresh
    // token (which the service had already rejected as expired), then read Claude Code's
    // credential, which starts a helper process to ask the Keychain. Measured on a Mac whose saved
    // sign-in had expired that morning: about 180 rounds an hour, each one a network request, a
    // process launch and five lines in the diagnostic log, for an answer that could not change.
    // The two rules below stop the repeats. The fetch itself keeps its cadence; a fetch the user
    // asks for by hand (`forced`) always tries everything.

    /// How long a refresh token the service rejected as invalid is left alone. Such a token does
    /// not come back to life, so in practice this ends when the user signs in again (a new token
    /// is a different token and is tried at once). The hourly retry only covers a wrong rejection.
    static let rejectedRefreshRetry: TimeInterval = 3600

    /// Whether to post a refresh token that the service rejected as invalid at `rejectedAt`.
    static func mayRetryRejectedRefresh(now: Date, rejectedAt: Date, forced: Bool) -> Bool {
        // A clock that moved backwards must not strand the token: `now` before the rejection counts as due.
        forced || now < rejectedAt || now.timeIntervalSince(rejectedAt) >= rejectedRefreshRetry
    }

    /// How long to wait before reading Claude Code's credential again after it gave nothing usable.
    static let emptyBootstrapRetry: TimeInterval = 300

    /// Whether to read Claude Code's credential again after it gave nothing usable at `emptyAt`.
    /// `credentialChanged` is true when its credential file has been written since. That is what
    /// a fresh Claude Code sign-in looks like where the credential is kept in a file. On macOS it
    /// is kept in the Keychain, there is no such file, and this is never true: there the wait
    /// ends after `emptyBootstrapRetry`, or at once when the user asks for a refresh (`forced`)
    /// or opens the card or the Account window (`mayLookAgain`).
    static func mayRetryBootstrap(now: Date, emptyAt: Date, credentialChanged: Bool, forced: Bool) -> Bool {
        forced || credentialChanged || now < emptyAt || now.timeIntervalSince(emptyAt) >= emptyBootstrapRetry
    }

    /// Opening the card or the Account window while there is no usable sign-in makes the app
    /// look at Claude Code's credential again, but not more often than this (each look starts a
    /// helper process).
    static let lookAgainEvery: TimeInterval = 10

    /// Whether opening the card or the Account window at `now` should make the app look for a
    /// sign-in again. Only when the numbers are missing for want of one (`noToken`), and not
    /// within `lookAgainEvery` of the last such look.
    static func mayLookAgain(now: Date, lastLook: Date?, noToken: Bool) -> Bool {
        guard noToken else { return false }
        guard let lastLook else { return true }
        return now < lastLook || now.timeIntervalSince(lastLook) >= lookAgainEvery
    }
}
