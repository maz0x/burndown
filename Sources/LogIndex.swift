import Foundation
import CoreServices

// The list of Claude's log files, kept current without walking the folder tree.
//
// Two scanners need the same thing every couple of seconds: which `.jsonl` files exist under
// ~/.claude/projects, and each one's modification date and size. Both used to get it by walking
// the whole tree themselves, on every tick. On a machine with six thousand logs that was the
// largest single cost in the app while a chat was running (two walks every two seconds), and when
// macOS throttled the app in the background the walks took longer than their own timer, queued up
// behind each other and held gigabytes of temporary objects (the measurements are in BACKLOG.md).
//
// Here the tree is walked once. After that the system tells us which files changed (FSEvents), and
// only those are looked at again. Three things keep that honest:
//   1. Files written in the last few minutes are looked at on every request anyway, so the growth
//      of a chat that is running right now never waits on an event.
//   2. The whole tree is walked again once a minute, which catches anything an event missed.
//   3. A change that only such a walk found, and that no event names in the seconds that follow,
//      is an event that went missing. Events are then not trusted and every request walks, as the
//      old code did, until five minutes pass with no further miss.
// Where the folder cannot be watched at all (it does not exist yet, or the watch fails to start),
// every request walks. A walk that fails (the folder cannot be opened or read just now) changes
// nothing: the list stays as it was and the next request tries again.

/// What the scanners need to know about one log file.
struct LogStat: Equatable {
    let mod: Date
    let size: UInt64
}

/// The bookkeeping, with no file system in it, so the headless suite can drive it directly.
struct LogIndexState {
    private(set) var files: [String: LogStat] = [:]
    /// Goes up whenever `files` changes in any way. A scanner that saw this number last time and
    /// sees it again knows that no log appeared, vanished, grew or was touched in between.
    private(set) var generation: UInt64 = 0
    private(set) var needsWalk = true
    private(set) var lastWalk: Date = .distantPast
    /// False while events are not trusted: one went missing less than `trustReturns` ago.
    private(set) var eventsTrusted = true
    private var dirs: Set<String> = []     // the folders the last walk went into
    private var dirty: Set<String> = []    // files an event named since the last request
    private var hot: Set<String> = []      // files written recently: looked at on every request
    /// Changes a walk found that no event had named, with the moment the walk found each one.
    /// The event may only be late, so each waits here for `missAge` before it counts as missed.
    private var suspects: [String: Date] = [:]
    private var lastReview: Date = .distantPast
    private var lastMiss: Date = .distantPast
    /// The paths that changed, each with the generation its change produced, oldest first.
    private var journal: [(generation: UInt64, path: String)] = []
    /// The journal names every change made after this generation.
    private var journalFrom: UInt64 = 0

    /// How long after its last write a file is still looked at on every request.
    static let hotWindow: TimeInterval = 600
    /// How long the event for a change that a walk found first is waited for. Events are delivered
    /// within about a second; this leaves a wide margin for one still on its way.
    static let missAge: TimeInterval = 10
    /// How long after the last missed event every request goes on walking before events are
    /// trusted again.
    static let trustReturns: TimeInterval = 300
    /// The most changes the journal remembers. A reader further behind than that is told to look
    /// at every file.
    static let journalCap = 2048

    enum Change: Equatable {
        case rescan              // the system says it lost track, or the folder itself moved
        case directory(String)   // a folder was created, removed or renamed
        case file(String)        // a log file was created, removed, renamed or written
    }

