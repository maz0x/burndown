import SwiftUI
import Charts

// The second dozen charts. Same contract as the first: ~74pt tall, legible over glass in both
// appearances, and a hover that answers with the real number.

// MARK: - 13. Burn distribution

struct BurnHistogramChart: View {
    let ctx: ChartCtx
    @State private var memo = ChartMemo()
    @State private var sel: CatValue?
    var body: some View {
        let p = ctx.p
        // ctx.tick, not Date(): a cache keyed on a clock that never repeats can never hit, which is
        // why this was the one chart still re-bucketing its whole series on every mouse move.
        let now = ctx.tick
        let lower = ctx.lower(ctx.burnSamples.first?.t, now: now)
        let bands = memo.value(ctx.dataKey + "|h\(ctx.burnSamples.count)") {
            burnHistogram(ctx.burnSamples, from: lower)
        }
        let peak = bands.map(\.v).max() ?? 0
        let total = bands.reduce(0) { $0 + $1.v }
        let busiest = bands.filter { $0.v > 0 }.last
        return VStack(alignment: .leading, spacing: 5) {
            if peak == 0 {
                chartPlaceholder("Warming up, collecting samples", p, height: ctx.plotH)
            } else {
                Chart {
                    ForEach(bands) { b in
                        BarMark(x: .value("band", b.name), y: .value("count", b.v), width: .ratio(kBarFill))
                            .foregroundStyle(ctx.accent.opacity(sel == nil || sel?.id == b.id ? 0.8 : 0.3))
                            .cornerRadius(1.5)
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, peak]) { v in
                        AxisGridLine().foregroundStyle(p.ink.opacity(v.as(Double.self) == 0 ? 0.14 : 0.07))
                        AxisValueLabel {
                            if let d = v.as(Double.self) {
                                Text("\(Int(d))").font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(p.sub).shadow(color: p.bg, radius: 1.5)
                            }
                        }
                    }
                }
                .chartXAxis {
                    // Label alternating bands only: all seven at 7.5pt collide at narrow widths
                    // (the Settings gallery cards). Hover still names every band exactly.
                    AxisMarks(values: bands.enumerated().filter { $0.offset % 2 == 0 }.map { $0.element.name }) { v in
                        AxisValueLabel {
                            if let s = v.as(String.self) {
                                Text(s).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(p.faint)
                            }
                        }
                    }
                }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let s: String = plotValue(proxy, geo, pt, as: String.self) else { sel = nil; return }
                    sel = bands.first { $0.name == s }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Burn rate distribution")
                .accessibilityValue("\(Int(total)) samples, heaviest band \(busiest?.name ?? "none")")
            }
            statLine(sel.map { "\(Int($0.v)) samples" } ?? "\(Int(total)) samples",
                     // "top band 20-60k/min" ran off the end of a gallery preview. The word
                     // "band" is doing no work next to the range itself.
                     sel.map { "· at \($0.name)/min" } ?? "· top \(busiest?.name ?? "-")/min", p)
        }
    }
}

// MARK: - 14. Pace gauge

