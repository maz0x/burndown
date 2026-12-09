import Foundation
import CoreServices

// Headless harness for the shared log-file index (Sources/LogIndex.swift). Same
// check()/failures/exit(1) pattern as the other suites, and it compiles the real file.
//
// Four parts: the bookkeeping with no file system in it, the rule that lets a refresh keep the
// record list it already built (Sources/MergeStamp.swift), the tree walk against the FileManager
// enumerator it replaced, and the live index against a real temporary folder.

var failures = 0
func check(_ cond: Bool, _ msg: String) {
    print(cond ? "  ok   \(msg)" : "  FAIL \(msg)")
    if !cond { failures += 1 }
}

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
func stat(_ mod: TimeInterval, _ size: UInt64) -> LogStat { LogStat(mod: at(mod), size: size) }

let fileFlags = UInt32(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)
let dirMade = UInt32(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemCreated)
let dirTouched = UInt32(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemInodeMetaMod)

print("events: what one file-system event means for the index")
do {
    typealias S = LogIndexState
    check(S.change(eventPath: "/r/p/a.jsonl", flags: fileFlags, root: "/r") == .file("/r/p/a.jsonl"),
          "a log file that was written is a file change")
    check(S.change(eventPath: "/r/p/sub/agents/b.jsonl", flags: fileFlags, root: "/r") == .file("/r/p/sub/agents/b.jsonl"),
          "at any depth")
    check(S.change(eventPath: "/r/p/notes.txt", flags: fileFlags, root: "/r") == nil, "another kind of file is ignored")
    check(S.change(eventPath: "/r/p/a.jsonl.tmp", flags: fileFlags, root: "/r") == nil, "a name that only contains .jsonl is ignored")
    check(S.change(eventPath: "/r/.hidden/a.jsonl", flags: fileFlags, root: "/r") == nil, "a file under a hidden folder is ignored")
    check(S.change(eventPath: "/r/p/.a.jsonl", flags: fileFlags, root: "/r") == nil, "a hidden file is ignored")
    check(S.change(eventPath: "/elsewhere/a.jsonl", flags: fileFlags, root: "/r") == nil, "a file outside the folder is ignored")
    check(S.change(eventPath: "/r2/p/a.jsonl", flags: fileFlags, root: "/r") == nil,
          "a folder whose name merely starts with the root's name is outside it")
    check(S.change(eventPath: "/r/p/new", flags: dirMade, root: "/r") == .directory("/r/p/new"), "a new folder is a folder change")
    check(S.change(eventPath: "/r/p/new/", flags: dirMade, root: "/r") == .directory("/r/p/new"), "with or without a trailing slash")
    check(S.change(eventPath: "/r/p", flags: dirTouched, root: "/r") == nil,
          "a folder that was only touched (a file inside it changed) is not a folder change")
    check(S.change(eventPath: "/r", flags: UInt32(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemRenamed), root: "/r") == .rescan,
          "the folder itself being renamed means look at everything again")
    for (flag, name) in [(kFSEventStreamEventFlagMustScanSubDirs, "must scan subfolders"),
                         (kFSEventStreamEventFlagUserDropped, "events dropped by the app side"),
                         (kFSEventStreamEventFlagKernelDropped, "events dropped by the system"),
                         (kFSEventStreamEventFlagRootChanged, "the root changed")] {
        check(S.change(eventPath: "/r/p/a.jsonl", flags: UInt32(flag), root: "/r") == .rescan, "\(name): look at everything again")
    }
}

