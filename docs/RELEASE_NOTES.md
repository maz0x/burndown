# What's new in Burndown

## 0.9.13

Burndown was using more of the Mac than a menu bar app should while Claude was working. This
release is about that, plus a few small fixes to what the card and the Insights window show.
Everything else shows exactly what it did before, and we checked it record by record against the
previous version.

### Lighter on your Mac

- **Far less processor time while a chat runs.** Every two seconds, Burndown listed every Claude
  Code log file on the Mac, twice, and then added up the whole week again from the beginning.
  With thousands of log files, that kept about a quarter of a processor core busy for as long as
  a chat was running. Burndown now asks macOS to tell it which files changed, and redoes its
  sums only when something did. Measured on a Mac with 5,900 log files and several chats
  running: the previous version used about 15% of one processor core, and this one uses about 1%
  to 4%, depending on how much Claude is writing. About half of what is left is redrawing the
  menu bar item as the live rate moves.
- **An open card no longer keeps the processor busy.** While the card was open, Burndown worked
  out the seven-day cost bars again on every refresh by asking the calendar which day each
  record in the history belonged to, about 160,000 of them, every two seconds while a chat was
  writing. It now uses a short table of day boundaries, and it does not redraw a chart when
  nothing in it has changed. Measured with the card open and three chats writing: the previous
  version used between 56% and 72% of one processor core, and this one uses about 8%. With the
  card open and nothing writing, it went from about 2% to 4% down to about 1.6%. The card looks
  exactly as it did, which was checked pixel by pixel. Memory with the card open is as before:
  it moves between about 150 MB and 430 MB while the charts redraw, because macOS itself uses
  that memory to draw charts, and it returns to the usual level when the card closes.
- **Less memory while it sits in the menu bar.** With the card closed, most of what Burndown
  kept in memory was your usage history, and it was held twice. Both copies are now stored far
  more compactly. Measured on the installed app with the card closed, one version after the
  other on a Mac with 5,500 chats and 130,000 usage records in the last 90 days: it rested at
  about 84 MB before this change and rests at about 53 to 66 MB after it. Both rise for a few
  seconds now and then, to about 130 MB before and about 120 MB after. Every number Burndown
  shows is the same as before. How much history is kept follows the Day span setting: in a test
  copy set to 30 days instead of 90, the same Mac settled at about 41 MB.
- **No more runaway memory in the background.** When macOS slowed Burndown down in the
  background, its two-second checks could queue up faster than they finished, and memory grew
  until the queue cleared. On one Mac, it reached 5.2 GB. A check now never starts while the
  previous one is still running.
- **Launching and the first Insights scan need less memory.** Large log files are read in pieces
  instead of all at once. The peak at launch dropped from about 530 MB to between 150 and 210
  MB. Launching straight into the Insights window, measured on the same copy of the logs, peaked
  at about 1.3 GB before and about 520 MB now. Much of what is left there is macOS drawing the
  charts.
- **An old chat you rename is no longer read again every two seconds.** A log file that had been
  touched in the last week, but whose usage was older than the history Burndown keeps, was read
  in full on every refresh. It is now read once.
- **An expired sign-in is no longer retried three times a minute.** When Burndown could not
  renew the saved sign-in, it kept retrying the same expired one every 20 seconds. It now waits
  (an hour for a sign-in the service has rejected, five minutes before looking at Claude Code's
  again) and still tries at once when you sign in again or ask for a refresh yourself. Opening
  Burndown's card also looks for Claude Code's sign-in again straight away.
- **The live tokens-per-minute figure reads each line once.** When Claude wrote to a log at the
  very moment Burndown was reading it, a few tokens could be counted twice in the live rate, or
  a half-written line could be missed. Burndown now reads only complete lines and picks up the
  rest on its next look. Totals were never affected.

### Small fixes

- **The Last 7 days bars move on at midnight.** After a night with no new usage, the bars on
  the card still ended on yesterday until Claude was used again, so yesterday's usage sat in the
  highlighted bar meant for today. They now follow the calendar.
- **The card no longer says there is no usage while it is still reading.** For about a minute
  after Burndown starts, the history charts on the card had nothing to draw yet and said "No
  chat activity" or "No usage". They now say "Reading your usage history" until the first read
  is done.
- **Insights keeps its margins at larger text sizes.** In a narrow Insights window at 110% text
  size or more, the export buttons at the bottom were wider than the window itself, and the
  whole page lost its margins: the icons beside the advice lines were cut in half at the left
  edge. The export columns now narrow to fit.
- **The text size control in Insights no longer hides a number.** It floated over the top-right
  corner of the window, so when the page was scrolled, it sat on top of the cost column, and one
  row's dollar amount was always hidden behind it. It now sits in the Insights header and
  scrolls away with the page.
- **No more "Other 0" row in Insights.** Under Current session, a few log entries naming no
  known model and carrying no usage showed up as an "Other" row reading 0. Rows with no usage
  are now left out.

## 0.9.12

