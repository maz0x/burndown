import SwiftUI
import Charts

// The twelve chart bodies. Every one is ~74pt tall, reads over translucent glass in light and dark,
// and answers a hover with a real number rather than sitting there inert.

/// Everything a chart body might need, so the dispatch in MonitorChart stays a one-liner per kind.
struct ChartCtx {
    var burnSamples: [TimedSample] = []
    var usageSamples: [TimedSample] = []
    var weeklySamples: [TimedSample] = []
    var records: [UsageRecord] = []
    /// True while the app's first read of the usage history is still running (see
    /// UsageEngine.historyLoading). Set after the context is built, so it is not an init argument.
    var historyLoading: Bool = false
    var sessionPct: Double = 0
    var weeklyPct: Double = 0
    var sessionResetAt: Date? = nil
    /// True on a weekly-only plan (no five-hour limit), so session lines, strips and titles are left out.
    var sessionLimitAbsent: Bool = false
    var weeklyResetAt: Date? = nil
    var modelLimits: [ScopedLimit] = []
    var accent: Color = .orange
    var secondary: Color = kSlate
    var p: Palette = .of(.light)
    // Plot height for every chart body: kChartH base + the corner grip's vertical boost
    // (settings.cardChartBoost). Popover-only; contact sheets and previews keep the base.
    var plotH: CGFloat = kChartH
    /// True while this chart is drawn as a frozen layout under a transform, rather than laid out.
    ///
    /// It does not change what a chart DRAWS; it is why `plotH` is the height the freeze was taken
    /// at rather than the live one. False during a settle, when the chart lays out for real.
    /// MonitorChart owns the mechanism and the reasoning; nothing inside a chart body reads this.
    var frozen: Bool = false
    /// True for the whole grip gesture, frozen or settling. Only ChartBodyView's Equatable reads it.
    var resizing: Bool = false
    var style: ChartStyle = .area
    var window: TimeInterval = 3600
    var days: Int = 14
    var hover: Bool = true
    /// True only for the Settings gallery's small preview tiles, which clip every chart at a fixed
    /// height. It is its own flag because `hover` is a user setting ("Hover readout"): a chart that
    /// treated "no hover" as "this is a preview" cut rows from the real card for anyone who had
    /// switched the readout off.
    var preview: Bool = false
    /// The live tokens-per-minute reading, so the burn chart's headline and the Session line
    /// cannot disagree. They used to: the Session line read the last 60 seconds while the chart
    /// read its most recent SAMPLE, so the card showed "0 tok/min" directly above "1k / min".
    var currentRate: Double = 0
    /// Series the user has switched off in the "Session + week %" legend, and the callback that
    /// toggles one. Supplied by the card (persisted); the Settings gallery leaves them inert.
    /// The conversations producing tokens right now, so a chart can mark one as live.
    var activeStreams: [(name: String, project: String, tok: Int)] = []
    /// The reader's chat-name truncation choice, so row charts shorten names the way the card does.
    var truncation: ChatTruncation = .middle
    var hiddenSeries: Set<String> = []
    var onToggleSeries: (String) -> Void = { _ in }
    /// The 15-second clock reading at the moment this context was built.
    ///
    /// Only ChartBodyView's Equatable reads it: two contexts built inside the same 15 seconds from
    /// the same data draw the same chart, so the second need not be drawn. Chart bodies keep
    /// reading `tick`, the clock as it is when they run.
    var stamp: Date = ChartCtx.clock15()
    /// Window start, clamped to the earliest sample for the "all time" sentinel.
    ///
    /// Never later than half an hour ago, whatever the data says. Every chart builds its x-domain
    /// as `lower ... now`, and a domain whose start is after its end is not a rendering quirk, it
    /// is a crash. The earliest record can sit in the future for reasons entirely outside this
    /// app: a machine whose clock was wrong when the log was written, or a timestamp read in the
    /// wrong zone. The charts should look odd in that case, not take the app down.
    func lower(_ earliest: Date?, now: Date) -> Date {
        // A fixed window is already in the past by construction; only the data-driven one can
        // wander forward. Clamping both would silently widen every short window to thirty minutes.
        guard window >= 3.0e9 else { return now.addingTimeInterval(-max(60, window)) }
        let newest = now.addingTimeInterval(-1800)
        return min(earliest ?? newest, newest)
    }

    /// The line width every time-series chart draws with.
    ///
    /// "Hairline" is offered to the user as a chart STYLE, and it thinned exactly one chart:
    /// BurnRate consulted ctx.style while Cumulative, both usage lines and MonthCost hardcoded
    /// 1.6. A style that changes one chart out of five is not a style, it is a bug with a label.
    var lineW: CGFloat { style == .hairline ? 1 : 1.6 }

    /// A clock that only moves every 15 seconds.
    ///
    /// Charts take their window from "now", so with the real clock no two renders ever agree and a
    /// cache keyed on the window can never hit. Moving a mouse across a chart re-renders it dozens
    /// of times a second. Fifteen seconds of staleness is invisible on an hour-wide plot and turns
    /// all of those renders into one piece of work.
    var tick: Date { ChartCtx.clock15() }
    static func clock15() -> Date {
        Date(timeIntervalSinceReferenceDate:
                (Date().timeIntervalSinceReferenceDate / 15).rounded(.down) * 15)
    }

    /// Cheap fingerprint of everything a roll-up over `records` depends on.
    ///
    /// Records are appended to, and trimmed from the front by the retention setting, so count alone
    /// is not enough: a trim plus an append leaves it unchanged. First and last dates close that.
    /// A copy with the plan's "no session limit" flag set. Lets a caller that builds a context
    /// from fixed sample data still say which plan the charts are being drawn for.
    func with(sessionLimitAbsent: Bool) -> ChartCtx { var c = self; c.sessionLimitAbsent = sessionLimitAbsent; return c }

    /// The line a history chart shows when it has nothing to draw. During the first read of the
    /// history that is "not read yet", which is a different fact from "no usage", so it gets the
    /// same words the Insights window uses while it loads.
    func emptyText(_ text: String) -> String { historyLoading ? "Reading your usage history" : text }

    var dataKey: String {
        "\(records.count)|\(records.first?.date.timeIntervalSince1970 ?? 0)"
        + "|\(records.last?.date.timeIntervalSince1970 ?? 0)|\(days)|\(window)"
        + "|\(tick.timeIntervalSinceReferenceDate)|\(sessionLimitAbsent)"
    }
}

/// One slot of scratch memory so a chart body can skip an aggregation it has already done.
///
/// Every chart here rolls up the whole retained history on each render, and the card re-renders on
/// the live tick AND on every mouse move while a chart is hovered. Held as `@State`, this survives
/// those renders; the chart asks for its value by a cheap key and only pays when the key changes.
/// Writing to it during `body` is deliberate: it is a cache, it publishes nothing, so it cannot
/// invalidate the view it lives in.
final class ChartMemo {
    private var key: String = ""
    private var box: Any?
    func value<V>(_ k: String, _ make: () -> V) -> V {
        if k == key, let v = box as? V { return v }
        let v = make()
        key = k; box = v
        return v
    }
}

/// The same idea as ChartMemo, but with a slot per named result.
///
/// A chart needs one cached aggregation; a window full of tables and charts needs several, all
/// invalidated by the same thing (the scope changed, or the scan landed). One of these holds them
/// all, so a hover redraw recomputes nothing.
final class Memo {
    private var slots: [String: (key: String, value: Any)] = [:]
    func value<V>(_ name: String, _ key: String, _ make: () -> V) -> V {
        if let hit = slots[name], hit.key == key, let v = hit.value as? V { return v }
        let v = make()
        slots[name] = (key, v)
        return v
    }
}

extension Double {
    func rounded(toPlaces n: Int) -> Double {
        let f = pow(10.0, Double(n))
        return (self * f).rounded() / f
    }
}

/// How much of its slot a categorical bar fills.
///
/// Eight sibling charts used five different fractions between 0.62 and 0.76, which reads as bars of
/// slightly different weights sitting in a row of charts that are meant to be one family.
let kBarFill: Double = 0.7

let kChartH: CGFloat = 74

