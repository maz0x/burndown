import Foundation
import Combine

// Headless harness for the engine's parsed-log cache (Sources/UsageEngine.swift). Same
// check()/failures/exit(1) pattern as the other suites, and it compiles the real file.
//
// The cache keeps each log line packed small: counts as 32-bit numbers, the model as a number,
// the project once per log, the chat's title once per stretch of lines. What it must hand back
// is what the build before it did, which kept every line as a record carrying its own three
// texts. That older build is written out here in the plainest way (`refRead`, `refMerge`), and
// the real engine is held against it, record by record and field by field, while a made-up set
// of logs is read whole, grown in pieces, renamed and rewritten.
//
// The logs live in a throwaway home folder that run-engine-tests.sh makes and points the
// process at (CFFIXED_USER_HOME), so nothing here reads or writes the real one.

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    print(cond ? "  ok   \(msg)" : "  FAIL \(msg)")
    if !cond { failures += 1 }
}

// The engine posts two notifications and reads two constants that are declared in the app's
// window and settings code, which a headless test cannot compile. Stand-ins; nothing below
// depends on them.
extension Notification.Name {
    static let burndownDidSignIn = Notification.Name("test.burndown.didSignIn")
    static let burndownDidSignOut = Notification.Name("test.burndown.didSignOut")
}
enum OneShot { static let heartbeat: TimeInterval = 5 }
let kAppVersion = "test"

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
do {
    let env = ProcessInfo.processInfo.environment
    let wanted = env["CUB_ENGINE_TEST_HOME"].map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    guard let wanted, wanted == home.resolvingSymlinksInPath().path, env["CUB_SANDBOX"] != nil,
          !fm.fileExists(atPath: home.appendingPathComponent(".claude").path) else {
        print("  FAIL start this with run-engine-tests.sh: it needs an empty home folder of its own")
        exit(1)
    }
}
let projects = home.appendingPathComponent(".claude/projects").path

// MARK: - The made-up logs

let t0 = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
let hour = 3600.0, day = 86400.0
let isoFrac = ISO8601DateFormatter(); isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
let isoPlain = ISO8601DateFormatter(); isoPlain.formatOptions = [.withInternetDateTime]
let opus = "claude-opus-4-5-20251101", sonnet = "claude-sonnet-4-5-20250929", haiku = "claude-haiku-4-5-20251001"

struct Log {
    let folder: String, name: String
    var path: String { projects + "/" + folder + "/" + name + ".jsonl" }
    func title(_ t: String) -> String { "{\"type\":\"custom-title\",\"customTitle\":\"\(t)\"}\n" }
    /// One usage line the way Claude Code writes it, `ago` seconds before the test began.
    /// `usage` is the inside of its usage object; `plainStamp` writes the time without a fraction.
    func line(_ ago: TimeInterval, id: String?, model: String? = opus, plainStamp: Bool = false, _ usage: String) -> String {
        let stamp = (plainStamp ? isoPlain : isoFrac).string(from: t0.addingTimeInterval(-ago))
        var message: [String] = []
        if let id { message.append("\"id\":\"msg_\(id)\"") }
        if let model { message.append("\"model\":\"\(model)\"") }
        message.append("\"usage\":{\(usage)}")
        let request = id.map { "\"requestId\":\"req_\($0)\"," } ?? ""
        return "{\"timestamp\":\"\(stamp)\",\(request)\"cwd\":\"/work/\(folder)\",\"message\":{\(message.joined(separator: ","))}}\n"
    }
    func write(_ text: String) {
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: path, contents: Data(text.utf8))
    }
    func append(_ text: String) {
        guard let h = FileHandle(forWritingAtPath: path) else { return }
        _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(text.utf8)); try? h.close()
    }
}

// MARK: - The plain build the cache is held against

struct RefLine {
    let ts: Date
    let key: String                       // "" when the line carried no message id
    let model: String, project: String, session: String
    let input: Int, output: Int, cache5m: Int, cache1h: Int, cacheRead: Int
}