print("bookkeeping: when the tree is walked and when it is not")
do {
    var s = LogIndexState()
    check(s.shouldWalk(now: at(0), watching: true, reconcileEvery: 60), "the first request walks")
    s.applyWalk(files: ["/r/p/a.jsonl": stat(-5000, 10), "/r/p/b.jsonl": stat(-9000, 20)], dirs: ["/r", "/r/p"], now: at(0), expected: true)
    let g0 = s.generation
    check(s.files.count == 2, "the walk's files are held")
    check(!s.shouldWalk(now: at(2), watching: true, reconcileEvery: 60), "two seconds later, with events arriving: no walk")
    check(!s.shouldWalk(now: at(59), watching: true, reconcileEvery: 60), "59 seconds later: still no walk")
    check(s.shouldWalk(now: at(60), watching: true, reconcileEvery: 60), "a minute later: the safety walk")
    check(s.shouldWalk(now: at(2), watching: false, reconcileEvery: 60), "with no events available every request walks, as the old code did")
    check(s.takePending(now: at(2)).isEmpty, "nothing changed and nothing is recent: no file is looked at")

    s.note(.file("/r/p/a.jsonl"))
    check(!s.shouldWalk(now: at(3), watching: true, reconcileEvery: 60), "a write to a known file does not ask for a walk")
    check(s.takePending(now: at(3)) == ["/r/p/a.jsonl"], "it asks for that one file to be looked at")
    s.apply(path: "/r/p/a.jsonl", stat: stat(3, 55), now: at(3))
    check(s.files["/r/p/a.jsonl"] == stat(3, 55) && s.generation > g0, "the new size is held and the generation moved")

    let g1 = s.generation
    check(s.takePending(now: at(5)) == ["/r/p/a.jsonl"], "a file written a moment ago is looked at again with no event at all")
    s.apply(path: "/r/p/a.jsonl", stat: stat(3, 55), now: at(5))
    check(s.generation == g1, "looking at a file that has not changed does not move the generation")
    check(s.takePending(now: at(3 + LogIndexState.hotWindow + 1)).isEmpty, "ten minutes after its last write it is no longer looked at on every request")

    s.note(.file("/r/p/a.jsonl"))
    _ = s.takePending(now: at(700))
    s.apply(path: "/r/p/a.jsonl", stat: nil, now: at(700))
    check(s.files["/r/p/a.jsonl"] == nil && s.generation > g1, "a file that is gone is dropped and the generation moved")

    s.note(.file("/r/q/new.jsonl"))
    check(s.shouldWalk(now: at(701), watching: true, reconcileEvery: 1e9), "a log in a folder the walk never saw asks for a walk")
    s.applyWalk(files: ["/r/p/b.jsonl": stat(-9000, 20), "/r/q/new.jsonl": stat(700, 1)], dirs: ["/r", "/r/p", "/r/q"], now: at(701), expected: true)
    check(s.files["/r/q/new.jsonl"] != nil && !s.shouldWalk(now: at(702), watching: true, reconcileEvery: 1e9), "after which it is known")
    s.note(.directory("/r/p/sub"))
    check(s.shouldWalk(now: at(703), watching: true, reconcileEvery: 1e9), "a new folder asks for a walk")
    s.applyWalk(files: s.files, dirs: ["/r", "/r/p", "/r/q", "/r/p/sub"], now: at(703), expected: true)
    let g2 = s.generation
    s.note(.rescan)
    check(s.shouldWalk(now: at(704), watching: true, reconcileEvery: 1e9), "lost events ask for a walk")
    s.applyWalk(files: s.files, dirs: ["/r", "/r/p", "/r/q", "/r/p/sub"], now: at(704), expected: true)
    check(s.generation == g2, "a walk that finds the same files does not move the generation")
}

print("bookkeeping: an event that goes missing is noticed, and one that is only late is not")
do {
    var s = LogIndexState()
    let a = "/r/p/a.jsonl", old = "/r/p/old.jsonl", late = "/r/p/late.jsonl", silent = "/r/p/silent.jsonl"
    let dirs: Set<String> = ["/r", "/r/p"]
    /// Requests every two seconds from `from` to `to`, as the live scanner makes them.
    func requests(_ from: TimeInterval, _ to: TimeInterval) {
        var t = from
        while t <= to { s.reviewTrust(now: at(t)); t += 2 }
    }
    var files = [a: stat(-5000, 10)]
    /// One request that walks: the look at what is waiting comes first, as in the app.
    func walk(_ t: TimeInterval, expected: Bool) {
        s.reviewTrust(now: at(t)); s.applyWalk(files: files, dirs: dirs, now: at(t), expected: expected)
    }
    walk(0, expected: true)
    // An event arrived for this one but the request that would look at it has not come yet.
    s.note(.file(a))
    files[a] = stat(58, 30)
    walk(60, expected: false)
    requests(62, 90)
    check(s.eventsTrusted, "a change whose event arrived before the safety walk is not held against the events")
    // A walk that an event asked for can find anything.
    files[old] = stat(-8000, 5)
    walk(100, expected: true)
    requests(102, 130)
    check(s.eventsTrusted, "nor is anything found by a walk that an event asked for")
    // The safety walk finds a file first, and its event turns up three seconds afterwards.
    files[late] = stat(40, 7)
    walk(160, expected: false)
    requests(162, 162)
    s.note(.file(late))
    requests(164, 200)
    check(s.eventsTrusted, "nor is a change the walk found first, whose event came a few seconds later, however old the file's date")
    check(!s.shouldWalk(now: at(201), watching: true, reconcileEvery: 60), "so far no extra walks")
    // The safety walk finds a file that no event ever names.
    files[silent] = stat(131, 9)
    walk(220, expected: false)
    requests(222, 230)
    check(s.eventsTrusted, "a change no event has named yet is waited for: ten seconds on, events are still trusted")
    requests(232, 232)
    check(!s.eventsTrusted, "past the wait with still no event: that event went missing, and events are not trusted")
    check(s.files[silent] != nil, "the walk's result was taken all the same")
    check(s.shouldWalk(now: at(233), watching: true, reconcileEvery: 60), "and from then on every request walks")
    // Every request walks now. Nothing more goes missing, and trust comes back.
    var t: TimeInterval = 234
    while t < 232 + LogIndexState.trustReturns {
        walk(t, expected: false); t += 2
    }
    check(!s.eventsTrusted, "it stays that way for five minutes")
    s.reviewTrust(now: at(232 + LogIndexState.trustReturns))
    check(s.eventsTrusted, "five minutes with nothing else missed: events are trusted again")
    walk(533, expected: false)
    check(!s.shouldWalk(now: at(535), watching: true, reconcileEvery: 60), "and the walking on every request stops")
    // While events are not trusted, a miss keeps the walking going.
    files[silent] = stat(600, 50)
    walk(600, expected: false)
    requests(602, 612)
    check(!s.eventsTrusted, "a second miss is caught the same way")
    t = 614
    while t < 900 {
        if Int(t) % 60 == 0 { files[a] = stat(t, UInt64(t)) }   // a write a minute that no event names
        walk(t, expected: false); t += 2
    }
    s.reviewTrust(now: at(912 + 2))
    check(!s.eventsTrusted, "while events keep going missing, trust does not come back")
}

