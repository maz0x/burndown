import Foundation
import Combine

/// One timestamped chart sample. `v` is raw (burn = tokens/min; usage = 0…1 fraction)
/// so the chart can plot it on a fixed wall-clock X axis and a fixed value Y axis.
struct TimedSample: Equatable { let t: Date; let v: Double }

/// Near-real-time token-consumption monitor.
///
/// Tails `~/.claude/projects/**/*.jsonl` every couple of seconds, reading only the bytes
/// APPENDED since the previous tick (never re-parsing history), and reports a
/// token *rate* (tokens/min over the last 60s) plus an `active` flag. This is
/// what makes the speedometer needle swing and the odometer roll when Claude is
/// actively working - a different signal from the cumulative % the API reports.
final class LiveActivity: ObservableObject {
    @Published private(set) var rate: Double = 0       // tokens in the last 60s
    @Published private(set) var active: Bool = false    // tokens landed in the last few seconds
    @Published private(set) var pulse: Int = 0          // bumps whenever new tokens arrive
    @Published private(set) var history: [Double] = []  // recent normalized rate samples (for the menu-bar spark, ~1.2s)
    /// Concurrent burn attribution: the chats/sessions that produced tokens in the last 60 s,
    /// as (display name, tokens), busiest first. Two or more = parallel sessions competing.
    @Published private(set) var activeStreams: [(name: String, project: String, tok: Int)] = []
    /// Demo mode: synthesizes organic burn activity so every live surface (flame, charts, tide,
    /// popover) can be seen in motion without spending real tokens. Never persisted to disk.
    @Published private(set) var demo = false

    // ── Time-stamped, wall-clock-windowed chart series (P0-A) ──
    // Burn = raw tokens/min, one sample per refresh, last 60 min.
    // Usage = session fraction 0…1, downsampled to ~1/60 s, last 6 h.
    // Both persist to disk so a relaunch keeps the curve instead of starting blank.
    @Published private(set) var burnSamples: [TimedSample] = []
    @Published private(set) var usageSamples: [TimedSample] = []   // session %
    @Published private(set) var weeklySamples: [TimedSample] = []  // weekly %, sampled alongside session

    /// Tokens/min that maps to a "pinned" needle / full burn scale. Heavy Opus
    /// streaming with cache reads runs ~10-40k tok/min; 60k = full dial.
    static let RATE_FULL: Double = 60_000
    static let HISTORY_LEN = 28
    static let burnWindow: TimeInterval = 35 * 24 * 60 * 60  // retain 35 d of burn so the 1w/1mo/All windows have data (thinned for old points)
    static let usageWindow: TimeInterval = 35 * 24 * 60 * 60 // retain 35 days of usage (so "1 month" / "All time" have data)
    static let usageMinSpacing: TimeInterval = 58            // downsample usage to ~1/60 s
    private static let burnCap = 8000                        // hard cap on burn point count (safety)

    /// 0…1 needle position.
    var norm: Double { min(1.0, rate / Self.RATE_FULL) }

    /// Append the current burn rate as one chart point - called once per refresh, so the
    /// Burn curve advances on every refresh (and on manual LIVE taps). Raw tokens/min.
    func recordBurn(at now: Date = Date()) {
        burnSamples.append(TimedSample(t: now, v: max(0, rate)))
        if burnSamples.count > Self.burnCap { burnSamples.removeFirst(burnSamples.count - Self.burnCap) }
        trimAndPersist(now)
    }

    /// Append the current session + weekly % as Usage points, downsampled to ~1/60 s regardless
    /// of the (possibly 2 s) refresh cadence - driven by a separate coarse timer in the app.
    /// `session` is nil on a plan with no session limit. Nothing is recorded for it then: a run of
    /// zeros in the history (and in the CSV export) would read as "the session was at 0%", which
    /// is a different statement from "there is no session".
    func recordUsage(session: Double?, weekly: Double, at now: Date = Date()) {
        guard now.timeIntervalSince(lastUsageAt) >= Self.usageMinSpacing else { return }
        lastUsageAt = now
        if let session { usageSamples.append(TimedSample(t: now, v: min(1, max(0, session)))) }
        weeklySamples.append(TimedSample(t: now, v: min(1, max(0, weekly))))
        trimAndPersist(now)
    }