    /// Turn one raw file-system event into what it means for the index, or nil when it is about
    /// something the index does not hold (another kind of file, or anything under a hidden name).
    /// `root` is the watched folder with every symbolic link resolved, which is how the system
    /// reports paths and also how the walk names the files it finds.
    static func change(eventPath raw: String, flags: UInt32, root: String) -> Change? {
        let lost = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                          | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped
                          | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount
                          | kFSEventStreamEventFlagUnmount)
        if flags & lost != 0 { return .rescan }
        let structural = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
                                | kFSEventStreamEventFlagItemRenamed)
        var path = Substring(raw)
        while path.count > 1, path.hasSuffix("/") { path = path.dropLast() }
        let p = Array(path.utf8), r = Array(root.utf8)
        if p == r { return flags & structural != 0 ? .rescan : nil }
        guard p.count > r.count + 1, p.starts(with: r), p[r.count] == UInt8(ascii: "/") else { return nil }
        let rel = String(decoding: p[(r.count + 1)...], as: UTF8.self)
        // The walk skips hidden names and never goes into a hidden folder, so an event anywhere
        // under one is about a file the index does not hold.
        if rel.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { return nil }
        if flags & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 {
            return flags & structural != 0 ? .directory(root + "/" + rel) : nil
        }
        guard rel.hasSuffix(".jsonl") else { return nil }
        return .file(root + "/" + rel)
    }

    mutating func note(_ change: Change) {
        switch change {
        case .rescan:
            needsWalk = true
            suspects.removeAll()   // the system has said it lost track: nothing here was silent
        case .directory(let dir):
            needsWalk = true
            // A folder that was moved in, or renamed, announces the files inside it this way.
            if !suspects.isEmpty {
                let under = Array((dir + "/").utf8)
                for path in suspects.keys where path.utf8.starts(with: under) { suspects[path] = nil }
            }
        case .file(let path):
            suspects[path] = nil   // the event came after the walk: late, not missing
            // A file in a folder the last walk did not go into: the folder is new, or it is one
            // the walk skips. Only a walk can tell which, so ask for one.
            let dir = String(path[..<(path.lastIndex(of: "/") ?? path.startIndex)])
            if dirs.contains(dir) { dirty.insert(path) } else { needsWalk = true }
        }
    }

    mutating func requestWalk() { needsWalk = true }

    /// Does this request have to walk the tree, or is looking at the named files enough?
    func shouldWalk(now: Date, watching: Bool, reconcileEvery: TimeInterval) -> Bool {
        needsWalk || !watching || !eventsTrusted || now.timeIntervalSince(lastWalk) >= reconcileEvery
    }

    /// Look at the changes that are waiting for their event. Called at the start of every request.
    ///
    /// A walk used to condemn the events on the spot: any change older than ten seconds that no
    /// event had named was taken as proof that one was lost, and events were never trusted again
    /// for the life of the app. Two ordinary things tripped that. A log written just before the
    /// Mac went to sleep: the walk that was due on waking ran before the event from before the
    /// sleep was delivered. And logs arriving with old dates (a restore, a copy that keeps dates,
    /// a moved project folder): the walk met them before their events. Every request then walked
    /// thousands of files again, which is the cost this file exists to remove.
    ///
    /// Now the change waits. If its event turns up it was only late. Only a change that is still
    /// unexplained after `missAge` of the app actually running counts as missed, and even then
    /// trust comes back once `trustReturns` has passed without another.
    mutating func reviewTrust(now: Date) {
        defer { lastReview = now }
        if !suspects.isEmpty {
            if now < lastReview || now.timeIntervalSince(lastReview) > Self.missAge {
                // Nothing looked for this long: the Mac slept or the app was held back. Events
                // from before the gap may still be on their way, so the wait starts again.
                for path in suspects.keys { suspects[path] = now }
            } else {
                var missed = false
                for (path, found) in suspects where now.timeIntervalSince(found) > Self.missAge {
                    suspects[path] = nil; missed = true
                }
                if missed { eventsTrusted = false; lastMiss = now }
            }
        }
        if !eventsTrusted, now < lastMiss || now.timeIntervalSince(lastMiss) >= Self.trustReturns {
            eventsTrusted = true
        }
    }

    /// Take the result of a full walk. `expected` is true when an event (or the first request)
    /// asked for this walk, and such a walk can find anything. False for a walk nothing asked
    /// for (the once-a-minute check, or any walk while events are not trusted): what it finds
    /// changed with no event to name it goes on the waiting list (see `reviewTrust`).
    mutating func applyWalk(files new: [String: LogStat], dirs newDirs: Set<String>, now: Date, expected: Bool) {
        if new != files {
            var changed: [String] = []
            for (path, st) in new where files[path] != st {
                changed.append(path)
                if !expected, !dirty.contains(path), suspects[path] == nil { suspects[path] = now }
            }
            for path in files.keys where new[path] == nil { changed.append(path) }
            files = new
            generation &+= 1
            if changed.count > Self.journalCap {
                journal.removeAll(); journalFrom = generation
            } else {
                for path in changed { journal.append((generation, path)) }
                trimJournal()
            }
        }
        needsWalk = false
        dirty.removeAll()
        lastWalk = now
        dirs = newDirs
        hot.removeAll()
        for (path, st) in new where now.timeIntervalSince(st.mod) < Self.hotWindow { hot.insert(path) }
    }

    /// A walk could not be made (the folder could not be opened or read). Nothing that is known
    /// is thrown away for that: the list stays, and the next request walks again.
    mutating func walkFailed() { needsWalk = true }

    /// Carry over what is known under folders (or about single files) the walk could not read,
    /// so one unreadable folder does not make its logs look deleted.
    func keepingKnown(under unread: [String], files new: inout [String: LogStat], dirs newDirs: inout Set<String>) {
        guard !unread.isEmpty else { return }
        let exact = Set(unread), prefixes = unread.map { Array(($0 + "/").utf8) }
        func covered(_ path: String) -> Bool {
            exact.contains(path) || prefixes.contains { path.utf8.starts(with: $0) }
        }
        for (path, st) in files where new[path] == nil && covered(path) { new[path] = st }
        for dir in dirs where !newDirs.contains(dir) && covered(dir) { newDirs.insert(dir) }
    }

    private mutating func trimJournal() {
        guard journal.count > Self.journalCap else { return }
        let drop = journal.count - Self.journalCap / 2
        journalFrom = journal[drop - 1].generation
        journal.removeFirst(drop)
    }

    /// The paths that changed (appeared, vanished, grew or were touched) after generation
    /// `since`, each once. nil when that is too long ago to say: the reader must then look at
    /// every file, as it does on its first pass.
    func changes(since: UInt64) -> [String]? {
        if since == generation { return [] }
        guard since >= journalFrom, since < generation else { return nil }
        var seen = Set<String>(), out: [String] = []
        for entry in journal.reversed() {
            if entry.generation <= since { break }
            if seen.insert(entry.path).inserted { out.append(entry.path) }
        }
        return out
    }

    /// The files to look at again now: every one an event named, and every one written recently.
    mutating func takePending(now: Date) -> [String] {
        for path in hot {
            if let st = files[path], now.timeIntervalSince(st.mod) < Self.hotWindow { continue }
            hot.remove(path)
        }
        let out = Array(dirty.union(hot))
        dirty.removeAll()
        return out
    }

    /// Record what one file looks like now. nil means it is gone (or is no longer a file the index holds).
    mutating func apply(path: String, stat: LogStat?, now: Date) {
        if let stat {
            if files[path] != stat { files[path] = stat; changed(path) }
            if now.timeIntervalSince(stat.mod) < Self.hotWindow { hot.insert(path) }
        } else {
            hot.remove(path)
            if files.removeValue(forKey: path) != nil { changed(path) }
        }
    }

    private mutating func changed(_ path: String) {
        generation &+= 1
        journal.append((generation, path))
        trimJournal()
    }
}