struct PaceGaugeChart: View {
    let ctx: ChartCtx
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        // Was a semicircular dial showing only the WORSE of the two windows, with 1.0x marked by
        // stroking a short dash in the background colour over the arc: an erase mark, which on a
        // light theme reads as a stray white line across the gauge. Two strips instead. Both
        // windows are visible at once (a comfortable week no longer hides behind a hot session),
        // 1.0x is a real tick rather than a hole, and each says in words what its pace means.
        let rS = ctx.sessionResetAt.map { paceReading(pct: ctx.sessionPct, secondsToReset: $0.timeIntervalSince(now),
                                                      window: 5 * 3600, atLimitLabel: "session limit") } ?? nil
        let rW = ctx.weeklyResetAt.map { paceReading(pct: ctx.weeklyPct, secondsToReset: $0.timeIntervalSince(now),
                                                     window: 7 * 86400, atLimitLabel: "weekly limit") } ?? nil
        let worst = max(rS?.ratio ?? 0, rW?.ratio ?? 0)
        return VStack(alignment: .leading, spacing: 5) {
            if rS == nil && rW == nil {
                chartPlaceholder("Waiting for a full window", p, height: ctx.plotH)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    // A weekly-only plan has no session window, so there is no strip to draw.
                    if !ctx.sessionLimitAbsent { paceStrip("Session", rS, p) }
                    paceStrip("Week", rW, p)
                }
                // Natural height (at least the base plot height), then the grip's boost as extra
                // space below, so the block grows by exactly the boost even when both captions
                // wrap and the strips are taller than the base. The drag-resize freeze depends on it.
                .frame(minHeight: kChartH, alignment: .top)
                .padding(.bottom, max(0, ctx.plotH - kChartH))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Pace")
                .accessibilityValue([rS.map { "session \(String(format: "%.1f", $0.ratio)) times the even pace, \($0.caption)" },
                                     rW.map { "week \(String(format: "%.1f", $0.ratio)) times the even pace, \($0.caption)" }]
                                        .compactMap { $0 }.joined(separator: ". "))
            }
            statLine(worst >= 1.0 ? "Over pace" : "Comfortable", "\u{00B7} 1.0× is on pace", p,
                     tint: worst >= 1.0 ? hue(worst, p) : nil)
        }
    }

    private func hue(_ r: Double, _ p: Palette) -> Color {
        r >= 1.6 ? p.overLimit : (r >= 1.0 ? p.warning : p.live)
    }

    /// Name, bar, multiple, and one line of plain English underneath.
    @ViewBuilder private func paceStrip(_ name: String, _ r: PaceReading?, _ p: Palette) -> some View {
        let barW: CGFloat = 104
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                Text(name).font(.system(size: 10)).foregroundStyle(p.sub)
                    .frame(width: 44, alignment: .leading)
                ZStack(alignment: .leading) {
                    Capsule().fill(p.track).frame(width: barW, height: 5)
                    if let r {
                        // The scale runs 0 to 2x, so the halfway point IS 1.0x.
                        Capsule().fill(hue(r.ratio, p))
                            .frame(width: max(3, barW * min(1, r.ratio / 2)), height: 5)
                    }
                    // The 1.0x mark: a tick standing proud of the bar, in ink. Drawn ON TOP of the
                    // fill so it stays readable when the fill has run past it, which is exactly
                    // when it matters.
                    Rectangle().fill(p.ink.opacity(0.45))
                        .frame(width: 1, height: 9).offset(x: barW / 2)
                }
                .frame(width: barW, height: 9)
                if let r {
                    Text(String(format: "%.1f×", r.ratio)).font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(p.ink).monospacedDigit().fixedSize()
                } else {
                    Text("--").font(.system(size: 10)).foregroundStyle(p.faint)
                }
            }
            Text(r?.caption ?? "not enough of this window has run yet")
                .font(.system(size: 9)).foregroundStyle(p.faint)
                // Two lines, not one: the sentence ends in "before the reset", and cutting it at
                // "arrives 3h..." changes what it says.
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 51)
        }
    }
}

// MARK: - 15. Model limits

struct ModelCapsChart: View {
    let ctx: ChartCtx
    var body: some View {
        let p = ctx.p
        var rows: [(name: String, pct: Double, active: Bool)] = [("All models", ctx.weeklyPct, false)]
        rows += ctx.modelLimits.map { (name: $0.label, pct: $0.pct, active: $0.active) }
        return VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(rows.indices, id: \.self) { i in
                    let r = rows[i]
                    HStack(spacing: 8) {
                        // The dot lives inside the name column, exactly as CapLimitRow does it, so
                        // a row without one starts at the same left edge as the heading above and
                        // as every other row chart in the card.
                        if r.active { Circle().fill(p.session).frame(width: 4, height: 4) }
                        Text(r.name).font(.system(size: 11, weight: r.active ? .semibold : .regular))
                            .foregroundStyle(r.active ? p.ink : p.sub)
                            .frame(width: 62, alignment: .leading).lineLimit(1)
                        HBar(pct: r.pct, color: r.active ? p.session : kSlate, track: p.track, height: 5,
                             a11yLabel: "\(r.name) weekly limit")
                        // "54%" beside a bar filled to 46% is a contradiction unless the reader
                        // already knows which one is which, and the only thing saying so was a
                        // 9.5pt caption at the bottom of the chart. The row says it itself now.
                        // Shared value column, and the text-safe tint of its own bar, so this row
                        // reads exactly like the same row in the card's week section and in the
                        // Account window. Three places, one appearance.
                        Text("\(usedAndLeftPercent(r.pct).left)% left")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(r.active ? p.sessionText : p.weeklyText)
                            .monospacedDigit()
                            .frame(width: kRowValueWidth, alignment: .trailing)
                    }
                }
                // What the dot means, said once under the rows instead of in the stat line, where
                // it was cut off whenever this was the card's last chart (the live indicator owns
                // the end of that line). The API sets is_active on the limit that binds right
                // now (in the recorded responses, always the fullest of the set). That is not a
                // forecast of which one runs out first, so the words do not claim one.
                // It may wrap but never truncate, and the dot is the rows' own dot.
                // The Settings gallery tile has a fixed height: with four or more rows this line
                // would push the stat line out of it, so the tile leaves it out there (ctx.preview,
                // never ctx.hover, which is the user's own setting). The real card always shows it.
                if ctx.modelLimits.contains(where: { $0.active }) && !(ctx.preview && rows.count > 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Circle().fill(p.session).frame(width: 4, height: 4)
                            // Sit the dot on the middle of the lowercase letters, not the baseline.
                            .alignmentGuide(.firstTextBaseline) { d in d[.bottom] + 1 }
                        Text("the tightest limit right now")
                            .font(.system(size: 9)).foregroundStyle(p.faint)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if rows.count < 3 { Spacer(minLength: 0) }
            }
            // minHeight, not height: the API can report several per-model caps, and a fixed frame
            // would clip the fourth row. The card grows with the rows instead. The boost goes
            // below as extra space rather than into the min-height, so this block grows by
            // exactly the boost once the rows are taller than the base, as the drag-resize
            // freeze assumes of every chart.
            .frame(minHeight: kChartH, alignment: .top)
            .padding(.bottom, max(0, ctx.plotH - kChartH))
            // Same gutters as the other row charts, so every value in the card ends on one edge.
            // The 2pt leading gutter aligned to nothing: the in-box left edge is now one token,
                .padding(.trailing, 8)   // the box's own content edge.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Weekly limits")
            // Rounded, not truncated, so the spoken figure matches the one drawn beside it. Int() on
            // 38.7 says 38 while the row says 39, and a screen reader disagreeing with the screen is
            // the one kind of accessibility bug the user cannot check for themselves.
            // The dot's line sits inside this element, whose children are not read, so the value
            // says which limit carries the dot; a listener would otherwise lose what it marks.
            .accessibilityValue((rows.map { "\($0.name) \(usedAndLeftPercent($0.pct).left) percent left" }
                                 + rows.filter { $0.active }.map { "\($0.name) is the tightest limit right now" })
                                .joined(separator: ", "))
            // Measured against the 264pt card, not guessed: both of the old captions ran past the
            // end of the line and were cut off mid-sentence. The dot's meaning now has its own
            // line above, so the stat line carries the count only.
            statLine("\(rows.count) weekly limit\(rows.count == 1 ? "" : "s")", "", p)
        }
    }
}