/// One chart body by kind. The single dispatch point shared by the popover (MonitorChart) and the
/// Settings gallery previews, so a chart can never render differently in the picker than in the card.
struct ChartBodyView: View {
    let kind: ChartKind
    let ctx: ChartCtx
    var body: some View {
        switch kind {
        case .burnLine:      BurnRateChart(ctx: ctx)
        case .burnSteps:     BurnRateChart(ctx: ctx, stepped: true)
        case .burnBars:      VolumeBarsChart(ctx: ctx)
        case .cumulative:    CumulativeChart(ctx: ctx)
        case .burnHistogram: BurnHistogramChart(ctx: ctx)
        case .sessionBurndown:
            BurndownChart(ctx: ctx, samples: ctx.usageSamples, currentPct: ctx.sessionPct,
                          resetAt: ctx.sessionResetAt, window: 5 * 3600, tint: ctx.accent)
        case .weekBurndown:
            BurndownChart(ctx: ctx, samples: ctx.weeklySamples, currentPct: ctx.weeklyPct,
                          resetAt: ctx.weeklyResetAt, window: 7 * 86400, tint: ctx.secondary)
        case .usageLines:    UsageLinesChart(ctx: ctx)
        case .paceGauge:     PaceGaugeChart(ctx: ctx)
        case .modelCaps:     ModelCapsChart(ctx: ctx)
        case .byModel:       ByModelChart(ctx: ctx)
        case .byProject:     ByProjectChart(ctx: ctx)
        case .costPerDay:    CostPerDayChart(ctx: ctx)
        case .topChats:      TopChatsChart(ctx: ctx)
        case .modelMix:      ShareSplitChart(ctx: ctx, byModel: true)
        case .projectMix:    ShareSplitChart(ctx: ctx, byModel: false)
        case .hourProfile:   HourProfileChart(ctx: ctx)
        case .dayHeatmap:    DayHeatmapChart(ctx: ctx)
        case .weekdayProfile: WeekdayProfileChart(ctx: ctx)
        case .dailyTokens:   DailyTokensChart(ctx: ctx)
        case .sessionBlocks: SessionBlocksChart(ctx: ctx)
        case .cacheMix:      CompositionChart(ctx: ctx, cacheOnly: true)
        case .inputOutput:   CompositionChart(ctx: ctx, cacheOnly: false)
        case .monthCost:     MonthCostChart(ctx: ctx)
        }
    }
}

/// Mid-gesture, a chart asked to be the same height as last time is the SAME view, so SwiftUI may
/// skip the body.
///
/// A grip drag re-proposes the card's geometry sixty times a second, and one Swift Charts body
/// costs about 6ms to lay out every time it is asked, whatever it is drawing (measured: cutting a
/// chart from 140 marks to 4 changed nothing; removing its axes and its hover overlay changed
/// nothing; replacing the chart with a plain rectangle took the whole card from 47ms a frame to
/// 17ms). Six charts on the card therefore ran a 60Hz drag at about 20fps. Freezing the layout
/// alone is not enough: the body re-runs on the new ctx and Charts re-solves anyway. This is the
/// other half.
///
/// plotH is the test rather than `frozen` because plotH is the only thing about a chart that a
/// drag changes, and gating on `frozen` charged for a relayout that could not produce a different
/// chart: the frame that re-freezes after a settle proposes the very height the settle just laid
/// out at, and re-running the body there cost ~25ms of the ~90ms worst frame for nothing.
///
/// Outside a gesture a chart is the same view when everything it draws from is the same: the
/// same data, colours, sizes and options, built inside the same 15 seconds of the chart clock.
///
/// It used to be that outside a gesture nothing compared equal, so every render of the card was a
/// real one for every chart on it. The card renders whenever anything it shows changes, every two
/// seconds while a chat is writing, and almost none of those renders change a chart. Each one
/// still cost a Swift Charts layout per chart, and something much larger: on redrawing ANY chart
/// (or Canvas) the system puts a fixed pool of drawing surfaces into use, about 250 MB, and hands
/// it back a second or so later. A test app holding one bare line chart, redrawn once a second,
/// shows exactly the same thing; the chart's size and contents make no difference, and re-running
/// a body that produces an identical chart still pays it. So an open card's memory swung between
/// about 100 and 350 MB every second or two. The only way not to pay is not to redraw a chart
/// that has not changed, which is what this decides.
///
/// A chart reads the clock as well as its data, which is why the clock is part of the test: the
/// first render after the 15-second clock moves is always a real one, as before. And a chart that
/// reads the REAL clock (see `readsWallClock`) is never skipped at all.
extension ChartBodyView: Equatable {
    static func == (a: ChartBodyView, b: ChartBodyView) -> Bool {
        guard a.kind == b.kind else { return false }
        // Mid-gesture, or entering or leaving one: the rule above, untouched.
        if a.ctx.resizing || b.ctx.resizing {
            return a.ctx.resizing && b.ctx.resizing && a.ctx.plotH == b.ctx.plotH
        }
        if a.kind.readsWallClock { return false }
        return a.ctx.drawsTheSame(as: b.ctx, for: a.kind)
    }
}

extension ChartKind {
    /// The charts whose bodies read the real clock instead of the 15-second chart clock: the two
    /// burndowns (their "now" marker and their forecast time move with it) and three that mark
    /// the current hour or day. Between two renders their drawing can differ although nothing
    /// they were handed has changed, so they are drawn on every render, exactly as before.
    ///
    /// That has a price on a card that shows one: every render of the card redraws that chart,
    /// and one redrawn chart is enough to bring the whole surface pool into use. Moving a chart
    /// off this list makes it follow the 15-second clock like the rest (its marker and forecast
    /// would then be up to 15 seconds behind); that is a change in behaviour and was left alone.
    /// run-chartdata-tests.sh checks this list against the source too.
    var readsWallClock: Bool {
        self == .sessionBurndown || self == .weekBurndown || self == .hourProfile || self == .weekdayProfile || self == .sessionBlocks
    }
    /// The charts that draw from the burn-rate samples or the live rate. Those two change every
    /// couple of seconds while a chat is writing, so a chart that reads neither must not be
    /// redrawn because they moved. run-chartdata-tests.sh checks this list against the source.
    var readsBurnRate: Bool { self == .burnLine || self == .burnSteps || self == .burnHistogram }
    /// The one chart that marks which chats are live and shortens their names the reader's way.
    var readsLiveChats: Bool { self == .topChats }
}

extension ChartCtx {
    /// Would a chart of this kind, drawn from `o`, come out the same as one drawn from this?
    ///
    /// Every input is compared except the two a chart cannot be drawn differently by: the series
    /// toggle (an action, not a value) and `resizing` (ChartBodyView handles the gesture itself).
    /// Records are compared by the same fingerprint the roll-up cache is keyed on, see `dataKey`.
    /// When in doubt this must answer false: a wasted redraw costs a little, a skipped one that
    /// was needed leaves a stale chart on screen.
    func drawsTheSame(as o: ChartCtx, for kind: ChartKind) -> Bool {
        guard stamp == o.stamp, plotH == o.plotH, frozen == o.frozen, style == o.style else { return false }
        guard window == o.window, days == o.days, hover == o.hover, preview == o.preview else { return false }
        guard sessionLimitAbsent == o.sessionLimitAbsent, hiddenSeries == o.hiddenSeries else { return false }
        // A first read that finds no usage at all leaves the record list as empty as it was, so
        // without this the chart would keep its "reading" line for good.
        guard historyLoading == o.historyLoading else { return false }
        guard sessionPct == o.sessionPct, weeklyPct == o.weeklyPct else { return false }
        guard sessionResetAt == o.sessionResetAt, weeklyResetAt == o.weeklyResetAt else { return false }
        guard accent == o.accent, secondary == o.secondary, p == o.p else { return false }
        guard modelLimits == o.modelLimits else { return false }
        guard records.count == o.records.count, records.first?.date == o.records.first?.date,
              records.last?.date == o.records.last?.date else { return false }
        guard usageSamples == o.usageSamples, weeklySamples == o.weeklySamples else { return false }
        if kind.readsBurnRate {
            guard currentRate == o.currentRate, burnSamples == o.burnSamples else { return false }
        }
        if kind.readsLiveChats {
            guard truncation == o.truncation, activeStreams.count == o.activeStreams.count else { return false }
            for (x, y) in zip(activeStreams, o.activeStreams) where x != y { return false }
        }
        return true
    }
}

/// True where a LiveCadence indicator sits on top of the stat line, so the line has to leave room
/// for it. The Settings gallery draws chart bodies WITHOUT one, and reserving 52pt there for
/// nothing was cutting off the end of every preview's caption.
private struct CadenceReserveKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var chartHasCadence: Bool {
        get { self[CadenceReserveKey.self] }
        set { self[CadenceReserveKey.self] = newValue }
    }
}

/// The one-line summary under every chart: bold number, faint caption, at the content edge.
///
/// It used to carry a 26pt indent so it lined up with a plotted chart's y-axis labels, plus an
/// opt-out for the charts that have no axis, plus a right-aligned variant for one chart that
/// totalled a column. Three positions for one idea. Every section heading in the card sits at the
/// content edge, so every summary sits at the content edge too, and a reader's eye finds all of
/// them in the same place.
func statLine(_ big: String, _ small: String, _ p: Palette, tint: Color? = nil) -> some View {
    StatLine(big: big, small: small, p: p, tint: tint)
}

