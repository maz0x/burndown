#!/bin/bash
# Tests for the Foundation-pure chart-data helpers (Sources/ChartData.swift).
# Mirrors run-tests.sh: compile the self-contained logic file with the test harness into a throwaway binary.
set -euo pipefail
cd "$(dirname "$0")"

OUT="$(mktemp -d)/burndown-chartdata-tests"

echo "→ Building chart-data test binary (ChartData)"
# Aggregation.swift comes along for modelFamily() and UsageRecord.totalTokens, which the
# per-model chart series depends on.
swiftc -O -o "$OUT" Sources/PrivateFile.swift Sources/ChartData.swift Sources/Aggregation.swift Sources/SessionTitles.swift Sources/Pricing.swift Tests/chartdata/main.swift

echo "→ Running"
"$OUT"

# Source policy: every Swift Charts plot goes through chartPlot(), which clips it.
#
# Swift Charts draws marks that fall outside the declared domain at extrapolated positions,
# OUTSIDE the plot, over whatever is next to them. That is not hypothetical: the week burndown
# trimmed to 6h painted its line and pace diagonal across the whole card. The clip lives in one
# shared modifier so a new chart cannot forget it, and this check is what keeps that true.
echo "→ Checking every chart plot is clipped"
# The directory is a variable so this gate can be proven non-vacuous: point CUB_CHART_SRC at a
# scratch copy of Sources carrying one unclipped Chart and the run must FAIL. Defaults to the
# real tree, so a normal run is unchanged.
CHART_SRC="${CUB_CHART_SRC:-Sources}"
# Trailing comments are stripped before the match rather than filtering whole doc-comment lines.
# Filtering on "///" cut both ways: real code that happened to sit on a line ending in a doc
# comment was excused, and a line that only NAMED chartPlotStyle in prose still had to be excused
# by hand. Strip from the first "//" and judge what is left.
BARE=$(grep -n "chartPlotStyle" "$CHART_SRC"/*.swift \
       | awk '{ code=$0; sub(/^[^:]*:[0-9]+:/, "", code); sub(/\/\/.*$/, "", code);
                if (code ~ /chartPlotStyle/) print }' \
       | grep -v "func chartPlot()" || true)
if [ -n "$BARE" ]; then
    echo "FAIL: chartPlotStyle used directly; use .chartPlot() so the plot is clipped:"
    echo "$BARE"
    exit 1
fi
# Counted across ALL of Sources, not just the chart files: this check found the Insights window's
# daily-tokens chart, which had been drawing unclipped for as long as it has existed.
#
# The pattern matches Chart followed by "{" OR "(", so the initialiser forms count too:
# `Chart(rows) {`, `Chart(data, id: \.id) {` and `Chart(rows, id: \.day) {` were all invisible to
# the old `^ *Chart {`, which only saw the bare trailing-closure form on its own line. The leading
# class keeps it from matching inside a longer name (MonitorChart(, TopChatsChart(), and whole
# comment lines are dropped so a Chart named in prose is not counted as one drawn.
CHARTS=$(grep -hE '(^|[^A-Za-z0-9_.])Chart[[:space:]]*[({]' "$CHART_SRC"/*.swift \
         | grep -vE '^[[:space:]]*//' | wc -l | tr -d ' ' || true)
PLOTS=$(grep -h "\.chartPlot()" "$CHART_SRC"/*.swift | grep -v "func chartPlot()" | wc -l | tr -d ' ' || true)
if [ "$CHARTS" -ne "$PLOTS" ]; then
    echo "FAIL: $CHARTS Chart bodies but $PLOTS clipped plots. Every Chart needs .chartPlot()."
    exit 1
fi
echo "✓ $CHARTS chart plots, all clipped"

# Source policy: a chart that is not redrawn when the burn rate or the live chats move must not
# draw from them.
#
# ChartBodyView skips redrawing a chart whose inputs are unchanged (see its Equatable). Two inputs
# change every couple of seconds while a chat is writing: the burn-rate samples with the live rate,
# and the list of live chats. They are compared only for the charts ChartKind.readsBurnRate and
# readsLiveChats name, so that every other chart can sit still. If another chart starts reading
# one of them it would be left showing a stale value, and this is what catches that.
echo "→ Checking which charts read the fast-moving inputs"
STRAY=$(awk '
  /^(private |fileprivate )?struct [A-Za-z0-9_]+/ {
      for (i = 1; i <= NF; i++) if ($i == "struct") { name = $(i + 1); sub(/[:{<(].*$/, "", name) }
  }
  { code = $0; sub(/\/\/.*$/, "", code)
    if (code ~ /ctx\.(burnSamples|currentRate)/ && name != "BurnRateChart" && name != "BurnHistogramChart")
        print FILENAME ":" FNR ": " name " reads the burn rate"
    if (code ~ /ctx\.(activeStreams|truncation)/ && name != "TopChatsChart")
        print FILENAME ":" FNR ": " name " reads the live chats"
  }' "$CHART_SRC"/ChartViews.swift "$CHART_SRC"/ChartViews2.swift || true)
if [ -n "$STRAY" ]; then
    echo "FAIL: a chart reads an input it is not redrawn for. Add its kind to readsBurnRate or readsLiveChats:"
    echo "$STRAY"
    exit 1
fi
# The same for the real clock: a chart that reads it is drawn on every render (ChartKind.readsWallClock),
# and a chart that is NOT on that list must not read it, or it would be left showing an old time.
CLOCKED=$(awk '
  /^(private |fileprivate )?struct [A-Za-z0-9_]+/ {
      for (i = 1; i <= NF; i++) if ($i == "struct") { name = $(i + 1); sub(/[:{<(].*$/, "", name) }
  }
  { code = $0; sub(/\/\/.*$/, "", code)
    if (code ~ /Date\(\)|shortClock\(|weekLeftString\(/ && name != "ChartCtx" && name != "BurndownChart" \
        && name != "HourProfileChart" && name != "WeekdayProfileChart" && name != "SessionBlocksChart")
        print FILENAME ":" FNR ": " name " reads the real clock"
  }' "$CHART_SRC"/ChartViews.swift "$CHART_SRC"/ChartViews2.swift || true)
if [ -n "$CLOCKED" ]; then
    echo "FAIL: a chart reads the real clock but may be skipped. Add its kind to readsWallClock:"
    echo "$CLOCKED"
    exit 1
fi
# And the kinds those lists name are exactly the kinds drawn by those charts. The dispatch in
# ChartBodyView is read as "kind chart" pairs; a case and its chart may sit on different lines.
PAIRS=$(awk '/^struct ChartBodyView/ { on = 1 } on && /^}/ { on = 0 }
  on { line = $0
       if (match(line, /case \.[A-Za-z]+:/)) { kind = substr(line, RSTART + 6, RLENGTH - 7) }
       if (match(line, /[A-Z][A-Za-z0-9]*Chart\(/)) print kind " " substr(line, RSTART, RLENGTH - 1) }' "$CHART_SRC"/ChartViews.swift || true)
kinds_for() { echo "$PAIRS" | awk -v want="$1" 'BEGIN { n = split(want, w, " "); for (i = 1; i <= n; i++) ok[w[i]] = 1 } ok[$2] { print $1 }' | sort | tr '\n' ' '; }
list_of() { awk -v name="$1" 'index($0, "var " name ": Bool") { on = 1 } on { print } on && /}/ { on = 0 }' "$CHART_SRC"/ChartViews.swift \
            | grep -oE '== \.[A-Za-z]+' | sed -E 's/^== \.//' | sort | tr '\n' ' ' || true; }
RATE_KINDS=$(kinds_for "BurnRateChart BurnHistogramChart"); RATE_LIST=$(list_of readsBurnRate)
CHAT_KINDS=$(kinds_for "TopChatsChart"); CHAT_LIST=$(list_of readsLiveChats)
CLOCK_KINDS=$(kinds_for "BurndownChart HourProfileChart WeekdayProfileChart SessionBlocksChart"); CLOCK_LIST=$(list_of readsWallClock)
if [ -z "$RATE_KINDS" ] || [ "$RATE_KINDS" != "$RATE_LIST" ] || [ -z "$CHAT_KINDS" ] || [ "$CHAT_KINDS" != "$CHAT_LIST" ] \
   || [ -z "$CLOCK_KINDS" ] || [ "$CLOCK_KINDS" != "$CLOCK_LIST" ]; then
    echo "FAIL: the kinds drawn by those charts and the lists that say so disagree:"
    echo "  burn rate: drawn by [ $RATE_KINDS] listed [ $RATE_LIST]"
    echo "  live chats: drawn by [ $CHAT_KINDS] listed [ $CHAT_LIST]"
    echo "  real clock: drawn by [ $CLOCK_KINDS] listed [ $CLOCK_LIST]"
    exit 1
fi
echo "✓ burn rate read by [ $RATE_KINDS], live chats by [ $CHAT_KINDS], the real clock by [ $CLOCK_KINDS], and by no other chart"