print("bookkeeping: a log written just before the Mac slept")
do {
    var s = LogIndexState()
    let a = "/r/p/a.jsonl", dirs: Set<String> = ["/r", "/r/p"]
    s.applyWalk(files: [a: stat(-5000, 10)], dirs: dirs, now: at(0), expected: true)
    var t: TimeInterval = 8
    while t <= 56 { s.reviewTrust(now: at(t)); t += 8 }
    // Written at 57. The Mac sleeps before the event is delivered and wakes three hours later.
    let wake: TimeInterval = 57 + 3 * 3600
    s.reviewTrust(now: at(wake))
    check(s.shouldWalk(now: at(wake), watching: true, reconcileEvery: 60), "on waking the safety walk is overdue")
    s.applyWalk(files: [a: stat(57, 99)], dirs: dirs, now: at(wake), expected: false)
    check(s.eventsTrusted, "it finds a write three hours old that no event named, and does not condemn the events for it")
    s.reviewTrust(now: at(wake + 2))
    s.note(.file(a))   // the event from before the sleep arrives
    t = wake + 4
    while t <= wake + 60 { s.reviewTrust(now: at(t)); t += 2 }
    check(s.eventsTrusted, "the event arrives a moment after the walk: events stay trusted")
    check(!s.shouldWalk(now: at(wake + 30), watching: true, reconcileEvery: 60), "and no request walks because of it")
    // The same, but the Mac goes back to sleep right after the walk, before the event.
    s.applyWalk(files: [a: stat(wake + 100, 150)], dirs: dirs, now: at(wake + 120), expected: false)
    let wake2 = wake + 120 + 2 * 3600
    s.reviewTrust(now: at(wake2))
    check(s.eventsTrusted, "asleep between the walk and the event: the hours asleep are not counted as waiting")
    s.reviewTrust(now: at(wake2 + 2))
    s.note(.file(a))
    t = wake2 + 4
    while t <= wake2 + 60 { s.reviewTrust(now: at(t)); t += 2 }
    check(s.eventsTrusted, "and the event that then arrives settles it")
    // A request that comes late (the app was held back for a while) restarts the wait as well.
    s.applyWalk(files: [a: stat(wake2 + 100, 200)], dirs: dirs, now: at(wake2 + 120), expected: false)
    s.reviewTrust(now: at(wake2 + 150))
    s.reviewTrust(now: at(wake2 + 152))
    check(s.eventsTrusted, "one late request does not use up the wait")
    s.note(.file(a))
}

print("bookkeeping: logs that arrive with old dates (a restore, a copy that keeps dates, a moved folder)")
do {
    var s = LogIndexState()
    var files = ["/r/p/a.jsonl": stat(-5000, 10)]
    var dirs: Set<String> = ["/r", "/r/p"]
    s.applyWalk(files: files, dirs: dirs, now: at(0), expected: true)
    // The safety walk runs in the middle of the copy, before any of its events are handled:
    // forty logs dated a year ago in a known folder, and a whole project folder moved in.
    for i in 0..<40 { files["/r/p/restored-\(i).jsonl"] = stat(-31_000_000, 100) }
    for i in 0..<10 { files["/r/moved/s\(i).jsonl"] = stat(-31_000_000, 100) }
    dirs.insert("/r/moved")
    s.reviewTrust(now: at(60))
    s.applyWalk(files: files, dirs: dirs, now: at(60), expected: false)
    check(s.eventsTrusted && s.files.count == 51, "the walk takes all fifty and does not condemn the events")
    s.reviewTrust(now: at(61))
    for i in 0..<40 { s.note(.file("/r/p/restored-\(i).jsonl")) }   // one event per copied file
    s.note(.directory("/r/moved"))                                    // one event for the moved folder
    check(s.shouldWalk(now: at(62), watching: true, reconcileEvery: 60), "the moved folder asks for one walk")
    s.reviewTrust(now: at(62))
    s.applyWalk(files: files, dirs: dirs, now: at(62), expected: true)
    var t: TimeInterval = 64
    while t <= 110 { s.reviewTrust(now: at(t)); t += 2 }
    check(s.eventsTrusted, "once their events arrive, a second later, nothing is held against the events")
    check(!s.shouldWalk(now: at(112), watching: true, reconcileEvery: 60), "and requests go back to not walking")
    // The system saying it lost track clears the list as well: that is not a silent miss.
    files["/r/p/another.jsonl"] = stat(-31_000_000, 5)
    s.reviewTrust(now: at(122))
    s.applyWalk(files: files, dirs: dirs, now: at(122), expected: false)
    s.note(.rescan)
    t = 124
    while t <= 160 { s.reviewTrust(now: at(t)); t += 2 }
    check(s.eventsTrusted, "nor is anything, once the system reports that it dropped events")
}