// MARK: - 16. Top chats

struct TopChatsChart: View {
    let ctx: ChartCtx
    /// Observed, so a rename redraws this chart immediately.
    @ObservedObject private var chatNames = ChatNames.shared

    /// The reader's own truncation choice, which this chart ignored while the chat rows below it
    /// honoured it. Hoisted out of the view body: inline, the ternary pushed the row expression
    /// past what the type-checker will solve.
    private var nameTruncation: Text.TruncationMode { ctx.truncation == .end ? .tail : .middle }

    /// Is this row's conversation producing tokens right now? Both sides resolve names through the
    /// same index, so matching on the display name is reliable.
    private func isLive(_ raw: String) -> Bool {
        let shown = chatNames.display(raw)
        return ctx.activeStreams.contains { chatNames.display($0.name) == shown }
    }
    @State private var sel: CatValue?
    @State private var memo = ChartMemo()
    /// The RAW row name being edited, never the displayed one: the alias is keyed on the raw name
    /// (see ChatNames.key), and the displayed one is what the alias already replaced.
    @State private var renaming: String? = nil
    @State private var renameText = ""
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.records.first?.date, now: now)
        let rows = memo.value(ctx.dataKey) { topChats(ctx.records, from: lower) }
        let total = rows.reduce(0) { $0 + $1.v }
        let peak = max(1, rows.map(\.v).max() ?? 1)
        // Drawn as plain rows, not a Swift Charts bar chart with a categorical axis.
        //
        // The chart version worked only while these labels were short. Once chats carried their
        // REAL titles the axis labels were long, and a categorical axis reserves no room for them:
        // names ran over the bars, the bars ran over the numbers, and the whole section turned into
        // a pile of overlapping text. A row is a name, a bar and a number in fixed columns, which
        // cannot collide however long the name is.
        return VStack(alignment: .leading, spacing: 5) {
            if rows.isEmpty {
                chartPlaceholder(ctx.emptyText("No chat activity in this window"), p)
            } else {
                // The name owns a line to itself, edge to edge.
                //
                // Sharing it with the token count still cost the name a fifth of the card, and
                // conversation titles are long: "Weebly mandamus page re..." with white space to
                // its right is the worst of both. The count moved down to sit at the END of the
                // bar, on the second line, where it reads as that bar's value and costs the name
                // nothing at all.
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(rows.prefix(4)) { r in
                        TopChatRow(row: r, peak: peak, p: p, accent: ctx.accent,
                                   name: chatNames.display(r.name), live: isLive(r.name),
                                   truncation: nameTruncation, selected: sel?.id == r.id,
                                   // Renaming is offered wherever a chat NAME is shown, not only in
                                   // the burning-now rows: the reader who wants to fix a title is
                                   // looking at whichever list he happens to be reading, and being
                                   // told "not here, scroll to the other list" is not an answer.
                                   // The gallery previews are static and must stay inert, so this
                                   // rides the same ctx.hover gate the selection does.
                                   renamable: ctx.hover && !isGeneratedTitle(chatNames.display(r.name)),
                                   editing: renaming == r.name, renameText: $renameText,
                                   onBeginRename: { renameText = chatNames.display(r.name); renaming = r.name },
                                   onCommitRename: { chatNames.setAlias(renameText, for: r.name); renaming = nil },
                                   onCancelRename: { renaming = nil })
                            .contentShape(Rectangle())
                            // Every other chart gates its hover on ctx.hover; this one did not, so
                            // the Settings gallery's static previews lit up under the pointer.
                            .onHover { inside in
                                guard ctx.hover else { return }
                                sel = inside ? r : nil
                            }
                    }
                }
                // No height frame at all. A row list is as tall as its rows; borrowing the plotted
                // charts' height here made SwiftUI lay the summary out as though the rows ended at
                // 74pt, and it printed itself straight over the fourth row.
                // The 2pt leading gutter aligned to nothing: the in-box left edge is now one token,
                .padding(.trailing, 8)   // the box's own content edge.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Top chats")
                .accessibilityValue(rows.map { "\(chatNames.display($0.name)) \(fmtTok(Int($0.v)))" }.joined(separator: ", "))
            }
            // The summary belongs to the ROWS, so it is drawn only when there are rows: outside
            // the branch it printed "top 0 chats" under the empty-state placeholder.
            //
            // With exactly one row the total IS that row's own number, printed twice a few points
            // apart, so the text is suppressed while the SLOT is kept: the live cadence indicator
            // overlays this line, and removing the view entirely would drop the indicator onto the
            // last row of data.
            if rows.isEmpty {
                statLine("", "", p)
            } else if rows.count == 1 && sel == nil {
                statLine("", "", p)
            } else {
                statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(total)),
                         sel.map { "\u{00B7} \(chatNames.display($0.name))" }
                            ?? (rows.count == 1 ? "\u{00B7} only chat this window"
                                                : "\u{00B7} top \(min(4, rows.count)) chats this window"), p)
            }
        }
    }
}


