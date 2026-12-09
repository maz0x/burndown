import Foundation

// Foundation-pure usage aggregation: rolls raw per-call usage records up by model family,
// by project, and by day, with estimated cost via Pricing.swift's tokenCost. This is the
// shared basis for several features: attribution (#1),
// per-project (#2), history/trends (#6), export (#8), and the recap card (#9).
//
// Kept AppKit / Combine / SwiftUI free so the headless harness (run-aggregation-tests.sh)
// can compile it against the real Pricing rate table with no UI. The app's UsageEngine maps
// each parsed ~/.claude log Entry into a UsageRecord and feeds these functions; the
// aggregation never touches the log format directly.

/// One shared copy of a piece of text, held as a single pointer.
///
/// A usage record names a model, a project and a chat. Held as three Strings that was 48 bytes
/// of every record, and every copy of a record had to count three references up and down. The
/// same few thousand texts are named by a few hundred thousand records, so each distinct text is
/// kept once, for the life of the process, and a record holds a pointer to it: 8 bytes that
/// copy like an integer.
///
/// Two handles are equal only when their texts are the same BYTES. That is stricter than
/// String's `==`, which also calls two different spellings of one accented letter equal, and it
/// is on purpose: `text` then hands back exactly the bytes that were put in, never the bytes of
/// an equal-looking text met earlier. Nothing is ever removed. The texts are model names,
/// project names and chat titles, so the table stays small.
struct SharedText: Hashable, @unchecked Sendable {
    private final class Box {
        let text: String
        init(_ text: String) { self.text = text }
    }
    /// The table's key: a String compared and hashed byte for byte.
    private struct Exact: Hashable {
        let text: String
        /// The same answer as comparing the bytes one at a time, which is what this did, only faster:
        /// texts of different lengths are told apart at once, and two native strings are compared
        /// in one memcmp. A string that cannot lend its bytes in one piece still takes the slow way.
        static func == (a: Exact, b: Exact) -> Bool {
            let x = a.text.utf8, y = b.text.utf8
            guard x.count == y.count else { return false }
            let fast: Bool? = x.withContiguousStorageIfAvailable { xs in
                y.withContiguousStorageIfAvailable { ys in
                    xs.isEmpty || memcmp(xs.baseAddress!, ys.baseAddress!, xs.count) == 0
                }
            } ?? nil
            return fast ?? x.elementsEqual(y)
        }
        func hash(into hasher: inout Hasher) {
            let done: Void? = text.utf8.withContiguousStorageIfAvailable { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
            if done == nil { for byte in text.utf8 { hasher.combine(byte) } }
        }
    }
    private static var table: [Exact: Unmanaged<Box>] = [:]
    private static let lock = NSLock()

    private let box: Unmanaged<Box>

    init(_ text: String) {
        Self.lock.lock(); defer { Self.lock.unlock() }
        if let known = Self.table[Exact(text: text)] { box = known; return }
        var own = text
        own.makeContiguousUTF8()   // a native Swift string, not a bridged one that keeps a parsed log line alive
        let made = Unmanaged.passRetained(Box(own))   // kept for good: see above
        Self.table[Exact(text: own)] = made
        box = made
    }

    var text: String { box._withUnsafeGuaranteedRef { $0.text } }

    static func == (a: SharedText, b: SharedText) -> Bool { a.box.toOpaque() == b.box.toOpaque() }
    func hash(into hasher: inout Hasher) { hasher.combine(box.toOpaque()) }
}

/// One normalized usage record (the smallest unit the rollups consume).
///
/// 72 bytes, and nothing in it is reference counted (it was 96 bytes holding three Strings). The
/// app keeps one of these for every message in the kept history, and builds the whole list again
/// whenever a log changes, so both the size and the cost of a copy are worth having small.
struct UsageRecord {
    let date: Date
    let modelText: SharedText
    var projectText: SharedText
    var sessionText: SharedText
    let input: Int
    let output: Int
    let cache5m: Int
    let cache1h: Int
    let cacheRead: Int