print("bookkeeping: a walk that fails changes nothing")
do {
    var s = LogIndexState()
    let files = ["/r/p/a.jsonl": stat(-5000, 10), "/r/q/b.jsonl": stat(-9000, 20)]
    s.applyWalk(files: files, dirs: ["/r", "/r/p", "/r/q"], now: at(0), expected: true)
    let g = s.generation
    check(s.shouldWalk(now: at(60), watching: true, reconcileEvery: 60), "the safety walk is due")
    s.walkFailed()
    check(s.files == files && s.generation == g, "it fails: every file is still listed and the generation has not moved")
    check(s.shouldWalk(now: at(62), watching: true, reconcileEvery: 60), "and the next request walks again")
    s.applyWalk(files: files, dirs: ["/r", "/r/p", "/r/q"], now: at(62), expected: true)
    check(s.generation == g && !s.shouldWalk(now: at(64), watching: true, reconcileEvery: 60), "the walk that works finds nothing changed")
    // One folder the walk could not read: what was known under it is carried over.
    var partial = ["/r/p/a.jsonl": stat(-5000, 10)], partialDirs: Set<String> = ["/r", "/r/p", "/r/q"]
    s.keepingKnown(under: ["/r/q"], files: &partial, dirs: &partialDirs)
    check(partial == files, "a folder that could not be read keeps the logs known under it")
    var other = ["/r/p/a.jsonl": stat(-5000, 10)], otherDirs: Set<String> = ["/r", "/r/p"]
    s.keepingKnown(under: ["/r/qq"], files: &other, dirs: &otherDirs)
    check(other.count == 1, "a folder whose name merely starts the same way is not confused with it")
}

print("bookkeeping: which files changed since a reader last asked")
do {
    var s = LogIndexState()
    let a = "/r/p/a.jsonl", b = "/r/p/b.jsonl", c = "/r/p/c.jsonl"
    s.applyWalk(files: [a: stat(-5000, 10), b: stat(-9000, 20)], dirs: ["/r", "/r/p"], now: at(0), expected: true)
    let g0 = s.generation
    check(s.changes(since: g0) == [], "nothing changed since the walk: an empty list, not 'look at everything'")
    s.apply(path: a, stat: stat(3, 55), now: at(3))
    let g1 = s.generation
    check(s.changes(since: g0) == [a], "one file grew: it is the one named")
    s.apply(path: a, stat: stat(3, 55), now: at(5))
    check(s.generation == g1 && s.changes(since: g1) == [], "looking at it again unchanged names nothing")
    s.apply(path: b, stat: stat(6, 21), now: at(6))
    s.apply(path: a, stat: stat(7, 60), now: at(7))
    check(Set(s.changes(since: g0) ?? []) == [a, b] && s.changes(since: g0)?.count == 2, "two files changed, one of them twice: each is named once")
    check(s.changes(since: g1) != nil && Set(s.changes(since: g1)!) == [a, b], "a reader that had seen the first change still gets both later ones")
    let g2 = s.generation
    s.apply(path: b, stat: nil, now: at(8))
    check(s.changes(since: g2) == [b], "a file that vanished is named too")
    let g3 = s.generation
    s.applyWalk(files: [a: stat(9, 70), c: stat(9, 1)], dirs: ["/r", "/r/p"], now: at(10), expected: true)
    check(Set(s.changes(since: g3) ?? []) == [a, c], "a walk names what it found changed or new")
    check(s.changes(since: s.generation + 5) == nil, "a generation this index never issued: look at everything")
    // Far more changes than are remembered: the reader is told to look at everything.
    let g4 = s.generation
    var many: [String: LogStat] = [:]
    for i in 0..<(LogIndexState.journalCap + 10) { many["/r/p/m\(i).jsonl"] = stat(11, 1) }
    s.applyWalk(files: many, dirs: ["/r", "/r/p"], now: at(12), expected: true)
    check(s.changes(since: g4) == nil, "a walk that changed thousands of files at once: look at everything")
    let g5 = s.generation
    for i in 0..<(LogIndexState.journalCap + 10) { s.apply(path: "/r/p/m\(i).jsonl", stat: stat(13, 2), now: at(13)) }
    check(s.changes(since: g5) == nil, "so many single changes that the oldest were forgotten: look at everything")
    let g6 = s.generation
    s.apply(path: "/r/p/m1.jsonl", stat: stat(14, 3), now: at(14))
    check(s.changes(since: g6) == ["/r/p/m1.jsonl"], "after which recent changes are named again")
}