/// Every complete line of a piece of a log, one at a time, into a record that carries its own
/// texts. `session` is the chat's title at the moment the piece is read.
func refRead(_ text: String, project: String, session: String) -> [RefLine] {
    var out: [RefLine] = []
    for raw in text.split(separator: "\n") {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
              let stamp = obj["timestamp"] as? String,
              let ts = isoFrac.date(from: stamp) ?? isoPlain.date(from: stamp),
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any] else { continue }
        let key = (message["id"] as? String).map { $0 + ":" + ((obj["requestId"] as? String) ?? "") } ?? ""
        let made = usage["cache_creation"] as? [String: Any]
        // With no breakdown, everything written to the cache counts as the five-minute kind.
        let cache5m = made.map { ($0["ephemeral_5m_input_tokens"] as? Int) ?? 0 } ?? ((usage["cache_creation_input_tokens"] as? Int) ?? 0)
        out.append(RefLine(ts: ts, key: key, model: (message["model"] as? String) ?? "unknown",
                           project: project, session: session,
                           input: (usage["input_tokens"] as? Int) ?? 0, output: (usage["output_tokens"] as? Int) ?? 0,
                           cache5m: cache5m, cache1h: (made?["ephemeral_1h_input_tokens"] as? Int) ?? 0,
                           cacheRead: (usage["cache_read_input_tokens"] as? Int) ?? 0))
    }
    return out
}

/// The merge: logs in a fixed order (earliest line, then the file's last change, then path),
/// lines in file order, nothing older than `since`, and of two lines with the same message id
/// the first one met is kept. A line with no id is always kept.
func refMerge(_ logs: [String: [RefLine]], since: Date) -> [RefLine] {
    func first(_ lines: [RefLine]) -> Date { lines.map(\.ts).min() ?? .distantFuture }
    func changed(_ path: String) -> Date { LogIndex.stat(path)?.mod ?? .distantPast }
    let ordered = logs.sorted { a, b in
        if first(a.value) != first(b.value) { return first(a.value) < first(b.value) }
        if changed(a.key) != changed(b.key) { return changed(a.key) < changed(b.key) }
        return a.key < b.key
    }
    var seen = Set<String>(), out: [RefLine] = []
    for (_, lines) in ordered {
        for l in lines where l.ts >= since {
            if !l.key.isEmpty { if seen.contains(l.key) { continue }; seen.insert(l.key) }
            out.append(l)
        }
    }
    return out
}

/// nil when the engine's records are the reference's, in order and in every field; otherwise
/// where they first part.
func difference(_ got: [UsageRecord], _ want: [RefLine]) -> String? {
    for (i, (g, w)) in zip(got, want).enumerated() {
        func at(_ field: String, _ a: Any, _ b: Any) -> String { "record \(i), \(field): \(a), expected \(b)" }
        if g.date != w.ts { return at("date", g.date.timeIntervalSince(t0), w.ts.timeIntervalSince(t0)) }
        if g.model != w.model { return at("model", g.model, w.model) }
        if g.project != w.project { return at("project", g.project, w.project) }
        if g.session != w.session { return at("chat", g.session, w.session) }
        if g.input != w.input { return at("input", g.input, w.input) }
        if g.output != w.output { return at("output", g.output, w.output) }
        if g.cache5m != w.cache5m { return at("five-minute cache", g.cache5m, w.cache5m) }
        if g.cache1h != w.cache1h { return at("one-hour cache", g.cache1h, w.cache1h) }
        if g.cacheRead != w.cacheRead { return at("cache read", g.cacheRead, w.cacheRead) }
    }
    return got.count == want.count ? nil : "\(got.count) records, expected \(want.count)"
}

func cost(_ lines: [RefLine]) -> Double {
    var sum = 0.0
    for l in lines {
        sum += tokenCost(model: l.model, input: l.input, output: l.output,
                         cache5m: l.cache5m, cache1h: l.cache1h, cacheRead: l.cacheRead)
    }
    return sum
}