    var model: String { modelText.text }
    /// Project / repo name (typically the last path component of the session cwd); "" if unknown.
    var project: String {   // resolved display name, not the encoded folder
        get { projectText.text }
        set { projectText = SharedText(newValue) }
    }
    /// Conversation / session log file name (per-chat attribution); defaults to "" so existing
    /// call sites that do not pass it keep compiling.
    var session: String {
        get { sessionText.text }
        set { sessionText = SharedText(newValue) }
    }

    init(date: Date, model: String, project: String, session: String = "",
         input: Int, output: Int, cache5m: Int, cache1h: Int, cacheRead: Int) {
        self.init(date: date, model: SharedText(model), project: SharedText(project), session: SharedText(session),
                  input: input, output: output, cache5m: cache5m, cache1h: cache1h, cacheRead: cacheRead)
    }

    /// For a caller that already holds the shared texts (one look-up per log, not one per record).
    init(date: Date, model: SharedText, project: SharedText, session: SharedText,
         input: Int, output: Int, cache5m: Int, cache1h: Int, cacheRead: Int) {
        self.date = date
        self.modelText = model; self.projectText = project; self.sessionText = session
        self.input = input; self.output = output
        self.cache5m = cache5m; self.cache1h = cache1h; self.cacheRead = cacheRead
    }
}

/// One parsed usage line as a log's cache keeps it: 40 bytes.
///
/// The cache holds every line of every log in the kept history, copies included (a resumed chat
/// repeats its earlier lines), so it is the largest thing the app keeps in memory. A line used
/// to be kept as 112 bytes: five 64-bit counts, three Strings, its cost and its key. Here the
/// counts are 32-bit, the model is a small number into a table the cache owns, the project and
/// the chat are kept once per log, and the cost is worked out when the line is used (the same
/// sum on the same numbers, so the same result).
///
/// A count that does not fit in 32 bits cannot be kept here. The initialiser hands back nil for
/// such a line, and the cache then keeps its five counts beside the list instead
/// (`PackedUsage.Wide`), so no number is ever cut short. Real logs never have one: a single message cannot hold four billion tokens.
struct PackedUsage {
    typealias Wide = (input: Int, output: Int, cache5m: Int, cache1h: Int, cacheRead: Int)
    let ts: Date
    let key: UInt64
    let input, output, cache5m, cache1h, cacheRead: UInt32
    let model: UInt32

    /// nil when a count is negative or too large for 32 bits; the caller keeps those counts as `Wide`.
    init?(ts: Date, key: UInt64, model: UInt32, _ w: Wide) {
        guard let i = UInt32(exactly: w.input), let o = UInt32(exactly: w.output), let c5 = UInt32(exactly: w.cache5m),
              let c1 = UInt32(exactly: w.cache1h), let cr = UInt32(exactly: w.cacheRead) else { return nil }
        self.ts = ts; self.key = key; self.model = model
        input = i; output = o; cache5m = c5; cache1h = c1; cacheRead = cr
    }
    /// The stand-in kept in the list for a line whose counts are held as `Wide`.
    init(wideAt ts: Date, key: UInt64, model: UInt32) {
        self.ts = ts; self.key = key; self.model = model
        input = 0; output = 0; cache5m = 0; cache1h = 0; cacheRead = 0
    }
    var counts: Wide { (Int(input), Int(output), Int(cache5m), Int(cache1h), Int(cacheRead)) }
}

extension UsageRecord {
    /// All billed tokens for this record (fresh input/output plus every cache bucket).
    var totalTokens: Int { input + output + cache5m + cache1h + cacheRead }
    /// Everything billed except cache READS: what "how hard am I going right now" should mean.
    ///
    /// Cache reads are a tenth the price and many times the volume of anything else, so a rate that
    /// counts them measures how much context is being re-read rather than how much work is being
    /// done, and it swamps the number the reader is actually watching. The live rate has always
    /// been computed this way (LiveActivity.swift); this names the basis so the charts alongside it
    /// can agree instead of each picking one. A chart that is ABOUT caching still counts reads.
    var burnTokens: Int { input + output + cache5m + cache1h }
    /// Estimated USD cost, delegating to the shared Pricing table (Pricing.swift).
    var cost: Double {
        tokenCost(model: model, input: input, output: output,
                  cache5m: cache5m, cache1h: cache1h, cacheRead: cacheRead)
    }
}

/// A rollup bucket: summed totals for one slice of records (one model family, project, or day).
struct UsageRollup {
    var key: String
    var records = 0
    var input = 0
    var output = 0
    var cache5m = 0
    var cache1h = 0
    var cacheRead = 0
    var cost = 0.0