print("live rate: reading what was appended to a log")
do {
    func whole(_ text: String) -> Int { LogTail.completeLength(Data(text.utf8)) }
    check(whole("one\ntwo\n") == 8, "bytes that end on a line break are all whole lines")
    check(whole("one\ntwo\nthr") == 8, "a last line still being written is not counted yet")
    check(whole("no line break at all") == 0, "with no line break nothing is taken")
    check(whole("") == 0, "nothing read, nothing taken")
    let slice = Data("skip\none\ntw".utf8).dropFirst(5)   // a slice, as a read handed on
    check(LogTail.completeLength(slice) == 4, "the count is of the bytes given, not of the buffer behind them")

    var asked = 0
    func plan(offset: UInt64, listed: UInt64, actual: UInt64?) -> LogTail.Plan {
        LogTail.plan(offset: offset, listed: listed, actual: { asked += 1; return actual })
    }
    check(plan(offset: 100, listed: 150, actual: 150) == .read && asked == 0, "the log grew: read it (the file system is not asked again)")
    check(plan(offset: 100, listed: 100, actual: 100) == .nothing && asked == 0, "the log is where the last read stopped: nothing to do")
    check(plan(offset: 150, listed: 100, actual: 150) == .nothing && asked == 1,
          "the last read went past the listed size and the list has not caught up: nothing is rewound")
    check(plan(offset: 150, listed: 100, actual: 180) == .read, "the same, and the log has grown again since: read on from where the read stopped")
    check(plan(offset: 150, listed: 100, actual: 40) == .startOver(at: 40), "the log really is shorter now: it was cut back, carry on from its new end")
    check(plan(offset: 150, listed: 100, actual: nil) == .nothing, "the log cannot be examined just now: leave it as it is")

    // The double count this replaces, played through. A log holds two lines when the index looks
    // at it; a third lands before the read. The read takes all three.
    var offset: UInt64 = 0
    var counted = 0
    func scan(listed: UInt64, file: String) {
        let bytes = Data(file.utf8)
        guard plan(offset: offset, listed: listed, actual: UInt64(bytes.count)) == .read else { return }
        let tail = bytes.dropFirst(Int(offset))
        let n = LogTail.completeLength(tail)
        counted += tail.prefix(n).split(separator: 0x0A).count
        offset += UInt64(n)
    }
    scan(listed: 8, file: "aaa\nbbb\nccc\n")              // listed at 8 bytes, 12 by the time it is read
    scan(listed: 12, file: "aaa\nbbb\nccc\n")             // the index catches up: nothing new
    scan(listed: 12, file: "aaa\nbbb\nccc\ndd")           // a fourth line, half written
    scan(listed: 14, file: "aaa\nbbb\nccc\ndd")
    scan(listed: 17, file: "aaa\nbbb\nccc\nddddd\n")      // and finished
    check(counted == 4 && offset == 18, "four lines written, in awkward pieces: each is counted once (\(counted)), none twice, none skipped")
}

print("merge stamp: when a refresh would rebuild the very same record list")
do {
    // A merge of the week starting at t=1000 whose earliest entry is at t=1500.
    let built = MergeStamp(cacheVersion: 7, since: at(1000), earliestInWindow: at(1500))
    func later(_ since: TimeInterval, version: UInt64 = 7) -> MergeStamp {
        MergeStamp(cacheVersion: version, since: at(since), earliestInWindow: at(1500))
    }
    check(later(1002).sameEntries(as: built), "two seconds later, no log changed: the same entries")
    check(later(1000).sameEntries(as: built), "the same window again: the same entries")
    check(later(1500).sameEntries(as: built), "the window start reaching the earliest entry exactly: it is still inside")
    check(!later(1500.001).sameEntries(as: built), "the window start passing the earliest entry: that entry left, not the same")
    check(!later(1002, version: 8).sameEntries(as: built), "a log was parsed in between: not the same")
    check(!later(998).sameEntries(as: built), "the window start moved backwards (the clock changed): not the same")
    let empty = MergeStamp(cacheVersion: 7, since: at(1000), earliestInWindow: .distantFuture)
    check(MergeStamp(cacheVersion: 7, since: at(99_999), earliestInWindow: .distantFuture).sameEntries(as: empty),
          "an empty window stays the same however far the clock moves")
    // Every refresh is compared with the merge the list was BUILT from, not with the previous
    // refresh, so a run of quiet refreshes cannot drift past an entry unnoticed.
    var rebuilt = 0, t: TimeInterval = 1000
    while t <= 1600 { if !later(t).sameEntries(as: built) { rebuilt += 1 }; t += 2 }
    check(rebuilt == 50, "ten minutes of 2-second refreshes: the list is left alone until the first entry leaves (rebuilt on \(rebuilt) of 301)")
}