    private func trim(_ now: Date) {
        let bCut = now.addingTimeInterval(-Self.burnWindow)
        let uCut = now.addingTimeInterval(-Self.usageWindow)
        if let i = burnSamples.firstIndex(where: { $0.t >= bCut }), i > 0 { burnSamples.removeFirst(i) }
        else if burnSamples.last.map({ $0.t < bCut }) == true { burnSamples.removeAll() }
        func trimWin(_ arr: inout [TimedSample]) {
            if let i = arr.firstIndex(where: { $0.t >= uCut }), i > 0 { arr.removeFirst(i) }
            else if arr.last.map({ $0.t < uCut }) == true { arr.removeAll() }
        }
        trimWin(&usageSamples); trimWin(&weeklySamples)
        // Thin the older tail so a week/month of history stays cheap to store and draw, while
        // recent detail is kept intact. Burn keeps 2 h dense; usage keeps 24 h dense.
        burnSamples = decimate(burnSamples, now: now, tiers: [(7200, 60), (86400, 600), (604_800, 3600)])
        usageSamples = decimate(usageSamples, now: now, tiers: [(86400, 600), (604_800, 3600)])
        weeklySamples = decimate(weeklySamples, now: now, tiers: [(86400, 600), (604_800, 3600)])
    }

    // Keep at most one sample per `spacing` once a point is older than the tier threshold
    // (tiers sorted ascending; the largest matching spacing wins). The newest sample is always kept.
    private func decimate(_ arr: [TimedSample], now: Date, tiers: [(TimeInterval, TimeInterval)]) -> [TimedSample] {
        guard arr.count > 8 else { return arr }
        func minGap(_ age: TimeInterval) -> TimeInterval {
            var g: TimeInterval = 0
            for (olderThan, spacing) in tiers where age >= olderThan { g = spacing }
            return g
        }
        // Each retention window keeps its LARGEST sample, not its first.
        //
        // These are burn rates, and the charts that draw them bucket with pickMax precisely so a
        // spike survives being squeezed into a few hundred pixels. Thinning that kept whichever
        // sample happened to come first threw those spikes away before the chart ever saw them, so
        // yesterday's worst minute quietly flattened into whatever was happening around it. The
        // newest sample is still always kept, and recent samples (gap 0) are all kept.
        var out: [TimedSample] = []; out.reserveCapacity(arr.count)
        let lastT = arr.last?.t
        var pending: TimedSample?          // the biggest sample seen in the window being filled
        var windowStart: Date?
        for s in arr {
            let gap = minGap(now.timeIntervalSince(s.t))
            if gap <= 0 || s.t == lastT {
                if let p = pending { out.append(p); pending = nil; windowStart = nil }
                out.append(s)
                continue
            }
            if let ws = windowStart, s.t.timeIntervalSince(ws) < gap {
                if s.v > (pending?.v ?? -.infinity) { pending = s }
            } else {
                if let p = pending { out.append(p) }
                pending = s; windowStart = s.t
            }
        }
        if let p = pending { out.append(p) }
        return out
    }