    var tokens: Int { input + output + cache5m + cache1h + cacheRead }
    var cacheTokens: Int { cache5m + cache1h + cacheRead }
    /// See UsageRecord.burnTokens: billed tokens minus cache reads.
    var burnTokens: Int { input + output + cache5m + cache1h }
    var freshTokens: Int { input + output }

    mutating func add(_ r: UsageRecord) {
        records += 1
        input += r.input;     output += r.output
        cache5m += r.cache5m; cache1h += r.cache1h; cacheRead += r.cacheRead
        cost += r.cost
    }
}

/// Coarse model family for attribution display (groups all Opus point releases together, etc.).
func modelFamily(_ model: String) -> String {
    let m = model.lowercased()
    if m.contains("opus")   { return "Opus" }
    if m.contains("sonnet") { return "Sonnet" }
    if m.contains("haiku")  { return "Haiku" }
    if m.contains("fable")  { return "Fable" }
    return "Other"
}

/// Group records by a key, returning rollups sorted by descending token total (biggest
/// spender first, the attribution order). Ties broken by key ascending for determinism.
func rollup(_ records: [UsageRecord], by key: (UsageRecord) -> String) -> [UsageRollup] {
    var map: [String: UsageRollup] = [:]
    for r in records {
        let k = key(r)
        var b = map[k] ?? UsageRollup(key: k)
        b.add(r)
        map[k] = b
    }
    return map.values.sorted { a, b in
        a.tokens != b.tokens ? a.tokens > b.tokens : a.key < b.key
    }
}

func rollupByModelFamily(_ records: [UsageRecord]) -> [UsageRollup] {
    rollup(records) { modelFamily($0.model) }
}

func rollupByProject(_ records: [UsageRecord]) -> [UsageRollup] {
    rollup(records) { $0.project.isEmpty ? kUnknownProject : $0.project }
}

func rollupBySession(_ records: [UsageRecord]) -> [UsageRollup] {
    rollup(records) { $0.session.isEmpty ? "(unknown)" : $0.session }
}

/// One conversation's total usage (a session log file), labeled by its actual title rather than
/// its folder, because most sessions run from the home directory and would otherwise all collapse
/// to "Home folder". This is what the Insights "Biggest chats" and "By project" views display.
struct SessionUsage: Identifiable {
    let id: String       // the log's path: unique, so lists can key on it
    let title: String    // customTitle / aiTitle / first user message / "Untitled chat"
    let project: String  // clean name from the real cwd ("Home folder", "website", "research", ...)
    let date: Date       // last activity in the session
    let tokens: Int
    let cost: Double
}

/// Merge session logs that belong to the same conversation.
///
/// Claude Code starts a NEW log file when a conversation is resumed or compacted, so one long
/// piece of work can be four files. Listed raw, that is four identical rows in "biggest chats",
/// same name, same day, four different numbers, and no way to tell what happened. The reader
/// thinks in conversations, not log files, so rows are merged by name and project: tokens and cost
/// add up, the date is the most recent, and `parts` says how many files it took.
struct MergedSession: Identifiable {
    let id: String
    let title: String
    let project: String
    let date: Date
    let tokens: Int
    let cost: Double
    let parts: Int
}

/// Per-conversation totals for a slice of records, computed FROM those records.
///
/// The obvious-looking alternative is to take the lifetime session rows and keep the ones whose
/// last activity falls inside the window, and that is what Insights used to do. It is wrong in a
/// way that is easy to miss and impossible to unsee: a conversation from months ago that you sent
/// one message to yesterday reports its ENTIRE life as this week's usage. A year-old chat could sit
/// at the top of "Biggest chats, 7 days" with a number larger than everything else combined.
///
/// Known limit: records carry the conversation's title, not its log id, so two different chats that
/// were both auto-labelled on the same day (both "Untitled chat, Aug 5") add up as one row here,
/// where the lifetime list keeps them apart. Giving UsageRecord a session id is the real fix and is
/// tracked separately; counting a named conversation correctly matters more than splitting two
/// unnamed ones.
func sessionsInWindow(_ records: [UsageRecord]) -> [SessionUsage] {
    var by: [String: SessionUsage] = [:]
    var order: [String] = []
    for r in records {
        let title = r.session.isEmpty ? "(unknown)" : r.session
        let project = r.project.isEmpty ? kUnknownProject : r.project
        let key = project + "\u{0000}" + title
        if let e = by[key] {
            by[key] = SessionUsage(id: e.id, title: e.title, project: e.project,
                                   date: max(e.date, r.date), tokens: e.tokens + r.totalTokens,
                                   cost: e.cost + r.cost)
        } else {
            by[key] = SessionUsage(id: key, title: title, project: project, date: r.date,
                                   tokens: r.totalTokens, cost: r.cost)
            order.append(key)
        }
    }
    return order.compactMap { by[$0] }
}

func mergeSessions(_ sessions: [SessionUsage]) -> [MergedSession] {
    var by: [String: MergedSession] = [:]
    var order: [String] = []
    for s in sessions {
        // A generated "Untitled chat" label is not a name, so it cannot be used to decide that two
        // logs are the same conversation. Those rows stay separate, keyed by their own id.
        let key = isGeneratedTitle(s.title) ? s.id : s.project + "\u{0000}" + s.title
        if let e = by[key] {
            by[key] = MergedSession(id: e.id, title: e.title, project: e.project,
                                    date: max(e.date, s.date), tokens: e.tokens + s.tokens,
                                    cost: e.cost + s.cost, parts: e.parts + 1)
        } else {
            by[key] = MergedSession(id: key, title: s.title, project: s.project, date: s.date,
                                    tokens: s.tokens, cost: s.cost, parts: 1)
            order.append(key)
        }
    }
    return order.compactMap { by[$0] }
}

/// Shown when a session's working directory could not be read from its log at all. Distinct from
/// kHomeProject, which is a real answer: this one means "the log did not say".
let kUnknownProject = "No folder recorded"

/// The bucket for sessions started from the home directory rather than a project folder.
/// Named once: the label, the "is this the home bucket" checks in Insights, and the parser that
/// produces it all have to agree, and three copies of a string literal is how they stop agreeing.
let kHomeProject = "Home folder"

/// A short, readable project name from a real cwd path.
///
/// Sessions started straight from the home directory become "Home folder". A bare "Home" was
/// honest but read like somebody's project called Home, sitting in a list of real project names.
func cleanProjectName(cwd: String, home: String) -> String {
    if cwd.isEmpty { return kUnknownProject }
    if cwd == home { return kHomeProject }
    let last = (cwd as NSString).lastPathComponent
    return last.isEmpty ? cwd : last
}

/// Day key "YYYY-MM-DD" in the given calendar (default current). Stable for charts and export.
func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

/// Day rollups in chronological order (for trend charts and the heatmap), not token-sorted.
func rollupByDay(_ records: [UsageRecord], calendar: Calendar = .current) -> [UsageRollup] {
    rollup(records) { dayKey($0.date, calendar: calendar) }.sorted { $0.key < $1.key }
}

/// Day rollups for a fixed run of calendar days, quiet days included.
///
/// `rollupByDay` only produces a row for a day that HAS usage, so a day off simply vanished from
/// the 14-day chart and the axis ran 01, 02, 03, 05: a missing bar reads as "no bar drawn here",
/// but a missing LABEL reads as "that day did not happen". A rhythm chart with days silently
/// removed is not a rhythm chart.
func rollupByDaysBack(_ records: [UsageRecord], days: Int, now: Date = Date(),
                      calendar: Calendar = .current) -> [UsageRollup] {
    let today = calendar.startOfDay(for: now)
    var byKey: [String: UsageRollup] = [:]
    guard let first = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return [] }
    for r in records where r.date >= first {
        let k = dayKey(r.date, calendar: calendar)
        var b = byKey[k] ?? UsageRollup(key: k)
        b.add(r)
        byKey[k] = b
    }
    return (0..<days).reversed().compactMap { back in
        guard let d = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
        let k = dayKey(d, calendar: calendar)
        return byKey[k] ?? UsageRollup(key: k)      // a quiet day is a zero, not an absence
    }
}