This release comes out of an outside review of the whole app. Every finding was checked against
the code before anything changed, and then everything that changed was reviewed again. That
second pass found the two most important fixes here: one about privacy, one about memory. It is
mostly fixes, with two new things: a reader window for What's new and Privacy, and a side by side
layout in Insights.

### Privacy

- **Burndown no longer looks at Claude Code's saved sign-in unless you asked it to.** Burndown
  promises to read the sign-in Claude Code keeps on your Mac only after you choose "Use my Claude
  Code sign-in". One code path did not keep that promise: when Burndown could not find your plan
  name in Claude Code's own account file, it read that saved sign-in to look up the plan name, both
  at launch and whenever the Account window opened. Only the plan name was used. The sign-in was
  never stored, logged or sent anywhere. It still should not have been read, and now it is not.
  If you never gave that consent, the one thing you may notice is a missing plan name until you
  sign in.

### Memory

- **Launching no longer spikes memory.** While reading your Claude Code logs, Burndown held on to
  every file it had read until the whole pass was finished. On a large log folder that added up to
  about 7.7 GB at the peak (measured on a 7.8 GB folder). It now lets go of each file as it moves
  to the next one, and the same scan peaks at about 0.35 GB. The first scan the Insights window
  ever makes dropped from about 10.8 GB to about 0.35 GB. Nothing got slower.

### Insights

- **The same logs now always give the same totals.** When a conversation was resumed, Claude Code
  copied part of it into a new log file, and which copy Burndown kept depended on an order that
  changed from launch to launch. Totals and the number of chats could shift slightly between two
  launches with nothing new in the logs. The order is now fixed, so the original conversation
  keeps its history and a resumed one counts only what is new.
- **The recap line stops repeating the numbers under it.** It used to spell out the tokens, the
  cost and the top model, which the three large figures directly below already show. It now says
  what they do not: how many days you were active, your top project and your busiest day.
- **Biggest chats and By project sit side by side** when the window is wide enough, instead of
  two full-width lists with very long bars. On a narrow window or at a large text size, they
  stack as before.
- **Budget and Export are in cards** like every other section, and the By model bars use each
  model's own colour, the same colours as the charts on the card.

### The card and its charts

- **By project is readable again.** The longest bar's number was drawn on top of the bar, and the
  last row was cut in half. It is now plain rows: name, bar, number.
- **The pace caption shows the whole sentence.** "at this pace the session limit arrives 3h..."
  was cut off before "before the reset", which changed its meaning. It now wraps onto a second
  line.
- **Hour of day** reads "avg at 2p, peak hour" instead of being cut off when it was the last
  chart on the card.
- **Model limits explains its dot in plain words.** The caption "dot = binding cap" was jargon
  and was cut off as well. A line under the rows now says what the dot marks: the tightest limit
  right now.
- The model names that are greyed out on a time window shorter than a day are easier to read.

### Windows

- **What's new and Privacy open inside Burndown.** The two links in the About window used to
  hand a file to whatever app opens Markdown on your Mac, which for many people is a code editor.
  They now open in a small reader window of Burndown's own.
- **Welcome is honest about "Use my Claude Code sign-in".** Newer versions of Claude Code no
  longer save a sign-in Burndown can read, so that button often cannot work, and it no longer
  says "Nothing new to approve". If it does fail, Burndown now switches live mode back off
  instead of leaving it on with nothing behind it.
- **Closing the About or Account window now really closes it.** Both kept updating in the
  background after they were closed.
- **The colour palette menu shows each palette's colours** beside its name.
- The two older widget styles are named "Twin tanks" and "Pills", without "(legacy)".

### Site and docs

- The site said the status line has six segments; it has seven. Two places said exports are
  saved to Downloads; they are saved wherever you choose. The FAQ now covers Pro, Max and Ultra.
- The dark hero picture had a bright box in its menu bar, and the card's pointer aimed at empty
  space instead of the icon. Both are fixed.

## 0.9.11

Two things in this release. Burndown asked Claude for your limits far more often than you told it
to, and that is fixed. And plans with a weekly limit and no five-hour session (verified Ultra) got
a full pass: an alert they were missing, and everything that still talked about a session that is
not there.

### Fetching your limits

- **"Refresh every" now means what it says.** With Smart refresh on, the app speeds up to a
  2 second beat while tokens are flowing, and every beat also asked Claude's usage service for your
  limits. The only brake was a fixed 20 seconds, so a "1m" setting was really a 20 second poll
  whenever a chat was running. The service rate limits that: on the machine where this was
  measured, about one request in seven was refused, which is where the "Limited" badge came from.
  Your limits are now fetched no more often than the interval you chose (and never more often than
  every 20 seconds). The fast beat still drives the local readings: burn rate, tokens and cost.
- **A refused request no longer adds a request.** After a rate limit the app waits 30, 60, then
  120 seconds, as before, but the retry now takes the place of the next regular fetch instead of
  going out on top of it, and it never comes sooner than your interval.
- **Opening the Account window, and starting the app, no longer force an extra fetch.** Clicking
  the LIVE badge is still an immediate refresh.