struct StatLine: View {
    let big: String, small: String, p: Palette
    var tint: Color? = nil
    @Environment(\.chartHasCadence) private var cadence
    var body: some View {
        HStack(spacing: 4) {
            Text(big).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint ?? p.ink)
                .monospacedDigit().lineLimit(1).fixedSize()
            if !small.isEmpty {
                Text(small).font(.system(size: 9.5)).foregroundStyle(p.faint).lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        // The trailing reserve is the live cadence indicator's slot, which the card draws on top
        // of this row. The gallery has no indicator, so it keeps the space.
        // 74, not 52: the resize grip sits in the same bottom-right corner as the indicator, and
        // at 52 the two overlapped on every card whose last section is a chart plate. The extra 22
        // is the grip's own corner, and the indicator is padded off the same 22 (see MonitorChart's
        // overlay) so the caption, the indicator and the grip each own their own strip.
        // No leading gutter: the in-box left edge is the box's content edge and nothing else,
        // so the stat line starts exactly where the rows and the chart above it start.
        .padding(.trailing, cadence ? 74 : 8)
    }
}

/// The trailing value column shared by every row-style chart, so a number in one chart ends on the
/// same edge as a number in the next.
let kRowValueWidth: CGFloat = 64
/// The bar height shared by every row-style chart.
let kRowBarHeight: CGFloat = 5

/// The mark in a chart legend: a short length of the line it stands for, dashed when the line is.
/// Lays its subviews out in a row, wrapping to a new line only when the next one will not fit.
///
/// The legends used to chunk themselves with a hardcoded "three per row", a number chosen for the
/// 264pt minimum card and never revisited. Four entries therefore always drew as 3 + 1, taking two
/// lines to say what fits comfortably on one at any real card width, and a WIDER card did not help
/// because the number was fixed. This asks each chip how wide it actually is and fills the width it
/// is given, so the same legend is one line on a wide card and wraps only when it genuinely must.
struct FlowLayout: Layout {
    var spacing: CGFloat = 10
    var rowSpacing: CGFloat = 3

    private func walk(_ subviews: Subviews, maxW: CGFloat,
                      place: ((LayoutSubview, CGPoint, CGSize) -> Void)?) -> CGSize {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + spacing + sz.width > maxW { y += rowH + rowSpacing; x = 0; rowH = 0 }
            if x > 0 { x += spacing }
            place?(s, CGPoint(x: x, y: y), sz)
            x += sz.width
            rowH = max(rowH, sz.height)
            widest = max(widest, x)
        }
        return CGSize(width: widest, height: y + rowH)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        let s = walk(subviews, maxW: maxW, place: nil)
        return CGSize(width: min(s.width, maxW), height: s.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = walk(subviews, maxW: bounds.width) { sub, pt, sz in
            sub.place(at: CGPoint(x: bounds.minX + pt.x, y: bounds.minY + pt.y), proposal: ProposedViewSize(sz))
        }
    }
}

struct LegendSwatch: View {
    let colour: Color
    let dashed: Bool
    /// Whether the series this swatch names is currently drawn.
    ///
    /// A switched-off series was marked by opacity alone, at 0.32, which is a difference the eye
    /// reads as "unimportant" rather than as "off": the reader cannot tell a faint line from a
    /// hidden one. Off is drawn hollow, which is a state rather than a shade.
    var on: Bool = true
    var body: some View {
        Capsule().fill(on ? AnyShapeStyle(colour) : AnyShapeStyle(Color.clear))
            .overlay { if !on { Capsule().strokeBorder(colour, lineWidth: 1) } }
            .frame(width: 9, height: 2.5)
            .mask(alignment: .leading) {
                if dashed {
                    HStack(spacing: 1.5) {
                        Capsule().frame(width: 3)
                        Capsule().frame(width: 3)
                    }
                } else {
                    Capsule()
                }
            }
            .frame(width: 9, height: 6)   // same footprint as the dot it replaced
    }
}

/// A categorical x axis that labels only some of its categories.
///
/// `AxisMarks` over a categorical scale draws a label for EVERY category. At 90 days that is 90
/// labels crammed into 264pt, which stops being text and becomes the grey smear under the bars.
/// Thinning counts back from the newest, so the most recent day always keeps its label, and hover
/// still names every single bar exactly, so nothing is actually lost.
/// Categorical x-axis ticks, thinned so labels never collide.
///
/// 8.5 is the card's tick tier. It defaulted to 8 and call sites passed 8.5 or nothing, so one role
/// was drawn at three sizes across sibling charts.
func thinnedCatXAxis(_ names: [String], _ p: Palette, size: CGFloat = 8.5,
                     maxLabels: Int = 7) -> some AxisContent {
    let step = max(1, Int((Double(names.count) / Double(maxLabels)).rounded(.up)))
    let last = names.count - 1
    let keep = names.enumerated().filter { (last - $0.offset) % step == 0 }.map { $0.element }
    return AxisMarks(values: keep) { v in
        AxisValueLabel {
            if let s = v.as(String.self) {
                Text(s).font(.system(size: size, design: .monospaced)).foregroundStyle(p.faint)
            }
        }
    }
}

// MARK: - 1/2. Burn rate (line, steps)

struct BurnRateChart: View {
    let ctx: ChartCtx
    var stepped = false
    @State private var sel: TimedSample?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.burnSamples.first?.t, now: now)
        let win = memo.value(ctx.dataKey + "|burn\(ctx.burnSamples.count)") {
            ctx.burnSamples.filter { $0.t >= lower }
        }
        // Time-weighted, not a plain mean over samples. The sampler runs about thirty times faster
        // while tokens are flowing than while idle, so a busy minute contributes thirty times as
        // many samples as a quiet one and a straight average is pulled toward whatever was
        // happening most often rather than for the longest. Each sample carries the span until the
        // next one; the last carries the median span so a trailing sample cannot dominate.
        let mean: Double = {
            guard win.count > 1 else { return win.first?.v ?? 0 }
            var gaps: [Double] = []
            for i in 1..<win.count { gaps.append(max(0, win[i].t.timeIntervalSince(win[i - 1].t))) }
            let typical = gaps.sorted()[gaps.count / 2]
            var num = 0.0, den = 0.0
            for (i, s) in win.enumerated() {
                let w = i < gaps.count ? gaps[i] : typical
                num += s.v * w; den += w
            }
            return den > 0 ? num / den : win.map(\.v).reduce(0, +) / Double(win.count)
        }()
        // The ceiling covers the window's TRUE maximum. It used to be built from the 97th
        // percentile, which by definition leaves the top 3% of samples above the axis: a sustained
        // real peak drew as a flat plateau at the top of the plot while the hover callout on that
        // same plateau read the true, much larger number. Nothing drawn here is clamped any more,
        // so the line is the data.
        // The domain gets the card-wide 1.1 headroom six other charts already use, so the newest
        // sample's dot at the very top is not drawn half outside the plot.
        let yMax = burnCeiling(win.map(\.v).max() ?? 0)
        let yDomainMax = yMax * 1.1
        // Steps stay raw (inventing slopes between bursts is exactly what the stepped view avoids);
        // the line view smooths, because a hairline through raw spiky data is unreadable.
        let base = bucketed(win, lower: lower, upper: now, buckets: 140, pickMax: true)
        let disp = stepped ? base : ema(base, 0.4)
        return VStack(alignment: .leading, spacing: 5) {
            if disp.isEmpty {
                chartPlaceholder("Warming up, collecting samples", p, height: ctx.plotH)
            } else {
                Chart {
                    if mean > 1500 {
                        // The dashed rule, with no label on it. The label sat at the trailing edge
                        // of the plot, which is exactly where the newest point lands, so on a busy
                        // chart it printed itself over the live data. The stat line under the chart
                        // already reads "avg NNN", so nothing is lost by taking it off the plot.
                        RuleMark(y: .value("avg", mean))
                            .foregroundStyle(p.sub.opacity(0.5))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    }
                    ForEach(disp, id: \.t) { s in
                        if ctx.style == .area || ctx.style == .gradient {
                            AreaMark(x: .value("t", s.t), y: .value("v", s.v))
                                .foregroundStyle(LinearGradient(colors: [ctx.accent.opacity(0.25), ctx.accent.opacity(0.02)],
                                                                startPoint: .top, endPoint: .bottom))
                                .interpolationMethod(stepped ? .stepEnd : .monotone)
                        }
                        LineMark(x: .value("t", s.t), y: .value("v", s.v))
                            .foregroundStyle(ctx.accent)
                            .lineStyle(StrokeStyle(lineWidth: ctx.style == .hairline ? 1 : 1.6, lineJoin: .round))
                            .interpolationMethod(stepped ? .stepEnd : .monotone)
                    }
                    if sel == nil, let last = disp.last {
                        PointMark(x: .value("t", last.t), y: .value("v", last.v))
                            .foregroundStyle(ctx.accent.opacity(0.18)).symbolSize(70)
                        PointMark(x: .value("t", last.t), y: .value("v", last.v))
                            .foregroundStyle(ctx.accent).symbolSize(26)
                    }
                    if let s = sel {
                        RuleMark(x: .value("t", s.t)).foregroundStyle(p.ink.opacity(0.25))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                        PointMark(x: .value("t", s.t), y: .value("v", s.v))
                            .foregroundStyle(ctx.accent).symbolSize(44)
                            .hoverCallout(fraction: hoverFraction(s.t, lower: lower, now: now)) {
                                let dom = dominantProject(ctx.records, around: s.t, halfWidth: max(150, now.timeIntervalSince(lower) / 60))
                                chartCallout("\(fmtTok(Int(s.v)))/min", relTimeLabel(s.t, now: now), p, detail: dom.map { "→ \($0.name)" })
                            }
                    }
                }
                .chartYScale(domain: 0...yDomainMax)
                .chartXScale(domain: lower...now)
                .chartYAxis { tokenYAxis(yMax, p, style: ctx.style) }
                .chartXAxis { timeXAxis(lower, now, p, style: ctx.style) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let d: Date = plotValue(proxy, geo, pt, as: Date.self) else { sel = nil; return }
                    let n = nearestSample(disp, to: d)
                    if n?.t != sel?.t { sel = n }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Burn rate")
                .accessibilityValue("Average \(fmtTok(Int(mean))) tokens per minute, peak \(fmtTok(Int(disp.map(\.v).max() ?? 0)))")
            }
            statLine(sel.map { "\(fmtTok(Int($0.v)))/min" } ?? "\(fmtTok(Int(max(0, ctx.currentRate))))/min",
                     sel != nil ? relTimeLabel(sel!.t, now: now) : "· avg \(fmtTok(Int(mean)))", p)
        }
    }
}