// ── A real folder ──────────────────────────────────────────────────────────────────────────────
let fm = FileManager.default
let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("burndown-logindex-\(getpid())")
try? fm.removeItem(at: base)
let root = base.appendingPathComponent("projects")
func write(_ rel: String, _ text: String = "x\n") {
    let url = root.appendingPathComponent(rel)
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    fm.createFile(atPath: url.path, contents: Data(text.utf8))
}
func append(_ rel: String, _ text: String) {
    guard let h = try? FileHandle(forWritingTo: root.appendingPathComponent(rel)) else { return }
    defer { try? h.close() }
    _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(text.utf8))
}
/// The listing the scanners used to build for themselves.
func enumeratorListing(_ root: URL) -> [String: LogStat] {
    var out: [String: LogStat] = [:]
    guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey],
                                     options: [.skipsHiddenFiles]) else { return out }
    for case let url as URL in walker {
        guard url.pathExtension == "jsonl" else { continue }
        let v = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey, .isDirectoryKey])
        if v?.isDirectory == true { continue }
        guard let mod = v?.contentModificationDate else { continue }
        out[url.path] = LogStat(mod: mod, size: UInt64(v?.fileSize ?? 0))
    }
    return out
}

print("parked log: a file whose records all fell out of the kept history")
do {
    // Its last record is at t=1000. The history is kept back to `retain`.
    func again(changed: Bool = false, retain: TimeInterval) -> Bool {
        ParkedLog.mustReadAgain(changed: changed, newest: at(1000), retain: at(retain))
    }
    check(!again(retain: 2000), "unchanged, and still older than the kept history: not read again")
    check(!again(retain: 1000.001), "unchanged, its last record just outside the kept history: not read again")
    check(again(retain: 1000), "the kept history widened to reach its last record exactly: read again")
    check(again(retain: 500), "the kept history widened past its last record (more days asked for): read again")
    check(again(changed: true, retain: 2000), "the file changed: read again, new records may have been appended")
    // The waste this replaced: a file touched this week with only old records was read on EVERY
    // refresh. Now a run of refreshes with a moving clock reads it zero times.
    var reads = 0, retain: TimeInterval = 2000
    for _ in 0..<300 { if again(retain: retain) { reads += 1 }; retain += 2 }
    check(reads == 0, "ten minutes of 2-second refreshes over an unchanged parked file: read \(reads) times")
}

print("walk: the same files, dates and sizes as the enumerator it replaced")
do {
    write("proj-a/one.jsonl", "one\n")
    write("proj-a/two.jsonl", String(repeating: "y", count: 5000))
    write("proj-a/notes.txt")
    write("proj-a/session/subagents/agent-1.jsonl", "agent\n")
    write("proj-b/three.jsonl")
    write("proj-b/.hidden.jsonl")
    write(".hidden-proj/four.jsonl")
    write("proj-b/with space and \u{00E9}.jsonl")
    write("proj-b/UPPER.JSONL")
    write("proj-b/flagged.jsonl")
    _ = chflags(root.appendingPathComponent("proj-b/flagged.jsonl").path, UInt32(UF_HIDDEN))
    try? fm.createDirectory(at: root.appendingPathComponent("proj-b/looks-like-a-log.jsonl"), withIntermediateDirectories: true)
    write("outside/five.jsonl")
    try? fm.createSymbolicLink(at: root.appendingPathComponent("proj-b/linked-folder"), withDestinationURL: root.appendingPathComponent("outside"))
    try? fm.createSymbolicLink(at: root.appendingPathComponent("proj-b/linked.jsonl"), withDestinationURL: root.appendingPathComponent("outside/five.jsonl"))

    let old = enumeratorListing(root)
    let new = LogIndex.walk(root.path)
    check(new != nil, "the folder can be walked")
    let files = new?.files ?? [:]
    check(Set(files.keys) == Set(old.keys), "the same paths (\(files.count) files; the enumerator found \(old.count))")
    check(files == old, "with the same modification date and size for every one")
    let names = Set(files.keys.map { ($0 as NSString).lastPathComponent })
    check(names.contains("one.jsonl") && names.contains("agent-1.jsonl") && names.contains("five.jsonl"), "logs are found at every depth")
    check(names.contains("with space and \u{00E9}.jsonl"), "a name with a space and an accent comes back intact")
    check(!names.contains(".hidden.jsonl") && !names.contains("four.jsonl") && !names.contains("flagged.jsonl"),
          "hidden files, files in hidden folders and files flagged hidden are left out")
    check(!names.contains("notes.txt") && !names.contains("UPPER.JSONL"), "other extensions are left out, and the extension is case sensitive")
    check(!names.contains("looks-like-a-log.jsonl"), "a folder named like a log is not listed as a file")
    check(names.contains("linked.jsonl"), "a link named like a log is listed (as the link itself)")
    check(files.keys.filter { $0.contains("linked-folder") }.isEmpty, "a linked folder is not followed")
    check(LogIndex.walk(base.appendingPathComponent("no-such-folder").path) == nil, "a folder that does not exist gives nil, not an empty list")

    // A root reached through a link above it is reported under its resolved path, as the enumerator does.
    let alias = base.appendingPathComponent("alias")
    try? fm.createSymbolicLink(at: alias, withDestinationURL: base)
    let viaAlias = LogIndex.walk(alias.appendingPathComponent("projects").path)?.files ?? [:]
    check(viaAlias == enumeratorListing(alias.appendingPathComponent("projects")) && !viaAlias.isEmpty,
          "through a linked parent folder: the same listing as the enumerator, resolved paths and all")
    // A root that is itself a link listed nothing with the enumerator, and still lists nothing.
    let linkRoot = base.appendingPathComponent("projects-link")
    try? fm.createSymbolicLink(at: linkRoot, withDestinationURL: root)
    check(enumeratorListing(linkRoot).isEmpty && LogIndex.walk(linkRoot.path) == nil, "a root that is itself a link is not followed, as before")
}