### Alerts

- **New: an alert for models with their own weekly limit.** Alerts knew Session, Weekly, Opus and
  Sonnet by name. The limit many accounts really have now is a different one (Fable, today), and
  nothing warned as it filled. "Model limits" in Settings, Alerts covers every model your plan
  caps separately, at 75, 90 or 95 percent and again at 100. It is on at 90% wherever alerts are
  on.
- **Alert levels that can never fire say so.** Session and Forecast have nothing to watch on a
  plan with no session limit, and Claude no longer reports the separate Opus and Sonnet numbers
  for most accounts. Those rows are greyed out with the reason, instead of offering a level that
  would sit there silently.
- **The model nudge in Insights works again.** It only looked at Opus and Sonnet, so it could not
  appear on an account that reports neither. It now also speaks up when a separately capped model
  passes 75%.

### Plans with no session limit

- **The Terminal Gauge shows the week.** It printed an empty bar and "0% session". It now leads
  with the week: bar, percentage and time to the weekly reset. An installed gauge updates itself
  the next time Burndown starts; there is nothing to reinstall. A new optional segment, `caps`,
  prints each separately capped model ("Fable 63%").
- **The JSON contract can tell "no session" from "0%".** `sessionLimitAbsent` is `true` on these
  plans, and `modelLimits` lists every separately capped model. Both are additions; nothing a
  script already reads has changed.
- **"Session + week %" stops drawing a session that is not there.** The chart drew a flat Session
  line at 0% and listed Session in its legend. It now draws the week and the models and is titled
  "Week %", in the card and in the chart gallery. The Pace chart drops its empty Session strip.
- **Settings stops offering things the card cannot show.** Greyed out, each with its reason:
  "Menu bar shows" (it is always the week), the four Session switches in Settings, Popover
  (Estimated cost, Token rate, Time ring, Forecast line), the Session row in the sections list,
  and Session burndown in the chart gallery.
- **Insights no longer counts "sessions left"** in its weekly pacing line, and the usage history
  (and its CSV export) no longer records a session series of zeros.
- **A leftover two-number menu bar style is replaced.** The seven styles built to show session and
  week together cannot draw a plan with one number. If one was still selected from before the plan
  changed, the menu bar switches to the default style.

### Everywhere

- **"Time to reset" (Settings, Menu Bar) is greyed out on icons that never show it.** It only ever
  worked on Hearth, Burnfront and Flame; on every other icon the switch silently did nothing.
- **The "S46 W13" number format is gone from the picker.** It had been offered since the first
  build and no icon ever drew it: choosing it gave the same menu bar as the percent sign.

Cards on plans with both limits look exactly as they did.

## 0.9.10

One change, for plans with a weekly limit and no five-hour session (verified Ultra).

- **The week's time left is written out again.** 0.9.9 gave these plans a new layout: the week as
  one large number with a small countdown ring beside it, and the plain "1d 18h left" text beside
  THIS WEEK was dropped because the ring said the same thing. In use the ring did not read as "time
  left in the week": it is small, it carries no label, and the words people looked for were gone.
  The week is back to the row every other plan has, with the percentage, its bar, and the time
  left in plain text beside the heading. The session gauge still does not appear on these plans,
  and the menu bar still shows the weekly percent.

Pro and Max cards are unchanged.

## 0.9.9

The whole card was reworked around three complaints that turned out to be load-bearing: resizing
fought the cursor, charts could draw outside their own boxes, and half the app's chats were called
"Untitled chat".

### Resizing that follows your hand

- **The card now resizes at full speed and tracks the cursor exactly.** The menu card used to live
  in a macOS popover, which re-centers itself, slides along with a drag, and animates back to its
  anchor, all at once. It now lives in a plain panel pinned at its top-left corner, so the corner
  grip moves the edge you are holding and nothing else. Measured before and after: a drag that ran
  at about 11 frames a second now runs at 60.
- **While you drag, charts stretch; when you pause or let go, they redraw sharp.** Redrawing six
  charts sixty times a second is beyond the chart engine, so during movement the card stretches
  them like a photo, and the moment your hand stops, even mid-drag, it lays them out for real at
  the current size. You can hold the grip, sweep, pause to inspect, and keep going.
- **The little pointer is back.** The menu card grew a peak on its top edge, cut into the glass
  itself, aimed at the Burndown icon even when the card is pushed sideways by a screen edge. The
  floating card has none, so the two no longer look like twins.
- **The floating card stopped wearing an old shadow.** A transparent window's shadow is only
  recomputed when the app asks, and nothing asked, so a long-lived floating card dragged around
  the shadow of an older, taller self: a pale ledge under its corners. It now refreshes whenever
  the card is shown, changes size, or changes its transparency settings.

### Charts that stay inside their boxes

- **No chart can draw outside its own plot any more.** The chart engine does not clip lines to the
  time range you ask for, so a trimmed week burndown drew its older half across the card and out of
  the window. Every one of the app's chart plots is now clipped, a test fails the build if a new
  chart forgets, and the burndown charts hand the plot only what is visible, entering at the right
  height at the left edge.