/// One rollup covering every record (the grand total), keyed "all".
func totals(_ records: [UsageRecord]) -> UsageRollup {
    var b = UsageRollup(key: "all")
    for r in records { b.add(r) }
    return b
}

/// Records whose date falls in [since, until). Used by the 24h / 7d / 30d windows.
func recordsInWindow(_ records: [UsageRecord], since: Date, until: Date) -> [UsageRecord] {
    records.filter { $0.date >= since && $0.date < until }
}

/// Last-7-days cost as 7 values normalized to the busiest day (0…1), oldest first, today last.
/// Powers the "This week" mini bar rhythm in the popover. Empty/quiet history → all zeros.
///
/// The card works this out again every time a record arrives while it is open, on the main
/// thread. Asking the calendar which day each record belongs to cost about a second for a
/// 90-day history (two calendar calls per record, each walking the time zone's rules), which was
/// 40 percent of the open card's main thread while a chat was writing. The calendar is now asked
/// once per DAY instead: the handful of days that can matter are looked up first, with the same
/// two calls, and each record is then placed by comparing its time against those day edges.
/// Records outside those days are skipped before their price is even looked up. The sums are
/// added in the same order as before, so the result is the same to the last bit.
func dailyCostSpark(_ records: [UsageRecord], now: Date = Date(), cal: Calendar = .current) -> [Double] {
    guard let days = SparkDays(now: now, cal: cal) else { return dailyCostSparkByCalendar(records, now: now, cal: cal) }
    var byDay = [Double](repeating: 0, count: 7)
    // A week of records names a handful of models; each one's price is found once, not per record.
    var prices: [String: Price] = [:]
    for r in records {
        let t = r.date.timeIntervalSinceReferenceDate
        guard t >= days.oldest, t < days.newest else { continue }
        // Newest day first: nearly every record that gets this far is from the last few days.
        for c in days.cells where t >= c.lo {
            if c.slot >= 0 {
                let price: Price
                if let known = prices[r.model] { price = known } else { price = priceFor(model: r.model); prices[r.model] = price }
                byDay[c.slot] += tokenCost(price: price, input: r.input, output: r.output,
                                           cache5m: r.cache5m, cache1h: r.cache1h, cacheRead: r.cacheRead)
            }
            break
        }
    }
    let peak = byDay.max() ?? 0
    return peak > 0 ? byDay.map { $0 / peak } : byDay
}