/// The shared index. Safe to call from any thread.
final class LogIndex {
    static let shared = LogIndex(root: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".claude/projects").path)

    /// The folder as the app names it. The files are reported under `canonicalRoot(root)`, which
    /// is the same string unless a parent folder is a symbolic link.
    let root: String
    private let reconcileEvery: TimeInterval
    private let watch: Bool
    private let lock = NSLock()
    private var state = LogIndexState()
    private var stream: FSEventStreamRef?
    private var watchedRoot = ""
    private var rootMoved = false
    /// Events arrive here, one at a time. The watch is also torn down here, so a teardown can
    /// never run underneath an event that is being delivered.
    private let queue = DispatchQueue(label: "com.maz.burndown.logindex", qos: .utility)
    private static let onQueue = DispatchSpecificKey<Bool>()

    /// `watch: false` never asks the system for events, so every request walks (used by the tests,
    /// and the behaviour everything falls back to).
    init(root: String, reconcileEvery: TimeInterval = 60, watch: Bool = true) {
        self.root = root
        self.reconcileEvery = reconcileEvery
        self.watch = watch
        queue.setSpecific(key: Self.onQueue, value: true)
    }

    deinit {
        guard let s = stream else { return }
        // The last reference can be let go from inside an event callback, which runs on `queue`.
        // Waiting for the queue from the queue would never return.
        if DispatchQueue.getSpecific(key: Self.onQueue) == true { Self.tearDown(s) }
        else { queue.sync { Self.tearDown(s) } }
    }

    /// Every log file under the root with its modification date and size, as of now.
    func snapshot(now: Date = Date()) -> (generation: UInt64, files: [String: LogStat]) {
        let l = listing(changedSince: nil, now: now)
        return (l.generation, l.files)
    }

    /// The same list, and with it the paths that changed since the caller last asked (it passes
    /// the generation it was given then). `changed` is nil when that cannot be said (the first
    /// request, or too many changes in between): the caller then looks at every file.
    func listing(changedSince: UInt64?, now: Date = Date()) -> (generation: UInt64, files: [String: LogStat], changed: [String]?) {
        lock.lock(); defer { lock.unlock() }
        if rootMoved, let s = stream {
            // The folder was renamed, deleted or replaced. The watch is on the old one.
            stream = nil; rootMoved = false
            queue.async { Self.tearDown(s) }
        }
        if watch, stream == nil { startWatching() }
        state.reviewTrust(now: now)
        var walkedOK = false
        if state.shouldWalk(now: now, watching: stream != nil, reconcileEvery: reconcileEvery) {
            let expected = state.needsWalk || stream == nil
            switch Self.walkResult(root) {
            case .listed(var files, var dirs, let unread):
                state.keepingKnown(under: unread, files: &files, dirs: &dirs)
                state.applyWalk(files: files, dirs: dirs, now: now, expected: expected)
                walkedOK = true
            case .noFolder:
                state.applyWalk(files: [:], dirs: [], now: now, expected: expected)
                walkedOK = true
            case .failed:
                state.walkFailed()
            }
        }
        if !walkedOK {
            // No walk, or one that failed: look at the files that are known to need it.
            for path in state.takePending(now: now) {
                switch Self.look(path) {
                case .present(let st): state.apply(path: path, stat: st, now: now)
                case .gone: state.apply(path: path, stat: nil, now: now)
                case .unknown: break   // it could not be examined just now: what is known stays
                }
            }
        }
        return (state.generation, state.files, changedSince.flatMap { state.changes(since: $0) })
    }

    /// True while the system is delivering change events for the folder (for the tests and for QA).
    var isWatching: Bool { lock.lock(); defer { lock.unlock() }; return stream != nil && state.eventsTrusted }

    // MARK: Watching

    private func startWatching() {
        guard let real = Self.canonicalRoot(root) else { return }   // no folder yet: walk until there is one
        watchedRoot = real
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes
                           | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        // One second of coalescing: the first change after a quiet spell is delivered at once, and
        // a busy folder wakes the app at most once a second. Running chats do not depend on this
        // (their files are looked at on every request); it only bounds how soon a NEW chat is seen.
        guard let s = FSEventStreamCreate(nil, logIndexEventCallback, &context, [watchedRoot] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        guard FSEventStreamStart(s) else {
            FSEventStreamInvalidate(s); FSEventStreamRelease(s)
            return
        }
        stream = s
        // Whatever changed before the watch began was not announced. The caller walks next.
        state.requestWalk()
    }

    private static func tearDown(_ s: FSEventStreamRef) {
        FSEventStreamStop(s)
        FSEventStreamInvalidate(s)
        FSEventStreamRelease(s)
    }

    /// Called on `queue` with one batch of events.
    fileprivate func received(paths: [String], flags: [UInt32]) {
        lock.lock(); defer { lock.unlock() }
        for (path, f) in zip(paths, flags) {
            if f & UInt32(kFSEventStreamEventFlagRootChanged) != 0 { rootMoved = true }
            if let change = LogIndexState.change(eventPath: path, flags: f, root: watchedRoot) {
                state.note(change)
            }
        }
    }

    // MARK: Reading the file system

    enum Look: Equatable {
        case present(LogStat)
        case gone       // no such file, or it is hidden or a folder: not a file the index holds
        case unknown    // it could not be examined (no permission, too many open files, ...)
    }

    /// One file as the index holds it. The link itself is examined, never what it points at,
    /// which is what the walk does too.
    static func look(_ path: String) -> Look {
        var st = Darwin.stat()
        guard lstat(path, &st) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .gone : .unknown }
        if (st.st_mode & S_IFMT) == S_IFDIR { return .gone }
        if st.st_flags & UInt32(UF_HIDDEN) != 0 { return .gone }
        return .present(logStat(st))
    }

    /// One file as the index holds it, or nil when it is gone, hidden, a folder, or cannot be examined.
    static func stat(_ path: String) -> LogStat? {
        if case .present(let st) = look(path) { return st }
        return nil
    }

    private static func logStat(_ st: Darwin.stat) -> LogStat {
        // Seconds since 2001 first, then the fraction: the same arithmetic Foundation uses for a
        // file's modification date, so the value is bit for bit the one the enumerator returned
        // (checked on 5,896 real logs). The order files are merged in breaks ties on this date.
        let seconds = Double(st.st_mtimespec.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate
        return LogStat(mod: Date(timeIntervalSinceReferenceDate: seconds + Double(st.st_mtimespec.tv_nsec) / 1_000_000_000),
                       size: UInt64(max(0, st.st_size)))
    }

    /// The root the way the FileManager enumerator names it: links in the folders ABOVE it are
    /// resolved (the enumerator reports resolved paths), but a root that is itself a link is not
    /// followed (the enumerator lists nothing for one). nil when there is no such folder.
    static func canonicalRoot(_ root: String) -> String? {
        var st = Darwin.stat()
        guard lstat(root, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR,
              let real = realpath(root, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// Walk the tree once. nil when there is no such folder or it could not be walked; see
    /// `walkResult`, which tells the two apart.
    static func walk(_ given: String) -> (files: [String: LogStat], dirs: Set<String>)? {
        if case .listed(let files, let dirs, _) = walkResult(given) { return (files, dirs) }
        return nil
    }

    enum Walk {
        /// `unread` names folders the walk could not read and files it could not examine. Nothing
        /// under those is in `files`, and that says nothing about whether it still exists.
        case listed(files: [String: LogStat], dirs: Set<String>, unread: [String])
        /// There is no folder there (or it is a link, which is not followed): no logs.
        case noFolder
        /// The folder is there but could not be walked just now. Nothing is known.
        case failed
    }

    /// Walk the tree once. The same rules and the same path strings as the FileManager enumerator
    /// the scanners used (`.skipsHiddenFiles`, no symbolic link followed), at well under half its
    /// cost: no URL object and no property dictionary is created per file.
    ///
    /// "The folder is not there" and "the folder could not be read" used to come back as the same
    /// empty answer. The second one happens (too many open files, a moment without permission),
    /// and an empty answer made every log look deleted: the engine dropped its whole parsed
    /// history and published zero until the next walk.
    static func walkResult(_ given: String) -> Walk {
        var rootStat = Darwin.stat()
        guard lstat(given, &rootStat) == 0 else { return errno == ENOENT || errno == ENOTDIR ? .noFolder : .failed }
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR else { return .noFolder }
        guard let root = canonicalRoot(given), let rootC = strdup(root) else { return .failed }
        defer { free(rootC) }
        var argv: [UnsafeMutablePointer<CChar>?] = [rootC, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return .failed }
        defer { fts_close(fts) }
        var files: [String: LogStat] = [:]
        var dirs: Set<String> = []
        var unread: [String] = []
        var opened = false
        while true {
            errno = 0
            guard let ent = fts_read(fts) else {
                if errno != 0 { return .failed }   // the walk broke off part of the way through
                break
            }
            let e = ent.pointee
            let info = Int32(e.fts_info)
            let isRoot = e.fts_level == 0
            var hidden = false
            if !isRoot {
                let first = withUnsafePointer(to: &ent.pointee.fts_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: 1) { $0.pointee }
                }
                hidden = first == CChar(UInt8(ascii: "."))
                if !hidden, let sp = e.fts_statp, sp.pointee.st_flags & UInt32(UF_HIDDEN) != 0 { hidden = true }
            }
            switch info {
            case FTS_D:
                if hidden { fts_set(fts, ent, FTS_SKIP); continue }
                if isRoot { opened = true }
                dirs.insert(String(cString: e.fts_path))
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                if hidden || isRoot { continue }
                guard e.fts_namelen > 6, let sp = e.fts_statp else { continue }
                let path = String(cString: e.fts_path)
                guard path.hasSuffix(".jsonl") else { continue }
                files[path] = logStat(sp.pointee)
            case FTS_DNR, FTS_ERR:
                // A folder that could not be read. At the top that is the whole walk.
                if isRoot { return .failed }
                if !hidden { unread.append(String(cString: e.fts_path)) }
            case FTS_NS:
                // A file that could not be examined. One that was deleted while the walk was
                // passing is simply gone; anything else is not known.
                if hidden || isRoot || e.fts_errno == ENOENT { continue }
                let path = String(cString: e.fts_path)
                if path.hasSuffix(".jsonl") { unread.append(path) }
            default:
                continue   // a folder on the way back out
            }
        }
        return opened ? .listed(files: files, dirs: dirs, unread: unread) : .failed
    }
}

private func logIndexEventCallback(_ stream: ConstFSEventStreamRef, _ info: UnsafeMutableRawPointer?,
                                   _ count: Int, _ eventPaths: UnsafeMutableRawPointer,
                                   _ eventFlags: UnsafePointer<FSEventStreamEventFlags>,
                                   _ eventIds: UnsafePointer<FSEventStreamEventId>) {
    guard let info else { return }
    let index = Unmanaged<LogIndex>.fromOpaque(info).takeUnretainedValue()
    guard let paths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue() as? [String] else { return }
    index.received(paths: paths, flags: Array(UnsafeBufferPointer(start: eventFlags, count: count)))
}

/// Reading what was appended to a log since the last look, for the live token rate.
/// Foundation-pure, so the headless suite checks the real rule.
enum LogTail {
    /// How many of these bytes are whole lines: everything through the last newline. A last line
    /// that is still being written is left for the next read, which gets all of it.
    static func completeLength(_ data: Data) -> Int {
        data.lastIndex(of: 0x0A).map { data.distance(from: data.startIndex, to: $0) + 1 } ?? 0
    }

    enum Plan: Equatable {
        case nothing                 // nothing new to read
        case read                    // read from the offset to the end of the file
        case startOver(at: UInt64)   // the file was cut back: carry on from its new end
    }

    /// What to do with a log, given where the last read stopped (`offset`) and the size the index
    /// lists for it. `actual` asks the file system for the size right now (nil when it cannot say)
    /// and is only called when the listed size is behind the offset.
    ///
    /// A listed size behind the offset used to be taken as "the file was cut back". Now that the
    /// offset is where a read really stopped, it can also mean the index has not caught up with
    /// that read yet, and treating that as a cut would count those lines a second time.
    static func plan(offset: UInt64, listed: UInt64, actual: () -> UInt64?) -> Plan {
        if listed > offset { return .read }
        if listed == offset { return .nothing }
        guard let real = actual() else { return .nothing }
        if real < offset { return .startOver(at: real) }
        return real > offset ? .read : .nothing
    }
}
