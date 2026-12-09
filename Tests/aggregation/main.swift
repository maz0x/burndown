import Foundation

// Headless tests for Sources/Aggregation.swift, compiled together with Sources/Pricing.swift
// so the cost math is exercised against the REAL rate table. No XCTest: a tiny assert plus a
// non-zero exit on any failure, matching the other run-*-tests.sh suites.

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    if cond { print("  ok: \(msg)") } else { print("  FAIL: \(msg)"); failures += 1 }
}
func approx(_ a: Double, _ b: Double, _ eps: Double = 1e-6) -> Bool { abs(a - b) < eps }

// Deterministic UTC calendar so day bucketing does not depend on the test machine's timezone.
var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
func d(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

let recs = [
    // opus, 1M fresh input
    UsageRecord(date: d("2026-06-01T10:00:00Z"), model: "claude-opus-4-8",  project: "alpha",
                input: 1_000_000, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0),
    // sonnet, 1M fresh output
    UsageRecord(date: d("2026-06-01T11:00:00Z"), model: "claude-sonnet-4-6", project: "alpha",
                input: 0, output: 1_000_000, cache5m: 0, cache1h: 0, cacheRead: 0),
    // opus, 1M cache read (next day, different project)
    UsageRecord(date: d("2026-06-02T09:00:00Z"), model: "claude-opus-4-8",  project: "beta",
                input: 0, output: 0, cache5m: 0, cache1h: 0, cacheRead: 1_000_000),
]

// --- totals ---
let t = totals(recs)
check(t.records == 3, "totals counts all records")
check(t.input == 1_000_000 && t.output == 1_000_000 && t.cacheRead == 1_000_000, "totals sum token buckets")
check(t.tokens == 3_000_000, "totals token sum = 3M")
check(t.freshTokens == 2_000_000 && t.cacheTokens == 1_000_000, "fresh vs cache split")

// --- cost integration with real Pricing ---
// opus input $5/M = 5.00 ; sonnet output $15/M = 15.00 ; opus cacheRead 0.1*5 = $0.50/M = 0.50
let expectedCost = 5.0 + 15.0 + 0.5
check(approx(t.cost, expectedCost), "totals cost uses real Pricing table (\(t.cost) ~ \(expectedCost))")

// --- model family normalization ---
check(modelFamily("claude-opus-4-8") == "Opus", "opus -> Opus")
check(modelFamily("claude-sonnet-4-6") == "Sonnet", "sonnet -> Sonnet")
check(modelFamily("claude-haiku-4-5") == "Haiku", "haiku -> Haiku")
check(modelFamily("gpt-5") == "Other", "unknown -> Other")

// --- rollup by model family (token-desc) ---
let byModel = rollupByModelFamily(recs)
check(byModel.count == 2, "two model families")
check(byModel.first?.key == "Opus" && byModel.first?.tokens == 2_000_000, "Opus leads with 2M")
check(byModel.last?.key == "Sonnet" && byModel.last?.tokens == 1_000_000, "Sonnet 1M")

// --- rollup by project (token-desc) ---
let byProj = rollupByProject(recs)
check(byProj.first?.key == "alpha" && byProj.first?.tokens == 2_000_000, "alpha leads (2M)")
check(byProj.contains { $0.key == "beta" && $0.tokens == 1_000_000 }, "beta 1M")
let unk = rollupByProject([UsageRecord(date: d("2026-06-01T10:00:00Z"), model: "claude-haiku-4-5",
                                       project: "", input: 10, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0)])
check(unk.first?.key == kUnknownProject, "a record with no project reads as \"No folder recorded\"")
check(!kUnknownProject.hasPrefix("("), "and not as a parenthesised placeholder the reader has to decode")

// --- rollup by session (per-chat) ---
let sessRecs = [
    UsageRecord(date: d("2026-06-01T10:00:00Z"), model: "claude-opus-4-8", project: "alpha", session: "chatA",
                input: 100, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0),
    UsageRecord(date: d("2026-06-01T11:00:00Z"), model: "claude-opus-4-8", project: "alpha", session: "chatA",
                input: 200, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0),
    UsageRecord(date: d("2026-06-01T12:00:00Z"), model: "claude-opus-4-8", project: "beta", session: "chatB",
                input: 50, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0),
]
let bySession = rollupBySession(sessRecs)
check(bySession.count == 2, "two sessions")
check(bySession.first?.key == "chatA" && bySession.first?.tokens == 300, "chatA aggregates to 300 tokens")

// --- rollup by day (chronological) ---
let byDay = rollupByDay(recs, calendar: utc)
check(byDay.count == 2, "two distinct days")
check(byDay.first?.key == "2026-06-01" && byDay.last?.key == "2026-06-02", "days in chronological order")
check(byDay.first?.records == 2, "2026-06-01 has 2 records")

// --- window filter ---
let win = recordsInWindow(recs, since: d("2026-06-02T00:00:00Z"), until: d("2026-06-03T00:00:00Z"))
check(win.count == 1 && win.first?.project == "beta", "window keeps only the 2026-06-02 record")

// --- empty input is safe ---
check(totals([]).tokens == 0 && rollupByDay([], calendar: utc).isEmpty, "empty records aggregate cleanly")

// --- quiet days must survive as zeros ---
// Two records three days apart: the days between them still have to exist, or the chart's axis
// jumps from 01 to 05 and reads as if those days never happened.
let sparse = [
    UsageRecord(date: d("2026-06-01T10:00:00Z"), model: "claude-opus-5", project: "a", session: "s",
                input: 10, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0),
    UsageRecord(date: d("2026-06-04T10:00:00Z"), model: "claude-opus-5", project: "a", session: "s",
                input: 20, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0),
]
let filled = rollupByDaysBack(sparse, days: 5, now: d("2026-06-05T12:00:00Z"), calendar: utc)
check(filled.count == 5, "asking for five days back gives five days")
check(filled.map(\.key) == ["2026-06-01", "2026-06-02", "2026-06-03", "2026-06-04", "2026-06-05"],
      "and they are consecutive, oldest first, with no gaps")
check(filled[1].tokens == 0 && filled[2].tokens == 0, "the quiet days come back as zeros")
check(filled[0].tokens == 10 && filled[3].tokens == 20, "the busy days keep their numbers")
check(rollupByDaysBack([], days: 3, now: d("2026-06-05T12:00:00Z"), calendar: utc).count == 3,
      "no records at all still gives a full run of zero days")
// Records older than the window must not leak in.
let old = [UsageRecord(date: d("2026-05-01T10:00:00Z"), model: "claude-opus-5", project: "a",
                       session: "s", input: 999, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0)]
check(rollupByDaysBack(old + sparse, days: 5, now: d("2026-06-05T12:00:00Z"), calendar: utc)
        .reduce(0) { $0 + $1.tokens } == 30, "older records stay outside the window")

// --- one conversation split across several log files ---
// Claude Code opens a new log when a chat is resumed or compacted, so a long piece of work shows
// up as several files with the same title. Listed raw that is four identical rows.
let split = [
    SessionUsage(id: "/1.jsonl", title: "Long piece of work", project: "Home folder",
                 date: d("2026-06-01T10:00:00Z"), tokens: 100, cost: 1),
    SessionUsage(id: "/2.jsonl", title: "Long piece of work", project: "Home folder",
                 date: d("2026-06-02T10:00:00Z"), tokens: 200, cost: 2),
    SessionUsage(id: "/3.jsonl", title: "Something else", project: "Home folder",
                 date: d("2026-06-01T10:00:00Z"), tokens: 50, cost: 0.5),
    // Same title, DIFFERENT project: a genuinely separate piece of work, kept separate.
    SessionUsage(id: "/4.jsonl", title: "Long piece of work", project: "site",
                 date: d("2026-06-01T10:00:00Z"), tokens: 30, cost: 0.3),
]
let merged = mergeSessions(split)
check(merged.count == 3, "same title and project merge, a different project does not")
let big = merged.first { $0.title == "Long piece of work" && $0.project == "Home folder" }!
check(big.tokens == 300 && big.cost == 3, "tokens and cost add up")
check(big.parts == 2, "and the row says how many logs it took")
check(big.date == d("2026-06-02T10:00:00Z"), "the date is the most recent of them")
check(merged.first { $0.project == "site" }?.parts == 1, "a single-log conversation stays a single part")
check(mergeSessions([]).isEmpty, "nothing in, nothing out")
// Two different untitled chats on the same day share a GENERATED label. Merging on that would add
// together work that has nothing to do with each other.
let untitled = [
    SessionUsage(id: "/u1.jsonl", title: "Untitled chat \u{00B7} Aug 1", project: "Home folder",
                 date: d("2026-06-01T10:00:00Z"), tokens: 100, cost: 1),
    SessionUsage(id: "/u2.jsonl", title: "Untitled chat \u{00B7} Aug 1", project: "Home folder",
                 date: d("2026-06-01T18:00:00Z"), tokens: 900, cost: 9),
]
check(mergeSessions(untitled).count == 2, "untitled chats are never merged into each other")
// Order in equals order out, so the list does not reshuffle itself between renders.
check(merged.map(\.title) == ["Long piece of work", "Something else", "Long piece of work"],
      "first-seen order is preserved")


// A conversation's totals inside a window must come from that window's records. Insights used to
// take the lifetime rows and keep the ones touched recently, so one message sent to an old chat
// dragged its entire history into "this week".
print("sessions inside a window:")
do {
    let now = Date()
    func rec(_ ago: Double, _ title: String, _ input: Int, _ project: String = "app") -> UsageRecord {
        UsageRecord(date: now.addingTimeInterval(-ago), model: "claude-fable-5", project: project,
                    session: title, input: input, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0)
    }
    // "Old chat" ran hot a year ago and was touched once this morning; only the touch is in window.
    let rows = sessionsInWindow([rec(3600, "Old chat", 500), rec(7200, "New chat", 2000)])
    check(rows.count == 2, "one row per conversation")
    let old = rows.first { $0.title == "Old chat" }
    check(old?.tokens == 500, "the old chat contributes only what it burned inside the window")
    check(rows.first { $0.title == "New chat" }?.tokens == 2000, "and the new one all of it")
    check(old?.date ?? .distantPast > now.addingTimeInterval(-3601), "the row is dated by its latest record")

    let split = sessionsInWindow([rec(60, "Fix the build", 10, "alpha"), rec(60, "Fix the build", 20, "beta")])
    check(split.count == 2, "the same name in two projects stays two rows")
    check(split.allSatisfy { $0.tokens == 10 || $0.tokens == 20 }, "and neither absorbs the other")

    let cached = sessionsInWindow([UsageRecord(date: now, model: "claude-fable-5", project: "app",
                                               session: "c", input: 1, output: 2, cache5m: 4,
                                               cache1h: 8, cacheRead: 16)])
    check(cached.first?.tokens == 31, "tokens include every cache bucket")
    check((cached.first?.cost ?? 0) > 0, "and the cost is real, not zero")
    check(sessionsInWindow([]).isEmpty, "no records means no rows, not one empty one")
}

// --- the seven-day cost bars: the fast path against the one-calendar-call-per-record reference ---
// The card recomputes these bars on the main thread whenever a record arrives while it is open,
// so the per-record calendar lookups were replaced by a table of day edges. The two must agree to
// the last bit, in every time zone, across clock changes and at midnight.
do {
    let models = ["claude-opus-4-8", "claude-sonnet-4-6", "claude-haiku-4-5", "claude-fable-5", "mystery-model"]
    /// Records shaped like real ones: mixed models, uneven sizes, in no date order, some in the
    /// future and some far older than the bars reach.
    func shaped(around now: Date, every step: TimeInterval, from: TimeInterval, to: TimeInterval, salt: Int) -> [UsageRecord] {
        var out: [UsageRecord] = []
        var t = from, i = salt
        while t <= to {
            i &+= 1
            out.append(UsageRecord(date: now.addingTimeInterval(t), model: models[i % models.count],
                                   project: "p\(i % 3)", session: "s\(i % 7)",
                                   input: (i * 7919) % 5000, output: (i * 104729) % 3000,
                                   cache5m: (i * 31) % 900, cache1h: (i * 17) % 400,
                                   cacheRead: (i * 1299709) % 250_000))
            t += step
        }
        // Out of order on purpose: the engine's list is merged per log file, not sorted by time.
        var shuffled: [UsageRecord] = []
        var a = out[...], flip = false
        while let x = flip ? a.popLast() : a.popFirst() { shuffled.append(x); flip.toggle() }
        return shuffled
    }
    func same(_ a: [Double], _ b: [Double]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.bitPattern == $1.bitPattern }
    }

    // 1. Every time zone the system knows, with "now" set around each clock change of 2026.
    var zones = 0, cases = 0, mismatches = 0, fastPath = 0
    var firstBad = ""
    let y0 = d("2026-01-01T00:00:00Z"), y1 = d("2027-01-01T00:00:00Z")
    // Seconds after a clock change: either side of it, then one, three, six and seven days on.
    let sparkOffsets: [TimeInterval] = [-1, 1, 86_400, 261_000, 518_340, 604_805]
    for id in TimeZone.knownTimeZoneIdentifiers {
        guard let tz = TimeZone(identifier: id) else { continue }
        zones += 1
        var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
        var nows: [Date] = [d("2026-06-15T12:34:56Z"), d("2026-12-31T23:59:59Z")]
        var at = y0
        while let tr = tz.nextDaylightSavingTimeTransition(after: at), tr < y1 {
            for off in sparkOffsets { nows.append(tr.addingTimeInterval(off)) }
            at = tr
        }
        for (n, now) in nows.enumerated() {
            let recs = shaped(around: now, every: 41 * 60, from: -11 * 86_400, to: 4 * 86_400, salt: n)
            let ref = dailyCostSparkByCalendar(recs, now: now, cal: cal)
            let fast = dailyCostSpark(recs, now: now, cal: cal)
            cases += 1
            if SparkDays(now: now, cal: cal) != nil { fastPath += 1 }
            if !same(ref, fast) { mismatches += 1; if firstBad.isEmpty { firstBad = "\(id) at \(now)" } }
        }
    }
    check(zones > 300 && cases > 1500, "the bars were compared in \(zones) time zones, \(cases) clock settings")
    check(mismatches == 0, "fast path and calendar reference agree to the bit everywhere" + (firstBad.isEmpty ? "" : " (first: \(firstBad))"))
    check(fastPath == cases, "and it was the fast path that was tested, not the fallback (\(fastPath) of \(cases))")

    // 2. Minute by minute across a week that holds a clock change, in zones that change at
    //    different hours: 2am (Los Angeles, both directions), 1am UTC (London), midnight (Cairo,
    //    Santiago, Havana), and a half-hour change (Lord Howe).
    let dense: [(String, String)] = [
        ("America/Los_Angeles", "2026-03-08T10:00:00Z"), ("America/Los_Angeles", "2026-11-01T09:00:00Z"),
        ("Europe/London", "2026-03-29T01:00:00Z"), ("Europe/London", "2026-10-25T01:00:00Z"),
        ("Africa/Cairo", "2026-04-23T22:00:00Z"), ("Africa/Cairo", "2026-10-29T21:00:00Z"),
        ("America/Santiago", "2026-09-06T04:00:00Z"), ("America/Santiago", "2026-04-05T03:00:00Z"),
        ("America/Havana", "2026-03-08T05:00:00Z"), ("America/Havana", "2026-11-01T05:00:00Z"),
        ("Australia/Lord_Howe", "2026-10-03T15:30:00Z"), ("Australia/Lord_Howe", "2026-04-04T15:00:00Z"),
        ("Asia/Kathmandu", "2026-07-01T18:15:00Z"), ("Pacific/Kiritimati", "2026-07-01T10:00:00Z"),
    ]
    var denseBad = 0, denseCases = 0
    for (id, around) in dense {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: id)!
        let pivot = d(around)
        // "now" on the change, a second either side of local midnight, and days later, so the
        // changed day lands in each of the seven bars and on both sides of the window's edge.
        let midnight = cal.startOfDay(for: pivot.addingTimeInterval(86_400))
        for now in [pivot, midnight.addingTimeInterval(-1), midnight, midnight.addingTimeInterval(1),
                    pivot.addingTimeInterval(2 * 86_400), pivot.addingTimeInterval(6 * 86_400 + 3600),
                    pivot.addingTimeInterval(7 * 86_400 + 7200)] {
            let recs = shaped(around: pivot, every: 60, from: -3 * 86_400, to: 3 * 86_400, salt: denseCases)
            denseCases += 1
            if !same(dailyCostSparkByCalendar(recs, now: now, cal: cal), dailyCostSpark(recs, now: now, cal: cal)) { denseBad += 1 }
        }
    }
    check(denseBad == 0, "minute by minute across clock changes and midnights: \(denseCases) cases, no difference")

    // 3. The edges themselves: a record on the stroke of midnight belongs to the new day, one a
    //    second earlier to the old one, and the eighth day back is in no bar.
    var la = Calendar(identifier: .gregorian); la.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let nowLA = d("2026-11-04T20:00:00Z")                       // Wed 4 Nov, noon in Los Angeles
    let today0 = la.startOfDay(for: nowLA)
    func one(_ at: Date) -> UsageRecord {
        UsageRecord(date: at, model: "claude-opus-4-8", project: "a", input: 1_000_000, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0)
    }
    func bars(_ r: [UsageRecord]) -> [Double] { dailyCostSpark(r, now: nowLA, cal: la) }
    check(bars([one(today0)]) == [0, 0, 0, 0, 0, 0, 1], "a record at midnight exactly is today's")
    check(bars([one(today0.addingTimeInterval(-1))]) == [0, 0, 0, 0, 0, 1, 0], "one second earlier is yesterday's")
    // Sunday 1 Nov 2026 is 25 hours long there. Its first and last seconds are both Sunday's.
    let sun0 = la.date(from: DateComponents(year: 2026, month: 11, day: 1))!
    check(bars([one(sun0), one(sun0.addingTimeInterval(25 * 3600 - 1))]) == [0, 0, 0, 1, 0, 0, 0],
          "both ends of a 25-hour day land in the same bar")
    check(bars([one(sun0.addingTimeInterval(25 * 3600))]) == [0, 0, 0, 0, 1, 0, 0], "and the next second is Monday's")
    let oldestBar = la.date(byAdding: .day, value: -6, to: today0)!
    check(bars([one(oldestBar)]) == [1, 0, 0, 0, 0, 0, 0], "six days back is the first bar")
    check(bars([one(oldestBar.addingTimeInterval(-1))]) == [0, 0, 0, 0, 0, 0, 0], "a second before that is in none")
    check(bars([one(today0.addingTimeInterval(86_400))]) == [0, 0, 0, 0, 0, 0, 0], "tomorrow is in none")
    check(bars([]) == [0, 0, 0, 0, 0, 0, 0], "no records, seven zeros")
    check(same(bars([one(today0), one(today0.addingTimeInterval(-1)), one(today0.addingTimeInterval(-2))]),
               [0, 0, 0, 0, 0, 1, 0.5]), "bars are scaled to the busiest day")

    // 4. What the card keeps its bars by. The bars end on today, so the same records give
    //    different bars the next day, and the key has to change at midnight even though no
    //    record did (the Mac idle overnight, the card opened in the morning).
    let lateEvening = today0.addingTimeInterval(86_400 - 60), justPast = today0.addingTimeInterval(86_400 + 60)
    let kept = [one(today0.addingTimeInterval(-3600)), one(today0.addingTimeInterval(3600)), one(today0.addingTimeInterval(7200))]
    func key(_ r: [UsageRecord], _ at: Date) -> CostSparkKey { CostSparkKey(r, now: at, cal: la) }
    check(key(kept, lateEvening) != key(kept, justPast), "past midnight with no new record: the key changes")
    check(dailyCostSpark(kept, now: lateEvening, cal: la) == [0, 0, 0, 0, 0, 0.5, 1]
          && dailyCostSpark(kept, now: justPast, cal: la) == [0, 0, 0, 0, 0.5, 1, 0],
          "and it has to: the same records, drawn the next day, sit one bar to the left")
    check(key(kept, nowLA) == key(kept, lateEvening), "later the same day with the same records: the key holds")
    check(key(kept, nowLA) == key(kept, nowLA.addingTimeInterval(1)), "second by second it holds, so the bars are not worked out on every render")
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
    check(CostSparkKey(kept, now: nowLA.addingTimeInterval(5 * 3600), cal: utc) != CostSparkKey(kept, now: nowLA, cal: utc)
          && key(kept, nowLA.addingTimeInterval(5 * 3600)) == key(kept, nowLA),
          "the day is the calendar's own: 5 pm in Los Angeles is the same day there and the next one in UTC")
    let replaced = [kept[0], kept[1], one(today0.addingTimeInterval(7260))]
    check(key(replaced, nowLA) != key(kept, nowLA), "a list replaced by one of the same length with a newer last record: the key changes")
    check(key([one(today0.addingTimeInterval(-7200)), kept[1], kept[2]], nowLA) != key(kept, nowLA), "or with an older first record")
    check(key(kept + [one(today0.addingTimeInterval(9000))], nowLA) != key(kept, nowLA), "a new record: the key changes")
    check(key([], nowLA) == key([], nowLA) && key([], nowLA) != key([], justPast), "an empty list has a key too, and a day")

    // 5. A history the size of the real one: the answer is the same and it no longer takes a
    //    second. (Timed loosely: the point is the order of magnitude, not the number.)
    var cur = Calendar(identifier: .gregorian); cur.timeZone = TimeZone(identifier: "America/Los_Angeles")!
    let big = shaped(around: nowLA, every: 48, from: -90 * 86_400, to: 0, salt: 5)
    let t0 = Date(); let refBig = dailyCostSparkByCalendar(big, now: nowLA, cal: cur); let tRef = Date().timeIntervalSince(t0)
    let t1 = Date(); let fastBig = dailyCostSpark(big, now: nowLA, cal: cur); let tFast = Date().timeIntervalSince(t1)
    check(same(refBig, fastBig), "\(big.count) records: same bars to the bit")
    print(String(format: "  note: %d records, calendar per record %.0f ms, day table %.2f ms", big.count, tRef * 1000, tFast * 1000))
    check(tFast * 20 < tRef, "and the day table is at least 20 times quicker")
}

