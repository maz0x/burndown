import Foundation

/// What one merge of the parsed log entries was made from: enough to tell, without doing the work
/// again, whether a later merge comes out exactly the same. Foundation-pure, so the headless suite
/// (`run-logindex-tests.sh`) checks the real rule.
///
/// The quick refresh merges the last week of entries every couple of seconds and then rebuilds the
/// published record list from them on the main thread. Most of those refreshes find nothing new:
/// no log was written since the last one, and only the clock moved. When the stamp says the merge
/// is the same, the record list it would build is the one already on screen, so it is left alone.
struct MergeStamp: Equatable {
    /// Goes up whenever the parsed-entry cache changes at all (a file parsed, grown, or dropped).
    let cacheVersion: UInt64
    /// The start of the window this merge was asked for.
    let since: Date
    /// The earliest entry inside the window, counted before copies are removed
    /// (.distantFuture when the window is empty).
    let earliestInWindow: Date

    /// Would a merge with this stamp contain exactly the entries of the `earlier` one?
    ///
    /// Yes when the cache is the same and no entry has left the window in between. The window only
    /// has a start, so an entry leaves when the start moves past it: nothing has left while the
    /// new start is no later than the earliest entry the earlier merge had. Copies are judged by
    /// the same entries in the same order, so they come out the same as well. A start that moved
    /// BACKWARDS (the clock was changed) could let older entries in, and that is not "the same".
    func sameEntries(as earlier: MergeStamp) -> Bool {
        cacheVersion == earlier.cacheVersion && earlier.since <= since && since <= earlier.earliestInWindow
    }
}

/// A log file whose records have all fallen out of the kept history.
///
/// Its records are let go to give the memory back, but the file is remembered (date, size, the
/// date of its last record), so the next refresh can tell it has not changed. Forgetting it
/// entirely made it look new on every refresh, and a file touched within the last week was then
/// read again in full every two seconds.
enum ParkedLog {
    /// Must a parked file be read again from the start?
    /// - `changed`: its modification date or size differs from when it was parked.
    /// - `newest`: the date of its last record when it was parked.
    /// - `retain`: how far back the history is kept now.
    ///
    /// Yes when it changed (new records may have been appended), or when the kept history now
    /// reaches back to its last record (the user asked for more days). Otherwise reading it would
    /// only find the same records and let them go again.
    static func mustReadAgain(changed: Bool, newest: Date, retain: Date) -> Bool {
        changed || newest >= retain
    }
}