- **Peaks are no longer beheaded.** The burn rate chart picked its ceiling from the 97th percentile
  of readings and its menu of ceilings stopped at 1.8M, so a real 2.2M/min peak drew as a flat
  plateau at 600k while the hover readout told the truth. The ceiling now always covers the real
  maximum, with no upper limit.
- **Hover readouts stay readable.** The floating value box used to run off the right edge of the
  card exactly when you hovered the newest data. It now stays inside the plot on every chart.
- **Each chart gets its own time window.** A quiet control on each chart's title row picks that
  chart's window, from 30 minutes to everything, including trimming the burndown charts to their
  recent stretch. Charts follow the global Settings choice until you change one, and can be handed
  back with "Follow settings".
- **Models stopped vanishing from the Session + week legend.** Any window under a day used to drop
  the per-model lines and their legend entries with them, so on the default one-hour window your
  main model was simply absent. The entries now stay, dimmed, and say what they need.

### Chats with names

- **"Untitled chat" is mostly gone.** Two causes, both fixed. A chat is scanned the moment it
  starts spending, usually before Claude Code writes its title, and that placeholder was stored
  as if it were the real name and never looked at again, in two separate caches. Placeholders are
  now provisional everywhere and the real title replaces them when it lands. And the many logs
  written by Claude Code's own subagents have no title by nature; they are now named after the
  conversation that spawned them, as "Agent" plus its title, and roll up together.
- **Rename any chat where you see it.** A clear Rename button appears when you hover a chat row,
  in Top chats, in the burning-now list, and in Insights, all writing to the same store. It used
  to be a tiny unlabeled pencil in one list only.

### Live numbers that explain themselves

- **Clicking LIVE always answers.** The badge's dot pulses on your click again, and if Claude's
  service asks the app to slow down, the badge now says Limited and its tooltip says when it will
  retry, instead of silently counting the age of the numbers upward. The pause is capped at two
  minutes and retries itself the moment it ends; it used to reach eight silent minutes.
- **Buttons in the card work reliably.** The new panel window type quietly refused clicks to
  buttons while letting drags through, the worst kind of half-broken. Fixed at the window level.

### Updates, grown up

- **Choose how often Burndown checks**: every launch, once a day, once a week, or only when you
  ask.
- **Choose what happens when one is found**: a notification with What's new and Install now
  buttons, or fully automatic download and install, which waits politely while chats are burning.
- **Release notes are finally shown.** The app always downloaded them with every check and showed
  them to no one. They now render in Settings under What's new.
- Update notifications respect quiet hours and re-announce once the quiet ends.

### Plans with weekly limits only

- **Ultra accounts no longer show a phantom session.** On October 30 Anthropic renamed Max 20x to
  Ultra and removed the five-hour limit for verified Ultra accounts; only the weekly limit and the
  separate weekly Fable cap remain. Claude's usage service now reports no session window for those
  accounts, and Burndown used to keep showing the last one it had ever seen, frozen at whatever it
  read, including "over limit" while Claude worked fine. The app now understands "this plan has no
  session limit" as a state of its own: the week becomes the main ring and menu bar number, the
  session gauge and its "5-hour" wording disappear, the "over" pill can only come from a real
  limit, and the cache can never bring an old session back. Pro, Max and Team keep today's layout.
- **Where the week went.** For those accounts the week section gains one quiet row showing how
  much of the week went to Claude Code, Chats and Cowork, the same split claude.ai shows.
- **Plan names follow Anthropic's.** Max 20x reads Ultra and Max 5x reads Max, in the menu bar
  title, the Account window and the edge-dock widget, which also drops its Session slot on
  weekly-only plans across every style and orientation.

### Sign-in and the Developer API, told straight

- **"Use my Claude Code sign-in" says why it fails.** Current Claude Code versions still write
  their Keychain entry but leave the token fields empty, so the borrowed sign-in silently landed
  on estimates while claiming no Claude Code sign-in existed. It now names the cause and points at
  Sign in with Claude, which keeps working.
- **The Developer API panel stops sending people to a page they don't have.** Anthropic serves
  spend reports only to Console organizations; a one-person Individual Org has no Admin keys page
  at all, and even an organization-scoped personal key is refused. The panel, the key message and
  the error texts now explain that Settings, Organization in the Console offers a conversion, and
  that an Admin key can manage the whole org, so give it an expiry.
- **The Developer API figure is honest about its date.** Anthropic's cost report never includes
  the current day, so the old "today" number was always zero. It now shows the last complete day,
  labelled as yesterday, and the first-of-month request no longer fails.

### Smaller things worth knowing

- "Chats burning now" is a real section you can drag anywhere in the popover's order.
- The chart panel runs flush to the card's bottom edge, one surface, one corner.
- The LIVE badge's tooltip wraps instead of running off both edges of the card.
- The right-click menu no longer opens with its first row hidden behind a scroll arrow.
- The About window stopped drawing a focus ring around the version number.
- The website gained a proper privacy page, the same document the app shows.