/// One row of TOP CHATS: the name on its own line, then the bar and the number.
///
/// Extracted from the chart body because the row had grown past what the Swift type-checker will
/// solve inline. It is also the natural home for the row's own rules: the live dot, the reader's
/// truncation choice, and the value column every row chart in the card shares.
private struct TopChatRow: View {
    let row: CatValue
    let peak: Double
    let p: Palette
    let accent: Color
    let name: String
    let live: Bool
    let truncation: Text.TruncationMode
    let selected: Bool
    /// Offer the pencil at all. False for a generated "Untitled chat" label, whose wording changes
    /// after midnight so an alias keyed to it would silently detach from its own chat overnight,
    /// and false in the Settings gallery, whose previews must stay inert.
    var renamable: Bool = false
    var editing: Bool = false
    @Binding var renameText: String
    var onBeginRename: () -> Void = {}
    var onCommitRename: () -> Void = {}
    /// Abandon the edit and put the name back. Escape and focus loss both take this path.
    var onCancelRename: () -> Void = {}
    @State private var hover = false
    @FocusState private var fieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                // A chat burning RIGHT NOW gets the same breathing dot the card uses below.
                // Without it, the busiest chat this window and the one actually running are
                // indistinguishable in a list whose whole job is telling them apart.
                if live {
                    // Same recipe as the chats-burning rows below, so one signal reads one way.
                    BreathDot(color: p.live, size: 5, lo: 0.4, hi: 1.0, period: 3.0, still: reduce)
                        .accessibilityHidden(true)
                }
                if editing {
                    TextField("", text: $renameText, onCommit: onCommitRename)
                        .textFieldStyle(.plain).font(.system(size: 11)).foregroundStyle(p.ink)
                        .focused($fieldFocused)
                        .onAppear { fieldFocused = true }
                        // Escape abandons the edit, and so does clicking away. Without either, the
                        // only way out of the field was to commit: a row opened by a mis-click
                        // stayed in edit mode with the name replaced by a text box.
                        .onExitCommand(perform: onCancelRename)
                        .onChange(of: fieldFocused) { focused in
                            if !focused, editing { onCancelRename() }
                        }
                } else {
                    Text(name)
                        .font(.system(size: 11)).foregroundStyle(p.ink)
                        .lineLimit(1).truncationMode(truncation)
                    // Right-aligned and RESERVED, like the burning-now rows: the same labelled
                    // control in the same place, so one affordance reads one way wherever a chat
                    // name appears, and the name does not reflow under the pointer.
                    Spacer(minLength: 6)
                    RenameButton(p: p, action: onBeginRename)
                        .opacity(hover ? 1 : 0)
                        .allowsHitTesting(hover && renamable)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { hover = $0 }
            HStack(spacing: 6) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(p.track)
                        Capsule().fill(accent.opacity(selected ? 1.0 : 0.8))
                            .frame(width: max(2, g.size.width * CGFloat(row.v / peak)))
                    }
                }
                .frame(height: kRowBarHeight)
                Text(fmtTok(Int(row.v)))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(p.sub).monospacedDigit()
                    .frame(width: kRowValueWidth, alignment: .trailing)
            }
        }
    }
}