// MARK: - Driving the engine

func spin(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
func wait(_ done: () -> Bool) { let giveUp = Date().addingTimeInterval(30); while !done(), Date() < giveUp { spin(0.005) } }

/// The scan the app runs at launch and every ten minutes: the last 30 days, published whole.
func deepScan(_ engine: UsageEngine) -> [UsageRecord]? {
    var got: [UsageRecord]? = nil
    let watch = engine.$records.dropFirst().sink { got = $0 }
    engine.fullScan()
    wait { got != nil }
    watch.cancel()
    return got
}

/// The refresh the app runs every couple of seconds: the last week, stitched onto what the
/// published list holds from before it.
func quickScan(_ engine: UsageEngine) -> [UsageRecord]? {
    var done = false
    let watch = engine.$snapshot.dropFirst().sink { _ in done = true }
    engine.quickRefresh()
    wait { done }
    watch.cancel()
    return done ? engine.records : nil
}

/// Scans until the engine shows the change just made to the logs. It learns of a change from
/// the file system a moment after the write, so an early scan may still show the logs as they
/// were. It must show exactly that (`before`) or exactly the new state, never anything else.
@discardableResult
func settle(_ what: String, before: [RefLine]?, after: [RefLine], _ scan: () -> [UsageRecord]?) -> [UsageRecord] {
    let giveUp = Date().addingTimeInterval(20)
    while true {
        guard let got = scan() else { check(false, "\(what): the scan did not finish"); return [] }
        guard let diff = difference(got, after) else { check(true, what); return got }
        if let before, difference(got, before) == nil, Date() < giveUp { spin(0.2); continue }
        check(false, "\(what): \(diff)")
        return got
    }
}

// MARK: - The run

print("the parsed-log cache against a plain build of the same records")

let halves = Log(folder: "alpha", name: "halves")      // read in pieces, renamed between them
let copyLog = Log(folder: "beta", name: "copy")        // holds a copy of one of halves' messages
let rewrite = Log(folder: "gamma", name: "rewrite")    // rewritten shorter later on

// A line with nothing but an output count: no message id, no model, no cache fields.
let bare = "\"output_tokens\":55"

let firstHalf = halves.title("Halves")
    + halves.line(50 * hour, id: "h1", "\"input_tokens\":1200,\"output_tokens\":340,\"cache_creation_input_tokens\":5000,"
                  + "\"cache_creation\":{\"ephemeral_5m_input_tokens\":3000,\"ephemeral_1h_input_tokens\":2000},\"cache_read_input_tokens\":90000")
    // A count too large for the packed form (over 32 bits), and a cache write with no breakdown.
    + halves.line(49 * hour, id: "h2", "\"input_tokens\":5000000000,\"output_tokens\":7,\"cache_creation_input_tokens\":11,\"cache_read_input_tokens\":13")
    + "{\"type\":\"user\",\"message\":{\"content\":\"a question, no usage\"}}\n"
    + halves.line(48 * hour, id: nil, model: nil, bare)
    + "{\"timestamp\":\"\(isoFrac.string(from: t0))\",\"message\":{\"usage\":{\"input_tokens\":1\n"   // cut short: not JSON
    + "{\"message\":{\"id\":\"msg_nostamp\",\"usage\":{\"input_tokens\":999}}}\n"                     // no timestamp
    // A breakdown that is present but empty: the total beside it is then not counted.
    + halves.line(47 * hour, id: "h4", model: haiku, plainStamp: true, "\"input_tokens\":10,\"output_tokens\":20,\"cache_creation_input_tokens\":77,\"cache_creation\":{}")
    + halves.line(46 * hour, id: "shared", "\"input_tokens\":100,\"output_tokens\":200")
let secondHalf = halves.line(30 * hour, id: "h5", model: sonnet, "\"input_tokens\":300,\"output_tokens\":400,\"cache_read_input_tokens\":500")
    + halves.line(29 * hour, id: "h6", "\"input_tokens\":1,\"output_tokens\":2,\"cache_read_input_tokens\":6000000000")
    + halves.line(28 * hour, id: nil, model: nil, bare)
    + halves.line(27 * hour, id: "h8", model: "some-model-not-in-the-price-list", "\"input_tokens\":5,\"output_tokens\":6")
let cut = secondHalf.count - 30   // the second half arrives in two writes, the first ending mid-line
let secondA = String(secondHalf.prefix(cut)), secondB = String(secondHalf.suffix(30))
let secondAWhole = String(secondA[...secondA.lastIndex(of: "\n")!])   // the complete lines of the first write
let lastLine = String(secondHalf.dropFirst(secondAWhole.count))
let late = halves.line(1 * hour, id: "h9", "\"input_tokens\":9,\"output_tokens\":9")

// The copy log starts 200 days back, so it is the earliest log and its copy of "shared" is the
// one that counts. Its ten-day-old line sits after a newer one: inside the month, outside the week.
let copyText = copyLog.title("Copy chat")
    + copyLog.line(200 * day, id: "d0", "\"input_tokens\":1,\"output_tokens\":1")
    + copyLog.line(46 * hour, id: "shared", "\"input_tokens\":111,\"output_tokens\":222")
    + copyLog.line(10 * day, id: "d1", model: sonnet, "\"input_tokens\":70,\"output_tokens\":80")
    + copyLog.line(28 * hour, id: nil, model: nil, bare)
    + copyLog.line(20 * hour, id: "d3", model: haiku, "\"input_tokens\":3,\"output_tokens\":4,\"cache_read_input_tokens\":5")
let rewriteV1 = rewrite.title("Rewrite me")
    + rewrite.line(45 * hour, id: "h1", "\"input_tokens\":1,\"output_tokens\":1")      // a copy: halves has it first
    + rewrite.line(44 * hour, id: "r1", "\"input_tokens\":1000,\"output_tokens\":2000")
    + rewrite.line(43 * hour, id: "r2", "\"input_tokens\":2,\"output_tokens\":4300000000")
    + rewrite.line(42 * hour, id: "r3", model: sonnet, "\"input_tokens\":6,\"output_tokens\":7")
let rewriteV2 = rewrite.title("Rewrite me")
    + rewrite.line(44 * hour, id: "r1", "\"input_tokens\":1,\"output_tokens\":2")
    + rewrite.line(2 * hour, id: "r9", model: haiku, "\"input_tokens\":8,\"output_tokens\":9")

halves.write(firstHalf); copyLog.write(copyText); rewrite.write(rewriteV1)

let monthAgo = t0.addingTimeInterval(-30 * day + hour)   // nothing in the logs is near either edge
let weekAgo = t0.addingTimeInterval(-7 * day - 4 * hour)

var ref: [String: [RefLine]] = [
    halves.path: refRead(firstHalf, project: "alpha", session: "Halves"),
    copyLog.path: refRead(copyText, project: "beta", session: "Copy chat"),
    rewrite.path: refRead(rewriteV1, project: "gamma", session: "Rewrite me"),
]
check(ref[halves.path]!.count == 5 && ref[copyLog.path]!.count == 5 && ref[rewrite.path]!.count == 4,
      "the reference reads 5, 5 and 4 usage lines from the three logs (a cut line and one with no time are not usage)")

let engine = UsageEngine()
var was = refMerge(ref, since: monthAgo)
check(was.count == 11, "eleven records are expected at first: two copies and one line from 200 days ago are left out")
settle("three logs read whole: every record, in order, field by field", before: nil, after: was) { deepScan(engine) }

// The chat is renamed, then its log grows: first by a write that ends in the middle of a line.
SessionTitles.shared.set("Halves, renamed", for: halves.name)
halves.append(secondA)
ref[halves.path]! += refRead(secondAWhole, project: "alpha", session: "Halves, renamed")
var now = refMerge(ref, since: monthAgo)
check(now.count == was.count + 3, "the first write adds three whole lines")
settle("a log that grew: old lines keep the old chat name, new lines carry the new one", before: was, after: now) { deepScan(engine) }
was = now

halves.append(secondB)
ref[halves.path]! += refRead(lastLine, project: "alpha", session: "Halves, renamed")
now = refMerge(ref, since: monthAgo)
check(now.count == was.count + 1, "the rest of the cut line adds one more")
settle("the line that arrived in two writes is read once, whole", before: was, after: now) { deepScan(engine) }
check(engine.snapshot.weeklyCost == cost(now.filter { $0.ts >= weekAgo }) && engine.snapshot.weeklyCost > 0,
      "the week's cost is the plain sum over the same records, to the last bit")
was = now

// The refresh that runs every couple of seconds: the week is merged again and put after what
// the list holds from before the week (here the ten-day-old line, which moves to the front).
halves.append(late)
let older = was.filter { $0.ts < weekAgo }
let weekBefore = older + refMerge(ref, since: weekAgo)
ref[halves.path]! += refRead(late, project: "alpha", session: "Halves, renamed")
let weekAfter = older + refMerge(ref, since: weekAgo)
check(older.count == 1 && weekAfter.count == was.count + 1 && weekAfter.first?.key == "msg_d1:req_d1",
      "the quick refresh is expected to keep the one older record and add the new line")
settle("the quick refresh after one more line: the same records as the plain build", before: weekBefore, after: weekAfter) { quickScan(engine) }

// A log rewritten shorter is read again from its start: what it held before is gone.
was = refMerge(ref, since: monthAgo)
rewrite.write(rewriteV2)
ref[rewrite.path] = refRead(rewriteV2, project: "gamma", session: "Rewrite me")
now = refMerge(ref, since: monthAgo)
check(now.count == was.count - 1, "the rewritten log holds two lines where it had three that counted")
let grown = settle("a log rewritten shorter is read whole again", before: was, after: now) { deepScan(engine) }

// A second engine meets the same logs for the first time and reads each of them in one go.
// Every line of the renamed chat is then read under its new name; nothing else may differ.
let whole: [String: [RefLine]] = [
    halves.path: refRead(firstHalf + secondHalf + late, project: "alpha", session: "Halves, renamed"),
    copyLog.path: refRead(copyText, project: "beta", session: "Copy chat"),
    rewrite.path: refRead(rewriteV2, project: "gamma", session: "Rewrite me"),
]
let fresh = settle("the same logs read in one go by a second engine", before: nil, after: refMerge(whole, since: monthAgo)) { deepScan(UsageEngine()) }
var renamed = 0, otherwise = 0
for (a, b) in zip(grown, fresh) {
    let rest = a.date == b.date && a.model == b.model && a.project == b.project && a.input == b.input && a.output == b.output
        && a.cache5m == b.cache5m && a.cache1h == b.cache1h && a.cacheRead == b.cacheRead
    if a.session == b.session { otherwise += rest ? 0 : 1 }
    else if rest, a.session == "Halves", b.session == "Halves, renamed" { renamed += 1 }
    else { otherwise += 1 }
}
check(grown.count == fresh.count && renamed == 4 && otherwise == 0,
      "read in pieces or in one go: the same records, but for the chat name on the four lines read before the rename")

// The full-history scan behind Insights builds its records another way (from its own cache on
// disk, nothing left out for age). Same logs, same plain build, every line of every age.
var all: [UsageRecord]? = nil
engine.scanAllUsage { records, _ in all = records }
wait { all != nil }
let everything = refMerge(whole, since: .distantPast)
check(everything.count == now.count + 1, "the full history also holds the line from 200 days ago")
check(all.map { difference($0, everything) == nil } ?? false,
      "the full-history scan: " + (all.flatMap { difference($0, everything) } ?? "every record, in order, field by field"))

if failures > 0 { print("\n\(failures) FAILED"); exit(1) }
print("\nall engine tests passed")