/// The reference: one calendar lookup per record. Kept as the definition of what the bars mean,
/// as the fallback if a calendar ever hands back days that do not sit edge to edge, and so the
/// tests can hold the fast path above against it.
func dailyCostSparkByCalendar(_ records: [UsageRecord], now: Date = Date(), cal: Calendar = .current) -> [Double] {
    let today = cal.startOfDay(for: now)
    var byDay = [Double](repeating: 0, count: 7)
    for r in records {
        let d = cal.startOfDay(for: r.date)
        if let days = cal.dateComponents([.day], from: d, to: today).day, days >= 0, days < 7 {
            byDay[6 - days] += r.cost
        }
    }
    let peak = byDay.max() ?? 0
    return peak > 0 ? byDay.map { $0 / peak } : byDay
}

/// What a set of seven-day cost bars was worked out from: the record list and the day the bars
/// end on. The card keeps its bars and works them out again only when this changes.
///
/// The record list is told apart the way the charts tell it apart for their own roll-ups: by
/// how many records it holds and by the first and the last one's time. The day is here because
/// the bars end on today. Keyed on the number of records alone, as they were, a card opened in
/// the morning after a night with no new record still drew bars that ended on yesterday, every
/// day one place too far to the right, and a list replaced by another of the same length was
/// not noticed either.
struct CostSparkKey: Equatable {
    let count: Int
    let first: Date?
    let last: Date?
    let day: Date   // the start of the day the bars end on