// MARK: - 17/18. Proportional share (model, project)

struct ShareSplitChart: View {
    let ctx: ChartCtx
    var byModel: Bool
    @State private var sel: CatValue?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.records.first?.date, now: now)
        let rows = memo.value(ctx.dataKey + "|m\(byModel)") {
            byModel ? shareSplit(ctx.records, from: lower) { modelFamily($0.model) }
                    : shareSplit(ctx.records, from: lower) { $0.project.isEmpty ? kUnknownProject : $0.project }
        }
        // The tail becomes a real slice rather than being dropped.
        //
        // These fractions sum to 1 across EVERY category, and the bar drew only the first six, so
        // with seven or more projects the bar simply did not fill and nothing on screen said why.
        // A proportional bar that does not add up is the one thing a proportional bar must not do.
        let head = Array(rows.prefix(6))
        let tail = rows.dropFirst(6).reduce(0.0) { $0 + $1.v }
        let shown = tail > 0.0005
            ? head + [CatValue(id: 9_999, name: "Other", v: tail)]
            : head
        func hue(_ i: Int, _ name: String) -> Color {
            if name == "Other" { return p.faint }   // a remainder, not a category
            return byModel ? modelHue(name, p) : categoryHue(i, ctx.accent, p)
        }
        return VStack(alignment: .leading, spacing: 5) {
            if shown.isEmpty {
                chartPlaceholder(ctx.emptyText("No usage in this window"), p, height: ctx.plotH)
            } else {
                // One proportional bar: the whole window is the bar, each slice is a share of it.
                GeometryReader { g in
                    let gap: CGFloat = 2
                    let avail = max(0, g.size.width - gap * CGFloat(max(0, shown.count - 1)))
                    HStack(spacing: gap) {
                        ForEach(Array(shown.enumerated()), id: \.element.id) { i, r in
                            hue(i, r.name)
                                .opacity(sel == nil || sel?.id == r.id ? 1 : 0.4)
                                .frame(width: avail * min(1, max(0.004, r.v)))
                                .onHover { inside in
                                    guard ctx.hover else { return }
                                    sel = inside ? r : (sel?.id == r.id ? nil : sel)
                                }
                        }
                    }
                }
                .frame(height: 22).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                // THREE legend rows total, overflow row included: a fourth row runs past the card and
                // collides with the stat line beneath it.
                VStack(alignment: .leading, spacing: 3) {
                    let overflow = shown.count > 3
                    let lead = Array(shown.prefix(overflow ? 2 : 3))
                    ForEach(Array(lead.enumerated()), id: \.element.id) { i, r in
                        legendRow(hue(i, r.name), r.name, r.v, p)
                    }
                    if overflow {
                        let rest = shown.dropFirst(2).reduce(0) { $0 + $1.v }
                        legendRow(p.faint, "\(shown.count - 2) more", rest, p)
                    }
                }
                .frame(height: ctx.plotH - 30, alignment: .top)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(byModel ? "Model mix" : "Project mix")
                .accessibilityValue(shown.map { "\($0.name) \(Int($0.v * 100)) percent" }.joined(separator: ", "))
            }
            statLine(sel.map { "\(Int(($0.v * 100).rounded()))%" } ?? "\(shown.count) \(shown.count == 1 ? (byModel ? "model" : "project") : (byModel ? "models" : "projects"))",
                     sel.map { "· \($0.name)" } ?? "· share of window", p)
        }
    }

    private func legendRow(_ c: Color, _ name: String, _ v: Double, _ p: Palette) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 1.5).fill(c).frame(width: 7, height: 7)
            Text(name).font(.system(size: 9.5)).foregroundStyle(p.sub).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text("\(Int((v * 100).rounded()))%").font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(p.faint).monospacedDigit()
        }
    }
}