## 0.9.8

- **Burndown no longer sits on a CPU core in the background.** If you have a lot of Claude Code
  history, the part of Burndown that reads your local logs was redoing work it had already done. It
  keeps a cache of what it has already counted, but two of its own scans wanted different amounts of
  history, and each one threw away what the other still needed. The quick scan runs every couple of
  seconds, so the deeper scan spent its life rebuilding a cache that was about to be discarded
  again. Measured on a 1.7 GB folder of logs, that was 162 MB of re-reading every two seconds and
  1.22 GB every ten minutes, none of it producing a different answer. The cache now keeps whatever
  the deepest scan needs, so a shallow scan cannot throw away a deep scan's work. The same numbers
  reach the screen for a small fraction of the effort: on the machine this was found on, a pegged
  core became almost nothing, and memory settled from about 800 MB to about 250 MB.
- **The deep scan can no longer start twice at once.** It runs on a ten minute timer, but the Day
  span setting and the LIVE button fire it too, and it had nothing to stop a second copy starting on
  top of one already running. The other two scans already had that guard.

## 0.9.7

- **Burndown stops asking macOS for permission every time.** If your Mac ever refused to open it
  and offered to move it to the Trash, that was macOS reacting to a downloaded copy it cannot
  verify, not a fault in the app. The button it puts in front of you deletes your install, which is
  a poor thing to have highlighted. Burndown now clears that mark from itself each time it starts,
  so once you have let it open, it stops happening. Updates were never affected: the installer has
  always cleared the mark on the copy it puts in place.
- **The README now answers "it will not open" directly**, in the words you would search for, and
  tells you to press Cancel rather than the button macOS highlights.

## 0.9.6

Three reviews of the whole app, run back to back: one through every calculation it makes, one
through the parts that had never been examined at all, and one through the design of the card.
184 findings. All but four are here. What that means in practice:

### The numbers are right now

- **Insights was counting a lot of your usage twice.** When you resume a conversation, Claude Code
  starts a new log and copies the earlier part of the chat into it. Burndown was adding up both
  copies. On a heavy machine more than half of all the rows turned out to be copies, which meant
  Insights could overstate tokens by about two and a half times and estimated spend by nearly three
  (dollars come off worse because the duplicated rows lean toward the expensive models). The menu
  bar card was always right, which is why the two could disagree about the same day.
- **"Biggest chats, 7 days" was showing a chat's whole lifetime.** If you sent one message
  yesterday to a conversation from months ago, its entire history counted as this week. The same
  fault was in "By project" and in the exports.
- **"7 days" now means seven days.** The summary used to say "7 days" and then, correctly, "across
  8 days", because the window was counted in hours and almost always clipped an eighth day.
- **Older Opus models were priced at a third of their real rate**, because the price list was
  matching against a name those models never actually use.
- **A forecast could quietly draw its "current pace" across a month of history** when the last hour
  was too quiet to read, and present that as a countdown.
- **A budget just after midnight could announce you were about to blow it.** One minute past twelve
  is a fraction of a percent of the day, so a single message was scaled up enormously. Weekly
  budgets also followed a rolling seven days rather than the week Claude actually resets.
- **Timestamps written in a different time zone were read as if they were yours**, which could move
  an evening's work onto the wrong day.
- **Averages, percentages and rounding now agree with each other.** The burn average was pulled
  toward busy moments because it counted samples rather than time. "Used" and "left" were rounded
  separately, so they could add up to 101. Sessions-left rounded up, promising a session that was
  not there. A run-out time on another day showed the hour but dropped the minutes.
- **The day charts no longer merge two days into one bar** when a month boundary falls inside the
  window, and the hour and weekday profiles no longer count a half day as a whole one.

### It behaves properly

- **Only one Burndown runs at a time.** Nothing stopped a second copy starting, so you could end up
  with two identical icons in the menu bar, both polling, with no way to tell which one a click
  would reach. Opening it again now brings the running one forward.
- **Two crashes are fixed.** A chat whose first message mentioned a slash-command tag could take the
  app down while it worked out that chat's name. So could a log written while the Mac's clock was
  wrong.
- **The runaway-burn alert no longer cries wolf.** It learned "your normal rate" from samples taken
  whether or not anything was running, so a quiet minute convinced it your normal was zero and the
  next reply looked infinitely faster than normal. It now learns only from real activity, waits
  until it has seen enough, and will not quietly accept a runaway as the new normal.
- **A threshold alert now re-arms if your reset time moves earlier.** It only noticed the clock
  moving forward, so a correction the other way left alerts silently switched off for that window.
- **Chat names, and the app's memory of them, are no longer lost to a race.** Two parts of the app
  could overwrite each other's work, and a save could write the version from just before the change
  that triggered it.
- **Opening Insights twice in quick succession no longer starts two full scans.**
- **The app gives memory back.** Opening Insights once held your whole history for the rest of the
  session; a widget switched off kept running invisibly; the file tracker never forgot logs that had
  been deleted.

### You can use it without a mouse