    init(_ records: [UsageRecord], now: Date = Date(), cal: Calendar = .current) {
        count = records.count
        first = records.first?.date
        last = records.last?.date
        day = cal.startOfDay(for: now)
    }
}

/// The calendar days a seven-day spark can draw from, as plain time ranges.
///
/// Each cell is one calendar day [lo, hi) and the bar its records add to (or -1 for none). The
/// bar is worked out by the very expression the reference uses, once per day, so a day that the
/// calendar counts oddly (a zone whose clocks change at midnight) is counted the same odd way.
/// The table runs from three days ahead to ten days back: beyond that the reference can only
/// answer "not one of the seven", in either direction.
struct SparkDays {
    var cells: [(lo: Double, hi: Double, slot: Int)] = []   // newest day first, edge to edge
    var oldest: Double { cells.last?.lo ?? 0 }
    var newest: Double { cells.first?.hi ?? 0 }

    init?(now: Date, cal: Calendar) {
        let today = cal.startOfDay(for: now)
        func cell(_ at: Date) -> (lo: Double, hi: Double, slot: Int)? {
            guard let iv = cal.dateInterval(of: .day, for: at), iv.duration > 0 else { return nil }
            let n = cal.dateComponents([.day], from: iv.start, to: today).day
            let slot = n.map { $0 >= 0 && $0 < 7 ? 6 - $0 : -1 } ?? -1
            return (iv.start.timeIntervalSinceReferenceDate, iv.end.timeIntervalSinceReferenceDate, slot)
        }
        guard let first = cell(today) else { return nil }
        var ahead = [first]
        for _ in 0..<3 {            // today's end is tomorrow's start, and so on
            guard let c = cell(Date(timeIntervalSinceReferenceDate: ahead[ahead.count - 1].hi)) else { return nil }
            ahead.append(c)
        }
        var back: [(lo: Double, hi: Double, slot: Int)] = []
        var edge = first.lo
        for _ in 0..<10 {           // one second before a day starts is the day before
            guard let c = cell(Date(timeIntervalSinceReferenceDate: edge - 1)) else { return nil }
            back.append(c); edge = c.lo
        }
        cells = ahead.reversed() + back
        // Edge to edge, or not at all: a gap or an overlap would mean a record could be placed by
        // its time differently from how the calendar would place it.
        for i in 1..<cells.count where cells[i].hi != cells[i - 1].lo { return nil }
    }
}

/// The project that ate the most tokens within ±halfWidth of `t` - powers the burn chart's
/// hover forensics ("what caused this spike?"). Returns (project, tokens) or nil if quiet there.
func dominantProject(_ records: [UsageRecord], around t: Date, halfWidth: TimeInterval) -> (name: String, tok: Int)? {
    var byProject: [String: Int] = [:]
    for r in records where abs(r.date.timeIntervalSince(t)) <= halfWidth {
        byProject[r.project.isEmpty ? "unknown" : r.project, default: 0] += r.totalTokens
    }
    guard let top = byProject.max(by: { $0.value < $1.value }), top.value > 0 else { return nil }
    return (top.key, top.value)
}
