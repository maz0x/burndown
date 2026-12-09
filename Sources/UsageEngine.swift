import Foundation
import Combine
import CryptoKit

// MARK: - Model pricing
// Price, priceFor, and the pure tokenCost(...) live in Sources/Pricing.swift (headless-testable).

private struct Entry {
    let ts: Date
    let input, output, cache5m, cache1h, cacheRead: Int
    let model: SharedText
    let project: SharedText
    let session: SharedText
    /// tokenCost(...) of the fields above, worked out once when the entry is made (at the merge,
    /// from a price looked up once per model: see the model table beside the entry cache). It
    /// used to be worked out on every read, and it is read several times per entry on every
    /// refresh: the price lookup inside it (lowercase the model name, then search it) was most
    /// of what a refresh spent its time on.
    let cost: Double
    var freshTokens: Int { input + output + cache5m + cache1h }
}

/// One usage line as the parser hands it back: what the line itself says, and nothing that
/// belongs to the log it came from (its project and chat are the caller's to add).
private struct ParsedUsage {
    let ts: Date
    let input, output, cache5m, cache1h, cacheRead: Int
    let model: SharedText
    var freshTokens: Int { input + output + cache5m + cache1h }
}

private struct Block { var start: Date; var lastTs: Date; var fresh: Int = 0; var cost: Double = 0 }

// The live usage model (WindowState, ScopedLimit, SurfaceShare, ModelUse, UsageSnapshot, APIUsage) and
// the parsers that fill it live in Sources/UsageParse.swift, Foundation-pure so the headless
// parse suite compiles the real code.

private let FIVE_HOURS: TimeInterval = 5 * 3600
private let WEEK: TimeInterval = 7 * 24 * 3600

// MARK: - OAuth usage API constants
private let USAGE_URL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
private let OAUTH_BETA = "oauth-2025-04-20"
private let CLIENT_UA = "claude-code/2.0.0"   // required prefix; without it → 429s
private let KEYCHAIN_SERVICE = "Claude Code-credentials"
private let OAUTH_CLIENT_ID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"  // Claude Code public client
private let TOKEN_URL = URL(string: "https://api.anthropic.com/v1/oauth/token")!

// Task.detached requires Sendable captures. UsageEngine is main-confined by discipline: every
// mutation of its published state happens through a DispatchQueue.main hop - the exact contract
// the GCD version ran under, which dispatch closures simply never type-checked. Asserted here,
// not compiler-checked; keep the main-hop rule when touching the fetch paths.
extension UsageEngine: @unchecked Sendable {}

final class UsageEngine: ObservableObject {
    @Published var snapshot = UsageSnapshot()
    @Published var ready = false
    /// True from the moment the first read of the usage history starts until it has delivered its
    /// records. Until then `records` is empty because nothing has been read yet, not because
    /// there was no usage, and a chart that says "No usage" in that minute is saying something
    /// untrue. Never true again after the first read, and never true in a run that does not scan
    /// (previews and QA renders set `records` themselves), so only the live app's first minute
    /// changes.
    @Published private(set) var historyLoading = false
    private var historyDelivered = false
    @Published var refreshAnchor = Date()   // when the current refresh cycle started (drives the LIVE countdown)
    /// The refresh heartbeat GATE. Bumped ONLY when a refresh succeeded AND it actually
    /// changed what is displayed (a rendered numeral differs after rounding, or session/week moved
    /// at least 0.5 points), and never within 5s of the last beat. A silent refresh is silent; a
    /// failed refresh never fakes a pulse. The countdown ring refills off `refreshAnchor` regardless.
    @Published private(set) var heartbeat: Int = 0
    private var lastBeatAt: Date = .distantPast
    private var lastBeatSession: Double = -1
    private var lastBeatWeekly: Double = -1

    private func considerHeartbeat(_ s: UsageSnapshot, succeeded: Bool) {
        guard succeeded else { return }                                  // never fake a pulse on stale data
        let moved = abs(s.sessionPct - lastBeatSession) >= 0.005         // 0.5 percentage points
                 || abs(s.weeklyPct - lastBeatWeekly) >= 0.005
        let renumbered = Int((s.sessionPct * 100).rounded()) != Int((max(0, lastBeatSession) * 100).rounded())
                      || Int((s.weeklyPct * 100).rounded()) != Int((max(0, lastBeatWeekly) * 100).rounded())
        guard moved || renumbered else { return }                        // a silent refresh is silent
        guard Date().timeIntervalSince(lastBeatAt) >= OneShot.heartbeat else { return }   // the second is swallowed
        lastBeatAt = Date(); lastBeatSession = s.sessionPct; lastBeatWeekly = s.weeklyPct
        heartbeat &+= 1
    }
    @Published var refreshPeriod: Double = 30   // current effective refresh interval (adapts to activity)
    // Normalized per-call usage records (last ~30d) + the active 5h block start, feeding the
    // attribution / per-project / history / export / recap features.
    @Published var records: [UsageRecord] = [] { didSet { recordsEdits &+= 1 } }
    /// Counts every assignment to `records`, whoever makes it. The quick refresh uses it to know
    /// whether the list is still the one it built last time. Main thread only, like `records`.
    private var recordsEdits: UInt64 = 0
    /// The merge the quick refresh last built `records` from, and `recordsEdits` right after it
    /// assigned them. Main thread only.
    private var lastQuickMerge: (stamp: MergeStamp, edits: UInt64)?
    /// The blocks the quick refresh last built, and the merge they were built from. Main thread only.
    private var lastQuickBlocks: (stamp: MergeStamp, blocks: [Block])?
    @Published var activeBlockStart: Date? = nil
    @Published var apiSpend = APISpend()     // developer API account spend (separate from the subscription)
    private var lastAPIFetch = Date(timeIntervalSince1970: 0)

    private let projectsDir: URL
    private let configURL: URL
    private let cacheURL: URL          // live percentages cache (no secrets)
    private var cap = 1_000_000
    private var weeklyCap = 2_000_000
    private var liveBackoffUntil: Date? = nil   // set on 429; skip fetches until then
    private var liveBackoffStep = 0
    /// When the last 429 arrived. A backoff step remembered from an incident half an hour ago says
    /// nothing about the service now, so a quiet gap starts the ladder over instead of resuming it
    /// near the top and making the first fresh 429 cost minutes.
    private var lastRateLimitAt: Date? = nil
    /// The automatic retry booked for the moment the backoff expires. Without it the retry waited
    /// for the next poll TICK to line up with the expiry, so the numbers sat stale for minutes
    /// after the service was ready again and only a manual click brought them back.
    private var liveRetryWork: DispatchWorkItem? = nil
    private var lastLiveFetch = Date(timeIntervalSince1970: 0)
    /// Seconds between two AUTOMATIC usage fetches: the user's "Refresh every" setting, never
    /// under 20 seconds. The app sets it (`rescheduleTimers`). It used to be a fixed 20 seconds
    /// here, which is what the 2 second live loop was really polling at while a chat was burning,
    /// whatever the setting said. The whole rule is in FetchSchedule.swift.
    var autoFetchInterval: TimeInterval = FetchSchedule.minInterval(refreshSeconds: 60)
    /// True while the last fetch ended in a failure that was NOT a rate limit. The next automatic
    /// try then waits only the floor, not the whole interval (FetchSchedule.wait(after:interval:)).
    private var lastFetchFailed = false
    private var fetchWait: TimeInterval { FetchSchedule.wait(after: lastFetchFailed, interval: autoFetchInterval) }
    /// How long until an automatic fetch may go out again (0 when it already may). The live loop
    /// reads it to land its next tick on that moment instead of one whole tick after it.
    var liveFetchWait: TimeInterval {
        FetchSchedule.waitForInterval(now: Date(), lastFetch: lastLiveFetch, interval: fetchWait)
    }

    /// QA (CUB_QA_FETCH=ok,429,ok ..., sandbox only): answer the usage call from this script instead
    /// of the network, and print one line per fetch with the gap since the previous one.
    ///
    /// The question "how often does the app really call the usage service" could only be answered
    /// by running the real loop, and running the real loop means spending the owner's own rate
    /// limit and touching his token and his cache. With the script the loop, the gate and the 429
    /// retry all run for real and nothing leaves the machine: no token is read, no request is
    /// sent, the cache and the debug log are not written. "ok" replays the cached reading, so the
    /// numbers on screen do not change either. The last entry repeats.
    /// True for a QA run (CUB_SANDBOX set). Such a run shows sample numbers, so nothing it holds
    /// may reach the owner's real files: the live cache, the statusline contract, the token and
    /// the chart history are not written, and no real usage request is sent unless the scripted
    /// replay below answers it. Without the variable this is false and none of those paths change.
    static let sandboxed = ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil

    static let qaFetchScript: [String]? = {
        guard let raw = ProcessInfo.processInfo.environment["CUB_QA_FETCH"] else { return nil }
        guard ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil else {
            fatalError("CUB_QA_FETCH replaces the usage call and must be run with CUB_SANDBOX set.")
        }
        let steps = raw.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        return steps.isEmpty ? ["ok"] : steps
    }()
    private var qaFetchCount = 0
    private var qaFetchRefused = 0     // times the live loop asked and the gate said "not yet"
    private var qaFetchPrev: Date? = nil
    private let qaFetchStart = Date()

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        projectsDir = home.appendingPathComponent(".claude/projects")
        configURL = home.appendingPathComponent(".config/burndown/config.json")
        cacheURL = home.appendingPathComponent(".config/burndown/live.json")
        loadLiveCache()
        apiSpend.configured = APIAccount.loadKey() != nil
    }

    // MARK: - Developer API account (optional, additive; never affects the subscription gauges)

    /// Refresh developer-API spend from the Admin Cost Report API. Only runs when an Admin key is
    /// saved. Throttled to 5 min (the data is daily-granularity and never includes today) unless `force`.
    func refreshAPISpend(force: Bool = false) {
        guard let key = APIAccount.loadKey() else {
            if apiSpend.configured { DispatchQueue.main.async { self.apiSpend = APISpend() } }
            return
        }
        if !force, Date().timeIntervalSince(lastAPIFetch) < 300 { return }
        lastAPIFetch = Date()
        Task.detached(priority: .utility) { [weak self] in
            let s = await APIAccount.fetchSpend(adminKey: key)
            DispatchQueue.main.async { self?.apiSpend = s }
        }
    }

    /// Save an Admin key, verify it against the live API, and report success (key kept only if it works).
    func setAdminKey(_ raw: String, completion: @escaping (Bool, String?) -> Void) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        Task.detached(priority: .userInitiated) { [weak self] in
            let s = await APIAccount.fetchSpend(adminKey: key)
            DispatchQueue.main.async {
                if s.error == nil {
                    APIAccount.saveKey(key)
                    self?.lastAPIFetch = Date()
                    self?.apiSpend = s
                    completion(true, nil)
                } else {
                    completion(false, s.error)   // do not save a key that failed
                }
            }
        }
    }

    func clearAdminKey() {
        APIAccount.clearKey()
        apiSpend = APISpend()
    }

    // QA: synchronously compute and print session/weekly + per-calendar-day cost,
    // to validate against ccusage's daily table (same-window comparison).
    func cliDump() {
        let now = Date()
        let entries = loadEntries(since: now.addingTimeInterval(-30 * 24 * 3600),
                                  retain: now.addingTimeInterval(-30 * 24 * 3600)).entries
        let blocks = Self.buildBlocks(entries)
        let activeStart = blocks.last.flatMap { now < $0.start.addingTimeInterval(FIVE_HOURS) ? $0.start : nil }
        let newCap = resolveCap(blocks: blocks, excludingStart: activeStart)
        let newWeekly = resolveWeeklyCap(entries: entries, now: now)
        let snap = Self.computeSnapshot(entries: entries, blocks: blocks, cap: newCap, weeklyCap: newWeekly, now: now,
                                        weeklyResetAt: self.snapshot.weeklyResetAt)
        print(String(format: "session: $%.2f  (%ld fresh tokens)", snap.sessionCost, snap.sessionFresh))
        print(String(format: "weekly:  $%.2f  (%ld fresh tokens)", snap.weeklyCost, snap.weeklyFresh))
        // Per calendar day (local), to line up with ccusage's daily rows.
        let cal = Calendar.current
        var byDay: [Date: Double] = [:]
        for e in entries { byDay[cal.startOfDay(for: e.ts), default: 0] += e.cost }
        let f = DateFormatter(); f.dateFormat = "MM-dd"
        print("by day:")
        for k in byDay.keys.sorted() where k >= now.addingTimeInterval(-8 * 86400) {
            print(String(format: "  %@  $%.2f", f.string(from: k), byDay[k]!))
        }
    }

    // MARK: - Local-log refreshes (token counts + cost)

    /// How many days of per-call records to keep for the day-scale charts. Follows the Day span
    /// setting (7/14/30/90) so a 90-day chart actually has 90 days behind it. The limit math never
    /// depends on this; it always derives from its own fixed windows.
    var recordDays: Int = 30

    func fullScan() {
        // Coalesce, the way quickRefresh and scanAllUsage already do. This is the deep 30-90 day
        // scan and it is on a 10-minute repeating timer, but it is also fired by the Day-span
        // setting and by the LIVE button. Without a guard, a scan that outlives its own timer tick
        // gets a second one started on top of it, and the two then contend for the entry-cache lock
        // while both walk a thousand logs. A scan already running will pick up anything newer.
        if fullScanInFlight { return }
        fullScanInFlight = true
        if !historyDelivered && !historyLoading { historyLoading = true }
        // Read every piece of shared state on the caller's thread, the way quickRefresh does.
        // recordDays is written by the settings sink on main, and reading it from the background
        // closure is a plain unsynchronized cross-thread read of a value the user can change at any
        // moment. prevWeeklyReset is the same story: it belongs to the published snapshot.
        let days = max(30, self.recordDays)
        let prevWeeklyReset = self.snapshot.weeklyResetAt
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let start = Date().addingTimeInterval(-Double(days) * 24 * 3600)
            let entries = self.loadEntries(since: start, retain: start).entries
            let blocks = Self.buildBlocks(entries)
            let now = Date()
            let activeStart = blocks.last.flatMap { now < $0.start.addingTimeInterval(FIVE_HOURS) ? $0.start : nil }
            let newCap = self.resolveCap(blocks: blocks, excludingStart: activeStart)
            let newWeekly = self.resolveWeeklyCap(entries: entries, now: now)
            let snap = Self.computeSnapshot(entries: entries, blocks: blocks, cap: newCap, weeklyCap: newWeekly, now: now,
                                            weeklyResetAt: prevWeeklyReset)
            DispatchQueue.main.async {
                self.cap = newCap; self.weeklyCap = newWeekly
                var s = snap; s.copyLive(from: self.snapshot)
                self.snapshot = s; self.ready = true
                self.records = Self.recordsFrom(entries)
                self.activeBlockStart = activeStart
                self.fullScanInFlight = false
                self.historyDelivered = true
                if self.historyLoading { self.historyLoading = false }
            }
        }
    }

    private var fullScanInFlight = false  // coalesce: never pile up overlapping deep 30-90 day scans
    private var refreshInFlight = false   // coalesce: never pile up overlapping full-week log scans
    /// The same coalescing for the full-history scan, plus everyone waiting on the one in flight.
    /// Both are touched only on the main thread (scanAllUsage is called from the Insights window).
    private var scanInFlight = false
    private var scanWaiters: [([UsageRecord], [SessionUsage]) -> Void] = []
    func quickRefresh() {
        if refreshInFlight { return }     // a scan is already running; the next tick will catch up
        refreshInFlight = true
        let cap = self.cap, weeklyCap = self.weeklyCap
        let prevWeeklyReset2 = self.snapshot.weeklyResetAt
        // Read on the caller's thread, like everything else here: recordDays is written by the
        // settings sink on main. This is the cache's retention depth, NOT this scan's window.
        let retainDays = max(30, self.recordDays)
        let lastMerge = self.lastQuickMerge
        let lastBlocks = self.lastQuickBlocks
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let scanStart = Date().addingTimeInterval(-WEEK - FIVE_HOURS)
            let (entries, stamp) = self.loadEntries(since: scanStart,
                                                    retain: Date().addingTimeInterval(-Double(retainDays) * 24 * 3600),
                                                    quick: true)
            // The blocks are built once and used twice (the snapshot, then the active block's
            // start). Each build sorts the whole week of entries, so the last build is kept and
            // used again while the entries are the same ones (no log changed; see MergeStamp).
            let sameBlocks = lastBlocks.map { stamp.sameEntries(as: $0.stamp) } ?? false
            let blocks = sameBlocks ? lastBlocks!.blocks : Self.buildBlocks(entries)
            let snap = Self.computeSnapshot(entries: entries, blocks: blocks, cap: cap, weeklyCap: weeklyCap, now: Date(),
                                            weeklyResetAt: prevWeeklyReset2)
            let now2 = Date()
            let activeStart = blocks.last.flatMap { now2 < $0.start.addingTimeInterval(FIVE_HOURS) ? $0.start : nil }
            // Built here, not on main. This maps a week of parsed entries into records, and it ran
            // inside the main-thread block below on every live tick: a couple of seconds apart,
            // forever, on the thread that also has to draw. The filter that follows it stays on
            // main because it reads the published store.
            //
            // Not built at all when this merge holds exactly the entries of the one the record
            // list was last built from (no log changed, only the clock moved: most refreshes).
            // The list it would produce is then the list already published; see MergeStamp.
            let sameAsLast = lastMerge.map { stamp.sameEntries(as: $0.stamp) } ?? false
            let fresh = sameAsLast ? nil : Self.recordsFrom(entries)
            DispatchQueue.main.async {
                var s = snap; s.copyLive(from: self.snapshot)
                self.snapshot = s; self.ready = true
                // The list is left alone only if nobody else has replaced it since this path built
                // it (a deep scan finishing does, and so does a QA seed).
                if fresh != nil || self.recordsEdits != lastMerge?.edits {
                    // MERGE the fresh window into the record store instead of replacing it: the quick
                    // scan only covers ~7 days, and overwriting would snap every 14/30/90-day chart
                    // back to a week of data until the next deep scan.
                    // Built at exactly the size needed. `filter` followed by `+` gave the same
                    // list in the same order, but left the published list with up to twice the
                    // room it used, for as long as it stayed published.
                    let week = fresh ?? Self.recordsFrom(entries)
                    var kept = 0
                    for r in self.records where r.date < scanStart { kept += 1 }
                    var merged: [UsageRecord] = []
                    merged.reserveCapacity(kept + week.count)
                    for r in self.records where r.date < scanStart { merged.append(r) }
                    merged.append(contentsOf: week)
                    self.records = merged
                    self.lastQuickMerge = (stamp, self.recordsEdits)
                }
                if !sameBlocks { self.lastQuickBlocks = (stamp, blocks) }
                self.activeBlockStart = activeStart
                self.refreshInFlight = false
            }
        }
    }

    /// One-off FULL-history scan (all ~/.claude logs, not just the live 30-day window), off the
    /// main thread, for the Insights all-time per-project and lifetime views. Heavier than the
    /// live refresh, so it runs only when the Insights window opens. The logs already hold the
    /// complete past, so this is fully retroactive and non-intrusive (read-only).
    func scanAllUsage(completion: @escaping ([UsageRecord], [SessionUsage]) -> Void) {
        // Coalesced, like quickRefresh. The caller's own guard cannot do this job: Insights only
        // marks itself scanned when the scan COMPLETES, and its window is kept alive across close
        // and reopen, so closing it during the first multi-second scan and opening it again starts
        // a second one. Two scans then walk a thousand files at once and both write the cache.
        // Everyone waiting gets the single result.
        scanWaiters.append(completion)
        if scanInFlight { return }
        scanInFlight = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { DispatchQueue.main.async { completion([], []) }; return }
            let (recs, sessions) = self.scanFilesSync()
            DispatchQueue.main.async {
                self.scanInFlight = false
                let waiting = self.scanWaiters
                self.scanWaiters = []
                for done in waiting { done(recs, sessions) }
            }
        }
    }

    /// The conversation title for a session log, read once and remembered.
    ///
    /// Bounded work: only for a session id the index has never seen, only that one file, and only
    /// its title-bearing lines. Everything after the title is found is skipped, so a huge log costs
    /// a few lines rather than a full parse. This is the live path, so it must never be expensive.
    static func resolvedTitle(sid: String, url: URL) -> String {
        if let known = SessionTitles.shared.title(for: sid) { return known }
        // A subagent is named after the conversation that spawned it. Reading its OWN head is
        // pointless: it has no title line, and its opening message is a task prompt, so the four
        // fallbacks below could only ever land on the placeholder.
        if isSubagentLog(url) {
            var parentTitle: String? = nil
            if let parent = subagentParent(of: url) {
                // The parent is a normal conversation log, never a subagent, so this recursion is
                // one level deep by construction.
                parentTitle = SessionTitles.shared.title(for: parent.sid)
                    ?? (FileManager.default.fileExists(atPath: parent.log.path)
                        ? resolvedTitle(sid: parent.sid, url: parent.log) : nil)
            }
            let label = subagentLabel(parentTitle: parentTitle)
            // Only remembered once the parent has a real name. Resolved against a parent that is
            // itself still untitled, the answer would be the generic "Agent tasks", and caching
            // that would freeze the row at its least useful wording forever.
            if let pt = parentTitle, !isGeneratedTitle(pt) {
                SessionTitles.shared.set(label, for: sid)
            }
            return label
        }
        var customTitle: String?, aiTitle: String?, firstUser: String?
        // Only the head of the file. A title and the opening user message are both written at the
        // start of a conversation, and these logs run to hundreds of megabytes: reading one whole
        // just to learn its name would put exactly the kind of stall on the live path that this
        // release is removing.
        var head: String? = nil
        if let h = try? FileHandle(forReadingFrom: url) {
            let data = (try? h.read(upToCount: 256 * 1024)) ?? Data()
            try? h.close()
            // Cut back to the last complete line so a title is never half-decoded.
            if let nl = data.lastIndex(of: 0x0A) {
                head = String(data: data[..<nl], encoding: .utf8)
            } else {
                head = String(data: data, encoding: .utf8)
            }
        }
        if let text = head {
            var scanned = 0
            text.enumerateLines { line, stop in
                scanned += 1
                // A proper title, if there is one, is written near the top. Past a few hundred
                // lines it is not coming, and the first user message is already in hand.
                if scanned > 400 || (customTitle != nil) { stop = true; return }
                if line.contains("\"customTitle\""), let o = jsonLine(line),
                   let t = o["customTitle"] as? String, !t.isEmpty { customTitle = t; stop = true; return }
                if aiTitle == nil, line.contains("\"aiTitle\""), let o = jsonLine(line),
                   let t = o["aiTitle"] as? String, !t.isEmpty { aiTitle = t }
                if firstUser == nil, line.contains("\"type\":\"user\""), let o = jsonLine(line) {
                    firstUser = firstUserText(o)
                }
            }
        }
        let mod = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let title = cleanChatTitle(customTitle) ?? cleanChatTitle(aiTitle)
            ?? cleanChatTitle(firstUser) ?? untitledChatLabel(mod)
        SessionTitles.shared.set(title, for: sid)
        return title
    }

    private static func jsonLine(_ line: String) -> [String: Any]? {
        guard let d = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }
    private static func firstUserText(_ o: [String: Any]) -> String? {
        guard let m = o["message"] as? [String: Any] else { return nil }
        if let s = m["content"] as? String { return s }
        if let arr = m["content"] as? [[String: Any]] {
            for b in arr where (b["type"] as? String) == "text" { return b["text"] as? String }
        }
        return nil
    }

    /// Full-history scan over every ~/.claude session log, backed by an on-disk cache.
    ///
    /// The first version read every file in full and JSON-decoded every interesting line, on every
    /// Insights open. On a working machine that is over a gigabyte across a thousand-plus files, so
    /// the window sat on a spinner for seconds each time, recomputing an answer that had not
    /// changed. Yesterday's logs cannot change, so now only files whose modification date or size
    /// moved are touched, and a file that merely grew is read from where the last scan stopped.
    /// Read-only, off the live path, still exact.
    func scanFilesSync() -> ([UsageRecord], [SessionUsage]) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: projectsDir, includingPropertiesForKeys: nil,
                                         options: [.skipsHiddenFiles]) else { return ([], []) }
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoNoFrac = ISO8601DateFormatter(); isoNoFrac.formatOptions = [.withInternetDateTime]

        let t0 = Date()
        let cache = ScanCache.load()
        var next: [String: CachedFile] = [:]
        var reused = 0, parsed = 0
        var foundTitles: [String: String] = [:]

        // Each file gets its own autorelease pool. Reading a log hands back autoreleased buffers, and
        // without a pool per file nothing drains them until this whole pass ends, so every file's
        // bytes pile up at once: that is the cold-start peak recorded in BACKLOG.md. Inside the pool
        // `return` leaves the closure, which is the same as moving on to the next file.
        for case let url as URL in walker {
            autoreleasepool {
                guard url.pathExtension == "jsonl" else { return }
                let vals = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                guard let modDate = vals?.contentModificationDate else { return }
                let mod = modDate.timeIntervalSince1970
                let size = UInt64(vals?.fileSize ?? 0)
                let path = url.path
                let sid = url.deletingPathExtension().lastPathComponent

                if let c = cache[path], c.mod == mod, c.size == size {
                    reused += 1
                    // A cached PLACEHOLDER is not accepted on this path either, and this is the path
                    // that matters: an unchanged file never reaches the parse below, so a title
                    // captured before Claude Code had written one would be served forever. Re-reading
                    // a head costs 256 KB and only happens while the name is still missing; the healed
                    // title is written back so the next launch does not repeat it.
                    if isGeneratedTitle(c.title) {
                        let fresh = Self.resolvedTitle(sid: sid, url: url)
                        next[path] = CachedFile(mod: c.mod, size: c.size, offset: c.offset,
                                                project: c.project, title: fresh, records: c.records)
                        foundTitles[sid] = fresh
                    } else {
                        next[path] = c
                        foundTitles[sid] = c.title
                    }
                    return
                }

                // Grown since last time: keep what was parsed and read only the new bytes. Anything
                // else (new file, shrank, rewritten) is read from the start.
                let prior = cache[path]
                let canAppend = prior != nil && size >= prior!.size && size >= prior!.offset
                let base = canAppend ? prior!.offset : 0
                guard let h = try? FileHandle(forReadingFrom: url) else { return }
                defer { try? h.close() }

                // The project and the title come from the head of the file, so they are only worth
                // reading when this file has never been parsed before.
                let project = prior?.project ?? Self.resolvedProject(url: url, home: home)
                // A cached PLACEHOLDER is not accepted. The scan cache keeps the title it captured when
                // a file was first parsed, and a file that has not changed since is never re-read, so a
                // chat scanned before Claude Code had written its title kept "Untitled chat, 2:03 PM"
                // in the cache for good, and the parsed records carried that string with them. Purging
                // the title index alone would not have reached these. Re-reading a head is cheap
                // (256 KB) and only happens while the name is still missing.
                let cachedTitle = (canAppend ? prior?.title : nil).flatMap { isGeneratedTitle($0) ? nil : $0 }
                let title = cachedTitle ?? Self.resolvedTitle(sid: sid, url: url)
                foundTitles[sid] = title

                let (items, consumed) = Self.parseUsage(from: h, at: base, iso, isoNoFrac)
                var recs = canAppend ? (prior?.records ?? []) : []
                recs.append(contentsOf: items.map {
                    CachedRecord(ts: $0.0.ts.timeIntervalSince1970, model: $0.0.model.text,
                                 input: $0.0.input, output: $0.0.output, cache5m: $0.0.cache5m,
                                 cache1h: $0.0.cache1h, cacheRead: $0.0.cacheRead,
                                 key: $0.1)
                })
                next[path] = CachedFile(mod: mod, size: size, offset: base + consumed,
                                        project: project, title: title, records: recs)
                parsed += 1
            }
        }

        ScanCache.save(next)
        SessionTitles.shared.merge(foundTitles)
        if ProcessInfo.processInfo.environment["CUB_SCAN_TIME"] != nil {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            print("CUB_SCAN: \(ms)ms  reused=\(reused) reparsed=\(parsed) "
                  + "records=\(next.values.reduce(0) { $0 + $1.records.count })")
            fflush(stdout)
        }

        // Flatten. De-duplication happens across the whole set, not per file, because the same
        // message really does appear in more than one log: Claude Code copies a conversation's
        // earlier usage lines into the new file when it is resumed or compacted. Counting those
        // copies inflated every Insights total, and the per-chat rows worst of all, since the
        // duplicates all land on the same conversation. The live path has always de-duped this way;
        // this one silently did not, so the card and Insights disagreed about the same day.
        //
        // The FIRST copy of each message wins, so the order the files are visited in decides the
        // totals. A dictionary's order changes with every launch, and the copies are not always
        // identical (the real logs hold a few whose token counts differ), so the same logs gave
        // different Insights totals and chat counts from one launch to the next. The files are
        // therefore walked oldest conversation first: by each file's earliest record, then by the
        // file's last change (a resumed copy can start with the very same first message, and the
        // original is the one that stopped being written first), then by path, which never ties.
        // The original conversation keeps its history and a resumed copy counts only what is new.
        var records: [UsageRecord] = []
        var sessions: [SessionUsage] = []
        var seen = Set<UInt64>()
        records.reserveCapacity(next.values.reduce(0) { $0 + $1.records.count })
        let firstTs = next.mapValues { f in f.records.lazy.map(\.ts).min() ?? .infinity }
        let ordered = next.sorted { a, b in
            let ta = firstTs[a.key] ?? .infinity, tb = firstTs[b.key] ?? .infinity
            if ta != tb { return ta < tb }
            if a.value.mod != b.value.mod { return a.value.mod < b.value.mod }
            return a.key < b.key
        }
        for (path, f) in ordered {
            guard !f.records.isEmpty else { continue }
            var tokens = 0
            var cost = 0.0
            var maxTs = Date(timeIntervalSince1970: 0)
            let projectText = SharedText(f.project), titleText = SharedText(f.title)   // once per log
            for r in f.records {
                // key 0 means the line carried no message id, so there is nothing to match on and
                // the row is kept. Dropping unidentifiable rows would lose real usage.
                if r.key != 0 {
                    if seen.contains(r.key) { continue }
                    seen.insert(r.key)
                }
                let date = Date(timeIntervalSince1970: r.ts)
                let rec = UsageRecord(date: date, model: SharedText(r.model), project: projectText, session: titleText,
                                      input: r.input, output: r.output, cache5m: r.cache5m,
                                      cache1h: r.cache1h, cacheRead: r.cacheRead)
                records.append(rec)
                tokens += rec.totalTokens
                cost += tokenCost(model: r.model, input: r.input, output: r.output,
                                  cache5m: r.cache5m, cache1h: r.cache1h, cacheRead: r.cacheRead)
                if date > maxTs { maxTs = date }
            }
            // Every row in this file was a copy of one already counted, which is exactly what a
            // resumed conversation's older log looks like once the newer one has been read. It
            // contributes nothing, and listing it would put an empty chat dated 1970 in front of
            // the reader.
            guard tokens > 0 || cost > 0 else { continue }
            sessions.append(SessionUsage(id: path, title: f.title, project: f.project,
                                         date: maxTs, tokens: tokens, cost: cost))
        }
        if ProcessInfo.processInfo.environment["CUB_SCAN_TIME"] != nil {
            let raw = next.values.reduce(0) { $0 + $1.records.count }
            print("CUB_SCAN: kept \(records.count) of \(raw) records "
                  + "(\(raw - records.count) were copies of a resumed conversation), "
                  + "\(sessions.count) chats")
            fflush(stdout)
        }
        return (records, sessions)
    }

    /// The project name for a log, read from the cwd recorded inside it.
    ///
    /// The encoded folder name would be cheaper but it contains the account name for anything run
    /// from the home directory, which must never reach the screen. Only the head of the file is
    /// read: cwd is written at the start of a session.
    static func resolvedProject(url: URL, home: String) -> String {
        var cwd: String?
        if let h = try? FileHandle(forReadingFrom: url) {
            let data = (try? h.read(upToCount: 256 * 1024)) ?? Data()
            try? h.close()
            let head = data.lastIndex(of: 0x0A).map { data[..<$0] } ?? data[...]
            if let text = String(data: head, encoding: .utf8) {
                var scanned = 0
                text.enumerateLines { line, stop in
                    scanned += 1
                    if scanned > 400 { stop = true; return }
                    if line.contains("\"cwd\""), let o = jsonLine(line), let c = o["cwd"] as? String {
                        cwd = c; stop = true
                    }
                }
            }
        }
        return cleanProjectName(cwd: cwd ?? "", home: home)
    }

    // MARK: - Live API fetch (authoritative %)

    /// Forget our private refreshed token, re-bootstrap from the Claude Code login
    /// (Keychain / ~/.claude credentials), and report success/failure so the UI can
    /// give the user real feedback. Backs the settings "Re-authenticate…" button.
    func reauthenticate(completion: @escaping (Bool) -> Void) {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/burndown/token.json")
        // A click in a QA window must not delete the owner's real sign-in.
        if !Self.sandboxed { try? FileManager.default.removeItem(at: url) }
        Self.forgetSignedIn()
        clearLiveBackoff()
        lastLiveFetch = Date(timeIntervalSince1970: 0)
        logPlanFields()                       // refresh the plan name from the credential too
        fetchLive(force: true, completion: completion)
    }

    // MARK: - In-app OAuth sign-in (PKCE) - no Terminal needed
    // Flow (matches Claude Code's public client): open claude.ai/oauth/authorize in the
    // browser → user approves → Anthropic shows a "code#state" string → user pastes it →
    // we exchange it for tokens at the OAuth token endpoint and store them privately.

    private var pendingVerifier: String?

    /// Have we stored our own OAuth token (i.e., the user signed in)?
    ///
    /// The menu bar item asks this every time it is drawn, up to thirty times a second, and each
    /// ask was a trip to the file system. The answer is now kept for a few seconds, and dropped
    /// at once wherever this app writes or removes the token itself.
    func isSignedIn() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        Self.signedInLock.lock(); defer { Self.signedInLock.unlock() }
        if let m = Self.signedInMemo, now >= m.at, now - m.at < 3 { return m.value }
        let v = FileManager.default.fileExists(atPath: Self.tokenStore().path)
        Self.signedInMemo = (v, now)
        return v
    }
    private static let signedInLock = NSLock()
    private static var signedInMemo: (value: Bool, at: TimeInterval)?
    private static func forgetSignedIn() {
        signedInLock.lock(); signedInMemo = nil; signedInLock.unlock()
    }

    /// Forget the stored token and clear live data → back to the signed-out state. Also revokes the
    /// CLI-borrow consent (via .burndownDidSignOut → settings), truncates the diagnostic log, and
    /// clears the published identity, so signing out actually stops everything and stays stopped.
    func signOut() {
        // A click in a QA window signs that run out in memory only; the owner's files stay.
        if !Self.sandboxed {
            try? FileManager.default.removeItem(at: Self.tokenStore())
            try? FileManager.default.removeItem(at: cacheURL)
        }
        Self.forgetSignedIn()
        Self.cliBootstrapAllowed = false
        Self.truncateDebugLog()
        var s = snapshot
        s.clearLive()
        s.liveUpdated = nil; s.liveError = nil; s.plan = nil
        s.accountEmail = nil; s.accountOrg = nil
        snapshot = s
        NotificationCenter.default.post(name: .burndownDidSignOut, object: nil)
    }

    private static func b64url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Build the authorize URL and remember the PKCE verifier for the exchange.
    func signInURL() -> URL? {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifier = Self.b64url(Data(bytes))
        pendingVerifier = verifier
        let challenge = Self.b64url(Data(SHA256.hash(data: Data(verifier.utf8))))
        var c = URLComponents(string: "https://claude.ai/oauth/authorize")!
        c.queryItems = [
            .init(name: "code", value: "true"),
            .init(name: "client_id", value: OAUTH_CLIENT_ID),
            .init(name: "response_type", value: "code"),
            .init(name: "redirect_uri", value: "https://console.anthropic.com/oauth/code/callback"),
            .init(name: "scope", value: "org:create_api_key user:profile user:inference"),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: verifier),
        ]
        return c.url
    }

    /// Exchange the pasted "code#state" for tokens; on success, refresh everything.
    func completeSignIn(_ pasted: String, completion: @escaping (Bool) -> Void) {
        guard let verifier = pendingVerifier else { completion(false); return }
        let t = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = t.split(separator: "#", maxSplits: 1).map(String.init)
        let code = parts.first ?? t
        let state = parts.count > 1 ? parts[1] : verifier
        Task.detached(priority: .userInitiated) { [weak self] in
            let body: [String: Any] = ["grant_type": "authorization_code", "code": code, "state": state,
                                       "client_id": OAUTH_CLIENT_ID,
                                       "redirect_uri": "https://console.anthropic.com/oauth/code/callback",
                                       "code_verifier": verifier]
            var ok = false
            for u in ["https://api.anthropic.com/v1/oauth/token", "https://console.anthropic.com/v1/oauth/token"] {
                if let url = URL(string: u), let tok = await Self.postTokenJSON(url, body) { Self.saveStored(tok); ok = true; break }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                if ok {
                    self.pendingVerifier = nil
                    self.clearLiveBackoff()
                    self.lastLiveFetch = Date(timeIntervalSince1970: 0)
                    // Completing sign-in IS opting in to live usage: without this, a fresh install
                    // (usageAPI off) would guard out the first fetch and report a successful
                    // exchange as a failed code. The notification persists the setting.
                    self.usageEnabled = true
                    NotificationCenter.default.post(name: .burndownDidSignIn, object: nil)
                    self.logPlanFields()
                    self.publishAccount()
                    self.fetchLive(force: true) { live in completion(live) }
                } else { completion(false) }
            }
        }
    }

    // async (was a DispatchSemaphore.wait over dataTask): the request suspends instead of parking
    // a GCD worker thread for up to 18s. The URLRequest timeout still bounds the wait.
    private static func postTokenJSON(_ url: URL, _ body: [String: Any]) async -> Tok? {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(CLIENT_UA, forHTTPHeaderField: "User-Agent")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else {
            dbg("signin@\(url.host ?? "")=0"); return nil
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let a = o["access_token"] as? String else {
            // Only an ERROR body may be logged. Reaching here with a 200 means the response
            // parsed as something other than the expected token pair, so the body is still
            // the credential; the log is written for users to paste into a public issue.
            if code == 200 {
                dbg("signin@\(url.host ?? "")=200 but the body was not a token pair")
            } else if let b = String(data: data, encoding: .utf8) {
                dbg("signin@\(url.host ?? "")=\(code) \(b.prefix(120))")
            } else { dbg("signin@\(url.host ?? "")=\(code)") }
            return nil
        }
        let rt = (o["refresh_token"] as? String) ?? ""
        let exp = Date().timeIntervalSince1970 * 1000 + (((o["expires_in"] as? Double) ?? 28800) * 1000)
        let scopes = (o["scopes"] as? [String]) ?? (o["scope"] as? String).map { $0.split(separator: " ").map(String.init) } ?? []
        let acct = o["account"] as? [String: Any]
        let email = (acct?["email_address"] as? String) ?? (acct?["emailAddress"] as? String) ?? (acct?["email"] as? String)
        let org = (o["organization"] as? [String: Any])?["name"] as? String
        return Tok(access: a, refresh: rt, expMs: exp, scopes: scopes, email: email, org: org)
    }

    var usageEnabled = true   // opt-in gate: when false, we never call the OAuth usage API (estimate-only mode)

    /// Diagnostics only (Account window drawer): when the stored private token expires.
    /// Reads the token file on call; never exposes the token itself.
    var tokenExpiry: Date? { Self.loadStored().map { Date(timeIntervalSince1970: $0.expMs / 1000) } }

    /// When opening the card or the Account window last made the app look for a sign-in again.
    private var lastSignInLook: Date?

    /// The user has just opened the card or the Account window.
    ///
    /// When the numbers are missing because there is no usable sign-in, this looks at Claude
    /// Code's credential again now. After that credential gave nothing usable it is otherwise
    /// left alone for five minutes (FetchSchedule, "Sign-ins that cannot work"), and on macOS a
    /// fresh Claude Code sign-in is invisible to the app in the meantime: it lives in the
    /// Keychain, so there is no file whose date could give it away. A person who has just signed
    /// in and opens the card to check should not be told "no sign-in" for five more minutes.
    ///
    /// Not a forced fetch: a refresh token the service rejected is still left alone, and a rate
    /// limit backoff is still respected. "No token" means no request reached the usage service,
    /// so the ordinary wait between fetches protects nothing here and is skipped once.
    func userIsLooking() {
        guard usageEnabled else { return }
        let now = Date()
        guard FetchSchedule.mayLookAgain(now: now, lastLook: lastSignInLook,
                                         noToken: snapshot.liveError == "no token") else { return }
        lastSignInLook = now
        Self.noteEmptyBootstrap(false, credentialFile: nil)
        if liveBackoffUntil == nil { lastLiveFetch = Date(timeIntervalSince1970: 0) }
        fetchLive()
    }

    func fetchLive(force: Bool = false, completion: ((Bool) -> Void)? = nil) {
        guard usageEnabled else { completion?(false); return }   // user has not opted into the live usage API
        // A QA run never sends a real request: it would spend the owner's rate limit with the
        // owner's token. Only the scripted replay (CUB_QA_FETCH) may stand in for the service.
        // The snapshot is left exactly as it is, so a demo seed keeps its LIVE badge and numbers,
        // and the caller hears "no" so a waiting button does not spin for ever.
        if Self.sandboxed && Self.qaFetchScript == nil { completion?(false); return }
        // One gate for every automatic fetch: not sooner than the user's interval after the last
        // one, and not inside a 429 backoff. The live loop calls this every 2 seconds while tokens
        // flow, so this line IS the polling rate. A manual refresh (force) passes it.
        let now = Date()
        guard FetchSchedule.mayFetch(now: now, lastFetch: lastLiveFetch, interval: fetchWait,
                                     backoffUntil: liveBackoffUntil, force: force) else {
            if Self.qaFetchScript != nil { qaFetchRefused += 1 }
            completion?(false); return
        }
        lastLiveFetch = now
        // QA: the scripted answer for this fetch, and the line that says when it went out.
        var scripted: String? = nil
        if let script = Self.qaFetchScript {
            let step = script[min(qaFetchCount, script.count - 1)]
            scripted = step
            qaFetchCount += 1
            let gap = qaFetchPrev.map { String(format: "%.1f", now.timeIntervalSince($0)) } ?? "-"
            print("CUB_FETCH n=\(qaFetchCount) t=\(String(format: "%.1f", now.timeIntervalSince(qaFetchStart)))s "
                  + "gap=\(gap)s answer=\(step) force=\(force) setting=\(Int(autoFetchInterval))s "
                  + "asked_and_refused_since_last=\(qaFetchRefused)")
            fflush(stdout)
            qaFetchPrev = now; qaFetchRefused = 0
        }
        let cacheURL = self.cacheURL
        Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let result: Result<APIUsage, LiveError>
            if let scripted {
                if scripted == "429" { result = .failure(LiveError(text: "rate limited")) }
                else if scripted == "fail" { result = .failure(LiveError(text: "http 0")) }
                else if let data = try? Data(contentsOf: cacheURL),
                        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    result = .success(decodeLiveCache(obj))
                } else { result = .failure(LiveError(text: "no cached reading to replay")) }
            } else {
                result = await Self.queryUsageAPI(forced: force)
            }
            let freshPlan = Self.planFromClaudeJson()   // live plan/tier, independent of the token
            DispatchQueue.main.async {
                var s = self.snapshot
                if let freshPlan { s.plan = freshPlan }   // pick up plan upgrades (5x→20x) without a restart
                var ok = false
                switch result {
                case .success(let api):
                    // Keep the last good reading for any window this response did not carry, and
                    // drop the session outright when the service says the plan has none (see
                    // UsageSnapshot.absorb for why those are different things).
                    s.absorb(api)
                    s.liveUpdated = Date()
                    s.liveError = nil
                    s.liveRetryAt = nil
                    self.clearLiveBackoff()
                    self.lastFetchFailed = false
                    if Self.qaFetchScript == nil { self.writeLiveCache(api) }
                    ok = true
                case .failure(let e):
                    s.liveError = e.text       // keep last-good apiSession/Weekly visible
                    self.lastFetchFailed = e.text != "rate limited"
                    if e.text == "rate limited" {
                        let now = Date()
                        // A step is only carried forward while the last 429 is recent. Otherwise
                        // this is a new incident and it starts at the bottom of the ladder again.
                        self.liveBackoffStep = FetchSchedule.backoffStep(previous: self.liveBackoffStep,
                                                                         lastRateLimitAt: self.lastRateLimitAt, now: now)
                        self.lastRateLimitAt = now
                        // The ladder (30, 60, 120s), and never sooner than the next fetch would have
                        // gone out anyway: the retry takes that fetch's place, it is not an extra.
                        let until = FetchSchedule.retryAt(now: now, lastFetch: self.lastLiveFetch,
                                                          interval: self.autoFetchInterval, step: self.liveBackoffStep)
                        let delay = until.timeIntervalSince(now)
                        self.liveBackoffUntil = until
                        s.liveRetryAt = until
                        if Self.qaFetchScript == nil {
                            Self.dbg("429 rate limited: step \(self.liveBackoffStep), retrying in \(Int(delay.rounded()))s")
                        } else {
                            print("CUB_FETCH 429 step=\(self.liveBackoffStep) ladder=\(Int(FetchSchedule.backoffDelay(step: self.liveBackoffStep)))s "
                                  + "retry_in=\(String(format: "%.1f", delay))s"); fflush(stdout)
                        }
                        self.scheduleLiveRetry(after: delay)
                    }
                }
                self.snapshot = s
                self.ready = true
                self.considerHeartbeat(s, succeeded: ok)   // heartbeat gate: only a real data change counts
                completion?(ok)
            }
        }
    }

    /// Drop the backoff and any retry booked against it. Used on success and wherever the
    /// credential changes underneath us, so a stale timer can never suppress a fresh fetch.
    private func clearLiveBackoff() {
        liveBackoffUntil = nil
        liveBackoffStep = 0
        liveRetryWork?.cancel()
        liveRetryWork = nil
        // The PUBLISHED half of the same fact. Only the success branch used to clear it, so after a
        // 429 followed by a sign-out or a re-authenticate the badge went on counting down to a
        // retry that had already been cancelled.
        if Thread.isMainThread { if snapshot.liveRetryAt != nil { snapshot.liveRetryAt = nil } }
        else { DispatchQueue.main.async { [weak self] in
            guard let self, self.snapshot.liveRetryAt != nil else { return }
            self.snapshot.liveRetryAt = nil
        } }
    }

    /// Fetch again the moment the backoff expires, rather than at whichever poll tick happens to
    /// come next. A newer backoff cancels this one, so only the latest retry is ever in flight.
    private func scheduleLiveRetry(after delay: TimeInterval) {
        liveRetryWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.liveRetryWork = nil
            self.fetchLive()
        }
        liveRetryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.5, execute: work)
    }

    private struct LiveError: Error { let text: String }

    // Non-secret diagnostics (never the token) to help debug auth/endpoint issues.
    // Private to the user (0600) and size-capped: past ~2 MB the file is cut back to its last
    // quarter, so it can never grow without bound on a user's machine.
    private static func dbg(_ s: String) {
        // A QA run's lines would sit among the owner's real ones and mislead whoever reads them.
        guard !sandboxed else { return }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/burndown/live-debug.log")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let line = ISO8601DateFormatter().string(from: Date()) + " " + s + "\n"
        guard let data = line.data(using: .utf8) else { return }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
           size > 2_000_000, let all = try? Data(contentsOf: url) {
            try? all.suffix(all.count / 4).write(to: url)
        }
        // Created private, then appended to. The append path cannot set permissions, so the file
        // has to exist with the right mode before the first byte goes into it.
        if !FileManager.default.fileExists(atPath: url.path) { writePrivate(Data(), to: url) }
        // The modern throwing API, not seekToEndOfFile/write. The legacy pair raises an
        // Objective-C exception on a write failure (a full disk, a revoked permission), and a
        // raised exception in Swift is not catchable: it terminates the process. A diagnostic log
        // must never be able to take the app down, least of all while it is recording a problem.
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            do {
                try h.seekToEnd()
                try h.write(contentsOf: data)
            } catch { /* the log is best effort; losing a line is not worth reporting */ }
        } else {
            writePrivate(data, to: url)
        }
    }

    /// Empty the diagnostic log (sign-out, or the Settings reset).
    static func truncateDebugLog() {
        guard !sandboxed else { return }   // a QA click must not wipe the owner's real log
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/burndown/live-debug.log")
        writePrivate(Data(), to: url)
    }

    /// `forced` is a fetch the user asked for by hand: it retries a sign-in that is otherwise being
    /// left alone (FetchSchedule, "Sign-ins that cannot work").
    private static func queryUsageAPI(forced: Bool = false) async -> Result<APIUsage, LiveError> {
        guard var token = await ensureAccessToken(forced: forced) else {
            dbgOnChange("token=unavailable")
            return .failure(LiveError(text: "no token"))
        }
        dbgOnChange(nil)   // there is a token again, so the next loss is news
        var (code, data) = await callUsage(token)
        if code == 401 {                          // token rejected → force one refresh + retry
            if let s = loadStored(), mayPostRefresh(s.refresh, forced: forced) {
                dbg("usage=401 forcing refresh")
                if let r = await refresh(s) { saveStored(r); token = r.access; (code, data) = await callUsage(token) }
            }
        }
        if code != 200 { dbg("usage=\(code)") }   // quiet in steady state
        guard code == 200, let data = data,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(LiveError(text: code == 429 ? "rate limited" : "http \(code)"))
        }
        // A 200 whose shape we no longer recognize must NOT zero the live windows and overwrite the
        // good cache: treat "parsed nothing meaningful" as a soft failure so the last
        // good numbers survive an API shape change until a build understands the new shape.
        guard let api = parseUsageResponse(obj) else {
            dbg("usage=200 but unrecognized shape; keeping last good data")
            return .failure(LiveError(text: "unexpected response"))
        }
        if api.sessionLimitAbsent { dbg("usage=no session limit on this plan (five_hour null, no session in limits[])") }
        return .success(api)
    }

    private static func callUsage(_ token: String) async -> (Int, Data?) {
        var req = URLRequest(url: USAGE_URL, timeoutInterval: 12)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(OAUTH_BETA, forHTTPHeaderField: "anthropic-beta")
        req.setValue(CLIENT_UA, forHTTPHeaderField: "User-Agent")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return (0, nil) }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200, let b = String(data: data, encoding: .utf8) { dbg("usageBody=\(b.prefix(140))") }
        return (code, data)
    }

    // MARK: - OAuth token manager
    // Reads the CLI credential ONCE to bootstrap, then maintains its own private
    // refreshed token at ~/.config/burndown/token.json (chmod 600).
    // Never writes back to the Keychain. Token never logged.

    private struct Tok { var access: String; var refresh: String; var expMs: Double; var scopes: [String]; var plan: String? = nil; var email: String? = nil; var org: String? = nil }

    private static func tokenStore() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/burndown/token.json")
    }

    private static func loadStored() -> Tok? {
        guard let d = try? Data(contentsOf: tokenStore()),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let a = o["access_token"] as? String, let r = o["refresh_token"] as? String else { return nil }
        return Tok(access: a, refresh: r, expMs: (o["expires_at"] as? Double) ?? 0,
                   scopes: (o["scopes"] as? [String]) ?? [],
                   email: o["email"] as? String, org: o["org"] as? String)
    }

    private static func saveStored(_ t: Tok) {
        // A QA run must never replace the owner's real token file with whatever it got hold of.
        guard !sandboxed else { return }
        var o: [String: Any] = ["access_token": t.access, "refresh_token": t.refresh,
                                "expires_at": t.expMs, "scopes": t.scopes]
        if let e = t.email { o["email"] = e }
        if let g = t.org { o["org"] = g }
        let url = tokenStore()
        // Private from birth: 0700 directory, and the file is CREATED with 0600 (no window where
        // a default-permission file exists before a later chmod). Keychain storage is queued for
        // the Developer ID build; an ad-hoc identity changes every rebuild and would re-prompt.
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.deletingLastPathComponent().path)
        if let d = try? JSONSerialization.data(withJSONObject: o) {
            FileManager.default.createFile(atPath: url.path, contents: d,
                                           attributes: [.posixPermissions: 0o600])
        }
        forgetSignedIn()
    }

    /// Email/org are returned only in the OAuth token-exchange response - capture them
    /// there (or fall back to Claude Code's ~/.claude.json oauthAccount).
    private static func readClaudeJsonAccount() -> (String?, String?) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        guard let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let acct = o["oauthAccount"] as? [String: Any] else { return (nil, nil) }
        let email = (acct["emailAddress"] as? String) ?? (acct["email_address"] as? String) ?? (acct["email"] as? String)
        let org = (acct["organizationName"] as? String) ?? (acct["organization_name"] as? String)
        return (email, org)
    }

    /// Derive the plan label from the LIVE ~/.claude.json oauthAccount, which reflects the account
    /// currently signed into Claude Code/Desktop. This is authoritative. The Keychain
    /// "subscriptionType" can be a stale, dead credential from an older CLI login (it can stay
    /// frozen on "pro" after an account is upgraded to Max), so we prefer this source.
    static func planFromClaudeJson() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json")
        guard let d = try? Data(contentsOf: url),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let acct = o["oauthAccount"] as? [String: Any] else { return nil }
        let tier = (acct["organizationRateLimitTier"] as? String)
            ?? (acct["userRateLimitTier"] as? String) ?? ""
        let type = (acct["organizationType"] as? String) ?? ""
        return planLabel(tier: tier, type: type, sub: acct["subscriptionType"] as? String)
    }

    /// The plan's display name for a tier/type pair (the mapping itself is `planLabel` in
    /// Sources/UsageParse.swift, where the headless suite can check it).
    static func planLabel(tier: String, type: String, sub: String?) -> String? {
        planDisplayName(tier: tier, type: type, sub: sub)
    }

    /// Publish the signed-in identity (email/org) to the snapshot for the Account UI.
    func publishAccount() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var email = Self.loadStored()?.email
            var org = Self.loadStored()?.org
            if email == nil { let a = Self.readClaudeJsonAccount(); email = a.0; org = org ?? a.1 }
            DispatchQueue.main.async {
                guard let self else { return }
                var s = self.snapshot; s.accountEmail = email; s.accountOrg = org; self.snapshot = s
            }
        }
    }

    /// Consent gate for borrowing Claude Code's credential. Set from settings.borrowCLI at startup
    /// and on change. When false, the app NEVER reads ~/.claude/.credentials.json or the CLI's
    /// Keychain item, so sign-out sticks and a fresh install touches nothing without permission.
    /// The only readers are readKeychainCreds' two callers, ensureAccessToken and logPlanFields,
    /// and both check this first. cliSignInPresent only asks whether the file or the item EXISTS
    /// (no -w, the secret is not read), so the welcome screen can offer the choice at all.
    static var cliBootstrapAllowed = false {
        didSet {
            // Consent just changed: whatever the last look at the credential found is out of date.
            guard cliBootstrapAllowed != oldValue else { return }
            authMemoLock.lock(); emptyBootstrap = nil; authMemoLock.unlock()
        }
    }

    /// Why the last attempt to borrow Claude Code's credential produced nothing, for the onboarding
    /// button to explain. Claude Code 2.1.3xx still writes its Keychain item but leaves the token
    /// fields empty (the real tokens live elsewhere now), so "present but unusable" is the common
    /// case and deserves its own message rather than "no sign-in on this Mac".
    enum BootstrapFailure { case noCredential, emptyToken, expired }
    static var lastBootstrapFailure: BootstrapFailure? = nil