- **Every segmented control in Settings was invisible to VoiceOver.** It read the options aloud but
  gave no way to choose one and never said which was selected. They are real buttons now.
- **Renaming a chat is reachable**, where before it needed a hover and a click on a pencil that only
  appears on hover.
- **The seven-day bars, the by-model section and the loading indicator** now describe themselves.
- **Reduce Motion is honoured** by the Insights loading animation.
- **The small info marks are easier to hit**, without moving anything on screen.

### Privacy and safety

- **Files holding your sign-in token, account details and chat names are private from the instant
  they are created**, rather than a moment later.
- **The updater only accepts downloads from GitHub**, and checks versions properly, so a test build
  can no longer look newer than a real one and a half-finished install is rolled back rather than
  left in place.
- **Exports cannot carry surprises.** A conversation named like a spreadsheet formula is no longer
  written in a form a spreadsheet would run, and a name written like a link is no longer turned into
  a working link in the report.
- **A screenshot or test run can no longer write into your real settings**, which previously could
  suppress a genuine alert or move a real timestamp.

### The card and the charts

- **The card reads as one thing.** Rates were written three different ways, headings came in four
  sizes, and a session under half a percent showed "0%" above a line reading two dollars a minute.
  There is one grammar now, and "<1" where "0" would be a lie.
- **A weekly limit's percentage matches the colour of its own bar** instead of borrowing another
  measurement's colour.
- **The week line keeps its own colour when it is running low**, instead of the whole curve turning
  warning brown and looking like a different measurement.
- **A label no longer prints on top of the line it describes.**
- **An empty bar is empty**, and a full ring is a full circle, rather than each showing a small
  artefact that reads as a glitch.
- **The share bar adds up.** With more than six projects it simply did not fill, and nothing said
  why. The remainder is now its own slice.
- **The busiest chat that is running right now is marked**, and chat names in that list follow the
  shortening you chose in Settings.
- **Model lines only appear on windows wide enough to mean something**, instead of drawing flat
  dashes across a four-hour view.
- **Switching a line off in the legend looks switched off**, rather than merely faint.
- **A day that cost forty cents no longer labels its chart "$0"**, and token axes label their middle
  as well as their ends.
- **Charts no longer throw away the spikes** they exist to show, when thinning older history.
- **Quiet hours, the widget edge, and several explanations now say what the app actually does.**
  Quiet hours drops alerts rather than saving them for later, and said the opposite. Turning the
  docked widget off and on again brought it back on the bottom instead of where you put it. The
  first-run tour claimed Burndown "contacts nothing" while the update check was on by default.
- **The widget follows a second Claude window**, and stops polling hard when Claude is not running.

## 0.9.5

- **The Account window is readable.** It was locked to a narrow width, which was the cause of all
  of it: your organization name arrived split across two lines and still cut off with dots, the
  padlock floated in the gap between two lines of a sentence that should have been one, and the
  diagnostics section talked about "folder 0700, files 0600". It is wider now, the organization
  name sits on its own line and simply fits, and the diagnostics say what they mean: your sign-in
  renews itself, and your data is readable only by you.
- **Everything in the card now lines up.** Section headings, rows, bars and numbers share one
  grid, so a total sits in the same place in every chart and a number in one chart ends on the
  same edge as a number in the next. "Last 7 days" was the one heading sitting on the right while
  its bars sat on the left; it reads like the rows above it now.
- **Each weekly limit's percentage is coloured to match its own bar**, in the card and the Account
  window alike, so the number and the bar read as one thing.
- **The average line on the burn charts lost its label.** It printed itself over the newest data
  point on a busy chart; the line under the chart already tells you the average.

- **The screenshot of the Insights window on the site was cut off down its right-hand side.** The
  window was widened in 0.9.4 but the picture of it was still being drawn at the old, narrower
  size, so the last column was sliced off mid-word in every published shot.
- **The "% left" figure on each weekly limit now matches the colour of its own bar**, so the number
  and the bar read as one thing rather than two. It uses a deepened version of that colour: the
  hues used for bars and dots are tuned to be seen, not read, and using them for a number directly
  fell below the readability standard in most of the themes.

## 0.9.4

- **Insights opens in a fraction of a second instead of several.** The scan behind it read every
  session log in full, every time you opened the window, even though yesterday's logs cannot
  change. It now remembers what each file contributed and only re-reads the ones that actually
  moved. Measured on a 1.2GB history: 8.4 seconds the first time, 0.07 seconds every time after.
- **Insights is a window you can read.** It opens twice as wide, remembers whatever size you leave
  it at, and has an A- / A+ control in the corner for text size. Numbers no longer wrap onto two
  lines, every money figure is written the same way, and the 14-day chart no longer skips days
  with no usage, which was making its dates jump.
- **Hovering the 14-day bars is instant.** Every table in the window was recomputing your whole
  history on each hover; at a large history that was over a second of work per frame, which is why
  All time crawled and Today felt fine.
- **"By project" says something useful.** If you run Claude from your home folder, everything used
  to collapse into one "Home folder" row. That row now opens into the conversations inside it, and
  when it is the only row the section lists your chats directly instead.