/// Ask the index until `done` is true or the time runs out. Events take up to about a second.
func eventually(_ index: LogIndex, within seconds: TimeInterval = 15, _ done: ([String: LogStat]) -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if done(index.snapshot().files) { return true }
        Thread.sleep(forTimeInterval: 0.1)
    }
    return done(index.snapshot().files)
}
let canon = LogIndex.canonicalRoot(root.path) ?? root.path

print("live index, told about changes (the safety walk is switched off for this part)")
do {
    let index = LogIndex(root: root.path, reconcileEvery: 1e9)
    let first = index.snapshot()
    check(first.files == LogIndex.walk(root.path)?.files, "the first request lists what a walk lists")
    check(index.isWatching, "the system is delivering change events for the folder")
    let again = index.snapshot()
    check(again.generation == first.generation, "asking again with nothing changed: same generation")

    // A file that was written recently is looked at on every request: no waiting on an event.
    let one = canon + "/proj-a/one.jsonl"
    append("proj-a/one.jsonl", "more\n")
    let grown = index.snapshot()
    check(grown.files[one]?.size == 9, "an append to a recent file is seen by the very next request (size \(grown.files[one]?.size ?? 0))")
    check(grown.generation != first.generation, "and the generation moved")

    // Everything below can only be learned from an event, because the safety walk is off.
    write("proj-a/brand-new.jsonl", "new\n")
    check(eventually(index) { $0[canon + "/proj-a/brand-new.jsonl"]?.size == 4 }, "a new log in a known folder appears")
    write("proj-c/deep/first.jsonl", "first\n")
    check(eventually(index) { $0[canon + "/proj-c/deep/first.jsonl"] != nil }, "a new log in a brand-new folder appears")
    // An old file (not recent, so not looked at on every request) that is written again.
    let old = root.appendingPathComponent("proj-b/three.jsonl")
    try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: old.path)
    check(eventually(index) { ($0[canon + "/proj-b/three.jsonl"]?.mod ?? Date()) < Date().addingTimeInterval(-80_000) }, "a changed date on an old log is picked up")
    append("proj-b/three.jsonl", "woken\n")
    check(eventually(index) { $0[canon + "/proj-b/three.jsonl"]?.size == 8 }, "an old log that is written again is picked up")
    try? fm.removeItem(at: root.appendingPathComponent("proj-a/two.jsonl"))
    check(eventually(index) { $0[canon + "/proj-a/two.jsonl"] == nil }, "a deleted log disappears")
    try? fm.moveItem(at: root.appendingPathComponent("proj-c"), to: root.appendingPathComponent("proj-d"))
    check(eventually(index) { $0[canon + "/proj-d/deep/first.jsonl"] != nil && $0[canon + "/proj-c/deep/first.jsonl"] == nil },
          "a renamed folder's logs move with it")
    write("proj-a/ignored.txt")
    write(".hidden-proj/six.jsonl")
    Thread.sleep(forTimeInterval: 1.5)
    let quiet = index.snapshot().files
    check(quiet == LogIndex.walk(root.path)?.files, "after all of that the index holds exactly what a fresh walk finds")
    check(index.isWatching, "and events are still trusted")
}