/// Distinct-but-calm hues for category slices that have no inherent colour of their own.
func categoryHue(_ i: Int, _ accent: Color, _ p: Palette) -> Color {
    let ramp: [Color] = [accent, kSlate,
                         Color(red: 0.46, green: 0.58, blue: 0.52),
                         Color(red: 0.66, green: 0.56, blue: 0.44),
                         Color(red: 0.55, green: 0.50, blue: 0.62),
                         Color(red: 0.70, green: 0.45, blue: 0.45)]
    return ramp[i % ramp.count]
}

// MARK: - 19. Day of week

struct WeekdayProfileChart: View {
    let ctx: ChartCtx
    @State private var sel: CatValue?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let rows = memo.value(ctx.dataKey) { weekdayProfile(ctx.records, days: ctx.days) }
        let peak = rows.map(\.v).max() ?? 0
        let today = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][(Calendar.current.component(.weekday, from: Date()) + 5) % 7]
        let busiest = rows.max { $0.v < $1.v }
        return VStack(alignment: .leading, spacing: 5) {
            if peak == 0 {
                chartPlaceholder(ctx.emptyText("No usage in the last \(ctx.days) days"), p, height: ctx.plotH)
            } else {
                Chart {
                    ForEach(rows) { r in
                        BarMark(x: .value("day", r.name), y: .value("tokens", r.v), width: .ratio(kBarFill))
                            .foregroundStyle(ctx.accent.opacity(r.name == today ? 1.0 : (sel == nil || sel?.id == r.id ? 0.7 : 0.3)))
                            .cornerRadius(1.5)
                    }
                }
                .chartYAxis { tokenYAxis(peak, p, style: ctx.style) }
                .chartXAxis {
                    AxisMarks { v in
                        AxisValueLabel {
                            if let s = v.as(String.self) {
                                Text(s).font(.system(size: 8.5)).foregroundStyle(p.faint)
                            }
                        }
                    }
                }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let s: String = plotValue(proxy, geo, pt, as: String.self) else { sel = nil; return }
                    sel = rows.first { $0.name == s }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Usage by day of week")
                .accessibilityValue("Busiest \(busiest?.name ?? "none")")
            }
            statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(busiest?.v ?? 0)),
                     sel.map { "· \($0.name) average" } ?? "· \(busiest?.name ?? "-") is your heaviest day", p)
        }
    }
}

// MARK: - 20. Tokens per day

struct DailyTokensChart: View {
    let ctx: ChartCtx
    @State private var sel: CatValue?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let rows = memo.value(ctx.dataKey) { dailyTokens(ctx.records, days: ctx.days) }
        let peak = rows.map(\.v).max() ?? 0
        let active = rows.filter { $0.v > 0 }
        let avg = active.isEmpty ? 0 : active.reduce(0) { $0 + $1.v } / Double(active.count)
        return VStack(alignment: .leading, spacing: 5) {
            if peak == 0 {
                chartPlaceholder(ctx.emptyText("No usage in the last \(ctx.days) days"), p, height: ctx.plotH)
            } else {
                Chart {
                    ForEach(rows) { r in
                        BarMark(x: .value("day", r.name), y: .value("tokens", r.v), width: .ratio(kBarFill))
                            .foregroundStyle(ctx.accent.opacity(sel == nil || sel?.id == r.id ? 0.8 : 0.3))
                            .cornerRadius(1.5)
                    }
                    if avg > 0 {
                        // Unlabelled, for the same reason as the burn charts: the stat line below
                        // already names the average, and a label inside the plot competes with the
                        // bars it is drawn over.
                        RuleMark(y: .value("avg", avg))
                            .foregroundStyle(p.sub.opacity(0.55))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                }
                .chartYAxis { tokenYAxis(peak, p, style: ctx.style) }
                .chartXAxis { thinnedCatXAxis(rows.map(\.name), p, maxLabels: 7) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let s: String = plotValue(proxy, geo, pt, as: String.self) else { sel = nil; return }
                    sel = rows.first { $0.name == s }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Tokens per day")
                .accessibilityValue("Average \(fmtTok(Int(avg))) per active day")
            }
            statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(avg)),
                     sel.map { "· \($0.name)" } ?? "· per active day, last \(ctx.days)d", p)
        }
    }
}

// MARK: - 21. Session blocks