- **The card stops growing off the bottom of the screen.** Add enough charts and it used to run
  past the edge of the display with no way to reach what fell off. It now stops just short of the
  bottom and scrolls.
- **Chats have names.** The card showed raw session ids like `ca73b9d7-2539-...` because only
  Insights ever read the real titles. Both now share one index, so a conversation is named
  everywhere it appears.
- **Export writes a real report.** It was a bare per-day table. The Markdown export is now a full
  report: totals, per model, per project with the home folder broken out, biggest conversations,
  day by day, and a note explaining what the dollar figures mean. Each button says what it gives
  you, and the period is in the filename.
- **The menu bar number matches your clock.** It takes the system colour by default now, so it
  stays readable over any wallpaper. The dot and glow keep their colour. Switchable in Appearance.
- **Every section in Insights explains itself**, with the same info marks the card uses.
- **The card reads properly at every width.** Chat names in Top chats now get a whole line to
  themselves with their bar underneath, so full titles fit instead of being cut to
  "Weebly m...redesign". Several rows had indents left over from chart layouts that no longer
  exist, which is why a lone model row sat pushed to the right and a chart's total hung in space
  away from the numbers it added up. The plan name in the header stays whole rather than shrinking
  while the word beside it stayed large.
- **One conversation, one row.** Claude Code starts a new log file when a chat is resumed or
  compacted, so a long piece of work appeared four or five times over with four different numbers.
  Those rows are added together now, with a count of how many logs it took. Chats with no title
  are never merged into each other, since their label is generated rather than their name.
- Big numbers read properly: a heavy week showed as "6972.0M" where it now says "7.0B".
- The card no longer contradicts itself: the token rate under the session number and the burn
  chart's headline read the same figure, and each model limit says "% left" in words rather than
  leaving a bar and a number to disagree.
- **The card no longer slows down while you use it.** Sixteen of the charts worked out their
  numbers from scratch every time the card redrew, which happens on the live tick and again on
  every mouse movement over a chart. On a long history that was most of a second of work,
  dozens of times a second, which is the sluggishness you could feel with the tokens-per-day
  chart on screen. Each chart now works out its numbers once and reuses them, and the daily
  roll-up itself is around 200 times faster.
- **Every model shows on the Session + week chart.** It used to draw a line only for models that
  have a weekly cap of their own, which on most accounts is one model, so Opus and Haiku simply
  had no line. Each line is now that model's share of your weekly allowance, so everything you
  use appears and the model lines add up to the week line. Click a name in the legend to hide
  its line, and it stays hidden until you bring it back.
- **The pace chart is readable.** The half-circle dial has been replaced by one strip each for
  the session and the week, so a comfortable week can no longer hide behind a busy session,
  with a line under each saying whether your current pace lasts to the reset or runs out before
  it. The stray white line across the old dial is gone with it.
- **Faded text is readable everywhere.** Every text colour in all 21 themes, light and dark, was
  measured against the accessibility contrast standard. 180 of those combinations fell short,
  the faintest greys worst of all. All of them now pass, and six themes also had a usage bar too
  close in colour to the groove behind it.
- **Chat names and renaming.** Hover a chat in "chats burning now" to read its full name, and
  click the pencil to rename it. Renaming had only ever been on the right-click menu, with
  nothing to tell you so, and the full name on hover never worked at all.
- **Chart explanations are complete.** In the chart gallery they were cut off after two lines,
  mid-sentence. They now show in full.
- **"Explain each section" is where you can find it**, at the top of the Popover pane instead of
  inside a collapsed drawer at the bottom.
- Sessions run from your home folder now say "Home folder" rather than "Home".
- **The small "?" marks in the card explain themselves again.** Clicking one now opens the
  explanation, the same way the ⓘ marks in Settings already did. Previously nothing happened at
  all, on click or on hover: the card's marks had never been given the tap behaviour the
  Settings ones got, and the hover tooltip they did have does not work inside the card.
  The card also stays open while you read, instead of closing under you.

## 0.9.3

- **Settings has been rebuilt around what you actually use.** The window used
  to open on a General pane holding twenty-six controls, most of which you set
  once and never touch again. Now every pane leads with the handful that
  matter and keeps the rest one click away in an Advanced drawer. Nothing was
  removed: every option that existed before is still there, still does the
  same thing, and your current settings carry over untouched.
- **A new Companions pane.** The floating window, the widget that attaches to
  the Claude window, and the screen-edge ember line have moved out of General
  into a pane of their own, one section each. General is down to the basics
  plus updates, and now also holds Export and Reset under Your data.
- **The menu bar pane leads with the styles worth trying.** Nine core styles
  are shown; the full library sits under All styles, which opens itself
  automatically if the style you are using lives in there, so your choice is
  never hidden. Number format and digit options moved into their own drawer.
- **Appearance is calm again.** The background section shows a live preview,
  the three styles and the five one-tap presets. The nine fine-tuning sliders
  are still all there, now behind Fine-tune background.