// MARK: - The small record: shared texts and packed lines
//
// A record holds a pointer to each of its three texts and the per-log cache packs a line into
// 40 bytes. Neither may change a single character or number that comes back out.
do {
    // 1. A text comes back as exactly the bytes that went in.
    let samples = ["", "claude-opus-4-5-20251101", "Untitled chat, 2:03 PM", "caf\u{E9}", "cafe\u{301}",
                   "\u{1F525} fire", String(repeating: "long ", count: 400), "tab\there", "a\u{0}b"]
    for text in samples {
        check(Array(SharedText(text).text.utf8) == Array(text.utf8), "a shared text hands back the same bytes (\(text.utf8.count) of them)")
    }
    // 2. One accented letter spelled two ways is `==` as a String. The handles must stay apart,
    //    or the second spelling would come back as the first.
    let composed = "caf\u{E9}", decomposed = "cafe\u{301}"
    check(composed == decomposed, "the two spellings are equal as Strings (the case being tested)")
    check(SharedText(composed) != SharedText(decomposed), "and are two different shared texts")
    check(Array(SharedText(decomposed).text.utf8) == Array(decomposed.utf8), "each keeping its own bytes")
    check(SharedText("same") == SharedText("sa" + "me"), "equal bytes are one shared text")
    // The table compares lengths first and then the bytes in one call; these are the cases that
    // shortcut has to get right.
    check(SharedText("") == SharedText(String()), "two empty texts are one shared text")
    check(SharedText("model-a") != SharedText("model-b"), "same length, one byte different: two shared texts")
    check(SharedText("opus") != SharedText("opus-4"), "a text and a longer one starting with it: two shared texts")
    check(SharedText(NSString(string: "bridged-\u{00E9}") as String) == SharedText("bridged-\u{00E9}"),
          "a bridged string with a non-ASCII letter is shared with the native one")
    check(SharedText(NSString(string: "bridged") as String) == SharedText("bridged"), "a bridged string is shared with a native one")
    var seen = Set<SharedText>(); for text in samples { seen.insert(SharedText(text)) }
    check(seen.count == samples.count, "every different text is a different handle")

    // 3. A record reads back what it was built from, through either initialiser, and its two
    //    changeable texts can be changed.
    let when = d("2026-06-01T10:00:00Z")
    var r = UsageRecord(date: when, model: "claude-opus-5", project: decomposed, session: "chat \u{1F525}",
                        input: 1, output: 2, cache5m: 3, cache1h: 4, cacheRead: 5)
    check(r.model == "claude-opus-5" && Array(r.project.utf8) == Array(decomposed.utf8) && r.session == "chat \u{1F525}",
          "a record's texts read back as given")
    check(r.input == 1 && r.output == 2 && r.cache5m == 3 && r.cache1h == 4 && r.cacheRead == 5 && r.date == when,
          "and so do its counts and date")
    let viaHandles = UsageRecord(date: when, model: SharedText("claude-opus-5"), project: SharedText(decomposed),
                                 session: SharedText("chat \u{1F525}"), input: 1, output: 2, cache5m: 3, cache1h: 4, cacheRead: 5)
    check(viaHandles.modelText == r.modelText && viaHandles.projectText == r.projectText && viaHandles.sessionText == r.sessionText,
          "both initialisers end at the same shared texts")
    r.project = "other"; r.session = "renamed"
    check(r.project == "other" && r.session == "renamed" && r.model == "claude-opus-5", "project and chat can be changed")
    check(UsageRecord(date: when, model: "m", project: "p", input: 0, output: 0, cache5m: 0, cache1h: 0, cacheRead: 0).session == "",
          "a record built without a chat has an empty one")
    check(MemoryLayout<UsageRecord>.stride <= 72, "a record is 72 bytes or less (it is \(MemoryLayout<UsageRecord>.stride))")
    check(MemoryLayout<PackedUsage>.stride <= 40, "a packed line is 40 bytes or less (it is \(MemoryLayout<PackedUsage>.stride))")

    // 4. Packing keeps every count, or refuses: it never cuts one short.
    let key: UInt64 = 0xDEAD_BEEF_0000_0001
    let fits: [PackedUsage.Wide] = [(0, 0, 0, 0, 0), (1, 2, 3, 4, 5), (Int(UInt32.max), 0, 0, 0, Int(UInt32.max)),
                                    (123_456, 7_890, 1_000_000, 2_000_000, 999_999_999)]
    for w in fits {
        guard let p = PackedUsage(ts: when, key: key, model: 7, w) else { check(false, "\(w) should pack"); continue }
        check(p.counts == w && p.ts == when && p.key == key && p.model == 7, "\(w) packs and reads back the same")
    }
    let tooBig: [PackedUsage.Wide] = [(Int(UInt32.max) + 1, 0, 0, 0, 0), (0, 5_000_000_000, 0, 0, 0), (0, 0, -1, 0, 0),
                                      (0, 0, 0, Int.max, 0), (0, 0, 0, 0, Int.min)]
    for w in tooBig { check(PackedUsage(ts: when, key: key, model: 7, w) == nil, "\(w) is refused, not cut short") }
    let standIn = PackedUsage(wideAt: when, key: key, model: 7)
    check(standIn.ts == when && standIn.key == key && standIn.model == 7, "the stand-in for a refused line keeps its date, key and model")

    // 5. The cost worked out from a price looked up once is the cost worked out from the name,
    //    to the last bit, for every model name the price table tells apart.
    let names = ["claude-opus-4-5-20251101", "claude-opus-4-20250514", "claude-opus-4-1-20250805", "claude-3-opus-20240229",
                 "claude-fable-5-2", "claude-sonnet-4-5-20250929", "claude-haiku-4-5-20251001", "<synthetic>", "unknown", ""]
    var worst = 0
    for name in names {
        let price = priceFor(model: name)
        for w in fits + [(987_654, 321, 55_555, 4_444, 333_333_333)] {
            let byName = tokenCost(model: name, input: w.input, output: w.output, cache5m: w.cache5m, cache1h: w.cache1h, cacheRead: w.cacheRead)
            let byPrice = tokenCost(price: price, input: w.input, output: w.output, cache5m: w.cache5m, cache1h: w.cache1h, cacheRead: w.cacheRead)
            if byName.bitPattern != byPrice.bitPattern { worst += 1 }
        }
    }
    check(worst == 0, "cost by price equals cost by model name bit for bit (\(names.count) names)")
}

if failures == 0 { print("ALL AGGREGATION TESTS PASSED") }
else { print("\(failures) FAILURE(S)"); exit(1) }