/// One token refresh at a time, and everyone else gets ITS answer.
///
/// Coalescing rather than queueing, because a second refresh is not merely wasteful here: refreshing
/// rotates the refresh token, so the loser of a race presents one that was invalidated a moment ago,
/// fails, and drops the user back to local estimates with nothing on screen to explain it.
actor RefreshGate {
    private var inFlight: Task<String?, Never>?
    func run(_ make: @Sendable @escaping () async -> String?) async -> String? {
        if let t = inFlight { return await t.value }
        let t = Task { await make() }
        inFlight = t
        let v = await t.value
        inFlight = nil
        return v
    }
}

    /// Serialises token refreshes. A refresh ROTATES the refresh token: the old one stops working
    /// the moment the new one is issued. Two refreshes racing means the slower one presents a token
    /// that has just been invalidated, fails, and drops the user back to local estimates with no
    /// explanation. Only one may be in flight, and whoever else arrives waits and re-reads the
    /// result rather than starting a second one.
    private static let refreshGate = RefreshGate()

    // What the two dead ends below remember, so a sign-in that cannot work is not tried again on
    // every 20-second retry. The rules and the measurement behind them are in FetchSchedule
    // ("Sign-ins that cannot work"). In memory only: a relaunch tries everything once more.
    private static let authMemoLock = NSLock()
    /// The refresh token the service last rejected as invalid, and when.
    private static var rejectedRefresh: (token: String, at: Date)?
    /// When Claude Code's credential last gave nothing usable, and its file's date at that moment.
    private static var emptyBootstrap: (at: Date, credentialFile: Date?)?
    /// The last "no token" line written to the diagnostic log (see dbgOnChange).
    private static var lastTokenNote: String?

    /// May this refresh token be posted now? False only for one the service has rejected recently.
    private static func mayPostRefresh(_ token: String, forced: Bool) -> Bool {
        authMemoLock.lock(); defer { authMemoLock.unlock() }
        guard let r = rejectedRefresh, r.token == token else { return true }
        return FetchSchedule.mayRetryRejectedRefresh(now: Date(), rejectedAt: r.at, forced: forced)
    }

    /// Remember (or, with nil, forget) the refresh token the service rejected as invalid.
    private static func noteRejectedRefresh(_ token: String?) {
        authMemoLock.lock(); defer { authMemoLock.unlock() }
        rejectedRefresh = token.map { ($0, Date()) }
    }

    /// Remember that Claude Code's credential gave nothing usable just now, or forget it.
    private static func noteEmptyBootstrap(_ empty: Bool, credentialFile: Date?) {
        authMemoLock.lock(); defer { authMemoLock.unlock() }
        emptyBootstrap = empty ? (Date(), credentialFile) : nil
    }

    /// May Claude Code's credential be read now? False only shortly after it gave nothing usable.
    private static func mayReadBootstrap(credentialFile: Date?, forced: Bool) -> Bool {
        authMemoLock.lock(); defer { authMemoLock.unlock() }
        guard let e = emptyBootstrap else { return true }
        return FetchSchedule.mayRetryBootstrap(now: Date(), emptyAt: e.at,
                                               credentialChanged: e.credentialFile != credentialFile, forced: forced)
    }

    /// A diagnostic line that would otherwise repeat on every retry: written when it differs from
    /// the last one, and not again until something else has been noted (nil clears it).
    private static func dbgOnChange(_ note: String?) {
        authMemoLock.lock()
        let changed = note != lastTokenNote
        lastTokenNote = note
        authMemoLock.unlock()
        if changed, let note { dbg(note) }
    }

    private static func claudeCredentialFileDate() -> Date? {
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    private static func ensureAccessToken(forced: Bool = false) async -> String? {
        let now = Date().timeIntervalSince1970 * 1000
        if let s = loadStored() {
            if s.expMs > now + 60_000 { return s.access }
            let got: String? = await refreshGate.run {
                // Re-read inside the gate: another caller may have refreshed while this one waited,
                // in which case there is a perfectly good token on disk and nothing left to do.
                let fresh = Date().timeIntervalSince1970 * 1000
                let base = loadStored() ?? s
                if base.expMs > fresh + 60_000 { return base.access }
                // A token the service has already rejected is not posted again on every retry.
                guard mayPostRefresh(base.refresh, forced: forced) else { return nil }
                if let r = await refresh(base) { saveStored(r); dbg("refresh=ok(stored)"); return r.access }
                dbg("refresh=failed(stored)")
                return nil
            }
            if let got { return got }
        }
        guard cliBootstrapAllowed else { dbgOnChange("bootstrap=disabled(no consent)"); return nil }
        // Claude Code's credential gave nothing a moment ago: do not launch the Keychain helper
        // again on every retry. lastBootstrapFailure keeps what the last real look found.
        // The wait ends after five minutes, or sooner when the user refreshes by hand, opens the
        // card or the Account window (userIsLooking), or, where Claude Code keeps its credential
        // in a file, when that file is written. On macOS it is in the Keychain and there is no
        // such file, so its date is nil before and after a sign-in and says nothing.
        let credentialFile = claudeCredentialFileDate()
        guard mayReadBootstrap(credentialFile: credentialFile, forced: forced) else { return nil }
        guard let kc = readKeychainCreds() else {
            noteEmptyBootstrap(true, credentialFile: credentialFile)
            lastBootstrapFailure = lastParseHadEmptyToken ? .emptyToken : .noCredential
            dbg(lastParseHadEmptyToken ? "bootstrap=empty-token (Claude Code keeps its tokens elsewhere now)"
                                       : "bootstrap=no-creds")
            return nil
        }
        // Use the CLI's credential only while its access token is still valid. Spending the CLI's
        // refresh token would rotate it and could invalidate the user's own Claude Code login, so
        // when it expires we surface the sign-in cue instead of refreshing on its behalf.
        if kc.expMs > now + 60_000 {
            noteEmptyBootstrap(false, credentialFile: credentialFile)
            lastBootstrapFailure = nil; saveStored(kc); return kc.access
        }
        noteEmptyBootstrap(true, credentialFile: credentialFile)
        lastBootstrapFailure = .expired
        dbg("bootstrap=cli-token-expired (not spending the CLI refresh token)")
        return nil
    }

    private static func refresh(_ t: Tok) async -> Tok? {
        guard !t.refresh.isEmpty else { return nil }
        var req = URLRequest(url: TOKEN_URL, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Minimal body only. Sending `scope` or an `anthropic-version` header on the refresh
        // grant makes Anthropic reject it with invalid_grant - that was the real cause of the
        // token dying every time the 8h access token expired. Verified: this minimal form works.
        let body: [String: Any] = ["grant_type": "refresh_token", "client_id": OAUTH_CLIENT_ID,
                                   "refresh_token": t.refresh, "expires_in": 28800]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, resp) = try? await URLSession.shared.data(for: req) else {
            dbg("refreshHTTP=0"); return nil
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200,
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let a = o["access_token"] as? String else {
            // Same rule as the sign-in path: a 200 body here is the rotated token pair.
            if code == 200 {
                dbg("refreshHTTP=200 but the body was not a token pair")
            } else if let b = String(data: data, encoding: .utf8) {
                dbg("refreshHTTP=\(code) body=\(b.prefix(140))")
            } else { dbg("refreshHTTP=\(code)") }
            // "invalid_grant" is the service saying this refresh token is dead (expired, revoked,
            // or already rotated). Remember it, so the retries that follow do not post it again.
            if code == 400 || code == 401,
               let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (o["error"] as? String) == "invalid_grant" {
                noteRejectedRefresh(t.refresh)
                dbg("refresh token rejected as invalid: leaving it alone for an hour (a new sign-in is tried at once)")
            }
            return nil
        }
        noteRejectedRefresh(nil)
        let rt = (o["refresh_token"] as? String) ?? t.refresh
        let exp = Date().timeIntervalSince1970 * 1000 + (((o["expires_in"] as? Double) ?? 28800) * 1000)
        return Tok(access: a, refresh: rt, expMs: exp, scopes: t.scopes)
    }

    /// Is a Claude Code sign-in present on this Mac? Presence check only: the credential file's
    /// existence, or the Keychain item's existence (no -w, so the secret itself is never read).
    static func cliSignInPresent() -> Bool {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
        if FileManager.default.fileExists(atPath: file.path) { return true }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", KEYCHAIN_SERVICE]
        p.standardOutput = Pipe(); p.standardError = Pipe()
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private static func readKeychainCreds() -> Tok? {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/.credentials.json")
        if let data = try? Data(contentsOf: file), let t = parseCreds(data) { return t }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        do { try p.run() } catch { dbg("keychain=launch-failed"); return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { dbg("keychain=exit\(p.terminationStatus)"); return nil }
        return parseCreds(data)
    }

    /// Set by `parseCreds` when the credential had an `accessToken` field with nothing in it: the
    /// shape Claude Code 2.1.3xx writes. Read by `ensureAccessToken` to name the failure.
    private static var lastParseHadEmptyToken = false

    private static func parseCreds(_ data: Data) -> Tok? {
        lastParseHadEmptyToken = false
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { dbg("parseCreds=not-json"); return nil }
        let inner = (obj["claudeAiOauth"] as? [String: Any]) ?? obj
        let token = (inner["accessToken"] as? String) ?? ""
        dbg("parseCreds keys=[\(inner.keys.sorted().joined(separator: ","))] sub=\((inner["subscriptionType"] as? String) ?? "nil") tier=\((inner["rateLimitTier"] as? String) ?? "nil") hasToken=\(inner["accessToken"] != nil) tokenEmpty=\(token.isEmpty)")
        guard !token.isEmpty else {
            if inner["accessToken"] != nil { lastParseHadEmptyToken = true }
            return nil
        }
        let a = token
        let exp = (inner["expiresAt"] as? Double) ?? (inner["expiresAt"] as? Int).map(Double.init) ?? 0
        var plan: String? = nil
        if let sub = inner["subscriptionType"] as? String, !sub.isEmpty {
            // The tier decides between Max and Ultra ("default_claude_max_20x" is Ultra since the
            // October 30, 2026 rename); the subscription type alone reads as "Max" / "Pro".
            plan = planDisplayName(tier: (inner["rateLimitTier"] as? String) ?? "", type: "", sub: sub)
        }
        return Tok(access: a, refresh: (inner["refreshToken"] as? String) ?? "", expMs: exp,
                   scopes: (inner["scopes"] as? [String]) ?? [], plan: plan)
    }

    /// One-shot: work out the plan name and publish it. The Claude Code credential is read only
    /// when the user has consented to borrowing it (cliBootstrapAllowed).
    func logPlanFields() {
        // A QA run shows a sample plan; it reads nothing from the owner's account files.
        guard !Self.sandboxed else { return }
        // Read on the calling thread, which is the main thread for every caller, so the value is
        // the consent in force right now and the background read below cannot race a change.
        let mayReadCredential = Self.cliBootstrapAllowed
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // Prefer the live account record. Fall back to the Claude Code credential only when it
            // is absent AND the user said yes to borrowing it: without that consent the credential
            // file and the Keychain item are never opened, which is what PRIVACY.md promises.
            let jsonPlan = Self.planFromClaudeJson()
            let plan = jsonPlan ?? (mayReadCredential ? Self.readKeychainCreds()?.plan : nil)
            Self.dbg("logPlanFields plan=\(plan ?? "nil") json=\(jsonPlan ?? "nil")")
            guard let plan else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                var s = self.snapshot; s.plan = plan; self.snapshot = s
            }
        }
    }

    // MARK: - Live cache (percentages only, for resilience + instant first paint)

    private func writeLiveCache(_ api: APIUsage) {
        // A QA run's snapshot may be sample data; it must not land in the owner's real cache
        // (or, through the call at the end, in the statusline contract).
        guard !Self.sandboxed else { return }
        var root = encodeLiveCache(api)
        root["updated"] = ISO8601DateFormatter().string(from: Date())
        // Persist the account identity too (no secrets) so the menu + Account window are instant on
        // relaunch instead of waiting on a network fetch (which caused lag + a growing/relocating window).
        if let pl = snapshot.plan { root["plan"] = pl }
        if let em = snapshot.accountEmail { root["email"] = em }
        if let og = snapshot.accountOrg { root["org"] = og }
        try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        // Owner-only from the instant it exists: this holds account email, org and plan.
        if let data = try? JSONSerialization.data(withJSONObject: root, options: .prettyPrinted) {
            writePrivate(data, to: cacheURL)
        }
        writeBurndownContract()
    }

    /// Tokens/min over the last 60s, pushed in by the app layer (which owns LiveActivity).
    /// The engine cannot compute it: it is a streaming reading, not a cumulative API figure.
    var liveBurnPerMin: Double = 0

    /// Stable machine-readable contract for external tools (Raycast / Stream Deck / scripts /
    /// statuslines): mirrors the live numbers into ~/.config/burndown/burndown-live.json
    /// using the versioned BurndownLive shape (Sources/LiveContract.swift).
    private func writeBurndownContract() {
        // The statusline and other tools read this file; sample numbers from a QA run must not.
        guard !Self.sandboxed else { return }
        let iso = ISO8601DateFormatter()
        let live = BurndownLive(
            schemaVersion: 1,
            generatedAt: iso.string(from: Date()),
            plan: snapshot.plan,
            sessionPct: snapshot.sessionPct,
            weeklyPct: snapshot.weeklyPct,
            opusPct: snapshot.apiOpus?.pct,
            sonnetPct: snapshot.apiSonnet?.pct,
            sessionResetAt: snapshot.sessionResetAt.map { iso.string(from: $0) },
            weeklyResetAt: snapshot.weeklyResetAt.map { iso.string(from: $0) },
            burnPerMin: liveBurnPerMin > 0 ? liveBurnPerMin : nil,
            sessionCost: snapshot.sessionCost > 0 ? snapshot.sessionCost : nil,
            sessionLimitAbsent: snapshot.sessionLimitAbsent ? true : nil,
            modelLimits: snapshot.modelLimits.isEmpty ? nil : snapshot.modelLimits.map {
                BurndownLiveCap(label: $0.label, pct: $0.pct, resetAt: $0.resetAt.map { iso.string(from: $0) })
            }
        )
        let url = cacheURL.deletingLastPathComponent().appendingPathComponent("burndown-live.json")
        // Carries the current chat's name, so it is owner-only like everything else here.
        if let d = encodeBurndownLive(live).data(using: .utf8) { writePrivate(d, to: url) }
    }

    private func loadLiveCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        // The cache is read into a fresh snapshot at init, so absorbing it is assigning it, with
        // one guarantee on top: a cache written from the no-session-limit state comes back as
        // that state, never as a session window the account does not have.
        snapshot.absorb(decodeLiveCache(obj))
        if let pl = obj["plan"] as? String { snapshot.plan = pl }
        if let em = obj["email"] as? String { snapshot.accountEmail = em }
        if let og = obj["org"] as? String { snapshot.accountOrg = og }
        // Restore the cache's own age: without it, a relaunch shows hours-old numbers
        // under a fresh LIVE badge. With it, the existing stale threshold engages immediately.
        snapshot.liveUpdated = (obj["updated"] as? String).flatMap(parseISO)
    }

    // MARK: - Local cap resolution

    private func resolveCap(blocks: [Block], excludingStart: Date?) -> Int {
        if let o = configuredCap("sessionCap"), o > 0 { return o }
        let prior = blocks.filter { $0.start != excludingStart && $0.fresh > 50_000 }.map { $0.fresh }.sorted()
        guard !prior.isEmpty else { return 1_000_000 }
        return max(1_000_000, prior[Int((Double(prior.count - 1) * 0.90).rounded())])
    }

    private func resolveWeeklyCap(entries: [Entry], now: Date) -> Int {
        if let o = configuredCap("weeklyCap"), o > 0 { return o }
        let cal = Calendar.current
        var byDay: [Date: Int] = [:]
        for e in entries { byDay[cal.startOfDay(for: e.ts), default: 0] += e.freshTokens }
        guard let firstDay = byDay.keys.min() else { return 2_000_000 }
        let today = cal.startOfDay(for: now)
        var sums: [Int] = []
        var end = cal.date(byAdding: .day, value: 6, to: firstDay)!
        while end < today {
            var s = 0
            for k in 0..<7 { if let day = cal.date(byAdding: .day, value: -k, to: end) { s += byDay[day] ?? 0 } }
            sums.append(s); end = cal.date(byAdding: .day, value: 1, to: end)!
        }
        let prior = sums.filter { $0 > 100_000 }.sorted()
        guard !prior.isEmpty else { return 2_000_000 }
        return max(2_000_000, prior[Int((Double(prior.count - 1) * 0.90).rounded())])
    }

    private func configuredCap(_ key: String) -> Int? {
        guard let data = try? Data(contentsOf: configURL),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cap = obj[key] as? Int else { return nil }
        return cap
    }

    // MARK: - Local snapshot computation

    /// `blocks` is `buildBlocks(entries)`, passed in because every caller needs it as well.
    private static func computeSnapshot(entries: [Entry], blocks: [Block], cap: Int, weeklyCap: Int, now: Date,
                                        weeklyResetAt: Date? = nil) -> UsageSnapshot {
        var snap = UsageSnapshot()
        snap.sessionCap = cap
        snap.weeklyCap = weeklyCap
        if let active = blocks.last, now < active.start.addingTimeInterval(FIVE_HOURS) {
            snap.sessionFresh = active.fresh
            snap.sessionCost = active.cost
            snap.resetAt = active.start.addingTimeInterval(FIVE_HOURS)
        }
        // The local estimate covers the same week the service is measuring, when the last live
        // answer told us where that week starts. A rolling seven days does not line up with a fixed
        // window, so the estimate disagreed with the live figure it stands in for, most visibly
        // right after a reset when a rolling week still carries the previous week's work.
        let weekAgo = weeklyResetAt.flatMap { $0 > now ? $0.addingTimeInterval(-WEEK) : nil }
            ?? now.addingTimeInterval(-WEEK)
        // The family of a model name is worked out once per distinct name, not once per entry
        // (it lowercases and searches the name). Each family's cost is still added up entry by
        // entry in the same order as before, so the sums are the same to the last bit.
        var familyOf: [SharedText: Int] = [:]      // model name → index into the two arrays below
        var familyNames: [String] = [], familyCost: [Double] = []
        var lastModel: SharedText? = nil, lastFamily = -1
        for e in entries where e.ts >= weekAgo {
            snap.weeklyFresh += e.freshTokens
            snap.weeklyCost += e.cost
            if lastFamily < 0 || e.model != lastModel {
                lastModel = e.model
                if let i = familyOf[e.model] { lastFamily = i } else {
                    let name = modelFamily(e.model.text)
                    if let i = familyNames.firstIndex(of: name) { lastFamily = i } else {
                        familyNames.append(name); familyCost.append(0); lastFamily = familyNames.count - 1
                    }
                    familyOf[e.model] = lastFamily
                }
            }
            familyCost[lastFamily] += e.cost
        }
        var byFamily: [String: Double] = [:]
        for (name, cost) in zip(familyNames, familyCost) { byFamily[name] = cost }
        // Per-model share of the week (all models, not just the API-capped ones). Sorted biggest
        // first; ties broken by name for determinism. Drops zero/negative-cost families.
        let total = byFamily.values.reduce(0, +)
        snap.modelUsage = byFamily
            .filter { $0.value > 0 }
            .map { ModelUse(label: $0.key, cost: $0.value, share: total > 0 ? $0.value / total : 0) }
            .sorted { $0.cost != $1.cost ? $0.cost > $1.cost : $0.label < $1.label }
        snap.lastUpdated = now
        return snap
    }

    private static func buildBlocks(_ entries: [Entry]) -> [Block] {
        guard !entries.isEmpty else { return [] }
        // Only the three fields a block is built from are sorted, not the whole entries (each
        // carries three strings, so sorting those meant copying and reference counting all of
        // them on every refresh). The sort is stable, so entries with the same timestamp keep
        // the order they had, exactly as when the entries themselves were sorted.
        let sorted = entries.map { (ts: $0.ts, freshTokens: $0.freshTokens, cost: $0.cost) }.sorted { $0.ts < $1.ts }
        var blocks: [Block] = []
        func floorHour(_ d: Date) -> Date {
            Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / 3600).rounded(.down) * 3600)
        }
        for e in sorted {
            if var last = blocks.last,
               e.ts < last.start.addingTimeInterval(FIVE_HOURS),
               e.ts.timeIntervalSince(last.lastTs) < FIVE_HOURS {
                last.fresh += e.freshTokens; last.cost += e.cost; last.lastTs = e.ts
                blocks[blocks.count - 1] = last
            } else {
                var b = Block(start: floorHour(e.ts), lastTs: e.ts)
                b.fresh = e.freshTokens; b.cost = e.cost
                blocks.append(b)
            }
        }
        return blocks
    }

    private static func recordsFrom(_ entries: [Entry]) -> [UsageRecord] {
        entries.map {
            UsageRecord(date: $0.ts, model: $0.model, project: $0.project,
                        session: $0.session, input: $0.input, output: $0.output,
                        cache5m: $0.cache5m, cache1h: $0.cache1h, cacheRead: $0.cacheRead)
        }
    }

    /// The ~/.claude/projects/<dir> folder a log file belongs to (the project key for attribution).
    /// Display name from Claude Code's ENCODED project folder, e.g. "-Users-someone-dev-app".
    /// The encoding just swaps "/" for "-", so the home directory encodes to a string containing
    /// the ACCOUNT NAME. That must never reach the screen: it is unreadable as a project name and
    /// it puts the user's identity into every screenshot. The full-parse path above resolves the
    /// real cwd instead; this one runs on the hot incremental read, which deliberately never
    /// re-reads the file head, so it decodes what it has and refuses to show the home prefix.
    private static func projectDisplayName(_ url: URL, home: String) -> String {
        let parts = url.pathComponents
        guard let i = parts.firstIndex(of: "projects"), i + 1 < parts.count else { return kUnknownProject }
        let encoded = parts[i + 1]
        let encodedHome = home.replacingOccurrences(of: "/", with: "-")
        if encoded == encodedHome { return kHomeProject }
        var rest = encoded
        if encoded.hasPrefix(encodedHome + "-") { rest = String(encoded.dropFirst(encodedHome.count + 1)) }
        let leaf = rest.split(separator: "-").last.map(String.init) ?? rest
        return leaf.isEmpty ? kHomeProject : leaf
    }

    // Per-file parsed-entry cache. loadEntries used to re-read and re-parse EVERY file modified in the
    // last week, in full, on every call - and it is called every ~2s while active, so on a heavy user
    // it pegged a background core. Now each file's parsed entries are cached by (mod-date, size); an
    // unchanged file is skipped entirely, so only the one or two files actually being written get
    // re-parsed. Keyed items carry the dedup key so cross-file de-duplication still happens at merge.
    // `offset` = bytes already parsed (a line boundary); `size` = file size at last scan (for the
    // unchanged check). A grown file is read from `offset` only; the trailing partial line is left
    // for the next scan.
    // `key` is the de-duplication key as a 64-bit hash (ScanCache.keyHash, the same one the Insights
    // scan uses; 0 = the line had no message id). It used to be the id string itself, a second
    // small allocation per record. `firstTs` and `maxTs` are the earliest and latest record in the
    // file, kept here so the merge does not have to walk every file's records to find them.
    //
    // The lines are kept packed (PackedUsage, 40 bytes each; they used to be 112). This cache
    // holds every line of every log in the kept history, copies included, so it is the largest
    // thing the app keeps in memory. What a packed line leaves out is kept once per log instead
    // of once per line: the project, and the chat title the lines were read under.
    private struct FileEntries {
        let mod: Date; let size: UInt64; let offset: UInt64
        let items: [PackedUsage]
        /// The counts of any line too large to pack, by its place in `items`. Empty for real logs.
        let wide: [Int: PackedUsage.Wide]
        let project: SharedText
        /// The chat title each stretch of `items` was read under: `items[..<upTo]` of the first,
        /// then on to the next one's `upTo`. One stretch, unless the chat was given its title
        /// between two reads: the lines read before keep the title they were read with, as they
        /// did when every line carried its own copy.
        let sessions: [(upTo: Int, text: SharedText)]
        let firstTs: Date   // .distantFuture when the file has no usage records
        let maxTs: Date     // .distantPast when the file has no usage records
        /// Set when the file's records have all fallen out of the kept history and were let go:
        /// the date of its last record. `items` is empty then. See ParkedLog.
        var parkedNewest: Date? = nil
    }
    private var entryCache: [String: FileEntries] = [:]
    /// The models the packed lines name by number, each with its price, looked up once. Guarded
    /// by entryCacheLock like the cache itself. A model is never removed, so a number stays good.
    private var packedModels: [(text: SharedText, price: Price)] = []
    private var packedModelNumber: [SharedText: UInt32] = [:]
    /// Goes up whenever `entryCache` changes at all (see MergeStamp). Guarded by the same lock.
    private var entryCacheVersion: UInt64 = 0
    private let entryCacheLock = NSLock()
    /// What the passes over the log files have covered so far (see loadEntries). `generation` is
    /// the LogIndex generation the last pass worked through. `coveredSince` is the date such that
    /// every log NOT in the cache was last changed before it, so a window that starts no earlier
    /// has nothing to find among them. nil until a pass has completed, and again after a pass
    /// that could not open a file. Guarded by entryCacheLock, like everything below.
    private var filePass: (generation: UInt64, coveredSince: Date)?
    /// The latest last-record date among the parked files. A kept history that starts after it
    /// reaches none of them (ParkedLog).
    private var newestParked: Date = .distantPast
    private var lastParkPass: Date = .distantPast
    /// The last merge made for the quick refresh, kept so that a refresh which finds no log
    /// changed hands back the same list instead of sorting and de-duplicating the week again.
    private var quickMerge: (stamp: MergeStamp, entries: [Entry])?
    /// Only ever used inside loadEntries, under entryCacheLock. They used to be created afresh on
    /// every call, every couple of seconds, and creating one is not cheap.
    private static let entryISO: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let entryISONoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let usageNeedle = Data("\"usage\"".utf8)

    /// Parse the usage lines out of a byte buffer (only lines whose bytes contain the usage needle are
    /// decoded, so huge tool-output lines cost a memchr). Returns the parsed items and how many bytes
    /// were consumed up to the last complete line (the trailing partial line is not consumed).
    private static func parseUsageBytes(_ data: Data, _ iso: ISO8601DateFormatter,
                                        _ isoNoFrac: ISO8601DateFormatter) -> (items: [(ParsedUsage, UInt64)], consumed: UInt64) {
        var items: [(ParsedUsage, UInt64)] = []
        // Parse ONLY the complete lines. The trailing piece after the last newline is not consumed
        // (see `consumed` below), so parsing it here would hand back an entry whose bytes the next
        // scan reads again: one write landing exactly on a line boundary, and that message is
        // counted twice. Deciding the boundary once, before the loop, is what keeps the two in step.
        let lastNL = data.lastIndex(of: 0x0A)
        let complete = lastNL.map { data[data.startIndex...$0] } ?? Data()[...]
        for lineData in complete.split(separator: 0x0A, omittingEmptySubsequences: false) {
            guard lineData.range(of: Self.usageNeedle) != nil, let line = String(data: lineData, encoding: .utf8),
                  let ld = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: ld) as? [String: Any],
                  let tsStr = obj["timestamp"] as? String,
                  let message = obj["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let ts = fastISO8601Date(tsStr) ?? iso.date(from: tsStr) ?? isoNoFrac.date(from: tsStr) else { continue }
            let key = ScanCache.keyHash((message["id"] as? String).map { $0 + ":" + ((obj["requestId"] as? String) ?? "") } ?? "")
            let cc = usage["cache_creation"] as? [String: Any]
            let totalCreate = (usage["cache_creation_input_tokens"] as? Int) ?? 0
            let c5 = (cc?["ephemeral_5m_input_tokens"] as? Int)
            let c1 = (cc?["ephemeral_1h_input_tokens"] as? Int) ?? 0
            let input = (usage["input_tokens"] as? Int) ?? 0
            let output = (usage["output_tokens"] as? Int) ?? 0
            let cache5m = c5 ?? (cc == nil ? totalCreate : 0)   // no breakdown → treat as 5m
            let cacheRead = (usage["cache_read_input_tokens"] as? Int) ?? 0
            let model = SharedText((message["model"] as? String) ?? "unknown")
            items.append((ParsedUsage(
                ts: ts, input: input, output: output, cache5m: cache5m, cache1h: c1, cacheRead: cacheRead,
                model: model), key))
        }
        // Consume exactly what was parsed: through the last newline. A trailing partial line is
        // left for the next scan, which reads it once the rest of it exists.
        let consumed = lastNL.map { UInt64(data.distance(from: data.startIndex, to: $0) + 1) } ?? 0
        return (items, consumed)
    }

    /// How much of a log is held in memory at a time while it is parsed.
    private static let readChunk = 4 << 20

    /// Parse the usage lines of an open log from `offset` to its end, a few megabytes at a time.
    ///
    /// The whole remainder used to be read into memory in one piece. A single conversation's log
    /// can run to hundreds of megabytes, and the first scan after launch reads such files from the
    /// start, so the launch peak was set by the largest log on the machine (measured: 0.5 to
    /// 0.65 GB on a folder whose largest log is 277 MB). Reading in pieces gives the same records:
    /// each piece is parsed up to its last complete line and the rest is carried into the next
    /// piece, which is the rule the incremental scan already relies on between two scans
    /// (CUB_SCAN_SELFTEST checks it on the real logs). `consumed` ends just after the last complete
    /// line, exactly as before; a trailing partial line is left for the next scan.
    private static func parseUsage(from h: FileHandle, at offset: UInt64, _ iso: ISO8601DateFormatter,
                                   _ isoNoFrac: ISO8601DateFormatter) -> (items: [(ParsedUsage, UInt64)], consumed: UInt64) {
        var items: [(ParsedUsage, UInt64)] = []
        var consumed: UInt64 = 0
        var carried = Data()   // the bytes after the last complete line read so far
        try? h.seek(toOffset: offset)
        var atEnd = false
        while !atEnd {
            autoreleasepool {
                guard let piece = try? h.read(upToCount: readChunk), !piece.isEmpty else { atEnd = true; return }
                // Only the new piece is searched for a line break. A piece without one is the
                // middle of a single long line: it is added to what is carried and nothing is
                // parsed yet. The carried bytes used to be copied and searched again with every
                // piece, so one line of many megabytes cost its length squared.
                guard let lastNL = piece.lastIndex(of: 0x0A) else { carried.append(piece); return }
                let cut = piece.index(after: lastNL)
                let head = piece[piece.startIndex..<cut]
                let buffer = carried.isEmpty ? head : carried + head
                let (found, used) = parseUsageBytes(buffer, iso, isoNoFrac)
                items.append(contentsOf: found)
                consumed += used   // the buffer ends on a line break, so all of it was used
                carried = Data(piece[cut...])
            }
        }
        return (items, consumed)
    }

    // QA (CUB_SCAN_SELFTEST): prove the delta read counts identically to a full read, on the REAL
    // logs. For each file: parse it whole, then parse it in two chunks split at a byte boundary
    // exactly the way the incremental scanner would (chunk 1 to its last newline, chunk 2 from there),
    // and assert the token totals + entry counts match. This is the correctness guarantee for the
    // partial-line / offset handling.
    static func scanSelfTest() -> String {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoNoFrac = ISO8601DateFormatter(); isoNoFrac.formatOptions = [.withInternetDateTime]
        guard let walker = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return "no projects dir" }
        var files = 0, mismatches = 0, tFull = 0, tDelta = 0, cFull = 0, cDelta = 0
        for case let url as URL in walker {
            guard url.pathExtension == "jsonl", let all = try? Data(contentsOf: url), all.count > 4 else { continue }
            files += 1
            let full = parseUsageBytes(all, iso, isoNoFrac).items
            let mid = all.count / 2
            let (i1, consumed1) = parseUsageBytes(Data(all[0..<mid]), iso, isoNoFrac)
            let (i2, _) = parseUsageBytes(Data(all[Int(consumed1)..<all.count]), iso, isoNoFrac)
            let delta = i1 + i2
            let ff = full.reduce(0) { $0 + $1.0.freshTokens }, fd = delta.reduce(0) { $0 + $1.0.freshTokens }
            tFull += ff; tDelta += fd; cFull += full.count; cDelta += delta.count
            if ff != fd || full.count != delta.count { mismatches += 1 }
        }
        let ok = tFull == tDelta && cFull == cDelta && mismatches == 0
        return "files=\(files) fullTokens=\(tFull) deltaTokens=\(tDelta) fullCount=\(cFull) deltaCount=\(cDelta) mismatches=\(mismatches) -> \(ok ? "PASS" : "FAIL")"
    }

    /// `since` is the window the CALLER wants back. `retain` is how far back the shared cache keeps
    /// its parsed entries, and it must be the DEEPEST window any caller uses - not this call's.
    /// Three callers share this one cache with different windows (quickRefresh ~7d, fullScan 30-90d,
    /// cliDump 30d). Pruning to the current caller's window meant the ~2s quickRefresh threw away
    /// every file older than a week, and the next fullScan re-read and re-parsed all of them from
    /// byte zero; measured on the owner's own logs that was 1.22 GB every 10 minutes, plus 162 MB
    /// re-parsed on EVERY quickRefresh tick from 18 files that are touched recently but whose last
    /// usage entry is older than the quick window. That is what pegged a core. Retention is now a
    /// property of the engine, so a deep entry survives a shallow scan.
    ///
    /// `quick` marks the call from quickRefresh, the one that repeats every couple of seconds: its
    /// merged list is kept, and handed back as it is while no log has changed.
    private func loadEntries(since: Date, retain: Date, quick: Bool = false) -> (entries: [Entry], stamp: MergeStamp) {
        entryCacheLock.lock(); defer { entryCacheLock.unlock() }
        // The shared index, not a walk of the tree. This runs every couple of seconds while a chat
        // is active, and listing thousands of files each time was the largest single cost in it.
        let index = LogIndex.shared.listing(changedSince: filePass?.generation)
        let files = index.files
        let iso = Self.entryISO, isoNoFrac = Self.entryISONoFrac
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        // Which files to look at. Looking every one of them up in the cache, thousands of lookups,
        // was done on every refresh, and nearly always to find that nothing had changed. A file
        // needs looking at only if it changed since the last pass, or if this call asks for more
        // than the passes so far have covered: a window starting earlier than any before it (a
        // log left out as too old may now belong), or a kept history that now reaches a parked
        // file. Otherwise the index's list of changed files is the whole job, and when that list
        // is empty there is no pass at all.
        let covered = filePass?.coveredSince
        // The cut-off for "too old to read". Never later than what earlier passes used, so a log
        // that changes is judged by the deepest window in use, as a pass over every file would.
        let floor = covered.map { min(since, $0) } ?? since
        var changedOnly: [String]? = nil
        if let covered, since >= covered, retain > newestParked, let changed = index.changed { changedOnly = changed }
        var stillThere = 0   // cached files that are in the index (counted on a pass over every file)
        var couldNotOpen = false
        func visit(_ path: String, _ st: LogStat) {
            let cached = entryCache[path]
            if cached != nil { stillThere += 1 }
            let parked = cached?.parkedNewest
            if let c = cached, c.mod == st.mod, c.size == st.size {
                // Unchanged: reuse what is cached. A parked file is read again only when the kept
                // history has been widened far enough back to reach its last record.
                guard let newest = parked,
                      ParkedLog.mustReadAgain(changed: false, newest: newest, retain: retain) else { return }
            }
            if st.mod < floor, cached == nil || parked != nil { return }        // old + nothing kept → skip
            // One autorelease pool per file, for the same reason as in scanFilesSync: otherwise the
            // buffers read from every file live until the whole pass ends (the measured cold-start
            // peak is in BACKLOG.md). `return` inside the pool moves on to the next file.
            autoreleasepool {
                let url = URL(fileURLWithPath: path, isDirectory: false)
                let mod = st.mod, size = st.size
                let project = Self.projectDisplayName(url, home: home)
                let sid = url.deletingPathExtension().lastPathComponent
                // The file is named after a UUID and the conversation's title lives inside it. Naming
                // records by the filename is what put raw session ids in front of the reader wherever
                // this path feeds a chart. Look the title up once per session and remember it.
                let session = Self.resolvedTitle(sid: sid, url: url)
                // Read only the appended bytes when the file only grew; otherwise (new / shrank / rotated)
                // read the whole thing.
                // Appending is only safe when the file has GROWN. Comparing against the parse offset
                // alone misses the case where a log was rewritten shorter and then grew again past that
                // offset: the bytes before it are different bytes now, and reading from there splices
                // the middle of a new file onto entries from an old one. The scan path already tests
                // both; this one is the same rule, written the same way.
                // A parked file kept no records, so there is nothing to append to: read it whole.
                let canAppend = cached != nil && parked == nil && size >= cached!.size && size >= cached!.offset
                let base = canAppend ? cached!.offset : 0
                var items = canAppend ? cached!.items : []
                var wide = canAppend ? cached!.wide : [:]
                var sessions = canAppend ? cached!.sessions : []
                guard let h = try? FileHandle(forReadingFrom: url) else {
                    // Leave the cache entry exactly as it was. Stamping the file's CURRENT date and
                    // size onto an entry we failed to read makes it look freshly parsed, so the
                    // unchanged check skips it from then on and that conversation's usage is frozen
                    // for the life of the process. A file we could not open is a file we know nothing
                    // new about; the next pass should try again (and so it looks at every file).
                    couldNotOpen = true
                    return
                }
                let (newItems, consumed) = Self.parseUsage(from: h, at: base, iso, isoNoFrac)
                try? h.close()
                var firstTs = canAppend ? cached!.firstTs : Date.distantFuture
                var maxTs = canAppend ? cached!.maxTs : Date.distantPast
                // Room for exactly what is being added. The list is copied whenever it grows (the
                // cache still holds the old one), so growing it by doubling bought nothing and
                // left up to half of every list unused.
                items.reserveCapacity(items.count + newItems.count)
                for (e, key) in newItems {
                    if e.ts < firstTs { firstTs = e.ts }
                    if e.ts > maxTs { maxTs = e.ts }
                    let model: UInt32
                    if let known = packedModelNumber[e.model] { model = known } else {
                        model = UInt32(packedModels.count)
                        packedModels.append((e.model, priceFor(model: e.model.text)))
                        packedModelNumber[e.model] = model
                    }
                    let counts: PackedUsage.Wide = (e.input, e.output, e.cache5m, e.cache1h, e.cacheRead)
                    if let packed = PackedUsage(ts: e.ts, key: key, model: model, counts) {
                        items.append(packed)
                    } else {
                        wide[items.count] = counts
                        items.append(PackedUsage(wideAt: e.ts, key: key, model: model))
                    }
                }
                if !newItems.isEmpty {
                    let title = SharedText(session)
                    if let last = sessions.last, last.text == title { sessions[sessions.count - 1].upTo = items.count }
                    else { sessions.append((items.count, title)) }
                }
                entryCache[path] = FileEntries(mod: mod, size: size, offset: base + consumed, items: items, wide: wide,
                                               project: SharedText(project), sessions: sessions,
                                               firstTs: firstTs, maxTs: maxTs)
                entryCacheVersion &+= 1
                if cached == nil { stillThere += 1 }
            }
        }
        if let changedOnly {
            for path in changedOnly {
                if let st = files[path] { visit(path, st) }
                else if entryCache.removeValue(forKey: path) != nil { entryCacheVersion &+= 1 }   // the log is gone
            }
        } else {
            for (path, st) in files { visit(path, st) }
        }
        filePass = couldNotOpen ? nil : (index.generation, floor)
        // Drop deleted files, and also files that have fallen entirely out of the window. Only the
        // first of those used to happen, so every log ever touched kept its parsed entries in
        // memory for the life of the process: on a machine with a thousand logs the cache grew
        // without limit and never gave anything back. A file that returns to the window later is
        // simply re-read from the start, which is what happens for one it had never seen.
        // Every cached file was met in the loop above unless one has vanished, and only then is
        // each cached path looked up in the index.
        //
        // A file that has fallen out of the window is PARKED, not forgotten: its records are let
        // go but its date, size and last record's date are kept. Forgetting it made it look like
        // a file never seen, so if it had been touched within the last week (an old chat that was
        // renamed, say) it was read again in full on every refresh and dropped again every time.
        // Measured on a frozen copy of 5,896 logs with 30 days kept: about 350 ms of CPU per
        // refresh, every two seconds while a chat ran. ParkedLog has the rule.
        //
        // This runs after a pass over every file, and otherwise once a minute: a file falls out
        // of the kept history because time passed, not because anything changed, and a minute's
        // delay in letting its records go changes no number (the merge below never reads them).
        let now = Date()
        if changedOnly == nil || now < lastParkPass || now.timeIntervalSince(lastParkPass) >= 60 {
            lastParkPass = now
            let someVanished = changedOnly == nil && stillThere != entryCache.count
            var dropped: [String] = []
            var parkedNow: [(path: String, newest: Date)] = []
            var latestParked = Date.distantPast
            for (path, fe) in entryCache {
                if someVanished, files[path] == nil { dropped.append(path); continue }
                if let newest = fe.parkedNewest {
                    if newest > latestParked { latestParked = newest }
                } else if let newest = fe.items.last?.ts, newest < retain {
                    parkedNow.append((path, newest))
                    if newest > latestParked { latestParked = newest }
                }
            }
            for path in dropped { entryCache[path] = nil }
            for (path, newest) in parkedNow {
                guard let fe = entryCache[path] else { continue }
                entryCache[path] = FileEntries(mod: fe.mod, size: fe.size, offset: fe.offset, items: [], wide: [:],
                                               project: fe.project, sessions: [],
                                               firstTs: .distantFuture, maxTs: .distantPast, parkedNewest: newest)
            }
            newestParked = latestParked
            if !dropped.isEmpty || !parkedNow.isEmpty { entryCacheVersion &+= 1 }
        }
        // The same cache and no entry has left the window since the last quick merge: the merge
        // below would come out entry for entry the same (MergeStamp), so it is not made again.
        if quick, let last = quickMerge {
            let again = MergeStamp(cacheVersion: entryCacheVersion, since: since, earliestInWindow: last.stamp.earliestInWindow)
            if again.sameEntries(as: last.stamp) { return (last.entries, again) }
        }
        // Merge cached items, de-duped by message id, filtered by `since`. The first copy wins, so
        // the files are walked in a fixed order, the same rule as scanFilesSync: earliest entry
        // first, then the file's last change, then path. Dictionary order changes with every
        // launch and the copies are not always identical, so without this the same logs could
        // give different numbers.
        //
        // Only files with a record inside the window take part. A file whose latest record is
        // older than `since` contributed nothing before either (every one of its records failed
        // the date test, and a record that fails it is never remembered as seen), so leaving it
        // out of the ordering changes no result; it only stops a refresh of the last week from
        // sorting and walking three months of files.
        var ordered: [(path: String, fe: FileEntries)] = []
        var total = 0
        for (path, fe) in entryCache where fe.maxTs >= since {
            ordered.append((path, fe)); total += fe.items.count
        }
        ordered.sort { a, b in
            if a.fe.firstTs != b.fe.firstTs { return a.fe.firstTs < b.fe.firstTs }
            if a.fe.mod != b.fe.mod { return a.fe.mod < b.fe.mod }
            return a.path < b.path
        }
        var seen = Set<UInt64>(); var out: [Entry] = []
        seen.reserveCapacity(total); out.reserveCapacity(total)
        var earliest = Date.distantFuture   // earliest entry in the window, copies included
        for (_, fe) in ordered {
            var stretch = 0   // which of fe.sessions the line at hand was read under
            let anyWide = !fe.wide.isEmpty
            for i in fe.items.indices {
                let line = fe.items[i]
                guard line.ts >= since else { continue }
                if line.ts < earliest { earliest = line.ts }
                // key 0: the line carried no message id, so there is nothing to match on; keep it.
                if line.key != 0 { if seen.contains(line.key) { continue }; seen.insert(line.key) }
                while stretch + 1 < fe.sessions.count, i >= fe.sessions[stretch].upTo { stretch += 1 }
                let c = anyWide ? (fe.wide[i] ?? line.counts) : line.counts
                let model = packedModels[Int(line.model)]
                // The same sum tokenCost(model:) makes, on the same numbers, with the price
                // priceFor(model:) gave for this model's name: the same cost to the last bit.
                out.append(Entry(ts: line.ts, input: c.input, output: c.output, cache5m: c.cache5m, cache1h: c.cache1h,
                                 cacheRead: c.cacheRead, model: model.text, project: fe.project,
                                 session: fe.sessions[stretch].text,
                                 cost: tokenCost(price: model.price, input: c.input, output: c.output,
                                                 cache5m: c.cache5m, cache1h: c.cache1h, cacheRead: c.cacheRead)))
            }
        }
        let stamp = MergeStamp(cacheVersion: entryCacheVersion, since: since, earliestInWindow: earliest)
        if quick {
            // The week's list is kept between refreshes, so it is cut to the room it uses. It was
            // given room for every line of every log that reaches into the week, copies and older
            // lines included: several times what it holds. Same entries, same order.
            if out.capacity > out.count + out.count / 8 {
                var exact: [Entry] = []
                exact.reserveCapacity(out.count)
                exact.append(contentsOf: out)
                out = exact
            }
            quickMerge = (stamp, out)
        }
        return (out, stamp)
    }
}

// MARK: - ISO8601 parse tolerant of 6-digit fractional seconds + offset

// parseISO + clampPct now live in Sources/Parsing.swift (Foundation-pure, headless-testable).