// MARK: - 3. Volume bars

struct VolumeBarsChart: View {
    let ctx: ChartCtx
    @State private var sel: TokBucket?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.records.first?.date, now: now)
        let n = 16
        let buckets = memo.value(ctx.dataKey) { bucketRecords(ctx.records, from: lower, to: now, buckets: n) }
        let peak = buckets.map(\.v).max() ?? 0
        let total = buckets.reduce(0) { $0 + $1.v }
        let per = now.timeIntervalSince(lower) / Double(n)
        return VStack(alignment: .leading, spacing: 5) {
            if peak == 0 {
                chartPlaceholder(ctx.emptyText("No usage in this window"), p, height: ctx.plotH)
            } else {
                Chart {
                    // RectangleMark, not BarMark: on a continuous Date scale BarMark collapses to zero
                    // width. Explicit bounds also give exact bucket widths.
                    ForEach(buckets) { b in
                        RectangleMark(xStart: .value("t0", b.t.addingTimeInterval(-per * 0.36)),
                                      xEnd: .value("t1", b.t.addingTimeInterval(per * 0.36)),
                                      yStart: .value("y0", 0.0),
                                      yEnd: .value("y1", b.v))
                            .foregroundStyle(ctx.accent.opacity(sel == nil || sel?.id == b.id ? 0.85 : 0.35))
                            .cornerRadius(1.5)
                    }
                    if let s = sel {
                        RuleMark(x: .value("t", s.t)).foregroundStyle(p.ink.opacity(0.18))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                            .hoverCallout(fraction: hoverFraction(s.t, lower: lower, now: now)) {
                                chartCallout(fmtTok(Int(s.v)), relTimeLabel(s.t, now: now), p)
                            }
                    }
                }
                .chartYScale(domain: 0...(peak * 1.15))
                .chartXScale(domain: lower...now)
                .chartYAxis { tokenYAxis(peak, p, style: ctx.style) }
                .chartXAxis { timeXAxis(lower, now, p, style: ctx.style) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let d: Date = plotValue(proxy, geo, pt, as: Date.self) else { sel = nil; return }
                    sel = buckets.min { abs($0.t.timeIntervalSince(d)) < abs($1.t.timeIntervalSince(d)) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Volume per bucket")
                .accessibilityValue("\(fmtTok(Int(total))) tokens total, busiest \(fmtTok(Int(peak)))")
            }
            statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(total)),
                     sel != nil ? "in \(fmtDuration(per))" : "· peak \(fmtTok(Int(peak))) per \(fmtDuration(per))", p)
        }
    }
}

// MARK: - 4. Cumulative

struct CumulativeChart: View {
    let ctx: ChartCtx
    @State private var sel: TokBucket?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.records.first?.date, now: now)
        let pts = memo.value(ctx.dataKey) { cumulativeRecords(ctx.records, from: lower, to: now, buckets: 90) }
        let total = pts.last?.v ?? 0
        return VStack(alignment: .leading, spacing: 5) {
            if total == 0 {
                chartPlaceholder(ctx.emptyText("No usage in this window"), p, height: ctx.plotH)
            } else {
                Chart {
                    ForEach(pts) { b in
                        AreaMark(x: .value("t", b.t), y: .value("total", b.v))
                            .foregroundStyle(LinearGradient(colors: [ctx.accent.opacity(0.22), ctx.accent.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("t", b.t), y: .value("total", b.v))
                            .foregroundStyle(ctx.accent).lineStyle(StrokeStyle(lineWidth: ctx.lineW))
                            .interpolationMethod(.monotone)
                    }
                    if let s = sel {
                        RuleMark(x: .value("t", s.t)).foregroundStyle(p.ink.opacity(0.25))
                        PointMark(x: .value("t", s.t), y: .value("total", s.v))
                            .foregroundStyle(ctx.accent).symbolSize(44)
                            .hoverCallout(fraction: hoverFraction(s.t, lower: lower, now: now)) {
                                chartCallout(fmtTok(Int(s.v)), "by \(relTimeLabel(s.t, now: now))", p)
                            }
                    }
                }
                .chartYScale(domain: 0...(total * 1.1))
                .chartXScale(domain: lower...now)
                .chartYAxis { tokenYAxis(total, p, style: ctx.style) }
                .chartXAxis { timeXAxis(lower, now, p, style: ctx.style) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let d: Date = plotValue(proxy, geo, pt, as: Date.self) else { sel = nil; return }
                    sel = pts.min { abs($0.t.timeIntervalSince(d)) < abs($1.t.timeIntervalSince(d)) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cumulative tokens")
                .accessibilityValue("\(fmtTok(Int(total))) tokens in this window")
            }
            statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(total)),
                     sel != nil ? "cumulative" : "· total this window", p)
        }
    }
}

// MARK: - 5/6. Burndown (session, week)

struct BurndownChart: View {
    let ctx: ChartCtx
    var samples: [TimedSample]
    var currentPct: Double
    var resetAt: Date?
    var window: TimeInterval
    var tint: Color
    @State private var sel: (t: Date, r: Double)?

    /// Recent drain in "fraction of the limit per second". Prefers the recent tail because that is what
    /// you are doing NOW; falls back to the average pace when the tail is too short to trust, so a cold
    /// start still forecasts while genuinely going idle clears the warning instead of freezing it.
    private func drainPerSecond(_ pts: [(t: Date, r: Double)], now: Date, start: Date, remaining: Double) -> Double? {
        let lookback = min(window / 4, 45 * 60)
        let tail = pts.filter { $0.t >= now.addingTimeInterval(-lookback) }
        if let first = tail.first, let last = tail.last {
            let dt = last.t.timeIntervalSince(first.t)
            if dt > 120 {
                let drop = first.r - last.r
                return drop > 0.001 ? drop / dt : nil
            }
        }
        let elapsed = now.timeIntervalSince(start)
        guard elapsed > 300, remaining < 1 else { return nil }
        let used = 1 - remaining
        return used > 0.001 ? used / elapsed : nil
    }