- **Alerts reads in the order you would set it up**: the levels first, then
  the extra warnings, then how alerts reach you, then a button to test one.
- **Popover size moved to the Popover pane**, where you would look for it.
- The window is slightly taller, section headings are consistent everywhere,
  and the whole thing was checked in both light and dark mode.

## 0.9.2

**Update if you have ever moved the Popover size slider.** At any size other
than 100 percent, the card could measure its own height back into itself and
grow without limit until macOS shut the app down. Setting it back to 100
percent avoided it; this release removes the cause, so every size is safe.

- **Resize the card by dragging its corner.** The popover and the floating
  window now have a grip in the bottom-right corner, and it resizes rather
  than zooms: the type stays the same size and the layout reflows. Drag
  sideways for a wider card, where bars stretch, chat names stop truncating,
  and charts get more room; drag down and every chart plot gets taller.
  Double-click the grip to snap back. The Popover size slider remains the
  separate text zoom, and the two compose.
- **Insights is a studio now.** A time scope (Today · 7 days · 30 days · All
  time) re-filters the recap, biggest chats, projects, and exports; the
  14-day rhythm is a real chart with a hover readout and a peak/avg line;
  exports ask where to save (and confirm) instead of silently writing to
  Downloads; and a stat trio (tokens, est. compute, top model) heads the page.
- **The Account window grew a Diagnostics and storage drawer**: token expiry,
  live-cache age, and exactly where (and how tightly) everything is stored.
- **The dock follower explains itself.** If docking is on without macOS
  Accessibility permission, a card in Settings says so, with one-click Grant
  and Open System Settings buttons. Granting also makes the follower fully
  event-driven, and the fallback tracking now stops burning CPU while events
  are flowing.
- **Escape and Cmd+W close every Burndown window.**
- **The floating window lost its ghost shadow** (the system drew a second,
  rectangular shadow under the card's own).
- **Quieter internals**: network calls moved to modern Swift concurrency (no
  more parked worker threads during slow requests), and the menu bar glyph
  re-renders the moment it moves to a display with a different pixel density.
- **Beacon, a new menu bar style.** It rests in the menu bar's own ink so it
  passes for a system icon, then winks to your accent for a fraction of a
  second every few seconds: proof the app is alive with no demand for
  attention. Five presets, a full set of knobs (mark, wink curve, cadence,
  randomness, length, strength, glow, rhythm), a Try it button, an optional
  double wink past your alert threshold, and a wink color that can ride your
  usage so the hue says how close you are to the cap. Idles at 2.6% of a core,
  lower than any other live style.
- **Floating windows breathe for free.** Perpetual animations moved off
  SwiftUI's display link onto Core Animation, so a breathing dot no longer
  costs a quarter of a CPU core.
- **New social preview card** for link unfurls.

## 0.9.1

Housekeeping, no feature changes.

- **The website moved** to burndown-app.pages.dev, and the Guide menu item now
  opens it directly. The old address is being retired, so update to keep that
  menu item working.
- **Install instructions rewritten.** Both documented ways past Gatekeeper had
  stopped working: Homebrew removed the `--no-quarantine` command-line flag, and
  Apple removed the right-click, Open shortcut in macOS 15. The README, the
  guide and the Homebrew cask now describe four routes that actually work.

## 0.9.0

The first public release.

Burndown is a native macOS menu bar app that shows how much of your Claude
session and weekly limits are left, which conversation is spending them, and
when your current pace reaches a cap.

- **The card.** Session and weekly percentages with reset clocks, every
  per-model weekly cap, live tokens per minute, and what the same work would
  have cost at API list prices.
- **Attribution.** Per-conversation and per-project usage, so the chat that
  quietly ate your week has a name, a token count and an estimated cost.
- **Forecasting.** Time to limit from your recent pace, weekly pacing in plain
  language, model-mix advice, and a pace gauge against the rate that lasts
  exactly to the reset.
- **Alerts, all off by default.** Thresholds, burn spikes, budgets, quiet
  hours, and adaptive runaway detection that learns your normal rate instead of
  using a fixed number.
- **Two dozen charts**, each drawn with sample or live data in a gallery before
  you choose it.
- **Yours to shape.** Twenty-plus themes, real Liquid Glass on macOS 26, a
  couple dozen menu bar glyphs, a widget that follows the Claude window, a
  screen-edge meter, a floating card, and a gauge for the Claude Code
  statusline.
- **Private by design.** Estimate mode makes no network requests at all. Live
  mode is opt-in and talks only to Anthropic. Nothing is sent anywhere else.
- **Self-updating**, verified against a published SHA-256 and the signature.

### Why 0.9 and not 1.0

Everything above works and is tested, but two things are still ahead: releases
are not yet Developer ID signed, so macOS asks once on first open, and support
for other providers is in active development. 1.0 is reserved for when those
land.

If something looks wrong, say so in
[Discussions](https://github.com/maz0x/burndown/discussions) or open an
[issue](https://github.com/maz0x/burndown/issues). Early reports carry the most
weight.