    /// Write the full retained history to a timestamped CSV in ~/Downloads and return the URL.
    /// One tidy long-format file: series, ISO-8601 timestamp, value (burn = tokens/min; the two
    /// usage series = 0…1 fraction). Returns nil only if the write fails.
    func exportCSV() -> URL? {
        let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime]
        var rows = ["series,timestamp,value"]
        func add(_ name: String, _ arr: [TimedSample]) {
            for s in arr { rows.append("\(name),\(iso.string(from: s.t)),\(s.v)") }
        }
        add("burn_tokens_per_min", burnSamples)
        add("session_pct", usageSamples)
        add("weekly_pct", weeklySamples)
        let df = DateFormatter(); df.dateFormat = "yyyyMMdd-HHmmss"
        let name = "burndown-history-\(df.string(from: Date())).csv"
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/\(name)")
        do { try rows.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8); return url }
        catch { return nil }
    }

    /// Clear all retained chart history (in memory and on disk). The live tailer keeps running,
    /// so fresh points start accumulating again immediately.
    func resetHistory() {
        burnSamples = []; usageSamples = []; weeklySamples = []; history = []
        lastUsageAt = .distantPast
        // A QA run clears its own memory only. Deleting the file would erase the owner's real
        // history from a run that is not his.
        guard !UsageEngine.sandboxed else { return }
        let url = storeURL
        q.async { try? FileManager.default.removeItem(at: url) }
    }

    private func trimAndPersist(_ now: Date) {
        trim(now)
        // Demo points live in memory only; setDemo(false) reloads the real persisted series.
        if !demo, now.timeIntervalSince(lastPersist) > 8 { lastPersist = now; persist() }
    }

    // ── Disk persistence (compact [epoch, value] pairs) ──
    private func persist() {
        // A QA run holds sample series (the demo seed puts fake ones in memory). Writing them would
        // replace up to 35 days of the owner's real chart history.
        guard !UsageEngine.sandboxed else { return }
        let b = burnSamples, u = usageSamples, w = weeklySamples, url = storeURL
        q.async {
            let obj: [String: Any] = ["burn":   b.map { [$0.t.timeIntervalSince1970, $0.v] },
                                      "usage":  u.map { [$0.t.timeIntervalSince1970, $0.v] },
                                      "weekly": w.map { [$0.t.timeIntervalSince1970, $0.v] }]
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let d = try? JSONSerialization.data(withJSONObject: obj) {
                writePrivate(d, to: url)
            }
        }
    }

    private func load() {
        guard let d = try? Data(contentsOf: storeURL),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        func arr(_ key: String) -> [TimedSample] {
            guard let raw = o[key] as? [[Double]] else { return [] }
            return raw.compactMap { $0.count == 2 ? TimedSample(t: Date(timeIntervalSince1970: $0[0]), v: $0[1]) : nil }
        }
        burnSamples = arr("burn"); usageSamples = arr("usage"); weeklySamples = arr("weekly")
        lastUsageAt = usageSamples.last?.t ?? .distantPast
        trim(Date())
    }

    private let storeURL: URL
    private var lastUsageAt: Date = .distantPast
    private var lastPersist: Date = .distantPast
    private let q = DispatchQueue(label: "com.maz.burndown.liveactivity")
    private var offsets: [String: UInt64] = [:]   // path → bytes already consumed
    private var events: [(ts: Date, tok: Int, path: String)] = []
    private var cwdByPath: [String: String] = [:]    // session file → its real cwd (for stream names)

    /// Forget files that no longer exist.
    ///
    /// Both maps above are keyed by path and were only ever added to, so every log the tail ever
    /// touched kept an entry for the life of the process, including ones deleted weeks ago. Small
    /// per entry and unbounded in aggregate, which is the shape of a leak rather than of a cache.
    private func pruneVanishedFiles(_ live: [String: LogStat]) {
        guard offsets.count > live.count || cwdByPath.count > live.count
              || titleByPath.count > live.count || titleScanned.count > live.count else { return }
        offsets = offsets.filter { live[$0.key] != nil }
        cwdByPath = cwdByPath.filter { live[$0.key] != nil }
        titleByPath = titleByPath.filter { live[$0.key] != nil }
        titleScanned = titleScanned.filter { live[$0] != nil }
    }
    private var titleByPath: [String: String] = [:]  // session file → chat title (customTitle/aiTitle)
    private var customTitled: Set<String> = []       // paths with a user-set customTitle (authoritative)
    private var titleScanned: Set<String> = []       // paths whose head was already scanned for a title
    private var timer: Timer?
    private let iso: ISO8601DateFormatter
    private let isoNoFrac: ISO8601DateFormatter

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        storeURL = home.appendingPathComponent(".config/burndown/chart-history.json")
        iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        isoNoFrac = ISO8601DateFormatter(); isoNoFrac.formatOptions = [.withInternetDateTime]
        load()   // restore the persisted hour/6-hour curves
    }

    // QA only - seed the published state so the popover harness can render a chart.
    // Uses realistic sub-gap spacing (burn ~1/min, usage ~1/100s) so the preview shows a
    // continuous curve, matching how the live samplers actually feed the series.
    func seedForPreview(history: [Double], rate: Double, active: Bool) {
        self.history = history; self.rate = rate; self.active = active
        // Exercise the parallel-sessions rows with distinct chat titles (full-name presentation QA).
        // INVENTED names only. These render into published screenshots and into Demo Mode, which
        // is what a stranger sees first, and the identity guard cannot read a string once it has
        // become pixels. Two of these used to name the owner's own client projects.
        activeStreams = [("Rebuild the marketing site", "example-site", 9_400),
                         ("Debug the sync worker", "sync-worker", 3_200)]
        let now = Date()
        let src = history.isEmpty ? [0.0] : history
        func lerp(_ f: Double) -> Double {       // sample the pattern at 0…1
            let idx = f * Double(src.count - 1)
            let lo = Int(idx), hi = min(src.count - 1, lo + 1)
            return src[lo] + (src[hi] - src[lo]) * (idx - Double(lo))
        }
        // Burn: 50 points across the last 50 min (~1/min), scaled to raw tok/min.
        let bn = 50
        burnSamples = (0..<bn).map { i in
            TimedSample(t: now.addingTimeInterval(-Double(bn - 1 - i) * 60), v: lerp(Double(i) / Double(bn - 1)) * Self.RATE_FULL) }
        // Usage: 180 points across the last 5 h (~1/100s) - session ramp 0.18 → 0.46, weekly 0.30 → 0.43.
        let un = 180
        usageSamples = (0..<un).map { i in
            TimedSample(t: now.addingTimeInterval(-Double(un - 1 - i) * 100), v: 0.18 + Double(i) / Double(un - 1) * 0.28) }
        weeklySamples = (0..<un).map { i in
            TimedSample(t: now.addingTimeInterval(-Double(un - 1 - i) * 100), v: 0.06 + Double(i) / Double(un - 1) * 0.07) }
    }

    // ── Demo mode ──
    private var demoTimer: Timer?
    private var lastDemoBurn: Date = .distantPast

    func setDemo(_ on: Bool) {
        demo = on
        demoTimer?.invalidate(); demoTimer = nil
        if on {
            let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.demoTick() }
            RunLoop.main.add(t, forMode: .common); demoTimer = t
            demoTick()
        } else {
            // Restore the real world: drop synthetic chart points by reloading the persisted
            // series (demo never persists), and let the real tailer repopulate rate/active.
            load()
            rate = 0; active = false; activeStreams = []
        }
    }

    // Organic synthetic burn: a slow swell + fast jitter + occasional spikes, so the flame
    // dances, the needle swings, the charts draw, and the tide warms - all with zero real usage.
    private func demoTick() {
        let t = Date().timeIntervalSinceReferenceDate
        let swell = (sin(t * 0.30) + 1) / 2                       // 0…1 slow wave (~21 s)
        let jitter = (sin(t * 2.3) + sin(t * 3.9)) * 0.07
        let spike = sin(t * 0.11) > 0.92 ? 0.38 : 0
        let n = min(1, max(0.05, swell * 0.55 + jitter + spike))
        rate = n * Self.RATE_FULL
        active = true
        var hist = history
        hist.append(n)
        if hist.count > Self.HISTORY_LEN { hist.removeFirst(hist.count - Self.HISTORY_LEN) }
        history = hist
        pulse += 1
        // Invented names, for the same reason as seedForPreview above: Demo Mode is shown to other
        // people, and a real client's project name has no business in it.
        activeStreams = [("Rebuild the marketing site", "example-site", Int(rate * 0.6)),
                         ("Debug the sync worker", "sync-worker", Int(rate * 0.3)),
                         ("Draft the launch email", "Home folder", Int(rate * 0.1))]
        // Feed the burn chart a point every ~4 s (in memory only; persistence is demo-gated).
        if Date().timeIntervalSince(lastDemoBurn) > 4 { lastDemoBurn = Date(); recordBurn() }
    }

    // Baseline once, then self-reschedule: stay responsive (2s) while tokens are flowing, back off
    // (8s) when quiet. Burn is still caught within one idle tick. The list of files and their
    // sizes comes from the shared LogIndex, which is told about changes instead of walking
    // thousands of session files on every tick.
    static let scanActive: TimeInterval = 2.0
    static let scanIdle: TimeInterval = 8.0
    // Byte needles: we scan the appended bytes for these before ever bridging a line to a Swift
    // String, so a 500KB tool-output line that carries neither is skipped for the cost of a memchr.
    private static let usageNeedle = Data("\"usage\"".utf8)
    private static let titleNeedle = Data("Title\"".utf8)   // matches customTitle"/aiTitle"

    func start() {
        stop()
        requestScan(prime: true)   // baseline offsets; don't count history
        scheduleScan(after: Self.scanActive)
    }

    private func scheduleScan(after delay: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.requestScan(prime: false)
            self.scheduleScan(after: self.active ? Self.scanActive : Self.scanIdle)
        }
        RunLoop.main.add(t, forMode: .common); timer = t
    }

    /// True from the moment a scan is handed to `q` until it has finished. Main thread only.
    private var scanPending = false
    /// A baseline that was asked for while another scan was still out. Main thread only.
    private var primeWaiting = false

    /// Hand one scan to the queue, unless one is already waiting or running.
    ///
    /// The timer used to queue a scan every two seconds whether or not the last one had finished.
    /// When macOS throttles the app in the background a scan can take longer than that, and then
    /// they pile up: each one in the pile walked the whole log tree, and because the queue never
    /// went idle, the temporary objects of every scan stayed alive until the pile cleared. macOS
    /// recorded that twice on the owner's Mac (over 50% CPU for minutes while memory climbed by
    /// gigabytes; BACKLOG.md has the reports). A scan that is skipped loses nothing: the next one
    /// reads everything appended since the last one that ran.
    private func requestScan(prime: Bool) {
        if scanPending {
            if prime { primeWaiting = true }   // a baseline must not be dropped; run it next
            return
        }
        scanPending = true
        q.async { [weak self] in
            // A pool of its own: a dispatch queue only empties its pool when it goes idle.
            autoreleasepool { self?.scan(prime: prime) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.scanPending = false
                if self.primeWaiting { self.primeWaiting = false; self.requestScan(prime: true) }
            }
        }
    }

    func stop() { timer?.invalidate(); timer = nil }

    /// The LogIndex generation the last scan worked through (nil before the first scan).
    private var scannedGeneration: UInt64?

    // Runs on `q` (serial) - `offsets`/`events` are only ever touched here.
    private func scan(prime: Bool) {
        let now = Date()
        let cutoff = now.addingTimeInterval(-180)   // ignore files untouched in the last 3 min
        var newTokens = 0
        // The index says which logs changed since the last scan (appeared, vanished, grew or were
        // touched), and only those are looked at. Every other file is exactly where the last scan
        // left it. This used to go through every log on the Mac whenever any one of them changed,
        // which while a chat runs is every scan. A baseline, and a first scan, look at them all.
        // The rate still has to be worked out below even when nothing changed, because it falls
        // as the last minute's tokens age out.
        let index = LogIndex.shared.listing(changedSince: prime ? nil : scannedGeneration, now: now)
        scannedGeneration = index.generation
        var vanished: [String] = []
        let files: [(path: String, st: LogStat)]
        if let changed = index.changed {
            files = changed.compactMap { path in
                guard let st = index.files[path] else { vanished.append(path); return nil }
                return (path, st)
            }
        } else {
            files = index.files.map { ($0.key, $0.value) }
        }
        for (path, st) in files { autoreleasepool {
            guard let off = offsets[path] else { offsets[path] = st.size; return }  // first sight → baseline
            if st.mod < cutoff { return }
            // The read below runs to the real end of the file, which can be past the size the
            // index had, so the place it stopped can be ahead of the index for a moment. Only a
            // file that is really shorter now was cut back (LogTail has the rule).
            switch LogTail.plan(offset: off, listed: st.size, actual: { LogIndex.stat(path)?.size }) {
            case .nothing: return
            case .startOver(let at): offsets[path] = at; return
            case .read: break
            }
            let url = URL(fileURLWithPath: path)
            // A log that cannot be opened just now is read the next time it changes. Moving the
            // offset past it here would drop those tokens from the live rate for good.
            guard let h = try? FileHandle(forReadingFrom: url) else { return }
            try? h.seek(toOffset: off)
            let tail = h.readDataToEndOfFile(); try? h.close()
            // Count what was read, up to the last complete line, and remember exactly that much.
            // The offset used to be set to the size from the index, taken a moment earlier: lines
            // that landed between that moment and the read were counted now and read again by the
            // next scan, and a half-written last line was skipped and never counted at all.
            let whole = LogTail.completeLength(tail)
            offsets[path] = off + UInt64(whole)
            guard !prime, whole > 0 else { return }
            let data = tail.prefix(whole)
            // Chat title: if this file never showed us a title (it usually appears near the start,
            // before we began tailing), scan its head once.
            if titleByPath[path] == nil, !titleScanned.contains(path) {
                titleScanned.insert(path)
                if let h2 = try? FileHandle(forReadingFrom: url) {
                    let head = h2.readData(ofLength: 96_000); try? h2.close()
                    if let headText = String(data: head, encoding: .utf8) { harvestTitles(from: headText, path: path) }
                }
            }
            // Process the appended bytes WITHOUT bridging the whole (possibly huge) delta to a Swift
            // String. Split on raw newlines and only decode the lines that actually carry a usage
            // record or a title - a session log can have 500KB+ lines (big tool outputs) that match
            // neither, and walking those as a bridged String was the entire scan cost.
            for lineData in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
                let hasUsage = lineData.range(of: Self.usageNeedle) != nil
                let hasTitle = !hasUsage && lineData.range(of: Self.titleNeedle) != nil
                guard hasUsage || hasTitle, let line = String(data: lineData, encoding: .utf8) else { continue }
                if hasTitle { harvestTitles(from: line, path: path) }
                guard hasUsage,
                      let d = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                      let msg = obj["message"] as? [String: Any],
                      let usage = msg["usage"] as? [String: Any] else { continue }
                // Remember this session's real cwd → proper, full stream names.
                if let cwd = obj["cwd"] as? String, !cwd.isEmpty { self.cwdByPath[path] = cwd }
                let ts = (obj["timestamp"] as? String).flatMap { fastISO8601Date($0) ?? self.iso.date(from: $0) ?? self.isoNoFrac.date(from: $0) } ?? now
                let cc = usage["cache_creation"] as? [String: Any]
                let totalCreate = (usage["cache_creation_input_tokens"] as? Int) ?? 0
                let tok = ((usage["input_tokens"] as? Int) ?? 0)
                        + ((usage["output_tokens"] as? Int) ?? 0)
                        + ((cc?["ephemeral_5m_input_tokens"] as? Int) ?? (cc == nil ? totalCreate : 0))
                        + ((cc?["ephemeral_1h_input_tokens"] as? Int) ?? 0)
                if tok > 0 { self.events.append((ts, tok, path)); newTokens += tok }
            }
        } }
        if index.changed == nil {
            pruneVanishedFiles(index.files)
        } else {
            for path in vanished {
                offsets[path] = nil; cwdByPath[path] = nil; titleByPath[path] = nil; titleScanned.remove(path)
            }
        }
        events.removeAll { $0.ts < now.addingTimeInterval(-120) }
        let recent60 = now.addingTimeInterval(-60)
        let sum60 = events.reduce(0) { $0 + ($1.ts >= recent60 ? $1.tok : 0) }
        let isActive = events.contains { $0.ts >= now.addingTimeInterval(-6) }
        let bump = newTokens > 0
        let r = Double(sum60)
        // Per-stream attribution: which session files produced the last minute's tokens.
        var byPath: [String: Int] = [:]
        for e in events where e.ts >= recent60 { byPath[e.path, default: 0] += e.tok }
        let streams = byPath.sorted { $0.value > $1.value }.prefix(3)
            .map { let n = streamName($0.key); return (name: n.name, project: n.project, tok: $0.value) }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard !self.demo else { return }   // demo owns the published state while it runs
            self.rate = r
            self.active = isActive
            self.activeStreams = streams
            var hist = self.history
            hist.append(min(1.0, r / Self.RATE_FULL))
            if hist.count > Self.HISTORY_LEN { hist.removeFirst(hist.count - Self.HISTORY_LEN) }
            self.history = hist
            if bump { self.pulse += 1 }
        }
    }

    /// Pull the chat title out of raw log text. A user-set `customTitle` is authoritative and
    /// wins forever; otherwise the latest `aiTitle` is kept (titles can be refined over time).
    private func harvestTitles(from text: String, path: String) {
        guard text.contains("\"customTitle\"") || text.contains("\"aiTitle\"") else { return }
        text.enumerateLines { line, _ in
            guard line.contains("\"customTitle\"") || line.contains("\"aiTitle\"") else { return }
            guard let d = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            if let t = o["customTitle"] as? String, !t.isEmpty {
                self.titleByPath[path] = t; self.customTitled.insert(path)
            } else if let t = o["aiTitle"] as? String, !t.isEmpty, !self.customTitled.contains(path) {
                self.titleByPath[path] = t
            }
        }
    }

    /// FULL, human-readable label for one burning chat. Prefers the chat's real TITLE
    /// (so three chats in the same project stay distinguishable), then the project name,
    /// then the encoded folder - never a chopped fragment, never three identical rows.
    /// The conversation's name and the project it runs in.
    ///
    /// This used to fall back to "project + the last four characters of the session id", which is
    /// how "Home folder \u{00B7} 735f" ended up where a chat name belongs. The shared title index
    /// knows the real name, and reads it from the file itself when it does not.
    private func streamName(_ path: String) -> (name: String, project: String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let project = cwdByPath[path].map { cleanProjectName(cwd: $0, home: home) } ?? ""
        if let t = titleByPath[path] { return (t, project) }
        let sid = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        let title = UsageEngine.resolvedTitle(sid: sid, url: URL(fileURLWithPath: path))
        return (title, project)
    }
}