    var body: some View {
        let p = ctx.p
        guard let reset = resetAt else {
            return AnyView(VStack(alignment: .leading, spacing: 5) {
                chartPlaceholder("Waiting for the reset time", p, height: ctx.plotH)
                statLine("--", "no window yet", p)
            })
        }
        let now = Date()
        let start = reset.addingTimeInterval(-window)
        // The visible left edge. The curve is still computed over the WHOLE window (that is what a
        // burndown is), but the chip can trim what is plotted so the recent part of a 7-day line is
        // readable.
        //
        // ⚠️ Swift Charts does NOT clip marks to the x domain. chartXScale sets the mapping from
        // value to position, and a value outside the domain maps to a position outside the plot,
        // where it is drawn anyway. With the chip at 6h this chart handed it two marks four days
        // to the left of the domain (the r=1.0 point synthesised at `start`, and the pace
        // diagonal's left anchor) and both were painted straight across the card, over everything
        // beside them. Everything handed to the Chart below has to lie inside visStart...reset
        // already. (The plot is also clipped now, see ChartBodyView, but that is the backstop, not
        // the fix: a line drawn to the wrong place and then hidden is still the wrong line, and it
        // would still be wrong the moment the plot grew.)
        let visStart = max(start, now.addingTimeInterval(-ctx.window))
        let remainingNow = max(0, 1 - currentPct)
        // Within ONE window usage only accumulates, so remaining can only fall, and it can never sit
        // below what the API reports right now. Enforcing both turns a stale sample into a flat stretch
        // instead of a dip-then-jump zigzag.
        let raw = samples.filter { $0.t >= start && $0.t <= now }
            .map { (t: $0.t, r: max(0, min(1, 1 - $0.v))) }.sorted { $0.t < $1.t }
        var pts: [(t: Date, r: Double)] = []
        var runMin = 1.0
        for s in raw { runMin = min(runMin, s.r); pts.append((t: s.t, r: max(runMin, remainingNow))) }
        if pts.first?.t ?? now > start.addingTimeInterval(60) { pts.insert((t: start, r: 1.0), at: 0) }
        pts.append((t: now, r: remainingNow))
        let drain = drainPerSecond(pts, now: now, start: start, remaining: remainingNow)
        let runOut: Date? = {
            guard let d = drain, d > 0, remainingNow > 0 else { return nil }
            let secs = remainingNow / d
            guard secs.isFinite, secs > 0 else { return nil }
            let t = now.addingTimeInterval(secs)
            return t < reset ? t : nil
        }()
        // The curve keeps its METRIC's colour, always. Swapping the entire line, area and dots to
        // warning whenever a run-out exists is why the week reads in a different colour here than
        // in every other place it appears, which looks like a different measurement rather than the
        // same one in trouble. The warning is already carried three times over: by the dashed
        // forecast segment, the run-out point, and the "Empty ~" caption.
        let curve = tint
        // What is actually PLOTTED: the trimmed curve, with a boundary point interpolated at the
        // visible edge so a trim cuts the line exactly where the plot starts instead of dropping
        // the segment that crosses it and starting the curve late, mid-air.
        //
        // Interpolating between two consecutive points of a non-increasing series gives a value
        // between them, so "remaining only falls, and never below what the API reports now" holds
        // for the trimmed series exactly as it does for the full one.
        let visPts: [(t: Date, r: Double)] = {
            guard let firstInside = pts.firstIndex(where: { $0.t >= visStart }) else { return [] }
            let inside = Array(pts[firstInside...])
            guard firstInside > 0 else { return inside }   // nothing was trimmed, nothing to splice
            let before = pts[firstInside - 1], after = pts[firstInside]
            let span = after.t.timeIntervalSince(before.t)
            guard span > 0 else { return inside }
            let f = visStart.timeIntervalSince(before.t) / span
            let edge = (t: visStart, r: before.r + (after.r - before.r) * f)
            return [edge] + inside
        }()
        let idx = Array(visPts.indices)
        // The even-pace diagonal, trimmed to the same edge. Its left anchor is where a perfectly
        // even burn would have been AT visStart, not the 100% it started the window at, or the
        // diagonal would be drawn from a point four days off the left of the plot.
        let paceLeft = (t: visStart, r: window > 0 ? 1 - visStart.timeIntervalSince(start) / window : 1)
        return AnyView(VStack(alignment: .leading, spacing: 5) {
            Chart {
                RectangleMark(xStart: .value("t", now), xEnd: .value("t", reset),
                              yStart: .value("y", 0.0), yEnd: .value("y", 1.0))
                    .foregroundStyle(p.ink.opacity(0.03))
                LineMark(x: .value("t", paceLeft.t), y: .value("pace", paceLeft.r), series: .value("s", "pace"))
                    .foregroundStyle(p.sub.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                LineMark(x: .value("t", reset), y: .value("pace", 0.0), series: .value("s", "pace"))
                    .foregroundStyle(p.sub.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                // The "even pace" caption is gone. It rode an invisible PointMark at the middle of
                // the plot, which is exactly where the diagonal it labels crosses the data line, so
                // the words sat on top of the curve. The dashed diagonal is self-explanatory next
                // to the curve it is compared against, and the stat line and the spoken value both
                // say the same thing in words already. (BurnRateChart lost its in-plot label for
                // the same reason.)
                RuleMark(x: .value("t", now)).foregroundStyle(p.ink.opacity(0.18)).lineStyle(StrokeStyle(lineWidth: 1))
                if ctx.style == .area || ctx.style == .gradient {
                    ForEach(idx, id: \.self) { i in
                        AreaMark(x: .value("t", visPts[i].t), y: .value("left", visPts[i].r), series: .value("s", "left"))
                            .foregroundStyle(LinearGradient(colors: [curve.opacity(0.22), curve.opacity(0.02)],
                                                            startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                }
                ForEach(idx, id: \.self) { i in
                    LineMark(x: .value("t", visPts[i].t), y: .value("left", visPts[i].r), series: .value("s", "left"))
                        .foregroundStyle(curve).lineStyle(StrokeStyle(lineWidth: ctx.lineW, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
                if let ro = runOut {
                    LineMark(x: .value("t", now), y: .value("fc", remainingNow), series: .value("s", "fc"))
                        .foregroundStyle(p.warning.opacity(0.75)).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                    LineMark(x: .value("t", ro), y: .value("fc", 0.0), series: .value("s", "fc"))
                        .foregroundStyle(p.warning.opacity(0.75)).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                    PointMark(x: .value("t", ro), y: .value("fc", 0.0)).foregroundStyle(p.warning).symbolSize(26)
                }
                PointMark(x: .value("t", now), y: .value("left", remainingNow))
                    .foregroundStyle(curve.opacity(0.18)).symbolSize(70)
                PointMark(x: .value("t", now), y: .value("left", remainingNow))
                    .foregroundStyle(curve).symbolSize(26)
                if let s = sel {
                    RuleMark(x: .value("t", s.t)).foregroundStyle(p.ink.opacity(0.25))
                    PointMark(x: .value("t", s.t), y: .value("left", s.r))
                        .foregroundStyle(curve).symbolSize(44)
                        // This chart's x domain is the whole burndown window, start to reset.
                        .hoverCallout(fraction: hoverFraction(s.t, lower: visStart, now: reset)) {
                            chartCallout("\(Int((s.r * 100).rounded()))% left", relTimeLabel(s.t, now: now), p)
                        }
                }
            }
            .chartYScale(domain: 0...1)
            .chartXScale(domain: visStart...reset)
            .chartYAxis { percentYAxis(p, style: ctx.style) }
            .chartXAxis {
                if ctx.style != .minimal {
                    AxisMarks(values: [visStart, reset]) { _ in AxisGridLine().foregroundStyle(p.ink.opacity(0.06)) }
                }
            }
            .chartPlot()
            .transaction { $0.animation = nil }
            .frame(height: ctx.plotH)
            .hoverCatcher { pt, proxy, geo in
                guard ctx.hover else { return }
                guard let pt, let d: Date = plotValue(proxy, geo, pt, as: Date.self), d <= now else { sel = nil; return }
                // Only points that are actually plotted: a trim can leave the nearest sample off
                // the left of the domain, and marking one there draws a callout for a dot the
                // reader cannot see.
                sel = visPts.min { abs($0.t.timeIntervalSince(d)) < abs($1.t.timeIntervalSince(d)) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Burndown")
            .accessibilityValue({
                let pctLeft = Int((remainingNow * 100).rounded())
                if let ro = runOut { return "\(pctLeft) percent left, empty about \(shortClock(ro)), before the reset" }
                return "\(pctLeft) percent left, on pace to last to the reset"
            }())
            HStack(spacing: 0) {
                // Both edge labels follow what is VISIBLE, not the whole window: a 7-day burndown
                // trimmed to the last hour wants clock times at its edges, not two identical dates.
                let visSpan = reset.timeIntervalSince(visStart)
                Text(windowEdgeLabel(visStart, window: visSpan)).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(p.faint)
                Spacer(minLength: 2)
                Text("now").font(.system(size: 8.5)).foregroundStyle(p.sub)
                Spacer(minLength: 2)
                Text(windowEdgeLabel(reset, window: visSpan)).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(p.faint)
            }
            .padding(.leading, 26).padding(.trailing, 6)
            if let ro = runOut {
                statLine("Empty ~\(shortClock(ro))", "", p, tint: p.warning)
            } else {
                statLine("On pace", "· \(weekLeftString(reset)) left", p)   // one vocabulary for time remaining
            }
        })
    }
}

// MARK: - 7. Session + week %

struct UsageLinesChart: View {
    let ctx: ChartCtx
    @State private var selT: Date?
    @State private var memo = ChartMemo()
    @State private var memo2 = ChartMemo()   // the two headline series, keyed the same way
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.usageSamples.first?.t, now: now)
        // Memoised with everything else in this body. These two filter and bucket the whole
        // retained series, and the body re-runs on every mouse move while the chart is hovered, so
        // they were the one part of this chart still paying full price per frame.
        let (s, w) = memo2.value(ctx.dataKey) {
            (bucketed(ctx.usageSamples.filter { $0.t >= lower }, lower: lower, upper: now, buckets: 120, pickMax: false),
             bucketed(ctx.weeklySamples.filter { $0.t >= lower }, lower: lower, upper: now, buckets: 120, pickMax: false))
        }
        // One line per model, each showing the share of the weekly allowance that model accounted
        // for, so the model lines add up to the Week line. See modelWeekShareSeries in ChartData.swift.
        // Memoised: it walks a week of records, and this body re-runs on every mouse move.
        // Model LINES are drawn only on day-scale windows and wider. A week's worth of share drawn
        // across four hours is a set of flat dashes, and a model with a single sample in that window
        // is one floating speck.
        //
        // The legend, though, lists every model of the week at ALL windows. It used to be built from
        // this same gated list, so on the DEFAULT one-hour window the models did not merely go
        // undrawn, they disappeared from the legend entirely: a model you had been watching was
        // simply absent, with nothing to say why or how to get it back. (The comment here used to
        // claim the legend kept listing them. It did not.) Gated entries are drawn in the hidden
        // style and say what they need, and the window control is one click away in the title row.
        let allModels = memo.value(ctx.dataKey + "|wk\(ctx.weeklyPct)") {
            modelWeekShareSeries(records: ctx.records, weeklyPct: ctx.weeklyPct,
                                 weeklyResetAt: ctx.weeklyResetAt, now: now)
                .map { (label: $0.label,
                        samples: bucketed($0.samples.filter { $0.t >= lower }, lower: lower, upper: now,
                                          buckets: 120, pickMax: false)) }
        }
        let modelsGated = ctx.window < 86_400
        let models = modelsGated ? [] : allModels
        let shown = { (k: String) in !ctx.hiddenSeries.contains(k) }
        let selS = selT.flatMap { nearestSample(s, to: $0) }
        let selW = selT.flatMap { nearestSample(w, to: $0) }
        // Everything the legend can offer, in draw order, with its colour.
        // `derived` marks the model lines: measured readings are solid, the per-model split is
        // worked out from the local logs, and the legend says which is which.
        // `gated` entries are real models of this week whose lines this window is too short to draw.
        // On a weekly-only plan there is no session line to offer, so the legend drops it.
        let hasSession = !ctx.sessionLimitAbsent
        let series: [(key: String, colour: Color, derived: Bool, gated: Bool)] =
            (hasSession ? [(key: "Session", colour: ctx.accent, derived: false, gated: false)] : [])
            + [(key: "Week", colour: ctx.secondary, derived: false, gated: false)]
            + allModels.map { (key: $0.label, colour: modelHue($0.label, p), derived: true, gated: modelsGated) }
        return VStack(alignment: .leading, spacing: 5) {
            if (hasSession ? s.isEmpty : true) && w.isEmpty {
                chartPlaceholder("Warming up, collecting samples", p, height: ctx.plotH)
            } else {
                Chart {
                    if hasSession && shown("Session") {
                        ForEach(s, id: \.t) { pt in
                            LineMark(x: .value("t", pt.t), y: .value("v", pt.v), series: .value("k", "Session"))
                                .foregroundStyle(ctx.accent).lineStyle(StrokeStyle(lineWidth: ctx.lineW)).interpolationMethod(.monotone)
                        }
                    }
                    if shown("Week") {
                        ForEach(w, id: \.t) { pt in
                            LineMark(x: .value("t", pt.t), y: .value("v", pt.v), series: .value("k", "Week"))
                                .foregroundStyle(ctx.secondary).lineStyle(StrokeStyle(lineWidth: ctx.lineW)).interpolationMethod(.monotone)
                        }
                    }
                    ForEach(models, id: \.label) { m in
                        if shown(m.label) {
                            ForEach(m.samples, id: \.t) { pt in
                                LineMark(x: .value("t", pt.t), y: .value("v", pt.v), series: .value("k", m.label))
                                    .foregroundStyle(modelHue(m.label, p))
                                    // Thinner and dashed, so a model never competes with the two
                                    // headline lines and you can tell a derived line from a measured one.
                                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                                    .interpolationMethod(.monotone)
                            }
                        }
                    }
                    if let t = selT {
                        RuleMark(x: .value("t", t)).foregroundStyle(p.ink.opacity(0.25))
                            .hoverCallout(fraction: hoverFraction(t, lower: lower, now: now)) {
                                // The model lines are on this chart, so they belong in its readout.
                                // Showing only S and W meant hovering a chart with five lines on it
                                // answered for two of them and left the rest to be guessed at.
                                // Hidden series are left out: the legend switched them off.
                                let each = models.compactMap { m -> String? in
                                    guard shown(m.label), let v = nearestSample(m.samples, to: t)?.v,
                                          v >= 0.005 else { return nil }
                                    return "\(m.label) \(Int((v * 100).rounded()))%"
                                }
                                chartCallout(
                                    (hasSession && shown("Session") ? "S \(Int(((selS?.v ?? 0) * 100).rounded()))%" : "")
                                    + (hasSession && shown("Session") && shown("Week") ? "  \u{00B7}  " : "")
                                    + (shown("Week") ? "W \(Int(((selW?.v ?? 0) * 100).rounded()))%" : ""),
                                    // The SAMPLE's own time, not the pointer's. These readings
                                    // come from nearestSample, which can be minutes away in a
                                    // sparse stretch, and labelling them with wherever the mouse
                                    // happened to be told the reader a value belonged to a moment
                                    // it did not.
                                    relTimeLabel((hasSession ? selS?.t : nil) ?? selW?.t ?? t, now: now), p,
                                    detail: each.isEmpty ? nil : each.joined(separator: "  \u{00B7}  "))
                            }
                    }
                }
                .chartYScale(domain: 0...1)
                .chartXScale(domain: lower...now)
                .chartYAxis { percentYAxis(p, style: ctx.style) }
                .chartXAxis { timeXAxis(lower, now, p, style: ctx.style) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let d: Date = plotValue(proxy, geo, pt, as: Date.self) else { selT = nil; return }
                    selT = d
                }
            }
            // The legend doubles as the switch: click a name to drop its line, click again to
            // bring it back. A hidden series fades rather than disappearing, so you can always
            // see what you turned off and how to get it back.
            // Every model in use gets an entry, so this can reach six. FlowLayout fills whatever
            // width the card gives it and wraps only when it has to.
            FlowLayout(spacing: 10, rowSpacing: 3) {
                ForEach(series, id: \.key) { item in
                    Button { ctx.onToggleSeries(item.key) } label: {
                        HStack(spacing: 4) {
                            // The swatch matches the STROKE, not just the colour. Session
                            // and Fable can land on nearly the same hue (Fable's family
                            // colour is clay, and clay is also the default accent), as can
                            // Week and Opus. Solid versus dashed tells them apart even
                            // when the colours do not.
                            LegendSwatch(colour: item.colour, dashed: item.derived,
                                         on: shown(item.key) && !item.gated)
                            Text(item.key).font(.system(size: 9.5)).foregroundStyle(p.sub).fixedSize()
                        }
                        // The fade stays, but it is no longer the only signal: a hollow
                        // swatch says "off" where a shade only says "quiet". A gated name is at
                        // 0.55, not 0.4: at 0.4 the names could hardly be read at all, and the
                        // hollow swatch already says they are unavailable.
                        .opacity(item.gated ? 0.55 : (shown(item.key) ? 1 : 0.45))
                        // Item 64: these rows hit-test about 12pt tall in a stack 3pt
                        // apart, so the pointer lands between two toggles as often as on
                        // one. A contiguous 18pt band per row fixes that without moving
                        // anything: the padding is inside the button's own label.
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).focusable(false)
                    .disabled(item.gated)
                    .help(item.gated ? "\(item.key) needs a window of a day or longer to draw" : "")
                    .accessibilityLabel(item.gated
                        ? "\(item.key), not drawn at this time window. Choose a day or longer to see it."
                        : "\(item.key), \(shown(item.key) ? "shown" : "hidden"). Click to toggle.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeInOut(duration: 0.15), value: ctx.hiddenSeries)
        }
    }
}

// MARK: - 8. By model

struct ByModelChart: View {
    let ctx: ChartCtx
    @State private var sel: Date?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.records.first?.date, now: now)
        let n = 14
        let rects = memo.value(ctx.dataKey) { modelStackRects(ctx.records, from: lower, to: now, buckets: n) }
        let families = Array(Set(rects.map(\.key))).sorted()
        // The legend shows the four BIGGEST families. Ranking by name and taking the first four
        // meant that with five models in play the omitted one was chosen alphabetically, so the
        // legend could leave out a heavier model than one it listed.
        let legendFamilies: [String] = {
            var tokens: [String: Double] = [:]
            for r in rects { tokens[r.key, default: 0] += (r.y1 - r.y0) }
            return families.sorted { (tokens[$0] ?? 0, $1) > (tokens[$1] ?? 0, $0) }.prefix(4).map { $0 }
        }()
        let colTop = rects.map(\.y1).max() ?? 0
        let total = rects.reduce(0) { $0 + ($1.y1 - $1.y0) }
        let selRects = sel.flatMap { d in rects.filter { $0.t0 <= d && $0.t1 >= d } } ?? []
        return VStack(alignment: .leading, spacing: 5) {
            if total == 0 {
                chartPlaceholder(ctx.emptyText("No usage in this window"), p, height: ctx.plotH)
            } else {
                Chart {
                    // Explicitly-bounded rectangles: BarMark stacking on a continuous Date scale draws
                    // nothing, and this way the stack order and bucket widths are exact.
                    ForEach(rects) { r in
                        RectangleMark(xStart: .value("t0", r.t0), xEnd: .value("t1", r.t1),
                                      yStart: .value("y0", r.y0), yEnd: .value("y1", r.y1))
                            .foregroundStyle(modelHue(r.key, p).opacity(sel == nil ? 0.9 : 0.5))
                    }
                    if let d = sel {
                        RuleMark(x: .value("t", d)).foregroundStyle(p.ink.opacity(0.2))
                            .hoverCallout(fraction: hoverFraction(d, lower: lower, now: now)) {
                                let txt = selRects.sorted { ($0.y1 - $0.y0) > ($1.y1 - $1.y0) }
                                    .map { "\($0.key) \(fmtTok(Int($0.y1 - $0.y0)))" }.joined(separator: "  ")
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
                .accessibilityLabel("Tokens by model")
                .accessibilityValue("\(fmtTok(Int(total))) tokens across \(families.count) models")
            }
            HStack(spacing: 8) {
                // Ranked by usage, not by name. `families` is a sorted SET, so taking the first
                // four dropped whichever family happened to sort last, which with five models
                // present meant the legend could omit a heavier one than it showed.
                ForEach(legendFamilies, id: \.self) { f in
                    HStack(spacing: 4) {
                        Circle().fill(modelHue(f, p)).frame(width: 5, height: 5)
                        Text(f).font(.system(size: 10)).foregroundStyle(p.sub).fixedSize()
                    }
                }
                Spacer(minLength: 4)
            }.padding(.leading, 26).padding(.trailing, 52)
        }
    }
}

// MARK: - 9. By project

struct ByProjectChart: View {
    let ctx: ChartCtx
    // The hovered project's NAME, not a copy of its row. A copy kept showing the old figure after
    // a data refresh, and once the ranking moved, the highlight (matched by rank) and the stat
    // line named two different projects. The row is looked up fresh from the current data on
    // every render, so a project that leaves the window simply stops being selected.
    @State private var selName: String?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let now = ctx.tick
        let lower = ctx.lower(ctx.records.first?.date, now: now)
        let rows = memo.value(ctx.dataKey) { topProjects(ctx.records, from: lower) }
        // The Settings gallery clips every preview tile at a fixed height, so it shows four rows.
        // Only the gallery: the real card shows every row whether or not hover is on.
        let shown = ctx.preview ? Array(rows.prefix(4)) : rows
        let sel = ctx.hover ? shown.first { $0.name == selName } : nil
        let total = shown.reduce(0) { $0 + $1.v }
        // In the gallery the stat line counts what the tile draws, so four bars never sit above
        // "across 5 projects" and a total that includes a fifth.
        let across = shown.count < rows.count
            ? "\u{00B7} top \(shown.count) of \(rows.count) projects"
            : "\u{00B7} across \(rows.count) project\(rows.count == 1 ? "" : "s")"
        return VStack(alignment: .leading, spacing: 5) {
            if rows.isEmpty {
                chartPlaceholder(ctx.emptyText("No usage in this window"), p, height: ctx.plotH)
            } else {
                // Plain rows, built the way ModelCapsChart and TopChatsChart are. As a Swift Charts bar
                // chart the longest bar's value label landed on top of its own bar and the last row
                // was cut in half by the fixed frame. A row is a name, a bar and a number in fixed
                // columns, so none of that can happen, and the card grows with the row count.
                let peak = max(1, shown.map(\.v).max() ?? 1)
                // No spacing between rows: each row carries half the old 7pt gap above and below
                // as padding inside its hit area, so the hover bands touch. With a gap between
                // them, moving down the list left every row for a moment and the stat line
                // flickered back to the total between each pair.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { r in
                        HStack(spacing: 8) {
                            // A Settings gallery tile can be as narrow as about 130pt inside (By model's
                            // legend takes the rest of that row), far narrower than the card. A row may
                            // never need more than that: when its minimum widths added up to 172pt the
                            // tile could not shrink, the whole Charts pane grew wider than its window
                            // and slid 22pt off both edges. So in a preview the name has no minimum,
                            // the bar's is small and the number's column is tight; the card keeps the
                            // roomier columns.
                            Text(r.name).font(.system(size: 11)).foregroundStyle(p.sub)
                                .lineLimit(1).truncationMode(.middle)
                                .frame(minWidth: ctx.preview ? 0 : 44, maxWidth: ctx.preview ? 64 : 80, alignment: .leading)
                                // In the narrow tile the name is served first, so it is the bar that
                                // gives way, down to its small minimum, before a name is cut.
                                .layoutPriority(ctx.preview ? 1 : 0)
                                .help(r.name)
                            HBar(pct: r.v / peak,
                                 color: ctx.accent.opacity(sel == nil || sel?.name == r.name ? 0.8 : 0.35),
                                 track: p.track, height: kRowBarHeight)
                                .frame(minWidth: ctx.preview ? 20 : 40)
                            Text(fmtTok(Int(r.v)))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundStyle(p.sub).monospacedDigit()
                                .frame(width: ctx.preview ? 36 : kRowValueWidth, alignment: .trailing)
                        }
                        .padding(.vertical, 3.5)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            guard ctx.hover else { return }
                            if inside { selName = r.name } else if selName == r.name { selName = nil }
                        }
                    }
                }
                // Take the outer half-gaps back, so the rows sit exactly where they did with a 7pt
                // spacing; the first and last hit bands just reach 3.5pt past the rows.
                .padding(.vertical, -3.5)
                // Take all the width on offer, as the Swift Charts version did. The gallery puts two
                // tiles in a row and shares the width by how much each wants; without this the
                // tile shrank to its minimum and its neighbour took the rest.
                .frame(maxWidth: .infinity, alignment: .leading)
                // Natural height (at least the base plot height), then the grip's boost as extra
                // space below. The drag-resize freeze assumes every chart grows by exactly the
                // boost; a min-height of plotH grew by less once the rows were taller than it.
                .frame(minHeight: kChartH, alignment: .top)
                .padding(.bottom, max(0, ctx.plotH - kChartH))
                .padding(.trailing, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Tokens by project")
                .accessibilityValue(shown.map { "\($0.name) \(fmtTok(Int($0.v)))" }.joined(separator: ", "))
            }
            statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(total)),
                     sel.map { "\u{00B7} \($0.name)" } ?? across, p)
        }
    }
}

// MARK: - 10. Cost per day

struct CostPerDayChart: View {
    let ctx: ChartCtx
    @State private var sel: CatValue?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let rows = memo.value(ctx.dataKey) { costPerDay(ctx.records, days: ctx.days) }
        let peak = rows.map(\.v).max() ?? 0
        let total = rows.reduce(0) { $0 + $1.v }
        return VStack(alignment: .leading, spacing: 5) {
            if peak == 0 {
                chartPlaceholder(ctx.emptyText("No spend in the last \(ctx.days) days"), p, height: ctx.plotH)
            } else {
                Chart {
                    ForEach(rows) { r in
                        BarMark(x: .value("day", r.name), y: .value("cost", r.v), width: .ratio(kBarFill))
                            .foregroundStyle(ctx.accent.opacity(sel == nil || sel?.id == r.id ? 0.85 : 0.35))
                            .cornerRadius(1.5)
                    }
                }
                .chartYAxis {
                    // Three labels, like the percent axes. Two give a reader the floor and the ceiling and
        // nothing to judge a value in between against.
        AxisMarks(position: .leading, values: [0, peak / 2, peak]) { v in
                        AxisGridLine().foregroundStyle(p.ink.opacity(v.as(Double.self) == 0 ? 0.14 : 0.07))
                        AxisValueLabel {
                            if let d = v.as(Double.self) {
                                Text(moneyAxisLabel(d)).font(.system(size: 9, weight: .medium, design: .monospaced))
                                    .foregroundStyle(p.sub).shadow(color: p.bg, radius: 1.5)
                            }
                        }
                    }
                }
                .chartXAxis { thinnedCatXAxis(rows.map(\.name), p, maxLabels: 7) }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let name: String = plotValue(proxy, geo, pt, as: String.self) else { sel = nil; return }
                    sel = rows.first { $0.name == name }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Cost per day")
                .accessibilityValue("About \(moneyCents(total)) over \(ctx.days) days")
            }
            statLine(sel.map { moneyCents($0.v) } ?? moneyCents(total),
                     sel.map { "· \($0.name)" } ?? "· last \(ctx.days) days", p)
        }
    }
}

// MARK: - 11. Hour of day

struct HourProfileChart: View {
    let ctx: ChartCtx
    @State private var sel: TokBucket?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        let rows = memo.value(ctx.dataKey) { hourOfDayProfile(ctx.records, days: ctx.days) }
        let peak = rows.map(\.v).max() ?? 0
        let busiest = rows.max { $0.v < $1.v }
        let thisHour = Calendar.current.component(.hour, from: Date())
        return VStack(alignment: .leading, spacing: 5) {
            if peak == 0 {
                chartPlaceholder(ctx.emptyText("No usage in the last \(ctx.days) days"), p, height: ctx.plotH)
            } else {
                Chart {
                    // Explicit bounds: a numeric x scale gives BarMark no step to infer, so it would
                    // render nothing at all.
                    ForEach(rows) { r in
                        RectangleMark(xStart: .value("h0", Double(r.id) - 0.38),
                                      xEnd: .value("h1", Double(r.id) + 0.38),
                                      yStart: .value("y0", 0.0), yEnd: .value("y1", r.v))
                            .foregroundStyle(ctx.accent.opacity(r.id == thisHour ? 1.0 : (sel == nil || sel?.id == r.id ? 0.7 : 0.3)))
                            .cornerRadius(1)
                    }
                }
                .chartXScale(domain: -0.5...23.5)
                .chartYScale(domain: 0...(peak * 1.1))
                .chartYAxis { tokenYAxis(peak, p, style: ctx.style) }
                .chartXAxis {
                    AxisMarks(values: [0.0, 6.0, 12.0, 18.0]) { v in
                        AxisGridLine().foregroundStyle(p.ink.opacity(0.06))
                        AxisValueLabel {
                            if let h = v.as(Double.self) {
                                Text(hourLabel(Int(h))).font(.system(size: 8.5, design: .monospaced)).foregroundStyle(p.faint)
                            }
                        }
                    }
                }
                .chartPlot()
                .transaction { $0.animation = nil }
                .frame(height: ctx.plotH)
                .hoverCatcher { pt, proxy, geo in
                    guard ctx.hover else { return }
                    guard let pt, let h: Double = plotValue(proxy, geo, pt, as: Double.self) else { sel = nil; return }
                    sel = rows.first { $0.id == Int(h.rounded()) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Usage by hour of day")
                .accessibilityValue("Busiest around \(hourLabel(busiest?.id ?? 0))")
            }
            statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(busiest?.v ?? 0)),
                     sel.map { "· avg at \(hourLabel($0.id))" } ?? "· avg at \(hourLabel(busiest?.id ?? 0)), peak hour", p)
        }
    }
}

// MARK: - 12. Activity heatmap

struct DayHeatmapChart: View {
    let ctx: ChartCtx
    @State private var sel: HeatCell?
    @State private var memo = ChartMemo()
    var body: some View {
        let p = ctx.p
        // Weekday labels repeat past 7 days, which would collide on the axis, so the grid is a week.
        let days = min(7, max(3, ctx.days))
        let cells = memo.value(ctx.dataKey) { heatCells(ctx.records, days: days) }
        let peak = cells.map(\.v).max() ?? 0
        let dayLabels = cells.filter { $0.hour == 0 }.map(\.dayLabel)
        return VStack(alignment: .leading, spacing: 5) {
            if peak == 0 {
                chartPlaceholder(ctx.emptyText("No usage in the last \(days) days"), p, height: ctx.plotH)
            } else {
                GeometryReader { geo in
                    let cols = 24, rows = days
                    let cw = geo.size.width / CGFloat(cols)
                    let ch = geo.size.height / CGFloat(rows)
                    ZStack(alignment: .topLeading) {
                        ForEach(cells) { c in
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(ctx.accent.opacity(c.v <= 0 ? 0.05 : 0.15 + 0.75 * (c.v / peak)))
                                .frame(width: max(1, cw - 1.5), height: max(1, ch - 1.5))
                                .offset(x: CGFloat(c.hour) * cw, y: CGFloat(c.dayIndex) * ch)
                                .overlay(alignment: .topLeading) {
                                    if sel?.id == c.id {
                                        RoundedRectangle(cornerRadius: 1.5).stroke(p.ink.opacity(0.6), lineWidth: 1)
                                            .frame(width: max(1, cw - 1.5), height: max(1, ch - 1.5))
                                            .offset(x: CGFloat(c.hour) * cw, y: CGFloat(c.dayIndex) * ch)
                                    }
                                }
                        }
                    }
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard ctx.hover else { return }
                        switch phase {
                        case .active(let pt):
                            let col = Int(pt.x / cw), row = Int(pt.y / ch)
                            sel = cells.first { $0.hour == col && $0.dayIndex == row }
                        case .ended: sel = nil
                        }
                    }
                }
                .frame(height: ctx.plotH)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Activity heatmap")
                .accessibilityValue("\(days) days by hour, busiest cell \(fmtTok(Int(peak))) tokens")
                HStack(spacing: 0) {
                    Text(dayLabels.first ?? "").font(.system(size: 8.5)).foregroundStyle(p.faint)
                    Spacer(minLength: 2)
                    Text("12p").font(.system(size: 8.5, design: .monospaced)).foregroundStyle(p.faint)
                    Spacer(minLength: 2)
                    Text(dayLabels.last ?? "").font(.system(size: 8.5)).foregroundStyle(p.faint)
                }
            }
            statLine(sel.map { fmtTok(Int($0.v)) } ?? fmtTok(Int(peak)),
                     sel.map { "· \($0.dayLabel) \(hourLabel($0.hour))" } ?? "· busiest hour, last \(days) days", p)
        }
    }
}

// MARK: - Shared axes

@AxisContentBuilder func tokenYAxis(_ peak: Double, _ p: Palette, style: ChartStyle) -> some AxisContent {
    if style != .minimal {
        AxisMarks(position: .leading, values: [0, peak]) { v in
            AxisGridLine().foregroundStyle(p.ink.opacity(v.as(Double.self) == 0 ? 0.14 : 0.07))
            AxisValueLabel {
                if let d = v.as(Double.self) {
                    Text(fmtTok(Int(d))).font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(p.sub).shadow(color: p.bg, radius: 1.5)
                }
            }
        }
    }
}

@AxisContentBuilder func percentYAxis(_ p: Palette, style: ChartStyle) -> some AxisContent {
    if style != .minimal {
        AxisMarks(position: .leading, values: [0, 0.5, 1.0]) { v in
            AxisGridLine().foregroundStyle(p.ink.opacity(v.as(Double.self) == 0 ? 0.14 : 0.07))
            AxisValueLabel {
                if let d = v.as(Double.self) {
                    // Rounded, like every other percent in the app. Truncating an axis label puts
                    // "49%" on a gridline drawn at 49.6, which is a tick that lies about where it is.
                    Text("\(Int((d * 100).rounded()))%").font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(p.sub).shadow(color: p.bg, radius: 1.5)
                }
            }
        }
    }
}

extension ChartContent {
    /// The hover callout, kept inside the chart's own bounds.
    ///
    /// Every chart used to pin its callout's LEADING edge to the hovered point and let it grow
    /// rightward, so hovering the right-hand half of any chart pushed the box past the card and the
    /// popover clipped it: the values you hovered to read were the ones you could not see. Two
    /// charts had a half-measure that flipped sides at the window's midpoint in TIME, which ignores
    /// how wide the box actually is and so still clipped whenever the box was wide.
    ///
    /// macOS 14 resolves this properly: Swift Charts measures the annotation and slides it back
    /// inside. `fraction` (0 at the window's start, 1 at now) drives the macOS 13 fallback, which is
    /// the old midpoint flip - imperfect, but the same behaviour that shipped before.
    /// `.chart` rather than `.plot` deliberately: the axis gutter is inside the card, so letting the
    /// box use it keeps more of the callout on screen.
    @ChartContentBuilder
    func hoverCallout<V: View>(fraction: Double, @ViewBuilder _ content: @escaping () -> V) -> some ChartContent {
        if #available(macOS 14.0, *) {
            self.annotation(position: .top, alignment: .leading, spacing: 2,
                            overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart)),
                            content: content)
        } else {
            self.annotation(position: .top, alignment: fraction > 0.5 ? .trailing : .leading,
                            spacing: 2, content: content)
        }
    }
}

extension View {
    /// Every Swift Charts plot in the app: transparent over the card's glass, and CLIPPED to its
    /// own plot area. Use this instead of writing chartPlotStyle by hand.
    ///
    /// The clip is the class-level guard, and it exists because Swift Charts does not clip marks to
    /// the x or y domain: a value outside the domain maps to a position outside the plot and is
    /// drawn there regardless. The week burndown trimmed to 6h did exactly that, painting its line
    /// and its pace diagonal four days' worth of plot width to the left, straight across the card
    /// (owner's screenshot). That particular bug is fixed at the source in BurndownChart, where it
    /// belongs; this makes sure the next one is a chart drawn wrong rather than a card drawn over.
    ///
    /// It clips MARKS only. Annotations, which is what hoverCallout is, are laid out against the
    /// chart rather than the plot and survive. That is why the clip is here and not on the chart's
    /// frame: on macOS 13 hoverCallout has no overflowResolution and may sit above the chart's top
    /// edge, so a frame-level clip would eat the callout on the oldest supported system.
    func chartPlot() -> some View { chartPlotStyle { $0.background(Color.clear).clipped() } }
}

/// Where a hovered date falls across the window, 0 to 1, for the callout's macOS 13 fallback.
func hoverFraction(_ t: Date, lower: Date, now: Date) -> Double {
    let span = now.timeIntervalSince(lower)
    guard span > 0 else { return 0 }
    return min(1, max(0, t.timeIntervalSince(lower) / span))
}

@AxisContentBuilder func timeXAxis(_ lower: Date, _ now: Date, _ p: Palette, style: ChartStyle) -> some AxisContent {
    if style != .minimal {
        AxisMarks(values: [lower, lower.addingTimeInterval(now.timeIntervalSince(lower) / 2)]) { v in
            AxisGridLine().foregroundStyle(p.ink.opacity(0.06))
            AxisValueLabel {
                if let d = v.as(Date.self) {
                    Text(relTimeLabel(d, now: now)).font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(p.sub).shadow(color: p.bg, radius: 1.5)
                }
            }
        }
    }
}

/// "12m" / "1h" / "6h" - the width of one bucket, for the volume caption.
func fmtDuration(_ s: TimeInterval) -> String {
    if s < 90 { return "\(max(1, Int(s.rounded())))s" }
    if s < 5400 { return "\(Int((s / 60).rounded()))m" }
    if s < 172800 { return "\(Int((s / 3600).rounded()))h" }
    return "\(Int((s / 86400).rounded()))d"
}