print("live index: the changes since the last request, and a folder that cannot be read")
do {
    let index = LogIndex(root: root.path, reconcileEvery: 1e9)
    let first = index.listing(changedSince: nil)
    check(first.changed == nil, "the first request names no changes: the reader looks at everything")
    let same = index.listing(changedSince: first.generation)
    check(same.changed == [], "asking again with nothing changed: an empty list of changes")
    let one = canon + "/proj-a/one.jsonl"
    append("proj-a/one.jsonl", "again\n")
    let grown = index.listing(changedSince: first.generation)
    check(grown.changed == [one], "an append is named, and only it")
    write("proj-a/journal-new.jsonl", "n\n")
    var named: [String]? = []
    let sawNew = eventually(index) { _ in
        named = index.listing(changedSince: grown.generation).changed
        return named?.contains(canon + "/proj-a/journal-new.jsonl") == true
    }
    check(sawNew, "a new log is named once its event arrives")

    if getuid() != 0 {
        // A project folder that cannot be read for a moment must not make its logs look deleted.
        let locked = root.appendingPathComponent("proj-b").path
        let before = index.snapshot()
        let hadB = before.files.keys.filter { $0.hasPrefix(canon + "/proj-b/") }.count
        chmod(locked, 0)
        if case .listed(let files, _, let unread) = LogIndex.walkResult(root.path) {
            check(unread == [canon + "/proj-b"], "the walk reports the folder it could not read")
            check(files.keys.filter { $0.hasPrefix(canon + "/proj-b/") }.isEmpty && !files.isEmpty, "and lists the rest")
        } else { check(false, "a tree with one unreadable folder can still be walked") }
        let forced = LogIndex(root: root.path, watch: false)   // every request walks
        _ = forced.snapshot()
        chmod(locked, 0o755)
        let whole = forced.snapshot()
        chmod(locked, 0)
        let during = forced.snapshot()
        check(hadB > 0 && during.files == whole.files && during.generation == whole.generation,
              "while one folder cannot be read, the \(hadB) logs known under it stay listed")
        chmod(locked, 0o755)
        // The whole folder unreadable: the walk fails, and nothing that is known is dropped.
        chmod(root.path, 0)
        if case .failed = LogIndex.walkResult(root.path) { check(true, "a folder that is there but cannot be read is a failed walk") }
        else { check(false, "a folder that is there but cannot be read is a failed walk") }
        let blind = forced.snapshot()
        check(blind.files == whole.files && blind.generation == whole.generation,
              "the list is kept through a failed walk (\(blind.files.count) logs, same generation)")
        chmod(root.path, 0o755)
        check(forced.snapshot().files == LogIndex.walk(root.path)?.files, "and once it can be read again the list is a fresh walk's")
    }
    if case .noFolder = LogIndex.walkResult(base.appendingPathComponent("no-such-folder").path) { check(true, "a folder that is not there is told apart from one that cannot be read") }
    else { check(false, "a folder that is not there is told apart from one that cannot be read") }
    check(LogIndex.look(canon + "/proj-a/nothing-here.jsonl") == .gone, "a file that is not there is gone")

    // Letting go of an index from its own event queue must not hang (it used to wait for itself).
    var temp: LogIndex? = LogIndex(root: root.path, reconcileEvery: 1e9)
    _ = temp?.snapshot()
    temp = nil
    check(true, "an index that is let go stops its watch")
}

print("live index with no events (the fallback)")
do {
    let index = LogIndex(root: root.path, watch: false)
    let before = index.snapshot()
    check(!index.isWatching, "it is not watching")
    write("proj-a/fallback.jsonl", "f\n")
    let after = index.snapshot()
    check(after.files[canon + "/proj-a/fallback.jsonl"] != nil && after.generation != before.generation,
          "a new log is seen by the very next request, because every request walks")
}

print("live index on a folder that does not exist yet")
do {
    let late = base.appendingPathComponent("later/projects")
    let index = LogIndex(root: late.path, reconcileEvery: 1e9)
    check(index.snapshot().files.isEmpty, "nothing is listed, and nothing fails")
    try? fm.createDirectory(at: late.appendingPathComponent("p"), withIntermediateDirectories: true)
    fm.createFile(atPath: late.appendingPathComponent("p/late.jsonl").path, contents: Data("l\n".utf8))
    let lateCanon = LogIndex.canonicalRoot(late.path) ?? late.path
    check(index.snapshot().files[lateCanon + "/p/late.jsonl"] != nil, "once the folder exists its logs are listed")
}

try? fm.removeItem(at: base)
print(failures == 0 ? "\nAll log-index tests passed." : "\n\(failures) log-index test(s) FAILED.")
exit(failures == 0 ? 0 : 1)