struct SessionBlocksChart: View {
    let ctx: ChartCtx
    @State private var sel: SessionBlock?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let blocks = memo.value(ctx.dataKey) { sessionBlocks(ctx.records, days: ctx.days) }
        let shown = Array(blocks.suffix(18))
        let peak = shown.map(\.tokens).max() ?? 0
        let avg = shown.isEmpty ? 0 : shown.reduce(0) { $0 + $1.tokens } / Double(shown.count)
        return VStack(alignment: .leading, spacing: 5) {
            if shown.isEmpty {
                chartPlaceholder(ctx.emptyText("No session blocks in the last \(ctx.days) days"), p, height: ctx.plotH)
            } else {
                Chart {
                    // Explicit bounds: block ids form a continuous numeric scale, where BarMark has no
                    // step to infer and renders nothing.
                    ForEach(shown) { b in
                        RectangleMark(xStart: .value("b0", Double(b.id) - 0.36),
                                      xEnd: .value("b1", Double(b.id) + 0.36),
                                      yStart: .value("y0", 0.0), yEnd: .value("y1", b.tokens))
                            .foregroundStyle(ctx.accent.opacity(sel == nil || sel?.id == b.id ? 0.8 : 0.3))
                            .cornerRadius(1.5)
                    }
                }
                .chartXScale(domain: (Double(shown.first?.id ?? 0) - 0.6)...(Double(shown.last?.id ?? 1) + 0.6))
                .chartYScale(domain: 0...(peak * 1.1))
                .chartXAxis(.hidden)
                .chartYAxis { tokenYAxis(peak, p, style: ctx.style) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let x: Double = plotValue(proxy, geo, pt, as: Double.self) else { sel = nil; return }
                    sel = shown.min { abs(Double($0.id) - x) < abs(Double($1.id) - x) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Session blocks")
                .accessibilityValue("\(shown.count) blocks, average \(fmtTok(Int(avg)))")
                HStack(spacing: 0) {
                    Text(shortClock(shown.first?.start ?? Date())).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(p.faint)
                    Spacer(minLength: 2)
                    Text("\(shown.count) blocks").font(.system(size: 8.5)).foregroundStyle(p.faint)
                    Spacer(minLength: 2)
                    Text("now").font(.system(size: 8.5)).foregroundStyle(p.sub)
                }.padding(.leading, 26).padding(.trailing, 6)
            }
            statLine(sel.map { fmtTok(Int($0.tokens)) } ?? fmtTok(Int(avg)),
                     sel.map { "· block from \(shortClock($0.start))" } ?? "· average block", p)
        }
    }
}

// MARK: - 22/23. Composition (cache mix, input vs output)

struct CompositionChart: View {
    let ctx: ChartCtx
    var cacheOnly: Bool
    @State private var sel: Date?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.records.first?.date, now: now)
        let n = 14
        let rects = memo.value(ctx.dataKey + "|c\(cacheOnly)") {
            cacheOnly ? cacheMixRects(ctx.records, from: lower, to: now, buckets: n)
                      : inputOutputRects(ctx.records, from: lower, to: now, buckets: n)
        }
        // Short legend labels: the full names ("Cache write") made the legend row wider than the card,
        // which pushed the whole chart out past the popover's edge.
        let keys = cacheOnly ? ["Fresh", "Cache read"] : ["Input", "Output", "Cache write", "Cache read"]
        let legendName: [String: String] = ["Input": "In", "Output": "Out", "Cache write": "Write", "Cache read": "Read"]
        let colTop = rects.map(\.y1).max() ?? 0
        let selRects = sel.flatMap { d in rects.filter { $0.t0 <= d && $0.t1 >= d } } ?? []
        // Cache hit share across the window: what fraction of everything came from cache reads.
        let cacheTotal = rects.filter { $0.key == "Cache read" }.reduce(0) { $0 + ($1.y1 - $1.y0) }
        let grand = rects.reduce(0) { $0 + ($1.y1 - $1.y0) }
        func hue(_ k: String) -> Color {
            switch k {
            case "Cache read":  return kSlate
            case "Cache write": return Color(red: 0.46, green: 0.58, blue: 0.52)
            case "Output":      return ctx.accent
            case "Input":       return ctx.accent.opacity(0.55)
            default:            return ctx.accent
            }
        }
        return VStack(alignment: .leading, spacing: 5) {
            if grand == 0 {
                chartPlaceholder(ctx.emptyText("No usage in this window"), p, height: ctx.plotH)
            } else {
                Chart {
                    ForEach(rects) { r in
                        RectangleMark(xStart: .value("t0", r.t0), xEnd: .value("t1", r.t1),
                                      yStart: .value("y0", r.y0), yEnd: .value("y1", r.y1))
                            .foregroundStyle(hue(r.key).opacity(sel == nil ? 0.9 : 0.5))
                    }
                    if let d = sel {
                        RuleMark(x: .value("t", d)).foregroundStyle(p.ink.opacity(0.2))
                            .hoverCallout(fraction: hoverFraction(d, lower: lower, now: now)) {
                                let txt = selRects.map { "\($0.key) \(fmtTok(Int($0.y1 - $0.y0)))" }.joined(separator: "  ")
                                chartCallout(txt.isEmpty ? "no usage" : txt, relTimeLabel(d, now: now), p)
                            }
                    }
                }
                .chartYScale(domain: 0...(colTop * 1.1))
                .chartXScale(domain: lower...now)
                .chartYAxis { tokenYAxis(colTop, p, style: ctx.style) }
                .chartXAxis { timeXAxis(lower, now, p, style: ctx.style) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let d: Date = plotValue(proxy, geo, pt, as: Date.self) else { sel = nil; return }
                    sel = d
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(cacheOnly ? "Cache efficiency" : "Token composition")
                .accessibilityValue(cacheOnly ? "\(Int(cacheTotal / max(1, grand) * 100)) percent from cache" : "\(fmtTok(Int(grand))) tokens")
                HStack(spacing: 7) {
                    ForEach(keys, id: \.self) { k in
                        HStack(spacing: 3) {
                            Circle().fill(hue(k)).frame(width: 5, height: 5)
                            Text(legendName[k] ?? k).font(.system(size: 8.5)).foregroundStyle(p.sub)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 26).padding(.trailing, 52)
            }
            if cacheOnly {
                statLine("\(Int(cacheTotal / max(1, grand) * 100))% cached",
                         "· \(fmtTok(Int(grand - cacheTotal))) fresh", p)
            } else {
                statLine(fmtTok(Int(grand)), "· all token types", p)
            }
        }
    }
}

// MARK: - 24. Spend to date

struct MonthCostChart: View {
    let ctx: ChartCtx
    @State private var sel: CatValue?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let (pts, projected) = memo.value(ctx.dataKey) { cumulativeCost(ctx.records, days: ctx.days) }
        let total = pts.last?.v ?? 0
        let top = max(projected, total) * 1.1
        return VStack(alignment: .leading, spacing: 5) {
            if total == 0 {
                chartPlaceholder(ctx.emptyText("No spend in the last \(ctx.days) days"), p, height: ctx.plotH)
            } else {
                Chart {
                    ForEach(pts) { c in
                        AreaMark(x: .value("day", c.name), y: .value("spend", c.v))
                            .foregroundStyle(LinearGradient(colors: [ctx.accent.opacity(0.22), ctx.accent.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("day", c.name), y: .value("spend", c.v))
                            .foregroundStyle(ctx.accent).lineStyle(StrokeStyle(lineWidth: ctx.lineW))
                            .interpolationMethod(.monotone)
                    }
                    if projected > total {
                        // The rule keeps its position and loses its label, like the averages above.
                        // A trailing annotation sits exactly where a rising cumulative line ends up.
                        RuleMark(y: .value("proj", projected))
                            .foregroundStyle(p.sub.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                    if let s = sel {
                        RuleMark(x: .value("day", s.name)).foregroundStyle(p.ink.opacity(0.25))
                            // Categorical x axis, so the fallback fraction comes from the day's
                            // position in the series rather than from a date.
                            .hoverCallout(fraction: pts.count < 2 ? 0
                                          : Double(pts.firstIndex { $0.name == s.name } ?? 0) / Double(pts.count - 1)) {
                                chartCallout(moneyCents(s.v), "by \(s.name)", p)
                            }
                    }
                }
                .chartYScale(domain: 0...max(0.01, top))
                .chartYAxis {
                    AxisMarks(position: .leading, values: [0, top]) { v in
                        AxisGridLine().foregroundStyle(p.ink.opacity(v.as(Double.self) == 0 ? 0.14 : 0.07))
                        AxisValueLabel {
                            if let d = v.as(Double.self) {
                                Text(moneyAxisLabel(d)).font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(p.sub).shadow(color: p.bg, radius: 1.5)
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { v in
                        AxisValueLabel {
                            if let s = v.as(String.self) {
                                Text(s).font(.system(size: 8, design: .monospaced)).foregroundStyle(p.faint)
                            }
                        }
                    }
                }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let s: String = plotValue(proxy, geo, pt, as: String.self) else { sel = nil; return }
                    sel = pts.first { $0.name == s }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Spend to date")
                .accessibilityValue("\(moneyCents(total)) so far, about \(moneyCents(projected)) at this rate")
            }
            // The projection moved off the plot and into the caption, which is where every other
            // chart puts its second fact.
            statLine(sel.map { moneyCents($0.v) } ?? moneyCents(total),
                     sel.map { "\u{00B7} by \($0.name)" }
                        ?? (projected > total ? "\u{00B7} at this pace \(moneyCents(projected))"
                                              : "\u{00B7} so far, last \(ctx.days)d"), p)
        }
    }
}
