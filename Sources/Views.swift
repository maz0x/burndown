import SwiftUI
import Charts
import ApplicationServices   // AXIsProcessTrusted, for the dock follower's permission card

extension View {
    /// Kill the system keyboard-focus ring (the roaming green box under Full Keyboard Access) across a
    /// whole subtree. Applied at the popover/account roots so no control ever draws a focus outline in
    /// these display-only surfaces. macOS 14+ disables the effect subtree-wide; on 13 it is a no-op and
    /// the per-button `.focusable(false)` handles the interactive rows.
    @ViewBuilder func noFocusRing() -> some View {
        if #available(macOS 14.0, *) { self.focusEffectDisabled() } else { self }
    }
}

// Preview an alert sound when the user picks one in Settings. Plays the exact bundled asset the
// notification will use (falling back to the named system sound, or a beep for the default).
func previewAlertSound(_ name: String) {
    if name.isEmpty { NSSound.beep(); return }
    if let url = Bundle.main.url(forResource: name, withExtension: "wav"),
       let s = NSSound(contentsOf: url, byReference: true) { s.play() }
    else { NSSound(named: name)?.play() }
}

// MARK: - Claude palette

// Usage accent: clay → burnt → rust. Works on light and dark.
func gaugeColor(_ pct: Double, _ over: Bool) -> Color {
    if over || pct >= 0.90 { return Color(red: 0.63, green: 0.20, blue: 0.10) }   // rust  #A0341A
    if pct >= 0.60         { return Color(red: 0.76, green: 0.37, blue: 0.24) }   // burnt #C15F3C
    return Color(red: 0.85, green: 0.47, blue: 0.34)                              // clay  #D97757
}
let kSlate = Color(red: 0.49, green: 0.56, blue: 0.65)   // time accent #7E8EA6

/// Height of one Settings pane when QA renders it without a ScrollView.
///
/// Free, and shared with the snapshot renderer. It used to keep its own numbers, which is how a
/// pane could grow in the app and still be captured at the old height, cutting the bottom off the
/// screenshot without anything failing. Measured with docs/measure-panes.sh, never guessed.
/// CUB_PANE_H overrides it, which is how the measuring pass gets a tall canvas to measure in.
func qaSettingsPaneHeight(_ t: SettingsTab) -> CGFloat {
    if let s = ProcessInfo.processInfo.environment["CUB_PANE_H"], let v = Double(s) { return CGFloat(v) }
    let open = ProcessInfo.processInfo.environment["CUB_OPEN_DRAWERS"] != nil
    // Measured by docs/measure-panes.sh, plus 6pt so a stray descender can never be shaved off.
    // The old menu bar number was 274pt short of its own open drawers, so that screenshot had been
    // going out with its bottom cut off.
    switch t {
    case .general:    return 799
    case .menuBar:    return open ? 1260 : 686
    case .popover:    return open ? 1464 : 1300
    case .data:       return 3594
    case .companions: return 436      // nothing to expand until a companion is switched on
    case .appearance: return open ? 1336 : 797
    case .alerts:     return 1135     // measured with alerts switched on, which is how it is shot
    }
}

struct Palette: Equatable {
    var bg, ink, sub, faint, track, divider, live, session, weekly, warning, overLimit, raisedBg: Color
    /// The hero hues, deepened enough to be READ rather than only seen.
    ///
    /// `session` and `weekly` are tuned as graphics: a dot, a bar in a groove, held to the 3:1 WCAG
    /// asks of a graphical object. The moment one of them colours a NUMBER it is text, and text is
    /// held to 4.5:1. Using the graphic version there failed in 28 of the 42 palette and scheme
    /// combinations, so the text version is derived once, per palette, alongside every other
    /// legibility correction. Filled in by `legible`; never set by hand.
    var sessionText: Color = .clear
    var weeklyText: Color = .clear
    // The selected whole-app palette. AppSettings keeps this in sync; views read it via of().
    static var current: PalettePreset = .stoneClay
    // raisedBg: inner chart-card / raised-surface fill. Derived per preset as bg blended
    // 30% toward track in the same scheme, unless an explicit anchor hex is passed (Stone & Clay).
    private static func pal(_ bg: String, _ ink: String, _ sub: String, _ faint: String, _ track: String, _ divider: String, _ live: String, _ session: String, _ weekly: String, _ warning: String, _ overLimit: String, _ raised: String? = nil) -> Palette {
        let raisedC: Color = raised.map { Color(hex: $0) }
            ?? Color(nsColor: (NSColor(hex: bg) ?? .windowBackgroundColor).blended(to: NSColor(hex: track) ?? .windowBackgroundColor, 0.30))
        return Palette(bg: Color(hex: bg), ink: Color(hex: ink), sub: Color(hex: sub), faint: Color(hex: faint), track: Color(hex: track), divider: Color(hex: divider), live: Color(hex: live), session: Color(hex: session), weekly: Color(hex: weekly), warning: Color(hex: warning), overLimit: Color(hex: overLimit), raisedBg: raisedC)
    }
    // Theme generator (mk()): derive the neutral roles from a bg/ink pair + two hero hues,
    // so a new theme needs only four hexes per scheme. sub/faint/track/divider fall out by blending; live,
    // warning, and overLimit use the shared scheme-aware role constants, keeping the role contract intact.
    private static func gen(_ bg: String, _ ink: String, _ session: String, _ weekly: String, dark: Bool) -> Palette {
        let bgN = NSColor(hex: bg) ?? .windowBackgroundColor, inkN = NSColor(hex: ink) ?? .labelColor
        let track = bgN.blended(to: inkN, 0.11)
        func c(_ t: CGFloat) -> Color { Color(nsColor: inkN.blended(to: bgN, t)) }   // ink shaded toward bg
        return Palette(bg: Color(hex: bg), ink: Color(hex: ink), sub: c(0.42), faint: c(0.60),
                       track: Color(nsColor: track), divider: Color(nsColor: bgN.blended(to: inkN, 0.13)),
                       live: Color(hex: dark ? "5FB585" : "4E9E6E"), session: Color(hex: session), weekly: Color(hex: weekly),
                       warning: Color(hex: dark ? "E0A23F" : "B8801C"), overLimit: Color(hex: dark ? "D2553A" : "A0341A"),
                       raisedBg: Color(nsColor: bgN.blended(to: track, 0.30)))
    }
    // MARK: Legibility correction

    /// Push a neutral tone toward the theme's own ink until it clears a contrast ratio.
    private static func toward(_ fg: Color, _ ink: Color, over surfaces: [Color], _ ratio: Double) -> Color {
        let f = NSColor(fg), i = NSColor(ink), s = surfaces.map { NSColor($0) }
        func worst(_ c: NSColor) -> Double { s.map { NSColor.wcagContrast(c, $0) }.min() ?? 21 }
        if worst(f) >= ratio { return fg }
        var t: CGFloat = 0.04
        while t <= 1 {
            let c = f.blended(to: i, t)
            if worst(c) >= ratio { return Color(nsColor: c) }
            t += 0.04
        }
        return ink
    }

    /// Deepen (light scheme) or lift (dark scheme) a coloured role until it clears a ratio,
    /// keeping its hue and saturation so the theme still looks like itself.
    private static func deepen(_ fg: Color, over surfaces: [Color], dark: Bool, _ ratio: Double) -> Color {
        let b = surfaces.map { NSColor($0) }
        guard let f = NSColor(fg).usingColorSpace(.deviceRGB) else { return fg }
        func worst(_ c: NSColor) -> Double { b.map { NSColor.wcagContrast(c, $0) }.min() ?? 21 }
        if worst(f) >= ratio { return fg }
        var h: CGFloat = 0, sat: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
        f.getHue(&h, saturation: &sat, brightness: &br, alpha: &a)
        for step in 1...40 {
            let k = CGFloat(step) / 40
            let nb = dark ? br + (1 - br) * k : br * (1 - k)
            let c = NSColor(hue: h, saturation: sat, brightness: nb, alpha: a)
            if worst(c) >= ratio { return Color(nsColor: c) }
        }
        return Color(nsColor: NSColor(hue: h, saturation: sat, brightness: dark ? 1 : 0, alpha: a))
    }

    /// Every palette, corrected for legibility before anyone draws with it.
    ///
    /// The audit (docs/contrast-audit.csv, written by CUB_CONTRAST) found `faint` under WCAG AA in
    /// all 42 palette-and-scheme combinations, which is exactly the "too faded and barely readable"
    /// this was reported as, plus `sub` failing over filled rows and bubbles, and the warning,
    /// live and over-limit roles failing wherever they are read as a sentence rather than shown as
    /// a dot. Correcting 42 hand-written hex triples would fix today and rot the next time a theme
    /// is added, so the correction lives here instead and no future theme can fail either.
    ///
    /// Only the ROLES THAT CARRY WORDS are corrected. The session and weekly hero hues are the
    /// identity of each theme and are shown as bars and dots, so they are held to the 3:1 that
    /// WCAG asks of a graphical object and otherwise left exactly as designed.
    private static func legible(_ p: Palette, dark: Bool) -> Palette {
        var q = p
        q.faint = toward(p.faint, p.ink, over: [p.bg, p.track], 4.5)
        q.sub   = toward(p.sub, p.ink, over: [p.bg, p.track, p.raisedBg], 4.5)
        // faint must never end up stronger than sub: they are a hierarchy, and correcting only the
        // weaker one can invert it.
        if NSColor.wcagContrast(NSColor(q.sub), NSColor(p.bg))
            < NSColor.wcagContrast(NSColor(q.faint), NSColor(p.bg)) {
            q.sub = q.faint
        }
        q.warning   = deepen(p.warning, over: [p.bg], dark: dark, 4.5)
        q.live      = deepen(p.live, over: [p.bg], dark: dark, 4.5)
        q.overLimit = deepen(p.overLimit, over: [p.bg], dark: dark, 4.5)
        // The hero hues are graphical, not textual: a dot on the window and a filled bar in its
        // groove. 3:1 is what WCAG asks of those, and six themes drew a bar only 2.3:1 against its
        // own track, which is a bar you cannot actually read. Held to 3:1 against BOTH surfaces,
        // hue and saturation untouched, so a theme still looks like itself.
        q.session   = deepen(p.session, over: [p.bg, p.track], dark: dark, 3.0)
        q.weekly    = deepen(p.weekly, over: [p.bg, p.track], dark: dark, 3.0)
        // Same hues again, taken further, for the places they carry a number instead of a shape.
        q.sessionText = deepen(q.session, over: [p.bg], dark: dark, 4.5)
        q.weeklyText  = deepen(q.weekly, over: [p.bg], dark: dark, 4.5)
        return q
    }

    /// Corrected palettes, cached. `of` is called from inside view bodies, so it has to be free
    /// after the first call for a given theme.
    private static var tuned: [String: Palette] = [:]
    static func of(_ s: ColorScheme) -> Palette { of(current, s) }

    /// Any preset's palette, not only the selected one, through the same correction and cache.
    /// The Color palette menu draws a swatch for every preset it lists, and a swatch made from
    /// the uncorrected table would show colours the app never actually draws.
    static func of(_ preset: PalettePreset, _ s: ColorScheme) -> Palette {
        let key = "\(preset.rawValue)|\(s == .dark)"
        if let hit = tuned[key] { return hit }
        let v = legible(raw(preset, s), dark: s == .dark)
        tuned[key] = v
        return v
    }

    /// The palettes as written, before the legibility correction. Audit-only, so the "before"
    /// half of docs/ can be regenerated rather than trusted.
    static func uncorrected(_ s: ColorScheme) -> Palette { raw(current, s) }

    private static func raw(_ preset: PalettePreset, _ s: ColorScheme) -> Palette {
        let dark = s == .dark
        // pal(bg, ink, sub, faint, track, divider, live, SESSION, WEEKLY, WARNING, OVERLIMIT). session +
        // weekly are the two hero metric colors; warning + overLimit are the threshold + over-limit roles,
        // no longer borrowed from the accent ramp. All 11 roles are defined per theme, light and dark.
        switch preset {
        case .stoneClay:       return dark ? pal("1A1917", "F2EFE8", "9C958A", "726B60", "2E2C28", "2E2C28", "5FB585", "DB7551", "8696AC", "E0A23F", "D2553A", "211F1C") : pal("F6F3ED", "211F1B", "6E685F", "938C81", "E5E0D6", "E5E0D6", "4E9E6E", "C25A35", "5E7186", "B8801C", "A0341A", "EEEAE1")
        case .clayLedger:      return dark ? pal("1B1A18", "F3EFE7", "A9A294", "6F695D", "2C2A26", "34312C", "E08A6B", "E08A6B", "8C9BB0", "E0A23F", "D2553A") : pal("F4F2EC", "1F1E1D", "6F6A60", "A39C8E", "E4DFD4", "DAD4C8", "C75D3C", "C75D3C", "5E7186", "B8801C", "A0341A")
        case .graphiteSlate:   return dark ? pal("161B21", "E8ECF2", "97A4B5", "5E6B7C", "242C35", "2D3640", "8FA3C0", "DE8158", "8FA3C0", "E0A23F", "DE6A4A") : pal("F2F4F7", "1C2530", "5E6B7C", "9AA6B5", "E1E6EC", "D5DBE3", "4F6B92", "C2633E", "4F6B92", "B8801C", "A33A1E")
        case .paperWhite:      return dark ? pal("0A0A0A", "FAFAFA", "B0B0B0", "6E6E6E", "1E1E1E", "2A2A2A", "FF6A45", "FF6A45", "9AA6B5", "E0A23F", "E8492B") : pal("FFFFFF", "111111", "5A5A5A", "9A9A9A", "ECECEC", "E0E0E0", "C53D1C", "C53D1C", "596A7B", "B8801C", "A0341A")
        case .sageLinen:       return dark ? pal("171A14", "ECEFE4", "9BA78C", "626B55", "252A20", "2E3427", "7FB089", "D89A63", "82B58E", "E0A23F", "D2553A") : pal("F1F3EC", "23291F", "5C6852", "97A189", "E2E6D9", "D6DBCB", "4C7A58", "B26A34", "4C7A58", "B8801C", "A0341A")
        case .midnightInk:     return dark ? pal("0E1620", "E6EEF6", "8FA3B7", "56697E", "1A2532", "22303F", "5BA3D0", "E0A24A", "5BA3D0", "E0A23F", "D2553A") : pal("EEF2F6", "16202B", "566678", "90A0B2", "DEE5EC", "D1DAE3", "2E7CB0", "C97A28", "2E7CB0", "B8801C", "A0341A")
        case .blushPastel:     return dark ? pal("1E1619", "F4E8ED", "B795A1", "735C64", "2C2126", "362830", "D88FAB", "E08FAE", "B49ACB", "E0A23F", "D2553A") : pal("FBF1F4", "2E2228", "7A6068", "BAA1A9", "F1E0E6", "EAD3DB", "B85F80", "B85F80", "7E6AA0", "B8801C", "A0341A")
        case .monoSlate:       return dark ? pal("1A1A19", "F0F0EE", "A0A09C", "65655F", "272725", "30302D", "C9C9C5", "C49A78", "9AA4B2", "E0A23F", "D2553A") : pal("F5F5F4", "1A1A19", "646461", "9E9E9A", "E6E6E4", "DBDBD8", "3D3D3B", "9A6F4E", "5F6B7A", "B8801C", "A0341A")
        case .electricPlum:    return dark ? pal("15101F", "EEE8FA", "A493C7", "665789", "211934", "2C2145", "A26BFF", "E0865E", "B07BE0", "E0A23F", "D2553A") : pal("F4F1FB", "1E1830", "615680", "9E92BD", "E6DEF6", "DAD0EF", "8B2FB0", "C2603A", "8B2FB0", "B8801C", "A0341A")
        case .harvestAmber:    return dark ? pal("1C1710", "F4ECDA", "B49C72", "766443", "2A2216", "352B1C", "E0A23F", "E0A23F", "8FA3C0", "C98A3A", "D2553A") : pal("FAF4E8", "2A2113", "73603B", "B39F75", "EFE4CC", "E7D8B9", "B5701A", "B5701A", "5E7186", "9A6A12", "A0341A")
        case .tealMist:        return dark ? pal("0F1A18", "E3F1ED", "86A8A0", "4E6B64", "1A2925", "22332F", "3FB7A1", "DE8158", "4FC0AA", "E0A23F", "D2553A") : pal("EDF5F3", "152824", "4F6E68", "8AA8A2", "DCEAE6", "CCE0DB", "1E8472", "C2633E", "1E8472", "B8801C", "A0341A")
        case .carbonLime:      return dark ? pal("121309", "EDEFE2", "9DA486", "5C6147", "1E2012", "272A18", "A6E22E", "A6E22E", "8FA3C0", "E0A23F", "D2553A") : pal("F3F4EE", "1C1F14", "5E6450", "979C82", "E4E6DA", "D8DBCB", "6F9913", "6F9913", "5E7186", "B8801C", "A0341A")
        case .porcelainIndigo: return dark ? pal("13141C", "ECEDF4", "9499B8", "585D7C", "1F2130", "282A3C", "7385F0", "DB7551", "7385F0", "E0A23F", "D2553A") : pal("F6F5F1", "1A1C2B", "555A78", "9398B4", "E7E6E0", "DCDBD3", "3848BE", "C2603A", "3848BE", "B8801C", "A0341A")
        // Generator-derived presets: bg, ink, session, weekly - the neutrals fall out.
        case .rosewood:     return dark ? gen("1C1614", "F2E7E4", "D9765F", "B29098", dark: true) : gen("FBF3F1", "2B1F1E", "B04A3E", "8A6E74", dark: false)
        case .forestNight:  return dark ? gen("121A14", "E6EFE6", "E0975C", "6FB07E", dark: true) : gen("F0F4EE", "1B241B", "C2703A", "4C7A55", dark: false)
        case .oceanDeep:    return dark ? gen("0E181F", "E4EEF4", "E0805F", "56B0CC", dark: true) : gen("EEF3F6", "16232B", "C65A44", "2E7A96", dark: false)
        case .sandstone:    return dark ? gen("1C1810", "F1E9DA", "E0925A", "97A0B0", dark: true) : gen("F7F1E8", "2A2318", "BE6A34", "6B7280", dark: false)
        case .plumDusk:     return dark ? gen("18131E", "EDE6F2", "DB6FA0", "9184D6", dark: true) : gen("F4F1F6", "241C2A", "B5487F", "6355A0", dark: false)
        case .espresso:     return dark ? gen("17110C", "EEE6DA", "E0A63F", "A79C8E", dark: true) : gen("F3EEE9", "241C15", "B0781E", "70685E", dark: false)
        case .arcticBlue:   return dark ? gen("0E141C", "E6EEF6", "5A9FE0", "8F9AAC", dark: true) : gen("F0F4F8", "1A222C", "2E6FB0", "5E6B7A", dark: false)
        case .honeyOat:     return dark ? gen("1B170E", "F1EAD8", "E0B355", "9FAC7E", dark: true) : gen("FAF5E9", "292417", "C08A2E", "6E7A52", dark: false)
        }
    }
}

// fmtTok + money moved to Sources/Format.swift (Foundation-pure, headless-testable).
func resetDayString(_ date: Date, now: Date = Date()) -> String {
    let f = DateFormatter()
    // A weekly window resets on the same weekday it began, so "Mon 9:00 AM" alone cannot say
    // whether that is tomorrow or in a week. Past six days out it takes the date instead.
    let days = Calendar.current.dateComponents([.day],
                                               from: Calendar.current.startOfDay(for: now),
                                               to: Calendar.current.startOfDay(for: date)).day ?? 0
    f.dateFormat = days >= 6 ? "MMM d, h:mm a" : "EEE h:mm a"
    return f.string(from: date)
}

/// Clock time alone ("4:12 PM"), or with the weekday when it is not today - a run-out three days out
/// must not read as this afternoon.
func shortClock(_ date: Date, now: Date = Date()) -> String {
    let f = DateFormatter()
    // Minutes are kept on every day, not only today. "Thu 4 PM" for a run-out at 4:55 is nearly an
    // hour out, and the whole value of this string is telling the reader when to stop.
    f.dateFormat = Calendar.current.isDate(date, inSameDayAs: now) ? "h:mm a" : "EEE h:mm a"
    return f.string(from: date)
}

/// Label for the ends of a chart window. A 7-day window starts and ends on the SAME weekday, so a
/// clock-and-weekday format would print "Mon 11 PM" at both ends; anything spanning more than a day
/// gets the calendar date instead.
func windowEdgeLabel(_ date: Date, window: TimeInterval) -> String {
    let f = DateFormatter()
    f.dateFormat = window > 36 * 3600 ? "MMM d" : "h:mm a"
    return f.string(from: date)
}

// weekLeftString + weekRingText + ringText moved to Sources/Format.swift (now: Date = Date() for testability).

// MARK: - Bar + ring

struct HBar: View {
    var pct: Double; var color: Color; var track: Color; var height: CGFloat = 9
    /// 0 at rest, ramping to 1 at the cap. There is no permanent progress-bar glow:
    /// the bar is a FLAT fill at rest and only earns its glow (and the overLimit tint) at redline.
    var redline: Double = 0
    var overLimit: Color? = nil
    var a11yLabel: String? = nil       // bars announce their value + updatesFrequently
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        GeometryReader { g in
            // Nothing used draws NOTHING. max(height, ...) exists so a sliver of usage is still
            // visible as a rounded pip rather than a hairline, but it also gave a bar at zero a
            // pip of its own, which reads as "a little bit used" when the honest answer is none.
            let w = pct <= 0 ? 0 : max(height, g.size.width * pct)
            let r = max(0, min(1, redline))
            let fill = (r > 0 && overLimit != nil) ? color.blended(to: overLimit!, r) : color
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule()
                    .fill(fill)                                                   // flat fill at rest (4.2)
                    .frame(width: w)
                    .shadow(color: fill.opacity(0.45 * r), radius: r > 0 ? 6 : 0) // redline-only glow (4.4.3)
                    .animation(reduce ? nil : .settle, value: pct)                // 480ms settle (7.5)
                    .animation(reduce ? nil : .emberEase(Dur.d320), value: r)
            }
        }.frame(height: height)
        .accessibilityElement()
        .accessibilityLabel(a11yLabel ?? "Usage bar")
        .accessibilityValue("\(Int((min(1, max(0, pct)) * 100).rounded())) percent")
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityHidden(a11yLabel == nil)   // unlabeled decorative bars stay silent
    }
}

// A per-model WEEKLY CAP line (limits[]): reads as a LIMIT - a "used" bar + "% left" - matching the
// all-models weekly bar. The binding (is_active) cap gets the bolder name + a leading ember dot.
// Shared by the popover and the Account window so both speak the same language.
struct CapLimitRow: View {
    let m: ScopedLimit; let p: Palette; var barColor: Color = kSlate; var nameWidth: CGFloat = 52
    /// Width of the trailing "% left" column. Fixed, so every row's number ends on the same edge
    /// as the bars above and below it instead of wherever its own digits happen to finish.
    var valueWidth: CGFloat = kRowValueWidth
    var body: some View {
        HStack(spacing: 8) {
            // The dot is drawn INSIDE the name column, not in front of it.
            //
            // It used to sit in its own slot with an empty spacer standing in when there was no
            // dot, so a lone inactive row was pushed 12pt to the right of the section above it
            // and looked indented for no reason a reader could see. Now the row always starts at
            // the section's own left edge, and the dot lives in the space the label already has.
            HStack(spacing: 5) {
                if m.active { Circle().fill(p.session).frame(width: 4, height: 4) }
                Text(m.label).font(.system(size: 12, weight: m.active ? .semibold : .regular))
                    .foregroundStyle(m.active ? p.ink : p.sub).lineLimit(1)
            }
            .frame(width: nameWidth, alignment: .leading)
            HBar(pct: m.pct, color: m.active ? barColor : barColor.opacity(0.6), track: p.track,
                 height: kRowBarHeight, a11yLabel: "\(m.label) weekly cap")
            // Tinted to its own bar, so the number and the bar it belongs to read as one thing.
            // Tinted to ITS OWN BAR, in the text-safe version of that hue (the graphic one is only
            // held to 3:1). The binding cap used to take the session orange while its bar stayed
            // slate, so the row showed an orange number attached to a blue bar and the eye read
            // them as two different facts. The dot beside the name already says which cap binds,
            // and saying it twice in two colours is what made the row look wrong.
            Text("\(usedAndLeftPercent(m.pct).left)% left")
                .font(.system(size: 12, weight: .medium, design: .monospaced)).monospacedDigit()
                .foregroundStyle(barColor == p.session ? p.sessionText : p.weeklyText)
                .frame(width: valueWidth, alignment: .trailing)
        }
        .help("\(m.label): \(usedAndLeftPercent(m.pct).used)% of its own weekly cap used" + (m.resetAt.map { ", resets \(resetDayString($0))" } ?? ""))
    }
}


// A restrained, on-brand hue per model family for the BY MODEL share split (clay / slate / sage /
// sand). Distinct enough to read at a glance, muted enough to stay calm.
func modelHue(_ family: String, _ p: Palette) -> Color {
    switch family {
    case "Fable":  return Color(hex: kAccentHex)
    case "Opus":   return kSlate
    case "Sonnet": return Color(red: 0.46, green: 0.58, blue: 0.52)
    case "Haiku":  return Color(red: 0.66, green: 0.56, blue: 0.44)
    default:       return p.sub
    }
}

// BY MODEL = where the week actually went: ONE segmented bar (not a stack of per-model progress bars,
// which duplicated the Fable cap bar) split by each model's share, with a compact 2-column legend
// beneath so up to four models fit the narrow popover without the labels wrapping.
// The same restraint for the surfaces the service splits a week by. Claude Code is the slate
// of the weekly bars it sits under; the chat surface takes the accent; the rest stay muted.
func surfaceHue(_ surface: String, _ p: Palette) -> Color {
    switch surface {
    case "Claude Code": return kSlate
    case "Chats":       return Color(hex: kAccentHex)
    case "Cowork":      return Color(red: 0.46, green: 0.58, blue: 0.52)
    default:            return Color(red: 0.66, green: 0.56, blue: 0.44)
    }
}

struct ByModelSplit: View {
    let usage: [ModelUse]; let p: Palette
    /// Which colour a segment takes. Models by default; the BY SURFACE split passes its own.
    var hue: (String, Palette) -> Color = modelHue
    var body: some View {
        let legend = Array(usage.prefix(4))
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let gap: CGFloat = 1.5
                let avail = max(0, g.size.width - gap * CGFloat(max(0, usage.count - 1)))
                HStack(spacing: gap) {
                    ForEach(usage) { u in
                        hue(u.label, p).frame(width: avail * min(1, max(0, u.share)))
                    }
                }
            }
            .frame(height: 7).clipShape(Capsule())
            // Packed, not laid out in fixed columns. A fixed "three across, else two" split the four
            // models onto two rows whatever the card's width, so a wide card still spent a second
            // row of height on labels that had room to sit on one. FlowLayout wraps only when the
            // names genuinely do not fit.
            FlowLayout(spacing: 12, rowSpacing: 5) {
                ForEach(legend) { u in
                    HStack(spacing: 5) {
                        Circle().fill(hue(u.label, p)).frame(width: 6, height: 6)
                        Text(u.label).font(.system(size: 10.5)).foregroundStyle(p.sub).fixedSize()
                        Text(u.share < 0.005 ? "<1%" : "\(Int((u.share * 100).rounded()))%")
                            .font(.system(size: 10.5, design: .monospaced)).foregroundStyle(p.faint)
                            .monospacedDigit().fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct TimeRing: View {
    var frac: Double; var big: String; var small: String
    var track: Color; var ink: Color; var faint: Color; var ring: Color; var size: CGFloat = 60
    var body: some View {
        let lw = max(2.2, size * 0.05)
        let f = max(0, min(1, frac))
        // A trim of 0.001 is not invisible: it is a nub at twelve o'clock that reads as a glitch on
        // a ring that should be empty. And a trim of 0.99 leaves a hairline gap at the same place
        // that reads as one too, on a window that has only just opened. Both ends are special.
        let full = f >= 0.995
        ZStack {
            Circle().stroke(track, lineWidth: lw)
            if full { Circle().stroke(ring, style: StrokeStyle(lineWidth: lw, lineCap: .round)) }
            // No implicit animation: the arc must not sweep in from 0 on first paint
            // (that read as bits of the ring "flying" onto the popover).
            // Angular gradient along the arc (dim tail, bright head) for depth.
            if f > 0, !full {
                Circle().trim(from: 0, to: f)
                    .stroke(AngularGradient(colors: [ring.opacity(0.55), ring], center: .center,
                                            startAngle: .degrees(0), endAngle: .degrees(360 * f)),
                            style: StrokeStyle(lineWidth: lw, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            // Rounded end cap dot, sitting EXACTLY on the arc centerline (radius = size/2, the
            // same circle the stroke is centered on). Same color as the arc head so it reads as
            // the arc's own tip, not a separate ornament; hidden when the arc is tiny or full.
            if f > 0.10, f < 0.985 {
                Circle().fill(ring)
                    .frame(width: lw * 1.3, height: lw * 1.3)
                    .offset(y: -size / 2)
                    .rotationEffect(.degrees(360 * f))
                    // The end dot is the arc's own tip - arc color, no halo, no glow, ever.
            }
            VStack(spacing: 0) {
                Text(big).font(.system(size: size * 0.30, weight: .medium, design: .serif)).foregroundStyle(ink)
                Text(small).font(.system(size: size * 0.185, weight: .medium)).foregroundStyle(faint)
            }
        }.frame(width: size, height: size)
    }
}

// MARK: - Usage detail (Layout B, Claude theme)

/// The whole-percent a headline shows, with "<1" instead of a flat 0 for real-but-tiny usage.
///
/// Rounding to nearest turns 0.4% into "0", which sat above a line reading two dollars and
/// eight thousand tokens a minute and made the card argue with itself. Zero is reserved for
/// actually zero.
func heroPercent(_ pct: Double) -> String {
    let v = max(0, pct) * 100
    if v <= 0 { return "0" }
    if v < 0.5 { return "<1" }
    return "\(Int(v.rounded()))"
}

/// The sections a card will actually draw, in order.
///
/// A section that would draw nothing is dropped here rather than left in to render empty: the
/// separator between sections is decided by position in this list, so an always-present-but-empty
/// section would leave a hairline with nothing under it. That is why "chats" is filtered on whether
/// anything is actually burning, not just on its setting.
func drawnCardSections(settings: AppSettings, live: LiveActivity, sessionLimitAbsent: Bool = false) -> [CardSection] {
    var secs = settings.visibleSections().filter {
        ($0 != .chart || settings.showBurnChart)
        && ($0 != .chats || !live.activeStreams.isEmpty)
    }
    // A plan with no session limit (verified Ultra) draws no session gauge, and the week takes
    // the slot the session held, so the one constraint the plan has reads where the primary
    // gauge always did. A week the user had already placed above the session stays put. The
    // session burndown chart has nothing to draw either, and a chart section it was the whole
    // of goes with it, so no empty plate is left behind.
    if sessionLimitAbsent {
        if let i = secs.firstIndex(of: .session) {
            secs.remove(at: i)
            if let w = secs.firstIndex(of: .week), w >= i { secs.remove(at: w); secs.insert(.week, at: min(i, secs.count)) }
        }
        if settings.chartKinds.allSatisfy({ $0 == .sessionBurndown }) { secs.removeAll { $0 == .chart } }
    }
    return secs
}

/// True when the chart plate is the last thing the whole card draws, so it goes flush to the bottom
/// edge (zero bottom padding, square bottom corners) instead of sitting on a margin.
///
/// "Last section" is not enough on its own: the developer API line draws AFTER the section loop and
/// under its own hairline, so with a key connected the plate is not last even when the chart section
/// is. Signed-out and skeleton cards draw no plate at all and want the full 16.
///
/// Free-standing because two views must agree on the answer from the same inputs: DetailCard drops
/// its bottom margin on it, and the host card puts the resize grip inside the plate's corner on it.
func chartPlateIsLast(settings: AppSettings, live: LiveActivity,
                      signedIn: Bool, loading: Bool, apiSpend: APISpend, sessionLimitAbsent: Bool = false) -> Bool {
    signedIn && !loading && drawnCardSections(settings: settings, live: live, sessionLimitAbsent: sessionLimitAbsent).last == .chart
        && !(settings.showDeveloperApiLine && apiSpend.configured && apiSpend.error == nil)
}

struct DetailCard: View {
    var snapshot: UsageSnapshot
    @ObservedObject var settings: AppSettings
    @ObservedObject var live: LiveActivity
    var refreshAnchor: Date = Date()
    var heartbeat: Int = 0          // the gated refresh heartbeat (0 in QA harnesses)
    var period: Double = 30
    var signedIn: Bool = true            // false to show the inline sign-in card
    var loading: Bool = false            // true on cold start, before any data (skeleton)
    var dailySpark: [Double] = []        // last-7-days cost, normalized 0…1 (This-week mini bars)

    /// What the seven mini bars say, in words.
    ///
    /// The values are normalised, so the only honest things to name are which day was busiest and
    /// how the others compare to it. That is also all the bars themselves convey to someone looking
    /// at them, which is the right bar for a spoken equivalent to clear.
    var sevenDaySpoken: String {
        let vals = Array(dailySpark.suffix(7))
        guard !vals.isEmpty, let peak = vals.max(), peak > 0 else { return "No usage in the last 7 days" }
        let names = ["6 days ago", "5 days ago", "4 days ago", "3 days ago", "2 days ago", "Yesterday", "Today"]
        let offset = names.count - vals.count
        let busiestIdx = vals.firstIndex(of: peak) ?? 0
        let busiest = names[min(names.count - 1, max(0, busiestIdx + offset))]
        let quiet = vals.filter { $0 <= 0 }.count
        var out = "Busiest was \(busiest)"
        if quiet > 0 { out += ", \(quiet) day\(quiet == 1 ? "" : "s") with no usage" }
        return out
    }
    var records: [UsageRecord] = []      // per-call records (burn-chart spike attribution)
    var historyLoading = false           // the first history read is still running (see UsageEngine)
    var apiSpend: APISpend = APISpend()  // developer-API spend (separate account); popover line only when configured
    var onRefresh: () -> Void = {}
    var onSignIn: () -> Void = {}         // sign-in card + re-auth banner action
    var onOpenLogs: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var milestonePulse = false      // one heartbeat when crossing 25/50/75/threshold
    @State private var lastSessionPct: Double = 0
    @State private var milestoneFiredAt: [Int: Date] = [:]   // 10-minute dedup per milestone
    // BY MODEL disclosure state lives in settings (not @State) so it survives the popover teardown on
    // close and reopens the way it was left. QA renders drive it via CUB_MODELS in qaSettings().

    @ViewBuilder
    private func eyebrow(_ t: String, _ p: Palette, note: String? = nil) -> some View {
        // The one eyebrow token: SF 11pt semibold, +1.4 tracking, sub, uppercase.
        // Chrome-gated: the eyebrows-off switch (area 3) drops every section label.
        // The self-explanation layer is a single faint dot beside the label; the plain-English
        // note lives in its hover tooltip, so it costs zero space and zero attention.
        if settings.popoverEyebrows {
            HStack(spacing: 5) {
                Text(t.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1.4)
                    .foregroundStyle(p.sub)
                if let note { InfoDot(text: note, p: p, accent: Color(hex: settings.accentHex), on: settings.popoverExplain) }
            }
            .padding(.bottom, settings.popoverCompact ? 6 : 8)
        }
    }

    // Compact dollar amount: "$112" or "$1.2k".
    /// One decimal below $10, whole dollars above, "k" past a thousand.
    ///
    /// NOT cents: this recomputes every couple of seconds while tokens are flowing, and a cents
    /// figure would tick continuously in the corner of the eye, which is the opposite of what a
    /// calm card is for. One decimal is enough to see a session move without it becoming a clock.
    private func money1k(_ v: Double) -> String {
        if v < 0.05 { return "$0" }
        if v < 10 { return String(format: "$%.1f", v) }
        if v < 1000 { return "$\(Int(v.rounded()))" }
        return String(format: "$%.1fk", v / 1000)
    }

    // The one contextual line under the Session number. Returns (text, color).
    // Covers offline/stale ("last updated"), fresh window, sparse-forecast (low confidence),
    // approaching-limit (warning), and the normal time-to-limit forecast. Over-limit is shown
    // by the hero pill instead, so this returns nil there.
    private func sessionStateLine(_ liveState: LiveState, _ sColor: Color, _ p: Palette) -> (String, Color)? {
        let sp = snapshot.sessionPct
        if liveState == .offline || liveState == .stale {
            if let u = snapshot.liveUpdated {
                let s = max(0, Date().timeIntervalSince(u))
                let ago = s < 60 ? "\(Int(s))s" : s < 3600 ? "\(Int(s / 60))m" : "\(Int(s / 3600))h"
                return ("Last updated \(ago) ago, retrying", p.sub)
            }
            return ("Reconnecting", p.sub)
        }
        // Over-limit: the reset time is the non-color cue (the OverPill above carries the
        // "Limit reached" label, so the caption adds the reset detail without repeating it).
        if snapshot.over {
            if let r = snapshot.sessionResetAt { return ("Resets in \(weekLeftString(r))", p.overLimit) }
            return nil
        }
        // "nothing burned yet" has to be true of everything the card is showing, not just of the
        // percentage. It sat directly under a line reading two dollars and eight thousand tokens a
        // minute, because a session under half a percent still rounds to zero.
        if sp <= 0.005 {
            let quiet = snapshot.sessionCost < 0.01 && live.rate < 1
            return (quiet ? "Fresh 5h window, nothing burned yet" : "Fresh 5h window", p.faint)
        }
        guard let f = forecastToLimit(live.usageSamples, current: sp, resetAt: snapshot.sessionResetAt) else { return nil }
        let clean = f.replacingOccurrences(of: "~", with: "")
        // Sparse data: a confident-looking ETA can rest on a thin recent slice, so flag low confidence.
        let recent = live.usageSamples.filter { $0.t >= Date().addingTimeInterval(-90 * 60) }
        if recent.count < 3 { return ("Rough estimate, still warming up", p.sub) }
        if sp >= 0.8 { return (clean, p.warning) }
        return (clean, sColor.opacity(0.9))
    }

    // The Session readout line under the hero numeral: estimated cost and live burn rate, each shown
    // only when its Popover toggle is on, so "Estimated cost" / "Token rate" actually control something.
    private func sessionMeta() -> String {
        var parts: [String] = []
        if settings.showCost { parts.append("~\(money1k(snapshot.sessionCost))") }
        if settings.showTokens { parts.append("\(fmtTok(Int(max(0, live.rate))))/min") }
        return parts.joined(separator: " · ")
    }

    /// The sections that will actually draw, in order. Shared with the card's own padding below,
    /// which has to know what its LAST element is (see drawnCardSections).
    private var drawnSections: [CardSection] { drawnCardSections(settings: settings, live: live, sessionLimitAbsent: snapshot.sessionLimitAbsent) }

    /// Whether the chart plate runs flush to the card's bottom edge (see chartPlateIsLast).
    private var plateIsLast: Bool {
        chartPlateIsLast(settings: settings, live: live,
                         signedIn: signedIn, loading: loading, apiSpend: apiSpend,
                         sessionLimitAbsent: snapshot.sessionLimitAbsent)
    }

    var body: some View {
        let p = Palette.of(scheme)
        let userAccent = NSColor(hex: settings.accentHex) ?? NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        let mode = settings.colorMode
        // Session follows the THEME's session color, unless the user picked a custom accent (then theirs wins).
        let accent = (settings.accentHex.uppercased() == kDefaultAccent.uppercased()) ? NSColor(p.session) : userAccent
        let sBase = Color(nsColor: usageNSColor(pct: snapshot.sessionPct, over: false, accent: accent, mode: mode))
        let sColor = snapshot.over ? p.overLimit : sBase
        // Week + rings use the theme's weekly color; over-limit flips to the overLimit role.
        let wColor = snapshot.weeklyOver ? p.overLimit : p.weekly
        let ringC = p.weekly
        let liveAccent = (mode == .system) ? p.sub : Color(nsColor: accent)
        let liveDot: Color = {
            switch settings.liveColor {
            case .theme:  return p.live
            case .accent: return Color(nsColor: accent)
            case .green:  return Color(hex: kLiveGreen)
            case .off:    return p.sub
            }
        }()
        // Re-auth: signed in but the token was rejected (no usable token / 401 / invalid).
        let reauth: Bool = {
            guard signedIn, let e = snapshot.liveError?.lowercased() else { return false }
            return e.contains("no token") || e.contains("401") || e.contains("auth") || e.contains("invalid")
        }()
        let liveState: LiveState = {
            // A REJECTED CREDENTIAL outranks everything, the booked retry included. Both can be
            // true at once - a 429 arrives, then the token is revoked - and counting down to a
            // retry that can only fail again tells the reader to wait when what they have to do is
            // sign in again.
            if reauth { return .offline }
            // A KNOWN backoff outranks having numbers on screen. Claude's service rate-limits a
            // burst of manual refreshes, and the old order treated "we still hold a reading" as
            // live: the badge kept saying LIVE while its tooltip counted the age upward, so
            // clicking it again and again looked like the click did nothing at all. The reading is
            // still shown (stale beats absent), but the badge now says why it is not moving.
            if let retry = snapshot.liveRetryAt, retry > Date() { return .rateLimited }
            if !snapshot.isLive {
                if let e = snapshot.liveError, !e.isEmpty {
                    let le = e.lowercased()
                    return (le.contains("429") || le.contains("rate") || le.contains("limit")) ? .rateLimited : .offline
                }
                return .est
            }
            if let u = snapshot.liveUpdated, Date().timeIntervalSince(u) > max(150, period * 4) { return .stale }
            return .live
        }()
        let title = snapshot.plan.map { "Claude \($0)" } ?? kAppName

        Group {
            if !signedIn {
                signedOutCard(p)
            } else if loading {
                skeletonCard(p)
            } else {
                liveCard(p: p, title: title, sColor: sColor, wColor: wColor, ringC: ringC,
                         liveAccent: liveAccent, liveDot: liveDot, liveState: liveState, reauth: reauth)
            }
        }
        .padding(.horizontal, 16).padding(.top, 16)
        // Zero, not a margin, when the chart plate is the last thing the card draws: the plate runs
        // FLUSH to the card's bottom edge and the card's own clip supplies the rounding there.
        // Any bottom margin at all leaves the plate's rounded corner nested inside the card's
        // rounded corner with a band of pale glass wrapping between the two, which reads as a
        // double corner rather than a margin, and it was worse the smaller the band got. Flush
        // means one corner, and the grip sits on the plate instead of floating in the band.
        // The plate squares its own bottom corners in this configuration (see PlateShape).
        .padding(.bottom, plateIsLast ? 0 : 16)
        // The card's one width constraint. 264 is the design width; the corner grip widens it and
        // every row reflows (bars, names, charts all fill their container - nothing else is fixed).
        .frame(width: CardResize.clampW(settings.cardWidth), alignment: .leading)
    }

    // Signed-in: the modular, reorderable, hideable sections (order + visibility from Settings).
    @ViewBuilder
    private func liveCard(p: Palette, title: String, sColor: Color, wColor: Color, ringC: Color,
                          liveAccent: Color, liveDot: Color, liveState: LiveState, reauth: Bool) -> some View {
        // The chart element folds the whole chart section away, dropping its divider too.
        // A section that is going to draw nothing is dropped BEFORE the loop, not left in to render
        // empty: the separator between sections is decided by position in this list, so an
        // always-present-but-empty section would leave a hairline with nothing under it. That is why
        // "chats" is filtered on whether anything is actually burning, not just on its setting.
        let sections = drawnSections
        VStack(alignment: .leading, spacing: 0) {
            if reauth { reauthBanner(p).padding(.bottom, 13) }
            ForEach(Array(sections.enumerated()), id: \.element) { idx, sec in
                if idx > 0, settings.popoverDividers {
                    // Flat 1px divider hairline (gradient dividers were cut). Chrome-gated;
                    // when off, the 12pt block spacing alone separates sections.
                    Rectangle().fill(p.divider).frame(height: 1)
                        .padding(.vertical, settings.popoverCompact ? 10 : 12)
                } else if idx > 0 {
                    Spacer().frame(height: settings.popoverCompact ? 16 : 20)
                }
                switch sec {
                case .header:
                    // Centred, not baseline-aligned. The heading is now a single concatenated Text
                    // whose baseline comes from its first run, so a baseline-aligned badge beside
                    // it sat visibly off the line.
                    HStack(alignment: .center, spacing: 8) {
                        // ONE Text, not two in a stack. As two, minimumScaleFactor shrank each
                        // separately: the plan name scaled down to 60% and truncated to
                        // "Claude Max..." while the word "usage" stayed at full size beside it, so
                        // the label ended up looking bigger than the thing it labels. Concatenated
                        // runs scale together, and the plan is the part that must survive.
                        (Text(title).font(.system(size: 15.5, weight: .bold)).foregroundColor(p.ink)
                         + Text(" usage").font(.system(size: 14, weight: .medium)).foregroundColor(p.faint))
                            .tracking(-0.1)
                            // 0.7, not 0.8: beside the OVER LIMIT badge "Claude Ultra usage" lost
                            // its last word to an ellipsis at the default card width, and the plan
                            // name is the part that must survive.
                            .lineLimit(1).minimumScaleFactor(0.7).layoutPriority(1)
                        Spacer(minLength: 6)
                        // Quiet-hours moon: a crescent leading the badge, text in the
                        // tooltip so the header title keeps its room; distinct from the connection state
                        // (data can be LIVE while alerts are muted).
                        if settings.quietHoursActive() {
                            Image(systemName: "moon.fill").font(.system(size: 10))
                                .foregroundStyle(p.faint).fixedSize()
                                .help("Alerts quiet until \(settings.quietUntilString)")
                                .accessibilityLabel("Alerts quiet until \(settings.quietUntilString)")
                        }
                        StatusBadge(state: liveState, over: snapshot.primaryOver, reauth: reauth, liveColor: liveDot, p: p,
                                    updated: snapshot.liveUpdated, retryAt: snapshot.liveRetryAt,
                                    period: period, anchor: refreshAnchor, heartbeat: heartbeat, onTap: onRefresh,
                                    tipAbove: (sections.firstIndex(of: .header) ?? 0) * 2 >= sections.count)
                            .fixedSize()
                    }
                    // Header aura CUT: its attention job transfers to the redline bloom.
                    .zIndex(1)   // keep the badge's hover tooltip above the following divider/section
                case .session:
                    sessionSection(p: p, sColor: sColor, ringC: ringC, liveState: liveState)
                case .chart:
                    chartSection(p: p, liveAccent: liveAccent, ringC: ringC, flush: plateIsLast)
                case .week:
                    weekSection(p: p, wColor: wColor)
                case .chats:
                    BurningChatsSection(live: live, p: p, accent: liveAccent,
                                        explain: settings.popoverExplain,
                                        truncation: settings.chatTruncation,
                                        eyebrows: settings.popoverEyebrows,
                                        chatsOpen: $settings.chatsExpanded)
                }
            }
            // Developer API spend: one opt-in line at the very bottom, only when a key is
            // configured. No key -> neither this line nor its hairline exist, layout byte-for-byte unchanged.
            if settings.showDeveloperApiLine, apiSpend.configured, apiSpend.error == nil {
                // Routed through the section separator so it honours the dividers setting and the
            // compact spacing system, instead of being a hand-rolled copy that ignores both.
            if settings.popoverDividers { Rectangle().fill(p.divider).frame(height: 1).padding(.vertical, settings.popoverCompact ? 10 : 12) }
                developerApiLine(p)
            }
        }
    }

    // The one Developer-API line: a separate account, so it never merges into the SESSION or WEEK
    // percent blocks. Eyebrow + connection dot on the left, dollars (its only unit) right-aligned.
    private func developerApiLine(_ p: Palette) -> some View {
        HStack(spacing: 7) {
            Text("DEVELOPER API").font(.system(size: 9.5, weight: .semibold)).tracking(1.0).foregroundStyle(p.sub).fixedSize()
            Circle().fill(p.live).frame(width: 5, height: 5)
            Spacer(minLength: 6)
            Text("$\(Int(apiSpend.monthToDate.rounded())) mo · $\(Int(apiSpend.lastDay.rounded())) \(apiSpend.lastDayLabel)")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.sub)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Developer API spend, \(Int(apiSpend.monthToDate.rounded())) dollars this month, \(Int(apiSpend.lastDay.rounded())) dollars \(apiSpend.lastDayLabel)")
    }

    private func sessionSection(p: Palette, sColor: Color, ringC: Color, liveState: LiveState) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            eyebrow("Session", p, note: "Claude counts usage in 5-hour sessions. This is the current one: how much is used, and the time until a fresh session starts.")
            if snapshot.over { OverPill(color: p.overLimit).padding(.bottom, 7) }
            // Hero numeral and the draining reset ring share the top row; the cost and status lines run
            // full-width beneath so they share the left edge with the bar and never get boxed/truncated.
            HStack(alignment: .top, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    // Hero numeral: INK at rest, warming to the session L+-7 gradient FROM the
                    // heavy tier, flat overLimit past 100%. There is no permanent gradient - the card is a cool
                    // instrument until you burn hot.
                    let warmth = snapshot.over ? 1.0 : max(0, min(1, (snapshot.sessionPct - (settings.alertSessionAt - 0.15)) / 0.15))
                    let heroBase = Color(nsColor: NSColor(p.ink).blended(to: NSColor(sColor), CGFloat(warmth)))
                    let heroText = heroPercent(snapshot.sessionPct)
                    Text(heroText)
                        .font(.system(size: 60, weight: .semibold, design: .serif)).tracking(-0.5)
                        .foregroundStyle(snapshot.over ? AnyShapeStyle(p.overLimit)
                            : warmth > 0.02 ? AnyShapeStyle(LinearGradient(colors: [heroBase.brighten(0.10 * warmth), heroBase], startPoint: .top, endPoint: .bottom))
                            : AnyShapeStyle(p.ink))
                        // The rolling-number animation counts integers, so it cannot animate "<1".
                        // It is switched off for that one case rather than forced.
                        .monospacedDigit()
                        .numberAnim(reduce || heroText == "<1" ? .none : settings.numberStyle,
                                    Int((snapshot.sessionPct * 100).rounded()))
                        .scaleEffect(milestonePulse ? 1.035 : 1, anchor: .leading)
                    Text("%").font(.system(size: 28, weight: .regular, design: .serif)).foregroundStyle(p.sub)
                }
                // The session block reads as ONE element with the full sentence.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Session")
                .accessibilityValue({
                    var s = snapshot.over ? "limit reached" : "\(heroPercent(snapshot.sessionPct)) percent used"
                    if settings.showCost { s += ", about \(money1k(snapshot.sessionCost))" }
                    if let r = snapshot.sessionResetAt { s += ", \(weekLeftString(r)) until reset" }
                    return s
                }())
                .accessibilityAddTraits(.updatesFrequently)
                // Milestone pulse: UPWARD crossings of 25 / 50 / 75 / the user's threshold.
                // Numeral only, scale 1.0 -> 1.035 -> 1.0 on a 480ms settle, deduped for 10 minutes so a
                // value oscillating across a line does not strobe.
                .onChange(of: snapshot.sessionPct) { new in
                    let old = lastSessionPct; lastSessionPct = new
                    guard !reduce else { return }
                    let marks = [0.25, 0.50, 0.75, settings.alertSessionAt]
                    for m in marks where old < m && new >= m {
                        let key = Int((m * 1000).rounded())
                        if let fired = milestoneFiredAt[key], Date().timeIntervalSince(fired) < OneShot.milestone { continue }
                        milestoneFiredAt[key] = Date()
                        withAnimation(.settle) { milestonePulse = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + Dur.d240) {
                            withAnimation(.settle) { milestonePulse = false }
                        }
                        break   // one heartbeat per commit even if two lines are crossed at once
                    }
                }
                Spacer(minLength: 0)
                if settings.showTimeRing {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    let rt = ringText(snapshot.sessionResetAt)
                    // Reset-imminent pulse: under 15 minutes to reset, the ring softly breathes -
                    // "hold on, a fresh window is close."
                    let secsLeft = snapshot.sessionResetAt.map { $0.timeIntervalSince(ctx.date) } ?? .infinity
                    let breathe = secsLeft > 0 && secsLeft < 10 * 60 && !reduce
                    // One Pulse: breathe on the BurnClock tier period, not a free-running rate.
                    let tier = BurnClock.tier(usage: snapshot.sessionPct, over: snapshot.over,
                                              burnRatio: min(2, live.norm * 2), threshold: settings.alertSessionAt,
                                              tokensFlowing: live.active)
                    let ph = breathe ? (1 - cos(ctx.date.timeIntervalSinceReferenceDate * 2 * .pi / tier.period)) / 2 : 0
                    TimeRing(frac: rt.0, big: rt.1, small: rt.2, track: p.track, ink: p.ink, faint: p.faint, ring: ringC, size: 62)
                        .shadow(color: ringC.opacity(0.18 + 0.30 * ph), radius: breathe ? 5 : 0)
                        .accessibilityLabel("Session resets in \(rt.1) \(rt.2)")
                }
                }
            }.padding(.top, 2)
            if !sessionMeta().isEmpty {
                Text(sessionMeta())
                    .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.sub).padding(.top, 8).lineLimit(1)
                    .help("What this session's usage would have cost at pay-as-you-go API prices (you are not billed this; your subscription covers it), and how many tokens per minute are flowing right now. Tokens are the small chunks of text Claude reads and writes.")
            }
            // The forecast line is user-hideable, but the over-limit / offline STATE cue always shows
            // (it is a fact about the data, not a projection).
            if (settings.showForecastLine || snapshot.over || liveState == .offline || liveState == .stale),
               let st = sessionStateLine(liveState, sColor, p) {
                // 11.5 regular, not 13 medium. This is context under the number, and it was set
                // HEAVIER than the cost line directly above it, so the quietest fact on the card
                // was also its boldest. Weight and colour are reserved for the warning and
                // over-limit branches, which set their own colour through st.1.
                Text(st.0).font(.system(size: 11.5)).foregroundStyle(st.1).padding(.top, 2).lineLimit(1)
                                }
            // Flat fill at rest; the glow and the overLimit tint are redline-only.
            HBar(pct: snapshot.sessionPct, color: sColor, track: p.track, height: 7,
                 redline: snapshot.over ? 1 : max(0, (min(1, snapshot.sessionPct) - 0.85) / 0.15),
                 overLimit: p.overLimit, a11yLabel: "Session usage").padding(.top, 13)
        }
    }

    // The chart in its own quiet card: a 4% ink tint, not elevation (no inner shadow).
    // `flush` is set when this plate is the last thing the card draws (see plateIsLast): the card
    // then gives it zero bottom padding and the plate meets the card's own edge.
    private func chartSection(p: Palette, liveAccent: Color, ringC: Color, flush: Bool) -> some View {
        // No session limit: the session burndown has nothing to draw, so it is left out here.
        let kinds = snapshot.sessionLimitAbsent ? settings.chartKinds.filter { $0 != .sessionBurndown } : settings.chartKinds
        return MonitorChart(live: live, kinds: kinds, sessionPct: snapshot.sessionPct,
                     weeklyPct: snapshot.weeklyPct, accent: liveAccent, secondary: ringC, p: p,
                     anchor: refreshAnchor, period: period, burnSpan: settings.burnSpan,
                     chartStyle: settings.chartStyle, showCadence: settings.showCountdownRing,
                     sessionResetAt: snapshot.sessionResetAt, weeklyResetAt: snapshot.weeklyResetAt,
                     chartDays: settings.chartDays, modelLimits: snapshot.modelLimits,
                     chartHover: settings.chartHover,
                     plotH: kChartH + CardResize.clampB(settings.cardChartBoost),
                     truncation: settings.chatTruncation, records: records,
                     historyLoading: historyLoading, explain: settings.popoverExplain,
                     sessionLimitAbsent: snapshot.sessionLimitAbsent,
                     hiddenSeries: Set(settings.hiddenUsageSeries),
                     onToggleSeries: { key in
                         if let i = settings.hiddenUsageSeries.firstIndex(of: key) {
                             settings.hiddenUsageSeries.remove(at: i)
                         } else {
                             settings.hiddenUsageSeries.append(key)
                         }
                     },
                     settings: settings, compact: settings.popoverCompact)
            // The width the charts get is the card's 16pt padding PLUS this box's own inset, and
            // cutting the inset alone just moved the charts up against the box edge. So the box
            // reaches OUT instead: -9 against the card's 16 leaves a 7pt margin outside it, while
            // the inset inside stays at 10 so nothing touches the border. Thin outside, roomy
            // inside, and the charts end up 12pt wider than they were before any of this.
            // 16 (card) - 9 (box reaches out) + 9 (inset) puts box content exactly on the card's
            // 16pt grid. It was an inset of 10, which landed everything inside the box one point
            // off the column every other section sits on: invisible alone, and the reason the box
            // never quite lined up with the rows above it.
            // The inset stays at its full value at the bottom in the flush case too: only the
            // plate SURFACE reaches the card edge, never the charts drawn on it.
            // Compact tightens the inset with everything else, because on a chart-heavy card this
            // band is paid twice over, once at each end of the tallest section in the card.
            .padding(.horizontal, 9).padding(.vertical, settings.popoverCompact ? 9 : 11)
            // The fill FOLLOWS THE SURFACE. p.raisedBg is opaque, so on a Clear or heavily faded
            // card the plate was the one solid rectangle on an otherwise see-through card: it read
            // as a panel dropped on top rather than as the 4% ink tint the design calls for. With
            // no surface behind it the plate becomes exactly that tint and nothing more.
            // The radius is derived rather than fixed: at the card's own 6..22 range a hardcoded 12
            // made the plate's top corners ROUNDER than the card containing them below a radius of
            // 14. Two off the card's own value, clamped, and at the default 14 it still yields 12.
            .background(PlateShape(radius: min(12, max(6, settings.glassCornerRadius - 2)),
                                   squareBottom: flush)
                .fill(settings.surfaceIsVisible ? AnyShapeStyle(p.raisedBg)
                                                : AnyShapeStyle(p.ink.opacity(0.04))))
            .padding(.horizontal, -kPlateOutset)
    }

    private func weekSection(p: Palette, wColor: Color) -> some View {
        // Layout groups by SCOPE so nothing reads out of place:
        //   ALL MODELS  -> the big weekly % + its 7-day history spark (both are the whole-account total)
        //   PER MODEL   -> the model caps that have their own weekly limit (Fable), always visible since
        //                  a cap can be the binding constraint; then a COLLAPSED "by model" share split.
        // The share split is one segmented bar (not per-model progress bars), so a model never shows two
        // separate bars, and the spark no longer sits marooned between a cap row and the share list.
        // A plan with no session limit (verified Ultra) has one constraint, and it is this one.
        // It still draws as the same row every other plan gets: the percentage, its bar, and the
        // time left written out in words beside the heading. For a while such a plan drew the week
        // as a 60pt hero with a countdown ring instead, and the ring replaced the words. A small
        // unlabelled circle did not read as "time left in the week" (2026-11-12), so the row is
        // back and the words with it.
        let weeklyOnly = snapshot.sessionLimitAbsent
        let resetCaption = settings.showWeekResets ? snapshot.weeklyResetAt.map { weekLeftString($0) + " left" } : nil
        let caps = snapshot.modelLimits
        let usage = snapshot.modelUsage
        // With eyebrows off the header row has nothing left to hold but the reset caption, and a
        // caption alone on a full-width row floats above a percentage it does not obviously belong
        // to. The row goes entirely and the caption hangs off the trailing edge of the percent row
        // below, which already ends in a bar with room to give.
        let hungCaption = settings.popoverEyebrows ? nil : resetCaption
        return VStack(alignment: .leading, spacing: 0) {
            if settings.popoverEyebrows {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("THIS WEEK").font(.system(size: 11, weight: .semibold)).tracking(1.4).foregroundStyle(p.sub)
                    InfoDot(text: (weeklyOnly ? "This plan has a weekly limit and no five-hour session, so this is the one number to watch: how much of the week is used, and the time until it resets."
                                        : "Your weekly allowance across every model.")
                            // The second sentence promises rows that only exist when the
                            // service reports per-model caps, so it is only said then.
                            + (snapshot.modelLimits.isEmpty ? ""
                               : " Some models also carry their own weekly cap, listed below."),
                            p: p, accent: Color(hex: settings.accentHex), on: settings.popoverExplain)
                    Spacer(minLength: 8)
                    if let rc = resetCaption {
                        Text(rc).font(.system(size: 12, design: .monospaced)).foregroundStyle(p.sub).lineLimit(1)
                    }
                }.padding(.bottom, settings.popoverCompact ? 6 : 8)
            }
            // ── ALL MODELS: the weekly pool everything counts against ──
            if settings.showWeekPercent {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        let weekText = heroPercent(snapshot.weeklyPct)
                        Text(weekText)
                            .font(.system(size: 30, weight: .semibold, design: .serif)).tracking(-0.25)
                            .foregroundStyle(wColor)
                            .monospacedDigit()
                            .numberAnim(reduce || weekText == "<1" ? .none : settings.numberStyle,
                                        Int((snapshot.weeklyPct * 100).rounded()))
                        Text("%").font(.system(size: 15, weight: .regular, design: .serif)).foregroundStyle(p.sub)
                    }
                    HBar(pct: snapshot.weeklyPct, color: wColor, track: p.track, height: 5, a11yLabel: "Weekly usage, all models").padding(.bottom, 6)
                    if let rc = hungCaption {
                        Text(rc).font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(p.sub).lineLimit(1).fixedSize()
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("This week, all models")
                .accessibilityValue("\(heroPercent(snapshot.weeklyPct)) percent used"
                                    + (hungCaption.map { ", \($0)" } ?? ""))
            } else {
                HStack(alignment: .center, spacing: 8) {
                    HBar(pct: snapshot.weeklyPct, color: wColor, track: p.track, height: 5, a11yLabel: "Weekly usage")
                    if let rc = hungCaption {
                        Text(rc).font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(p.sub).lineLimit(1).fixedSize()
                    }
                }.padding(.top, 4)
            }
            // Where the week went, by surface, when the service reports it. Directly under the
            // total it splits, before the history and the per-model rows.
            if !snapshot.weeklyBreakdown.isEmpty { surfaceRow(p) }
            // 7-day history belongs with the all-models total, right beneath it.
            if settings.showLast7Days, dailySpark.contains(where: { $0 > 0 }) {
                // Label LEADING, data trailing, like every other row in the card. This one was the
                // exception: its label sat on the right while its bars sat on the left, so the
                // eye had to switch sides to read a section that lives directly under THIS WEEK.
                HStack(alignment: .bottom, spacing: 5) {
                    // Secondary eyebrow tier: 9.5 semibold, tracking 1.0. It was 9 BOLD at 0.8, a fourth
            // size and a weight nothing else in the card uses.
            Text("LAST 7 DAYS").font(.system(size: 9.5, weight: .semibold)).tracking(1.0)
                        .foregroundStyle(p.sub).padding(.bottom, 1).fixedSize()
                    // The row-level .help() this replaces would have fired UNDER the mark too,
                    // showing the same sentence twice. One affordance per thing.
                    InfoDot(text: "Your daily usage over the last 7 days. The tallest bar is your busiest day, and today is the highlighted bar on the right.",
                            p: p, accent: Color(hex: settings.accentHex), on: settings.popoverExplain)
                        .padding(.bottom, 1)
                    Spacer(minLength: 8)
                    HStack(alignment: .bottom, spacing: 3) {   // 5pt bars / 3pt gap (design annotation 9)
                        ForEach(Array(dailySpark.suffix(7).enumerated()), id: \.offset) { i, v in
                            let isToday = i == min(6, dailySpark.count - 1)
                            RoundedRectangle(cornerRadius: 1)
                                .fill(isToday ? wColor : wColor.opacity(0.55))
                                .frame(width: 5, height: 3 + 13 * max(0, min(1, v)) + (isToday ? 1 : 0))
                        }
                    }
                }
                .frame(height: 16, alignment: .bottom).padding(.top, 8)
                // Seven days of real numbers that a screen reader could not see at all: the bars are
                // bare rectangles, and the eyebrow beside them named the section without saying
                // anything about the data. Spoken as one summary rather than seven anonymous bars.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Last 7 days")
                .accessibilityValue(sevenDaySpoken)
            }
            // ── PER MODEL: caps (a model with its own weekly limit) stay visible; the share split hides ──
            if !caps.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(caps) { capRow($0, p, wColor) }
                }.padding(.top, 12)
            }
            if settings.showOpusShare, !usage.isEmpty {
                // The mark sits OUTSIDE the disclosure button. Nested inside its label, the button
                // would swallow the tap and the explanation could never open. Text and chevron are
                // each their own button, so the row still collapses from either end.
                HStack(spacing: 6) {
                    Button { withAnimation(.emberEase(Dur.d120)) { settings.modelsExpanded.toggle() } } label: {
                        HStack(spacing: 6) {
                            // No subtitle. "share of week" could not fit beside the heading at any
                            // card width and rendered as "share...", which is not a word. The info
                            // mark next to it says the same thing properly.
                            Text("BY MODEL").font(.system(size: 9.5, weight: .semibold)).tracking(1.0)
                                .foregroundStyle(p.sub).fixedSize()
                        }
                        .frame(height: 22)              // the row already owns this height; the
                        .contentShape(Rectangle())      // button had been hit-testing under 18
                    }.buttonStyle(.plain).focusable(false)
                    .accessibilityLabel("By model")
                    .accessibilityHint(settings.modelsExpanded ? "Hides the per-model split" : "Shows the per-model split")
                    .accessibilityAddTraits(settings.modelsExpanded ? [.isButton, .isSelected] : .isButton)
                    InfoDot(text: "How this week's usage splits across the models you used, as a share of the week. Click the row to see the full list.",
                            p: p, accent: Color(hex: settings.accentHex), on: settings.popoverExplain)
                    Button { withAnimation(.emberEase(Dur.d120)) { settings.modelsExpanded.toggle() } } label: {
                        HStack(spacing: 0) {
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(p.faint).rotationEffect(.degrees(settings.modelsExpanded ? 90 : 0))
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).focusable(false)
                    // The chevron is a second way to press the SAME control, so it is decoration as
                    // far as a screen reader is concerned. Announced separately it would read as an
                    // unnamed button that does something unexplained.
                    .accessibilityHidden(true)
                }.frame(height: 22).padding(.top, caps.isEmpty ? 12 : 9)
                if settings.modelsExpanded {
                    ByModelSplit(usage: usage, p: p).padding(.top, 6)
                }
            }
        }
    }

    private func capRow(_ m: ScopedLimit, _ p: Palette, _ wColor: Color) -> some View {
        CapLimitRow(m: m, p: p, barColor: wColor)
    }

    // The week by surface (Claude Code / Chats / Cowork / Other), as the usage service reports
    // it: one segmented bar and a packed legend, the same shape as BY MODEL so the two splits
    // read as siblings. Shares of the week's usage, so a surface that used nothing is not drawn.
    private func surfaceRow(_ p: Palette) -> some View {
        let rows = snapshot.weeklyBreakdown.filter { $0.pct > 0 }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("BY SURFACE").font(.system(size: 9.5, weight: .semibold)).tracking(1.0)
                    .foregroundStyle(p.sub).fixedSize()
                InfoDot(text: "Where this week's usage came from: Claude Code, chats on claude.ai, Cowork, or anything else, each as a share of the week.",
                        p: p, accent: Color(hex: settings.accentHex), on: settings.popoverExplain)
            }
            ByModelSplit(usage: rows.map { ModelUse(label: $0.label, cost: 0, share: $0.pct) }, p: p,
                         hue: { surfaceHue($0, $1) })
        }
        .padding(.top, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("This week by surface")
        .accessibilityValue(rows.map { "\($0.label) \(Int(($0.pct * 100).rounded())) percent" }.joined(separator: ", "))
    }

    // Re-auth banner: the token expired; tap to sign in again.
    private func reauthBanner(_ p: Palette) -> some View {
        Button(action: onSignIn) {
            HStack(spacing: 9) {
                Image(systemName: "key.fill").font(.system(size: 11))
                Text("Sign-in expired").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 6)
                Text("Sign in").font(.system(size: 11, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(p.overLimit)
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: 9).fill(p.overLimit.opacity(0.13)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(p.overLimit.opacity(0.30), lineWidth: 1))
        }.buttonStyle(.plain)
    }

    // Signed-out: an inline sign-in card replaces the whole popover body.
    private func signedOutCard(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(kAppName).font(.system(size: 16, weight: .bold, design: .serif)).foregroundStyle(p.ink)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.system(size: 9))
                    Text("SIGNED OUT").font(.system(size: 10, weight: .bold)).tracking(0.8).lineLimit(1)
                }.fixedSize().foregroundStyle(p.sub).padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(p.faint.opacity(0.22)))
            }.padding(.bottom, 13)
            Rectangle().fill(p.divider).frame(height: 1)
            VStack(spacing: 0) {
                LivingFlameMark(size: 34).padding(.top, 16).padding(.bottom, 12)   // living in the sign-in card
                Text("Connect your plan").font(.system(size: 19, weight: .semibold, design: .serif)).foregroundStyle(p.ink)
                Text("See your session and weekly usage the moment you sign in.")
                    .font(.system(size: 13)).foregroundStyle(p.sub).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 200)
                    .padding(.top, 4).padding(.bottom, 16)
                Button(action: onSignIn) {
                    Text("Sign in with Claude").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(RoundedRectangle(cornerRadius: 9).fill(p.session))
                }.buttonStyle(.plain)
                Button(action: onOpenLogs) {
                    Text("Open diagnostic logs").font(.system(size: 12)).foregroundStyle(p.sub)
                }.buttonStyle(.plain).padding(.top, 10)
                HStack(spacing: 5) {
                    Image(systemName: "lock.fill").font(.system(size: 9))
                    Text(kTrustSentence).font(.system(size: 11)).multilineTextAlignment(.center)
                }.foregroundStyle(p.faint).padding(.top, 13)
            }.frame(maxWidth: .infinity).padding(.top, 14)
        }
    }

    // Warming-up skeleton: cold start, before the first data lands.
    private func skeletonCard(_ p: Palette) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                // The connected header's exact spec. This state ran a sans version of it, so the
                // wordmark visibly changed shape the moment real data landed.
                Text(kAppName).font(.system(size: 16, weight: .bold, design: .serif)).foregroundStyle(p.ink)
                Text("usage").font(.system(size: 16, weight: .semibold)).foregroundStyle(p.faint)
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: "clock").font(.system(size: 9, weight: .bold))
                    Text("WARMING UP").font(.system(size: 10, weight: .bold)).tracking(0.8).lineLimit(1)
                }.fixedSize().foregroundStyle(p.warning).padding(.horizontal, 9).padding(.vertical, 4)
                    .background(Capsule().fill(p.warning.opacity(0.16)))
            }.padding(.bottom, 13)
            Rectangle().fill(p.divider).frame(height: 1).padding(.bottom, 14)
            eyebrow("Session", p)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 12) { Skeleton(w: 120, h: 48, p: p); Skeleton(w: 60, h: 13, p: p) }
                Spacer()
                Skeleton(w: 62, h: 62, p: p, circle: true)
            }
            Skeleton(w: nil, h: 7, p: p).padding(.top, 14)
            Rectangle().fill(p.divider).frame(height: 1).padding(.vertical, 14)
            Skeleton(w: nil, h: 74, p: p, radius: 12)
        }
    }
}

// One expanding-and-fading ring - fires once per refresh (recreated via .id).
private struct PingRing: View {
    var color: Color
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        Circle().stroke(color, lineWidth: 1).frame(width: 7, height: 7)
            .scaleEffect(on ? 2.1 : 1).opacity(on ? 0 : 0.45)
            .onAppear { if !reduce { withAnimation(.easeOut(duration: 0.9)) { on = true } } }   // reduce motion: static ring
    }
}

struct StatusBadge: View {
    var state: LiveState
    var over: Bool = false
    var reauth: Bool = false
    var liveColor: Color
    var p: Palette
    var updated: Date?
    /// When the app will try again after being rate limited, so the tooltip can say so.
    var retryAt: Date?
    var period: Double = 30
    var anchor: Date = Date()      // when the current refresh cycle started (pings the dot)
    var heartbeat: Int = 0         // bumped ONLY by a gated refresh heartbeat
    var onTap: () -> Void = {}
    var tipAbove: Bool = false     // show the tooltip above the badge (when the header sits low in the card)
    @State private var pingID = 0
    @State private var bump = false
    @State private var hoverTip = false
    @State private var hoverToken = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduce

    private enum Kind { case live, est, stale, rate, offline, reauth, over }
    private var kind: Kind {
        if over { return .over }
        if reauth { return .reauth }
        switch state {
        case .live: return .live
        case .est: return .est
        case .stale: return .stale
        case .rateLimited: return .rate
        case .offline: return .offline
        }
    }
    private var label: String {
        switch kind {
        case .live: return "Live"; case .est: return "Est"
        case .stale:                                   // STALE shows its age
            if let u = updated {
                let s = max(0, Date().timeIntervalSince(u))
                return "Stale " + (s < 3600 ? "\(Int(s / 60))m" : "\(Int(s / 3600))h")
            }
            return "Stale"
        // "Limited", not "Rate-limited": the longer word is what crowded the plan name out of the
        // header at the default card width, and the hourglass glyph plus the tooltip already say
        // which kind of limit this is.
        case .rate: return "Limited"; case .offline: return "Offline"
        case .reauth: return "Re-auth"; case .over: return "Over limit"
        }
    }
    // Distinct roles per state (no longer borrowing amber/rust from the accent ramp).
    private var tint: Color {
        switch kind {
        case .live: return liveColor
        case .est, .stale, .rate: return p.warning
        case .offline: return p.sub
        case .reauth, .over: return p.overLimit
        }
    }
    // Leading glyph so the state never reads by color alone. Live uses a pulsing dot instead.
    private var icon: String? {
        switch kind {
        case .live: return nil
        case .est: return "circle"
        case .stale: return "clock.arrow.circlepath"
        case .rate: return "hourglass"
        case .offline: return "wifi.slash"
        case .reauth: return "key.fill"
        case .over: return "exclamationmark.triangle.fill"
        }
    }
    private func fire() {
        pingID += 1
        guard !reduce else { return }   // reduce motion: no dot bump
        // Heartbeat flare at T+80: scale 1.0 -> 1.35 -> 1.0 on the flare curve, 720ms total.
        withAnimation(.flare(Dur.d240)) { bump = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + Dur.d240) {
            withAnimation(.emberEase(Dur.d480)) { bump = false }
        }
    }
    private var tipText: String {
        // Every state explains itself in plain English: the badge is jargon to a
        // stranger, so the tooltip says what the state means and what to do about it.
        let age: String? = updated.map {
            let s = max(0, Date().timeIntervalSince($0))
            return s < 60 ? "\(Int(s))s" : s < 3600 ? "\(Int(s / 60))m" : "\(Int(s / 3600))h"
        }
        switch kind {
        case .live:
            return "Live: numbers straight from Claude's usage service." + (age.map { " Updated \($0) ago," } ?? "") + " click to refresh"
        case .est:
            return "Estimated from the Claude logs on this Mac. Sign in and turn on live usage for exact numbers. Click to refresh"
        case .stale:
            return "Live data is older than expected" + (age.map { " (\($0) ago)" } ?? "") + ". Showing the last numbers received. Click to retry"
        case .rate:
            // The wait is named, because a silent backoff looks exactly like frozen numbers.
            let wait = retryAt.map { max(0, Int($0.timeIntervalSinceNow.rounded())) }
            return "Claude's usage service is asking us to slow down. Burndown retries gently on its own"
                + (wait.map { ". Trying again in \($0)s" } ?? "")
        case .offline:
            return "Could not reach Claude. Showing the last known numbers. Click to retry"
        case .reauth:
            return "Your sign-in expired or was revoked. Open Account from the menu and sign in again"
        case .over:
            return "You have hit this limit. Claude pauses until the window resets"
        }
    }

    var body: some View {
        let c = tint
        HStack(spacing: 5) {
            if kind == .live {
                ZStack {
                    PingRing(color: c).id(pingID)
                    // Between heartbeats the LIVE dot breathes 0.80 + 0.20b on the tier
                    // period; its ping scales 1.0 -> 1.35 -> 1.0 (7.4).
                    // A REAL CABasicAnimation (see BreathDot), not SwiftUI's `.repeatForever`.
                    // SwiftUI does not hand a repeating animation to the render server: it keeps its own
                    // display link running and re-lays out the whole hosting view every frame. This one
                    // dot was costing ~23% of a core in the floating window. Core Animation interpolates
                    // out of process instead, so the app does no per-frame work at all.
                    BreathDot(color: c, size: 6, lo: 0.80, hi: 1.0,
                              period: BurnTier.idle.period, still: reduce)
                        .frame(width: 6, height: 6)
                        .scaleEffect(bump ? 1.35 : 1)
                }.frame(width: 7, height: 7)
            } else if let ic = icon {
                Image(systemName: ic).font(.system(size: 9, weight: .bold))
            }
            // Tracking 0.5, not 0.8. The badge shares the header line with the plan name, and at
            // the default 264pt width the widest states pushed the title down to "Claude Max 2…",
            // which is not a truncation a reader can decode: it reads as a different plan.
            Text(label.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.5)
        }
        .foregroundStyle(c)
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(Capsule().fill(c.opacity(0.16)))
        .contentShape(Capsule())
        // A click IS the acknowledgement. The heartbeat ping below deliberately stays silent when a
        // refresh changes nothing, which is right for the automatic cycle and wrong for the one case
        // where a person pressed the badge and is waiting to see that something happened: a manual
        // refresh that returns identical numbers used to give no feedback anywhere in the card.
        // (The menu bar glyph has always flared on manual refresh; only the badge went quiet.)
        .onTapGesture { fire(); onTap() }
        // Fast custom tooltip (~600ms) - the system .help() tooltip takes ~2s, and AppKit does not
        // run .help tooltips inside an NSPopover at all. Anchored to the badge's trailing edge so it
        // flows left into the card, and flipped above when the header sits low.
        .overlay(alignment: tipAbove ? .bottomTrailing : .topTrailing) {
            if hoverTip {
                // WRAPS, never one long line. These strings run to ~85 characters, and at a natural
                // single-line width that is ~400pt inside a card whose MINIMUM width is 264pt, so
                // the tooltip ran off both edges and the card clipped it: the explanation was
                // unreadable in exactly the state that needed explaining.
                // The width is FIXED, not a maximum. An overlay is proposed the size of the view it
                // decorates, and this badge is about 86pt wide, so a maxWidth could never widen past
                // that proposal: the text wrapped into a column one word per line. A fixed width
                // overrides the proposal, and 220pt is a comfortable two or three lines for every
                // string above at every card size.
                Text(tipText).font(.system(size: 10, weight: .medium)).foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 220, alignment: .leading)
                    .padding(.horizontal, 7).padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.primary.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.18), radius: 5, y: 2)
                    .offset(y: tipAbove ? -26 : 26).zIndex(10).transition(.opacity)
            }
        }
        .onHover { inside in
            if inside {
                let token = UUID(); hoverToken = token
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if hoverToken == token { withAnimation(.easeOut(duration: 0.12)) { hoverTip = true } }
                }
            } else { hoverToken = UUID(); withAnimation(.easeOut(duration: 0.1)) { hoverTip = false } }
        }
        // The heartbeat fires only when the refreshed data actually changed what is
        // displayed (gated + 5s rate-limited in UsageEngine). A silent refresh is silent.
        .onChange(of: heartbeat) { _ in if kind == .live { fire() } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Connection status: \(label)")
        .accessibilityValue(tipText)
        .accessibilityAddTraits(.isButton)
    }
}


// MARK: - MonitorChart (the real, instrumented analytics chart)


private func fmtMins(_ m: Double) -> String { m >= 90 ? String(format: "%.1fh", m / 60) : "\(Int(m.rounded()))m" }

// The in-popover chart picker (chip + overlay gallery) is gone on purpose: chart selection lives in
// Settings > Charts, which has room for real previews. The popover header now just names the chart.

/// GitHub release notes, flattened to something readable in a small pane.
///
/// Not a Markdown renderer: heading marks, emphasis and code ticks are stripped so the text reads
/// as prose, and bullets are normalised to one mark. Deliberately conservative, because this string
/// comes off the network and is only ever displayed.
func releaseNotesPlain(_ notes: String) -> String {
    var out: [String] = []
    for raw in notes.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n",
                                                                       omittingEmptySubsequences: false) {
        var l = String(raw).trimmingCharacters(in: .whitespaces)
        if l.isEmpty { if out.last != "" { out.append("") }; continue }
        var bullet = false
        while l.hasPrefix("#") { l.removeFirst() }
        l = l.trimmingCharacters(in: .whitespaces)
        if l.hasPrefix("- ") || l.hasPrefix("* ") { bullet = true; l.removeFirst(2) }
        l = l.replacingOccurrences(of: "**", with: "")
             .replacingOccurrences(of: "`", with: "")
             .trimmingCharacters(in: .whitespaces)
        if l.isEmpty { continue }
        out.append(bullet ? "\u{2022} " + l : l)
    }
    return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The chart's own time window, as a quiet dropdown in its title row.
///
/// Deliberately near-silent: the current span in the same faint ink and the same 9.5pt as the title
/// beside it, with no border, no background and no menu arrow until the pointer is over it. At rest
/// it reads as part of the title ("BURN RATE   24h"), which is information the reader wanted anyway,
/// and the whole control is about thirty points wide. The alternative shapes were a row of chips per
/// chart (a permanent second line of furniture on every chart) or scroll-to-zoom (invisible, and
/// unreachable without a trackpad).
///
/// "Follow settings" is a real entry rather than a hidden default, so a chart can be handed BACK to
/// the global setting after being changed. Without it the first click would silently and permanently
/// detach that chart from Settings, with no way to reattach it.
struct ChartSpanMenu: View {
    let kind: ChartKind
    @ObservedObject var settings: AppSettings
    let p: Palette
    /// So VoiceOver names the chart the way its title row does on a plan with no session limit.
    var sessionLimitAbsent = false
    @State private var hovering = false

    private var usesDays: Bool { kind.usesDays }
    /// A burndown's own window. Present means the default entry is "the whole window" rather than
    /// "whatever Settings says", and the options are the shorter windows it can be trimmed to.
    private var pinnedLabel: String? { kind.pinnedWindowLabel }

    private var current: String {
        if usesDays { return "\(settings.dayspan(for: kind))d" }
        if let full = pinnedLabel, settings.chartSpans[kind.rawValue] == nil { return full }
        return settings.span(for: kind).tiny
    }
    private var overridden: Bool {
        usesDays ? settings.chartDayspans[kind.rawValue] != nil
                 : settings.chartSpans[kind.rawValue] != nil
    }
    /// The default entry: back to the global setting for an ordinary chart, back to the whole
    /// limit window for a burndown.
    private var defaultTitle: String {
        pinnedLabel.map { "Whole window (\($0))" } ?? "Follow settings"
    }

    var body: some View {
        Menu {
            Button(defaultTitle) {
                if usesDays { settings.setDayspan(nil, for: kind) } else { settings.setSpan(nil, for: kind) }
            }
            Divider()
            if usesDays {
                ForEach([7, 14, 30, 90], id: \.self) { n in
                    Button("\(n) days") { settings.setDayspan(n, for: kind) }
                }
            } else {
                ForEach(AppSettings.trimOptions(for: kind)) { s in
                    Button(s.label) { settings.setSpan(s, for: kind) }
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(current)
                    .font(.system(size: 9.5, weight: overridden ? .semibold : .regular))
                    .monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 6, weight: .semibold))
                    .opacity(hovering ? 1 : 0)
            }
            .foregroundStyle(hovering ? p.sub : p.faint)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4)
                .fill(hovering ? p.ink.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        // .button + .plain, NOT .borderlessButton: the borderless style draws its own disclosure
        // arrow on the leading edge that .menuIndicator(.hidden) does not suppress, so the control
        // came out as an arrow with the span tucked behind it, and it took a focus ring on click.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .noFocusRing()
        .fixedSize()
        .onHover { hovering = $0 }
        .animation(.easeInOut(duration: 0.15), value: hovering)
        .help(pinnedLabel.map { "How much of the \($0) window this chart shows. Pick a shorter one for a closer look at the recent part of the curve." }
              ?? "Time window for this chart. Charts follow Settings until you change one here.")
        .accessibilityLabel("Time window for \(kind.label(sessionLimitAbsent: sessionLimitAbsent)): \(current)")
    }
}

struct MonitorChart: View {
    @ObservedObject var live: LiveActivity
    var kinds: [ChartKind]
    var sessionPct: Double
    var weeklyPct: Double
    var accent: Color        // session / burn series (clay / chosen accent / mono in None)
    var secondary: Color     // weekly line (slate / mono in None)
    var p: Palette
    var anchor: Date = Date()
    var period: Double = 30
    var burnSpan: ChartSpan = .h1
    var chartStyle: ChartStyle = .area
    var showCadence = true
    var sessionResetAt: Date? = nil   // burndown needs the window end to draw the pace line
    var weeklyResetAt: Date? = nil
    var chartDays: Int = 14           // span for the day-scale charts (cost, hour profile, heatmap)
    var modelLimits: [ScopedLimit] = []   // per-model weekly caps, for the Model limits chart
    var chartHover: Bool = true
    var plotH: CGFloat = kChartH   // per-chart plot height (base + the corner grip's vertical boost)
    var truncation: ChatTruncation = .middle
    var records: [UsageRecord] = []   // per-call usage records (spike attribution on hover)
    var historyLoading = false        // the first history read is still running (see UsageEngine)
    var explain = false               // self-explanation layer: each chart's blurb under its title
    /// Weekly-only plan: no session line, strip or title wording on the charts that would show one.
    var sessionLimitAbsent = false
    /// The "Session + week %" legend switches, threaded through from settings so a hidden line
    /// stays hidden after the card is closed and rebuilt.
    var hiddenSeries: Set<String> = []
    var onToggleSeries: (String) -> Void = { _ in }
    /// Contact sheets label each cell themselves, so they turn the per-chart title row off to
    /// avoid printing the name twice.
    var chrome = true
    /// Present only in the live card. Gallery previews and the screenshot renderer pass nil, so they
    /// draw no per-chart window control and keep rendering exactly as before.
    var settings: AppSettings? = nil
    /// The card's compact-spacing setting. The chart stack is the tallest thing in a chart-heavy
    /// card and honoured it nowhere, so "tighten the vertical spacing" left the block that has the
    /// most vertical spacing to give exactly as it was.
    var compact = false
    @State private var gearHover = false
    /// Each chart block's size as last laid out at rest. The size a drag freezes against.
    @State private var restSize: [ChartKind: CGSize] = [:]

    /// The card geometry the grip drag in flight started from, or nil when there is no drag.
    ///
    /// Gallery previews and the screenshot renderer pass no settings, so they can never freeze:
    /// a contact sheet must be a true render or it is not evidence of anything.
    private var resizeStart: (width: Double, boost: Double)? {
        guard let settings, settings.cardResizeInFlight else { return nil }
        return settings.cardResizeStart
    }

    /// The frozen layout box for one chart, and the transform that stretches it to the size the
    /// drag has reached. nil means "lay this chart out normally".
    ///
    /// Returns nil whenever anything needed is missing rather than guessing: no drag in flight, no
    /// start geometry, or no rest measurement for this kind yet (its first render, or a chart
    /// switched on mid-drag). The scale factors are clamped so a stale or wild measurement can
    /// only cost the chart its cursor tracking, never draw it stretched off the card.
    ///
    /// It also returns nil when the drag has travelled NOWHERE, which is what makes settle-on-pause
    /// work: a transform of exactly 1 is not worth having, and taking the normal branch instead
    /// means the chart lays out for real at the current geometry AND re-measures, so the next burst
    /// of movement stretches from what the reader is actually looking at. Settings.settleCardResize
    /// creates that condition on purpose by re-anchoring the start after the grip goes quiet.
    private func stretch(_ kind: ChartKind) -> (box: CGSize, sx: CGFloat, sy: CGFloat)? {
        guard let settings, let start = resizeStart,
              let box = restSize[kind], box.width > 1, box.height > 1 else { return nil }
        // The chart's slot and the card grow by the same number of points (the insets between them
        // are constant), and a block's height grows by exactly the boost, so both deltas are exact.
        let dw = CGFloat(CardResize.clampW(settings.cardWidth) - CardResize.clampW(start.width))
        let dh = CGFloat(CardResize.clampB(settings.cardChartBoost) - CardResize.clampB(start.boost))
        guard abs(dw) > 0.5 || abs(dh) > 0.5 else { return nil }
        let sx = min(2.5, max(0.4, (box.width + dw) / box.width))
        let sy = min(2.5, max(0.4, (box.height + dh) / box.height))
        return (box, sx, sy)
    }

    /// Everything the chart bodies read, assembled PER CHART.
    ///
    /// This used to be built once for the whole section, which is why the time window could only
    /// ever be a single global setting. The window and day span now resolve per kind, so one chart
    /// can be on the last hour while the one under it shows the week. Charts with no override
    /// resolve to the same globals as before, so nothing moves until something is changed.
    private func ctx(for kind: ChartKind) -> ChartCtx {
        // A burndown resolves to its own limit window, trimmed if the chip asks for less. It goes
        // through ctx like every other window so ChartCtx.dataKey covers the trim and the chart
        // cache cannot serve the previous one.
        let window = settings.map { $0.window(for: kind) } ?? kind.pinnedWindow ?? burnSpan.seconds
        let days = settings.map { $0.dayspan(for: kind) } ?? chartDays
        // Whether THIS chart is really being drawn as a frozen transform right now, which is not
        // the same as "a drag is in flight": a chart with no rest measurement, and every chart in
        // the moment after a settle, lays out normally. Deciding it per chart from the same call
        // the view below makes is what keeps the two in step. Claiming frozen while laying out
        // normally would be the worst of both: SwiftUI would skip the body (see ChartBodyView's
        // Equatable) and the settle would render the OLD chart at the new size.
        let frozen = stretch(kind) != nil
        var c = ChartCtx(burnSamples: live.burnSamples, usageSamples: live.usageSamples,
                 weeklySamples: live.weeklySamples, records: records,
                 sessionPct: sessionPct, weeklyPct: weeklyPct,
                 sessionResetAt: sessionResetAt, sessionLimitAbsent: sessionLimitAbsent, weeklyResetAt: weeklyResetAt,
                 modelLimits: modelLimits,
                 accent: accent, secondary: secondary, p: p,
                 // While frozen the plot height is held at the value the freeze was taken from, to
                 // match the layout box the chart is drawn inside (see `stretch`). Without this a
                 // body that did re-run would size itself past its box and be clipped. Unfrozen
                 // (including the settle) it is the live height, so the relayout is a true one.
                 plotH: frozen ? (resizeStart.map { kChartH + CGFloat(CardResize.clampB($0.boost)) } ?? plotH) : plotH,
                 frozen: frozen,
                 resizing: resizeStart != nil,
                 style: chartStyle,
                 window: window, days: days, hover: chartHover,
                 currentRate: live.rate,
                 // What is burning right now, and the reader's own truncation choice: TOP CHATS
                 // could show neither, so it marked no live chat and ignored a setting ChatRow
                 // three inches below it honours.
                 activeStreams: live.activeStreams.map { ($0.name, $0.project, $0.tok) },
                 truncation: truncation,
                 hiddenSeries: hiddenSeries, onToggleSeries: onToggleSeries)
        c.historyLoading = historyLoading
        return c
    }

    var body: some View {
        let on = live.active
        let shown = kinds.isEmpty ? [ChartKind.burnBars] : kinds
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            // One block per selected chart: a quiet title naming the view (its tooltip explains it in a
            // sentence), the body, and 14pt of air before the next (10pt compact). The gear on the
            // first row opens Settings > Charts, where selection and every chart option live.
            ForEach(Array(shown.enumerated()), id: \.element) { i, kind in
                if i > 0 { Spacer().frame(height: compact ? 5 : 7) }
                if chrome {
                HStack(spacing: 5) {
                    Text(kind.label(sessionLimitAbsent: sessionLimitAbsent).uppercased())
                        .font(.system(size: 9.5, weight: .semibold)).tracking(1.0)
                        .foregroundStyle(p.faint)
                    InfoDot(text: kind.blurb(sessionLimitAbsent: sessionLimitAbsent), p: p, accent: accent, on: explain)
                    Spacer()
                    // Every chart with a time axis gets the control. For the two burndowns it trims
                    // the visible left edge of their fixed window rather than choosing a rolling
                    // one. The pace gauge and the model caps have no time axis at all, so they
                    // still get nothing: there would be no window for the control to mean.
                    if let settings, kind.usesTimeChip {
                        ChartSpanMenu(kind: kind, settings: settings, p: p, sessionLimitAbsent: sessionLimitAbsent)
                    }
                    // One trailing slot on EVERY title row, the same width whether it holds
                    // anything or not. The gear used to sit inside the first row's HStack after
                    // its span chip, so that row's chip was pushed left by the gear's width and
                    // the chips no longer formed a column down the card. One gear is still right;
                    // it just has to cost every row the same space.
                    Group {
                        if i == 0 {
                            Button { NotificationCenter.default.post(name: .openChartSettings, object: nil) } label: {
                                Image(systemName: "gearshape").font(.system(size: 10.5))
                                    .foregroundStyle(gearHover ? p.sub : p.faint).opacity(gearHover ? 1 : 0.5)
                            }
                            .buttonStyle(.plain).focusable(false)
                            .accessibilityLabel("Choose charts and chart options")
                            .onHover { gearHover = $0 }
                            .animation(.easeInOut(duration: 0.15), value: gearHover)
                        } else {
                            // A REAL view, not an empty branch. An HStack drops a nil child from
                            // its layout entirely, frame modifier and all, so the first version of
                            // this reserved nothing on the other rows and the column stayed ragged
                            // by exactly the slot's width plus one gap.
                            Color.clear.frame(height: 1)
                        }
                    }
                    .frame(width: kChartTitleTrailingSlot, alignment: .trailing)
                }
                }
                let block = ChartBodyView(kind: kind, ctx: ctx(for: kind))
                    .equatable()   // frozen charts compare equal, so the body is skipped too
                    // Only the chart that actually HOSTS the indicator reserves room for it. The
                    // flag defaulted to true and was never set per chart, so all of them held back
                    // 52 points on the trailing edge of their stat line for something only the last
                    // one draws, and every other caption truncated about 44 points early.
                    .environment(\.chartHasCadence, showCadence && i == shown.count - 1)
                    // One place for the refresh indicator: it lands on the trailing edge of the LAST
                    // chart's stat line, instead of every chart re-implementing it.
                    .overlay(alignment: .bottomTrailing) {
                        if showCadence, i == shown.count - 1 {
                            LiveCadence(on: on, accent: accent, faint: p.faint, track: p.track, anchor: anchor, period: period)
                                // Off the corner the resize grip owns. The two drew on top of each
                                // other on every card that ends in a chart plate: the grip's
                                // longest stroke crossed the indicator's dot, so neither read as
                                // itself. StatLine reserves the matching 74 for both.
                                .padding(.trailing, 22)
                        }
                    }
                // Moving: the chart lays out at the size it had when the movement began and is
                // DRAWN at the size the drag has reached, so its axis labels, line weights and stat
                // line stretch with it. Deliberate, and the whole point: a real reflow costs one
                // Swift Charts layout per chart per frame, ~6ms whatever the chart contains, and
                // six charts ran a 60Hz drag at about 20fps. A transform costs nothing. The outer
                // frame reports the stretched size so the card still grows under the cursor.
                //
                // Still (a settle, or before the first movement, or no drag at all): every value
                // below is nil or 1, which is ordinary layout, and the block measures itself for
                // the next burst of movement to stretch from.
                //
                // ONE chain, not two branches, on purpose. Two branches are two view identities, so
                // every freeze and unfreeze tore the chart subtree down and rebuilt it: the first
                // moving frame after a settle cost 115ms, twice the budget for a moving frame. Same
                // modifiers with different values is a relayout, which is what this actually is.
                let s = stretch(kind)
                block
                    // Measured only while laying out for real. Frozen, this would measure the
                    // frozen box and feed it back as the new rest size, which is a ratchet.
                    .background(GeometryReader { g in
                        Color.clear.preference(key: ChartBlockSizeKey.self,
                                               value: s == nil ? [kind: g.size] : [:])
                    })
                    .frame(width: s?.box.width, height: s?.box.height, alignment: .topLeading)
                    .scaleEffect(x: s?.sx ?? 1, y: s?.sy ?? 1, anchor: .topLeading)
                    .frame(width: s.map { $0.box.width * $0.sx },
                           height: s.map { $0.box.height * $0.sy }, alignment: .topLeading)
            }
            // "Chats burning now" used to be drawn here, at the tail of the chart section. It is a
            // section of its own now (CardSection.chats) so it can be dragged anywhere in the card,
            // and so it survives hiding the charts. See BurningChatsSection.
        }
        .onPreferenceChange(ChartBlockSizeKey.self) { sizes in
            // Only real movement, and only ever growth or shrinkage worth a point. A preference
            // that writes @State on every layout pass, and whose written value feeds the next
            // layout, is how a card ends up in a measurement loop (see MenuCard's ContentHeightKey
            // guard, and the runaway it was added for).
            var next = restSize
            var moved = false
            for (k, v) in sizes where v.width > 1 && v.height > 1 {
                let old = next[k]
                if abs((old?.width ?? 0) - v.width) > 0.5 || abs((old?.height ?? 0) - v.height) > 0.5 {
                    next[k] = v; moved = true
                }
            }
            if moved { restSize = next }
        }
    }
}

/// Each visible chart block's laid-out size, keyed by kind, collected while the card is at rest.
private struct ChartBlockSizeKey: PreferenceKey {
    static let defaultValue: [ChartKind: CGSize] = [:]
    static func reduce(value: inout [ChartKind: CGSize], nextValue: () -> [ChartKind: CGSize]) {
        value.merge(nextValue()) { _, newer in newer }
    }
}

/// The conversations spending tokens right now.
///
/// Its own section, rather than a tail appended to the last chart, so its position is the reader's
/// choice like every other panel. Draws nothing at all when nothing is burning, which is why it
/// keeps its own `isEmpty` check rather than relying on the section list alone.
struct BurningChatsSection: View {
    @ObservedObject var live: LiveActivity
    let p: Palette
    let accent: Color
    var explain = false
    var truncation: ChatTruncation = .middle
    /// The card's eyebrow setting. This heading cannot simply vanish with the others: it carries
    /// the count and it is the collapse control, so with eyebrows off it stops being a LABEL and
    /// is restyled as one, in sentence case and the quietest ink.
    var eyebrows = true
    /// Bound (not @State) so the list reopens the way the user left it: the popover discards its
    /// content view on close, which would reset any local state.
    @Binding var chatsOpen: Bool
    @ObservedObject private var chatNames = ChatNames.shared
    @State private var renaming: String? = nil
    @State private var renameText = ""

    /// The heading's words. The count is kept in both styles: it is the one number this section
    /// puts in front of the reader before they open it.
    private var burningHeading: String {
        let n = live.activeStreams.count
        if eyebrows { return n == 1 ? "1 CHAT BURNING NOW" : "\(n) CHATS BURNING NOW" }
        return n == 1 ? "1 chat burning now" : "\(n) chats burning now"
    }

    var body: some View {
        Group {
            // Calm single-line rows. Ranked ember dot + middle-truncated name + rate.
            // No per-row share bars. Roomy 12pt gaps.
            if !live.activeStreams.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    // Eyebrow row: the count lives IN the eyebrow; the whole row is the
                    // collapse control, and its chevron reflects the state.
                    // Same shape as BY MODEL: the mark cannot live inside the disclosure button or
                    // the button eats its tap, so the label and the chevron are separate buttons
                    // with the mark between them. The whole row still collapses.
                    HStack(spacing: 4) {
                        Button {
                            withAnimation(.emberEase(Dur.d240)) { chatsOpen.toggle() }
                        } label: {
                            // Tracking 1.4 with the other eyebrows, so all four card headings
                            // share one metric. With eyebrows off it is not an eyebrow at all:
                            // sentence case, no tracking, faint ink, which reads as the control it
                            // still has to be rather than as the one label that refused to leave.
                            Text(burningHeading)
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(eyebrows ? 1.4 : 0)
                                .foregroundStyle(eyebrows ? p.sub : p.faint).fixedSize()
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(chatsOpen ? "Hide burning chats" : "Show burning chats")
                        InfoDot(text: "The conversations spending tokens right now, busiest first, each with its rate over the last minute. Hover a row to read its full name, and click the pencil to rename it.",
                                p: p, accent: accent, on: explain)
                        Button {
                            withAnimation(.emberEase(Dur.d240)) { chatsOpen.toggle() }
                        } label: {
                            HStack(spacing: 0) {
                                Spacer(minLength: 6)
                                Image(systemName: chatsOpen ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 8, weight: .semibold)).foregroundStyle(p.faint)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHidden(true)
                    }
                    if chatsOpen {
                    ForEach(Array(live.activeStreams.prefix(3).enumerated()), id: \.offset) { i, s in
                        ChatRow(tok: s.tok, rank: i, p: p, project: s.project, truncation: truncation,
                                display: chatNames.display(s.name),
                                renamed: chatNames.isRenamed(s.name),
                                editing: renaming == s.name, renameText: $renameText,
                                onBeginRename: { renameText = chatNames.display(s.name); renaming = s.name },
                                onCommitRename: { chatNames.setAlias(renameText, for: s.name); renaming = nil },
                                onReset: { chatNames.reset(s.name) })
                    }
                    // Max 3 rows, then the overflow is named in `faint`.
                    if live.activeStreams.count > 3 {
                        Text("+ \(live.activeStreams.count - 3) more")
                            .font(.system(size: 11.5)).foregroundStyle(p.faint)
                    }
                    }
                }
                // No .help here. It fired on hover at the same moment as the row's own name bubble,
                // so hovering a chat produced TWO overlapping popups, one of them answering a
                // question nobody had asked. The info mark beside the heading already says this.
            }
        }
    }
}

// Bottom-right live indicator: a calm pulsing dot + the refresh cadence label ("live" / "30s").
// (Replaced the draining countdown ring, which re-rendered every second and read as a fidgety little
// clock; a slow opacity breath on a single dot says "live and updating" without the busywork.)
struct LiveCadence: View {
    var on: Bool
    var accent: Color
    var faint: Color
    var track: Color = .gray
    var anchor: Date
    var period: Double
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        HStack(spacing: 5) {
            if on {
                // CA-driven, for the same reason as the StatusBadge dot: a SwiftUI `.repeatForever`
                // here re-renders the entire card every display frame.
                BreathDot(color: accent, size: 6, lo: 0.4, hi: 1.0, period: 3.0, still: reduce)
                    .frame(width: 6, height: 6)
                    .help("Live - updates every \(fmtCadence(period))")
            } else {
                Image(systemName: "pause.fill").font(.system(size: 8)).foregroundStyle(faint).frame(width: 8, height: 8)
                    .help("Paused")
            }
            Text(on ? fmtCadence(period) : "paused").font(.system(size: 11)).foregroundStyle(faint).monospacedDigit()
        }
    }
}

// ema moved to Sources/ChartData.swift (Foundation-pure, headless-testable).

// One contiguous-run point for a Swift Charts series. A new `seg` starts after a
// sleep-sized time gap so the line + area break there instead of bridging the gap.
struct ChartPoint: Identifiable { let id: Int; let t: Date; let v: Double; let seg: Int }

// segmentize moved to Sources/ChartData.swift.

// bucketed moved to Sources/ChartData.swift.

// relTimeLabel + fmtCadence moved to Sources/Format.swift.

// percentile moved to Sources/Format.swift.

// nearestSample moved to Sources/ChartData.swift.

// burnCeiling moved to Sources/Format.swift.

// The hover crosshair callout (value + when).
// Glassy hover callout: frosted material card with a hairline, deeper drop shadow, and a warm
// accent tick on the leading edge - reads as a premium inspector, not a plain tag.
// `detail` (optional) gets its OWN line with room to breathe - long project names shown whole,
// middle-truncated only past ~30 characters, never chopped to a useless fragment.
func chartCallout(_ big: String, _ small: String, _ p: Palette, detail: String? = nil) -> some View {
    HStack(spacing: 6) {
        RoundedRectangle(cornerRadius: 1).fill(Color(hex: kAccentHex)).frame(width: 2.5)
        VStack(alignment: .leading, spacing: 0) {
            Text(big).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(p.ink)
            Text(small).font(.system(size: 8.5)).foregroundStyle(p.faint)
            if let detail {
                Text(detail).font(.system(size: 8.5, weight: .medium)).foregroundStyle(p.sub)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 190, alignment: .leading)
            }
        }
    }
    .padding(.horizontal, 6).padding(.vertical, 4)
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.regularMaterial))
    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(p.bg.opacity(0.55)))
    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(p.divider, lineWidth: 0.5))
    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
    .fixedSize(horizontal: false, vertical: true)
}

// A calm empty/warming-up state for the chart, so a brand-new install (no samples yet) shows a clear
// placeholder instead of bare axes or being handed an empty Swift Charts series.
//
// `height` is the plot height the caller would have drawn a chart into, and every plotted chart
// passes its own `ctx.plotH`. Hardcoded, it equalled kChartH at boost 0 only, so the moment a
// chart's window emptied on a card whose grip had been dragged down, that block collapsed by up to
// 90pt and the whole card jumped. The row-style charts keep the default: their height is their
// rows, not a plot.
@ViewBuilder func chartPlaceholder(_ text: String, _ p: Palette, height: CGFloat = kChartH) -> some View {
    // The mark is a full-width rule on the plot's BASELINE, not a short bar floating in the middle
    // of the block. Floating, it aligned with nothing and read as a stray dash; on the baseline it
    // reads as the empty plot it stands for, because that is exactly where the chart's own axis
    // would be.
    VStack(spacing: 0) {
        Spacer(minLength: 0)
        Text(text).font(.system(size: 11)).foregroundStyle(p.faint)
        Spacer(minLength: 0)
        Rectangle().fill(p.divider).frame(height: 1)
    }
    .frame(maxWidth: .infinity)
    .frame(height: height)
}






struct OverPill: View {
    var color: Color
    var label: String = "Limit reached"
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9))
            Text(label).font(.system(size: 11, weight: .bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9).padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
        // Ember breathing: a slow warm pulse around the pill while over the limit - urgency you
        // feel peripherally, without a flashing alarm. CA-driven (see BreathHalo): the 4fps
        // TimelineView this replaces re-rendered the entire card on every tick.
        .background {
            if !reduce {
                BreathHalo(color: color, opacityRange: 0.25...0.55, radiusRange: 4...7,
                           period: 2 * .pi / 1.6)   // the old sin(t * 1.6) cadence, ~3.9s
            }
        }
    }
}

// A static placeholder block for the warming-up skeleton (no shimmer, so it is reduce-motion safe).
struct Skeleton: View {
    var w: CGFloat?
    var h: CGFloat
    var p: Palette
    var circle: Bool = false
    var radius: CGFloat = 6
    var body: some View {
        Group {
            if circle { Circle().fill(p.track) }
            else { RoundedRectangle(cornerRadius: radius).fill(p.track) }
        }
        .frame(width: w, height: h)
        .frame(maxWidth: w == nil ? .infinity : nil, alignment: .leading)
    }
}

// MARK: - Edge dock widget (follows the Claude Desktop window)

// Transparent margin around the card so its drop shadow never clips at the panel edge.
let kEdgePad: CGFloat = 14

// Session and weekly colours for the docked widget: a custom accent drives the session hue,
// and either bar flips to the over-limit role once its window is past 100%.
private func dockColors(_ s: UsageSnapshot, _ settings: AppSettings, _ p: Palette) -> (s: Color, w: Color) {
    let custom = settings.accentHex.uppercased() != kDefaultAccent.uppercased()
    let accent = NSColor(hex: settings.accentHex) ?? NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
    let sBase = custom ? Color(nsColor: usageNSColor(pct: s.sessionPct, over: false, accent: accent, mode: settings.colorMode)) : p.session
    return (s.over ? p.overLimit : sBase, s.weeklyOver ? p.overLimit : p.weekly)
}

// Shared UI state for the edge-dock widget (the lost/rescan state lives in AppKit, the view reads it).
final class EdgeState: ObservableObject {
    @Published var lost = false
    var onRescan: () -> Void = {}
}

struct EdgeDockView: View {
    @ObservedObject var engine: UsageEngine
    @ObservedObject var settings: AppSettings
    @ObservedObject var edgeState: EdgeState
    @Environment(\.colorScheme) private var scheme
    @State private var natSize = CGSize(width: 100, height: 60)
    var body: some View {
        if edgeState.lost { lostPlaque } else { widget }
    }

    // Lost state: a 160x44 plaque when Claude is running but its window can't be found.
    private var lostPlaque: some View {
        let p = Palette.of(scheme)
        return Button(action: edgeState.onRescan) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(p.sub)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Claude window not found").font(.system(size: 11, weight: .medium)).foregroundStyle(p.ink)
                    Text("Click to re-scan").font(.system(size: 10)).foregroundStyle(p.sub)
                }
            }
            .padding(.horizontal, 12).frame(width: 160, height: 44)
            .background(RoundedRectangle(cornerRadius: 11).fill(p.bg))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(p.divider, lineWidth: 0.6))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }.buttonStyle(.plain)
    }

    private var widget: some View {
        let s = engine.snapshot, p = Palette.of(scheme), c = dockColors(s, settings, p)
        let horizontal = settings.dockEdge.horizontal
        // A plan with weekly limits only (verified Ultra) has no session slot to draw.
        let d = WData(s: s.sessionPct, w: s.weeklyPct, sc: c.s, wc: c.w, p: p, weekOnly: s.sessionLimitAbsent)
        let r: CGFloat = horizontal ? 11 : 12
        let scale = max(0.7, min(1.8, settings.widgetScale))
        return widgetContent(settings.widgetStyle, d, horizontal: horizontal, scale: scale)
            .padding(.vertical, horizontal ? 3 : 9).padding(.horizontal, horizontal ? 11 : 6)
            .background(RoundedRectangle(cornerRadius: r).fill(p.bg))
            .overlay(RoundedRectangle(cornerRadius: r).stroke(p.divider, lineWidth: 0.6))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            // Adjustable size: measure the natural card, scale it, then reserve the scaled size so the panel hugs it.
            // fixedSize is what makes "natural" true: the frame below is built FROM this measurement
            // and proposes itself back down, so without it a greedy element would return
            // natSize * scale on every pass and compound at any widgetScale off 1.0. That is the
            // same loop that ran the popover card to 1e10 points and aborted the app (2026-08-01);
            // this measurement sits behind an NSPanel frame, so it is the same hazard.
            .fixedSize()
            .background(GeometryReader { g in Color.clear.preference(key: WidgetSizeKey.self, value: g.size) })
            .scaleEffect(scale, anchor: .center)
            .frame(width: natSize.width * scale, height: natSize.height * scale)
            .onPreferenceChange(WidgetSizeKey.self) { natSize = $0 }
            .padding(kEdgePad)
            // Right-click position presets along the docked edge, plus a lock.
            .contextMenu {
                let vertical = !settings.dockEdge.horizontal
                Button(vertical ? "Top" : "Start") { settings.edgePx = 0; settings.edgeFromEnd = false }
                Button("Center") { settings.edgePx = -1 }
                Button(vertical ? "Bottom" : "End") { settings.edgePx = 0; settings.edgeFromEnd = true }
                Divider()
                Toggle("Dock inside the window", isOn: $settings.dockInside)
                Toggle("Lock position", isOn: $settings.dockLocked)
            }
    }
}

private struct WidgetSizeKey: PreferenceKey {
    static var defaultValue = CGSize(width: 100, height: 60)
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { let n = nextValue(); if n != .zero { value = n } }
}

// The Living Ember brand mark: Burndown's flame, drawn in code so it scales anywhere.
// A teardrop flame with a white-hot core over a warm coal glow - matches the menu-bar Flame glyph.
struct FlameMark: View {
    var size: CGFloat
    var body: some View {
        let u = size / 100
        // Flame canon: the MARK uses the app-icon hues VERBATIM. The fire palette is
        // reserved for typographic heat and never recolors the mark.
        // Anatomy: teardrop + warm radial gradient from the heart, a nested cream core at 94% in
        // the lower belly, THREE embers above the crown, over a soft warm halo. Never smoke.
        // Degradation: below 20pt the mark drops its sparks; below 14pt it also drops the core.
        let showSparks = size >= 20
        let showCore = size >= 14
        ZStack {
            // soft warm halo
            Ellipse().fill(Color(hex: "E2510B").opacity(0.25))
                .frame(width: 62 * u, height: 26 * u).offset(y: 34 * u).blur(radius: 4 * u)
            // outer teardrop, radial gradient from the heart point
            FlameShape()
                .fill(RadialGradient(stops: [.init(color: Color(hex: "FFF6D6"), location: 0.0),
                                             .init(color: Color(hex: "F9A825"), location: 0.34),
                                             .init(color: Color(hex: "E2510B"), location: 0.72),
                                             .init(color: Color(hex: "A0341A"), location: 1.0)],
                                     center: .init(x: 0.5, y: 0.72), startRadius: 1 * u, endRadius: 62 * u))
                .frame(width: 62 * u, height: 78 * u)
            // nested cream core in the lower belly, 94 percent
            if showCore {
                FlameShape().fill(Color(hex: "FFF6D6").opacity(0.94))
                    .frame(width: 26 * u, height: 34 * u).offset(y: 14 * u)
            }
            // three embers above the crown: FFE9A8 / F9A825 / FFE9A8
            if showSparks {
                Circle().fill(Color(hex: "FFE9A8").opacity(0.90)).frame(width: 4 * u).offset(x: 2 * u, y: -44 * u)
                Circle().fill(Color(hex: "F9A825").opacity(0.70)).frame(width: 3 * u).offset(x: 14 * u, y: -34 * u)
                Circle().fill(Color(hex: "FFE9A8").opacity(0.55)).frame(width: 2.4 * u).offset(x: -9 * u, y: -37 * u)
            }
        }
        .frame(width: size, height: size)
    }
}

// Teardrop flame silhouette in a unit rect: pointed crown, round belly.
struct FlameShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        p.move(to: CGPoint(x: r.midX, y: r.minY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.minY + h * 0.62),
                   control1: CGPoint(x: r.midX - w * 0.10, y: r.minY + h * 0.26),
                   control2: CGPoint(x: r.minX, y: r.minY + h * 0.38))
        p.addArc(center: CGPoint(x: r.midX, y: r.minY + h * 0.62), radius: w / 2,
                 startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        p.addCurve(to: CGPoint(x: r.midX, y: r.minY),
                   control1: CGPoint(x: r.maxX, y: r.minY + h * 0.38),
                   control2: CGPoint(x: r.midX + w * 0.10, y: r.minY + h * 0.26))
        p.closeSubpath()
        return p
    }
}

// The FlameMark, alive: the same silhouette on a LOCKED outline, breathing
// in scale about its centroid with a breathing warm halo behind it, so it always reads as the logo. Used
// in exactly two places: About and the signed-out "Connect your plan" card. Reduce motion: the static mark.
struct LivingFlameMark: View {
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        if reduce {
            FlameMark(size: size)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 6.0)) { ctx in   // 6fps: a slow breath needs no more
                let t = ctx.date.timeIntervalSinceReferenceDate
                let breath = 0.5 - 0.5 * cos(t * 2 * .pi / 4)   // 4s breath (the halo cadence)
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [Color(hex: Fire.glow).opacity(0.24 + 0.12 * breath), .clear],
                                             center: .center, startRadius: 0, endRadius: size * 0.7))
                        .frame(width: size * 1.7, height: size * 1.7)
                    FlameMark(size: size).scaleEffect(1.0 + 0.026 * breath, anchor: .center)
                }
            }
        }
    }
}

struct AboutView: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var copied = false
    @State private var hoverLink: String? = nil
    @State private var kindled = false
    private func aboutLink(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).foregroundStyle(Palette.of(scheme).session).underline(hoverLink == label)
        }.buttonStyle(.plain).onHover { hoverLink = $0 ? label : nil }
    }
    var body: some View {
        let p = Palette.of(scheme)
        VStack(spacing: 0) {
            // The living FlameMark: breathing on a locked outline with its own warm halo.
            LivingFlameMark(size: 42).padding(.top, 28)
            Text(kAppName).font(.system(size: 26, weight: .semibold, design: .serif)).tracking(-0.2)
                .foregroundStyle(p.ink).padding(.top, 14)
            // Version pill: click copies the full build string.
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(kAppName) \(kAppVersion)", forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Text(copied ? "Copied" : "Version \(kAppVersion)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced)).foregroundStyle(p.sub)
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(Capsule().stroke(p.divider, lineWidth: 1))
            }.buttonStyle(.plain).padding(.top, 8).help("Click to copy the version")
            .accessibilityLabel("Version \(kAppVersion), click to copy")
            Text("See the limit coming.")
                .font(.system(size: 12.5)).foregroundStyle(p.sub).padding(.top, 10)
            Rectangle().fill(p.divider).frame(width: 156, height: 1).padding(.vertical, 16)
            // The lock is part of the sentence, not a sibling of it. As an HStack item it was
            // centred against a two-line paragraph, so it floated in the gap between the lines
            // and read as a stray icon; concatenated Text lets it sit on the first line and
            // wrap with the words.
            (Text(Image(systemName: "lock.fill")).font(.system(size: 8.5))
             + Text("  ") + Text(kTrustSentence).font(.system(size: 11)))
                .foregroundStyle(p.sub).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .help("Stored at ~/.config/burndown, permissions 600, never synced.")
            // Clickable, but still the anchor of the credit block: keeping it ink rather than
            // accent stops it competing with the three real links below it.
            Button {
                NSWorkspace.shared.open(URL(string: "https://github.com/maz0x")!)
            } label: {
                Text("Made by maz0x").font(.system(size: 12, weight: .medium))
                    .foregroundStyle(p.ink).underline(hoverLink == "maz0x")
            }
            .buttonStyle(.plain).padding(.top, 12)
            .onHover { hoverLink = $0 ? "maz0x" : nil }
            .help("Open github.com/maz0x")
            // Hovering the home line makes the mark catch: the static mark becomes the living
            // one and the text warms up. Motion is opt-in by pointer and honours reduce motion.
            HStack(spacing: 4) {
                Text("Kindled in California").font(.system(size: 11))
                    .foregroundStyle(kindled ? p.session : p.faint)
                Group {
                    if kindled && !reduce { LivingFlameMark(size: 12) } else { FlameMark(size: 10) }
                }
                .frame(width: 13, height: 13)   // fixed box: swapping marks must not nudge the row
                .scaleEffect(kindled ? 1.12 : 1)
            }
            .padding(.top, 1)
            .onHover { kindled = $0 }
            .animation(.easeOut(duration: 0.28), value: kindled)
            // Links row: middle-dot separated, accent, hover underline. Every link works:
            // What's new + Privacy open the docs bundled with the app in the app's own reader
            // window (handing them to the system opened a code editor, or nothing); the tour
            // reopens onboarding.
            HStack(spacing: 6) {
                aboutLink("What's new") { openBundledDoc("RELEASE_NOTES", title: "What's new") }
                Text("·").foregroundStyle(p.faint)
                aboutLink("Privacy") { openBundledDoc("PRIVACY", title: "Privacy") }
                Text("·").foregroundStyle(p.faint)
                aboutLink("Welcome tour") { NotificationCenter.default.post(name: .showWelcomeTour, object: nil) }
            }.font(.system(size: 11)).padding(.top, 10)
            // Brand adjacency, not impersonation: the third-party line lives on the app's own face.
            Text("An independent project, not affiliated with Anthropic.")
                .font(.system(size: 9.5)).foregroundStyle(p.faint).padding(.top, 8)
            Spacer(minLength: 0)
        }
        .frame(width: 300, height: 360).background(p.bg)
        // No focus ring on open. This window is a plaque: the first control in it is the version
        // pill, so opening About put a green ring around the version number as if the reader had
        // tabbed to it and were about to do something. Everything here stays focusable and
        // keyboard-reachable, it just does not paint the ring. (macOS 13 has no focusEffectDisabled
        // and will still draw it; the ring is cosmetic and nothing else about the window changes.)
        .noFocusRing()
    }

    /// Open a markdown doc shipped inside the app bundle (Resources/<name>.md) in the reader
    /// window. The app delegate owns that window, reached the same way as the welcome tour.
    private func openBundledDoc(_ name: String, title: String) {
        NotificationCenter.default.post(name: .showBundledDoc, object: nil,
                                        userInfo: ["name": name, "title": title])
    }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

// MARK: - Account (its own window - opened from the menu; not in Settings)

/// Hold-to-copy: press 0.35s, the value fills accent 12 percent (radius 4), a "Copied"
/// chip fades in 120ms, holds 960ms, fades 240ms. Reduce motion: no fades. VoiceOver custom action.
struct HoldToCopy<Label: View>: View {
    var value: String
    var accent: Color
    var p: Palette
    var voiceLabel: String
    @ViewBuilder var label: () -> Label
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var pressing = false
    @State private var copied = false
    private func copy() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
        withAnimation(reduce ? nil : .emberEase(Dur.d120)) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + Dur.d120 + Dur.d960) {
            withAnimation(reduce ? nil : .emberEase(Dur.d240)) { copied = false }
        }
    }
    var body: some View {
        label()
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(accent.opacity(pressing || copied ? 0.12 : 0)))
            .overlay(alignment: .trailing) {
                if copied {
                    Text("Copied").font(.system(size: 10.5, weight: .medium)).foregroundStyle(p.bg)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(p.ink.opacity(0.85)))
                        .offset(x: 44).transition(.opacity)
                }
            }
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.35, pressing: { pressing = $0 }, perform: copy)
            .accessibilityElement()
            .accessibilityLabel(voiceLabel)
            .accessibilityValue(value)
            .accessibilityAction(named: "Copy") { copy() }
    }
}

// MARK: - Progressive disclosure: the one Advanced drawer token (Account, Settings).
// Collapsed by default so the everyday path never meets the knobs inside; state is per-appearance
// (@State), so every window opens calm. The 80/20 law: essentials visible, depth one click away.
struct AdvancedCard<Content: View>: View {
    var title = "Advanced"
    let p: Palette
    var content: () -> Content
    var spacing: CGFloat = 10
    @State private var open: Bool

    /// `startOpen` is for the one case where staying shut would hide the user's own choice:
    /// the menu-bar style library opens itself when the style in use lives inside it.
    /// CUB_OPEN_DRAWERS is QA only, so documentation captures can photograph a pane's depth.
    /// `spacing` is 0 for a drawer holding a settings row list, whose rows carry their own
    /// height and hairlines: any gap there makes the dividers float instead of separating.
    init(title: String = "Advanced", p: Palette, startOpen: Bool = false, spacing: CGFloat = 10,
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.p = p
        self.content = content
        self.spacing = spacing
        _open = State(initialValue: startOpen
                      || ProcessInfo.processInfo.environment["CUB_OPEN_DRAWERS"] != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.emberEase(Dur.d240)) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold)).foregroundStyle(p.sub)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(title.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1.4)
                        .foregroundStyle(p.sub)
                    Spacer()
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(open ? "expanded" : "collapsed")")
            if open {
                VStack(alignment: .leading, spacing: spacing) { content() }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.raisedBg))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// How tall the Account window renders for a screenshot. Its content is longer than the window,
/// which scrolls; the picture cannot, so it gets the full height. At the old 450 the Contact and
/// privacy sections were simply below the frame, and the published picture never showed them.
let kAccountPreviewHeight: CGFloat = 760

/// The Account window's width, shared by the window and by the screenshot that pictures it.
///
/// Named once because they have to agree: when Insights was widened and its renderer was not, every
/// published screenshot of it lost its right-hand column, and nothing failed to say so.
let kAccountWindowWidth: CGFloat = 460

struct AccountView: View {
    @ObservedObject var engine: UsageEngine
    @ObservedObject var settings: AppSettings
    var onStartSignIn: () -> Void
    var onFinishSignIn: (String, @escaping (Bool) -> Void) -> Void
    var onOpenLogs: () -> Void
    var previewSignedIn: Bool? = nil   // QA-only override for the headless snapshot harness
    private var signedInNow: Bool { previewSignedIn ?? engine.isSignedIn() }
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var signInStep = false
    @State private var codeText = ""
    @State private var authBusy = false
    @State private var authResult: Bool? = nil
    @State private var recheckBusy = false
    // Developer API account (Admin key) state
    @State private var apiKeyField = ""
    @State private var apiBusy = false
    @State private var apiError: String? = nil
    @State private var apiEditing = false

    private func money2(_ v: Double) -> String { v >= 1000 ? String(format: "$%.0f", v) : String(format: "$%.2f", v) }
    private func agoShort(_ d: Date) -> String {
        let s = max(0, Date().timeIntervalSince(d))
        return s < 60 ? "just now" : s < 3600 ? "\(Int(s / 60))m ago" : "\(Int(s / 3600))h ago"
    }
    // The ONE eyebrow token: 11pt semibold, +1.4 tracking, `sub`.
    private func eyebrow(_ t: String, _ p: Palette) -> some View {
        Text(t).font(.system(size: 11, weight: .semibold)).tracking(1.4).foregroundStyle(p.sub)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    // A shared card token (radius 12, 14pt padding, raisedBg, no border/shadow).
    @ViewBuilder private func card<C: View>(_ p: Palette, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10) { c() }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.raisedBg))
    }
    // A 26pt stat row: label SF 13pt sub, value SF 13pt medium ink MONO.
    private func statRow(_ k: String, _ v: String, _ p: Palette) -> some View {
        HStack { Text(k).font(.system(size: 13)).foregroundStyle(p.sub); Spacer(minLength: 8)
                 Text(v).font(.system(size: 13, weight: .medium, design: .monospaced)).monospacedDigit()
                     .foregroundStyle(p.ink).lineLimit(1) }
            .frame(height: 26)
    }
    // Opus / Sonnet split row with a 40x4pt micro-bar in `session` at 70 percent.
    private func splitRow(_ k: String, _ pct: Double, _ p: Palette) -> some View {
        HStack(spacing: 8) {
            Text(k).font(.system(size: 12)).foregroundStyle(p.sub).frame(width: 52, alignment: .leading)
            ZStack(alignment: .leading) {
                Capsule().fill(p.track).frame(width: 40, height: 4)
                Capsule().fill(p.session.opacity(0.7)).frame(width: max(4, 40 * min(1, max(0, pct))), height: 4)
            }
            Spacer(minLength: 6)
            Text("\(Int((pct * 100).rounded()))%").font(.system(size: 12, weight: .medium, design: .monospaced))
                .monospacedDigit().foregroundStyle(p.ink)
        }.frame(height: 22)
    }

    // One per-model weekly cap (limits[]): name, usage bar, and how much is LEFT. The binding limit
    // (`active`) gets an ember dot + the session hue.

    // DEVELOPER API card: a distinct login, in the shared card token.
    @ViewBuilder private func apiCard(_ p: Palette, _ coral: Color) -> some View {
        let spend = engine.apiSpend
        card(p) {
            HStack(spacing: 6) {
                eyebrow("DEVELOPER API", p)
                Text("SEPARATE ACCOUNT").font(.system(size: 8.5, weight: .semibold)).tracking(0.6)
                    .foregroundStyle(p.faint).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().strokeBorder(p.divider, lineWidth: 1))
            }
            if spend.configured && !apiEditing {
                if spend.error == nil {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "key.fill").font(.system(size: 15)).foregroundStyle(coral).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(money2(spend.monthToDate))
                                .font(.system(size: 22, weight: .semibold, design: .serif)).monospacedDigit().foregroundStyle(p.ink)
                            Text("THIS MONTH").font(.system(size: 8.5, weight: .semibold)).tracking(0.8).foregroundStyle(p.faint)
                            Text("\(money2(spend.lastDay)) / \(spend.lastDayLabel)  ·  \(money2(spend.dailyAvg)) / day avg")
                                .font(.system(size: 11.5)).foregroundStyle(p.sub).padding(.top, 3)
                        }
                        Spacer(minLength: 4)
                    }
                    if spend.daily.count >= 2 {
                        DailyCostSpark(values: Array(spend.daily.suffix(14)), color: p.session.opacity(0.55))
                            .frame(height: 22)
                    }
                    HStack(spacing: 6) {
                        Circle().fill(p.live).frame(width: 5, height: 5)
                        if let f = spend.fetchedAt { Text("Updated " + agoShort(f)).font(.system(size: 10.5)).foregroundStyle(p.faint) }
                        Spacer(minLength: 8)
                        Button("Change") { apiEditing = true; apiKeyField = ""; apiError = nil }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(coral)
                        Button("Remove") { engine.clearAdminKey(); apiKeyField = ""; apiError = nil }
                            .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(p.sub)
                    }
                } else if let e = spend.error {
                    Text(e).font(.system(size: 11.5)).foregroundStyle(p.warning).fixedSize(horizontal: false, vertical: true)
                    HStack { Spacer()
                        Button("Change") { apiEditing = true; apiKeyField = ""; apiError = nil }
                            .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(coral)
                        Button("Remove") { engine.clearAdminKey() }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(p.sub)
                    }
                }
            } else {
                Text("A separate pay-as-you-go account. It needs an Admin key (sk-ant-admin01…) from platform.claude.com, under Settings, Admin keys. No Admin keys page there means an Individual Org: Anthropic only serves spend reports to organizations, and Settings, Organization can convert yours. The key stays on this Mac and Burndown only reads spend with it, but an Admin key can manage the whole org, so give it an expiry.")
                    .font(.system(size: 11.5)).foregroundStyle(p.sub).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    // SecureField, not TextField: this is a long-lived org-scoped credential and
                    // the copy above tells the user to paste it in, which is exactly when a
                    // screen share or a recording is most likely to be capturing the window.
                    SecureField("sk-ant-admin01-...", text: $apiKeyField)
                        .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced)).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(p.track))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(coral.opacity(apiKeyField.isEmpty ? 0 : 0.6), lineWidth: 1))
                    Button {
                        guard !apiBusy, !apiKeyField.isEmpty else { return }
                        apiBusy = true; apiError = nil
                        engine.setAdminKey(apiKeyField) { ok, err in
                            apiBusy = false
                            if ok { apiKeyField = ""; withAnimation(.emberEase(Dur.d240)) { apiEditing = false } } else { apiError = err }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if apiBusy { ProgressView().controlSize(.mini).scaleEffect(0.7) }
                            Text(apiBusy ? "Checking\u{2026}" : "Verify").font(.system(size: 12, weight: .medium))
                        }.padding(.horizontal, 12).padding(.vertical, 6)
                            .background(Capsule().fill(apiKeyField.isEmpty ? p.sub.opacity(0.35) : coral)).foregroundStyle(.white)
                    }.buttonStyle(.plain).disabled(apiKeyField.isEmpty || apiBusy)
                }
                if let e = apiError {
                    Text(e).font(.system(size: 11.5)).foregroundStyle(p.warning).fixedSize(horizontal: false, vertical: true)
                }
                if spend.configured {
                    Button("Cancel") { withAnimation(.emberEase(Dur.d240)) { apiEditing = false }; apiKeyField = ""; apiError = nil }
                        .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(p.sub)
                }
            }
        }
    }

    var body: some View {
        let p = Palette.of(scheme)
        // The scroll wrapper only exists in the live window; ImageRenderer (QA) cannot size a
        // ScrollView, so preview mode renders the content directly at a fixed height.
        Group {
            if previewSignedIn == nil {
                ScrollView { content(p) }
            } else {
                content(p).frame(height: kAccountPreviewHeight, alignment: .top)
            }
        }
        // The view's own size, and the reason the window and its screenshot kept disagreeing:
        // this was hard-coded to 340x450 and quietly overrode both the window's content size and
        // the renderer's proposal. Width comes from the shared constant now; height is fixed only
        // for the screenshot, where nothing can scroll, and left to the window otherwise.
        .frame(width: kAccountWindowWidth,
               height: previewSignedIn == nil ? nil : kAccountPreviewHeight)
        .background(p.bg)
        .onAppear { engine.refreshAPISpend() }
    }

    private func diagRow(_ label: String, _ value: String, _ p: Palette) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(p.faint).frame(width: 84, alignment: .leading)
            Text(value).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.sub)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func content(_ p: Palette) -> some View {
        let coral = Color(hex: settings.accentHex)
        VStack(alignment: .leading, spacing: 16) {
                // Masthead (the shared Account and Settings chrome).
                VStack(alignment: .leading, spacing: 3) {
                    Text("Account").font(.system(size: 22, weight: .semibold, design: .serif)).foregroundStyle(p.ink)
                    Text("Your Claude subscription connection.").font(.system(size: 11)).foregroundStyle(p.sub)
                }

                if signedInNow {
                    signedIn(p, coral)
                } else if !signInStep {
                    signedOut(p, coral)
                } else {
                    oauthFlow(p, coral)
                }

                apiCard(p, coral)   // the Developer API is a coequal source, always shown

                // Diagnostics live behind the drawer: real facts for a bug report or a trust
                // check, zero noise for everyone else.
                AdvancedCard(title: "Diagnostics and storage", p: p) {
                    // "expires in 4h" on its own reads like a countdown to something breaking. It
                    // renews itself, so the row says that first and the timing second.
                    diagRow("Sign-in", engine.tokenExpiry.map {
                        $0 > Date() ? "renews itself, current one lasts \(weekLeftString($0))"
                                    : "renewing on the next check"
                    } ?? "not signed in yet", p)
                    diagRow("Live data", engine.snapshot.liveUpdated.map {
                        "last checked \(Int(max(0, Date().timeIntervalSince($0))))s ago"
                    } ?? "not fetched yet", p)
                    diagRow("Where it is kept", "~/.config/burndown, readable only by you", p)
                }

                // Privacy footer: lock + trust sentence, no chmod here; logs link below.
                VStack(alignment: .leading, spacing: 8) {
                    // firstTextBaseline, not centre: when the sentence wrapped, a centred lock sat
                    // halfway down the gap between its two lines, attached to neither.
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "lock.fill").font(.system(size: 9))
                        Text(kTrustSentence).font(.system(size: 11))
                            .fixedSize(horizontal: false, vertical: true)
                    }.foregroundStyle(p.sub)
                    Button(action: onOpenLogs) { Text("Open diagnostic logs").font(.system(size: 12)) }
                        .buttonStyle(.plain).foregroundStyle(coral)
                }
        }
        .padding(20)
    }

    // MARK: signed-in
    @ViewBuilder private func signedIn(_ p: Palette, _ coral: Color) -> some View {
        let snap = engine.snapshot
        VStack(alignment: .leading, spacing: 16) {
            // Plan hero: NO seal badge; plan name serif with a quiet checkmark.circle in live.
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(snap.plan.map { "Claude \($0)" } ?? "Claude subscription")
                            .font(.system(size: 22, weight: .semibold, design: .serif)).foregroundStyle(p.ink)
                            .lineLimit(1).minimumScaleFactor(0.6)
                        Image(systemName: "checkmark.circle").font(.system(size: 14)).foregroundStyle(p.live)
                    }
                    if let e = snap.accountEmail {
                        HoldToCopy(value: e, accent: coral, p: p, voiceLabel: "Copy email address") {
                            Text(e).font(.system(size: 12.5)).foregroundStyle(p.sub).lineLimit(1)
                        }
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 4) {
                    Button(recheckBusy ? "Checking\u{2026}" : "Re-check") {
                        recheckBusy = true; engine.reauthenticate { _ in recheckBusy = false }
                    }
                    .buttonStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(coral).disabled(recheckBusy)
                    .help("Re-read your plan and refresh usage now (picks up a plan upgrade).")
                    HoverUnderline("Sign out", size: 13, color: p.sub) {
                        engine.signOut(); signInStep = false; authResult = nil; codeText = ""
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                eyebrow("RESET TIMELINE", p)
                if let r = snap.sessionResetAt { statRow("Session", "resets in " + weekLeftString(r), p) }
                if let r = snap.weeklyResetAt { statRow("Weekly", "resets " + resetDayString(r), p) }
            }

            if let w = snap.apiWeekly {
                // Same coherent split as the popover: WEEKLY LIMITS first (the all-models pool + any
                // per-model caps, all "% left"), then a clearly separate BY MODEL attribution list
                // (each model's share of the week, one consistent metric). Never mixed in one column.
                VStack(alignment: .leading, spacing: 9) {
                    eyebrow("WEEKLY LIMITS", p)
                    HStack(spacing: 8) {
                        // Built on the same geometry as the CapLimitRows beneath it. It was
                        // hand-rolled at 13pt with a natural-width value while they use the shared
                        // 12pt component with a fixed column, so the right edges did not line up
                        // and this row's number was ink where theirs are tinted: one list that
                        // visibly disagreed with itself about what a row looks like.
                        Text("All models").font(.system(size: 12)).foregroundStyle(p.sub)
                            .frame(width: 66, alignment: .leading)
                        HBar(pct: w.pct, color: kSlate, track: p.track, height: kRowBarHeight,
                             a11yLabel: "Weekly usage, all models")
                        Text("\(usedAndLeftPercent(w.pct).left)% left")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .monospacedDigit().foregroundStyle(p.weeklyText)
                            .frame(width: kRowValueWidth, alignment: .trailing)
                    }
                    ForEach(snap.modelLimits) { m in CapLimitRow(m: m, p: p, barColor: kSlate, nameWidth: 66) }
                }

                if !snap.modelUsage.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            eyebrow("BY MODEL", p)
                            // Same as the card: the explanation lives in the mark, not in a faint
                            // subtitle floating beside the heading.
                            InfoDot(text: "How this week's usage splits across the models you used, as a share of the week.",
                                    p: p, accent: Color(hex: settings.accentHex))
                        }
                        ByModelSplit(usage: snap.modelUsage, p: p)
                    }
                }

                if !snap.weeklyBreakdown.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 6) {
                            eyebrow("BY SURFACE", p)
                            InfoDot(text: "Where this week's usage came from: Claude Code, chats on claude.ai, Cowork, or anything else, each as a share of the week.",
                                    p: p, accent: Color(hex: settings.accentHex))
                        }
                        ByModelSplit(usage: snap.weeklyBreakdown.filter { $0.pct > 0 }.map { ModelUse(label: $0.label, cost: 0, share: $0.pct) },
                                     p: p, hue: { surfaceHue($0, $1) })
                    }
                }
            }

            if let o = snap.accountOrg {
                VStack(alignment: .leading, spacing: 4) {
                    eyebrow("CONTACT", p)
                    // Label on one line, value on the next, both leading.
                    //
                    // It used to be a right-aligned value in a fixed 190pt box capped at two lines,
                    // so an organization named after an email address arrived split across two
                    // lines AND truncated with an ellipsis: the two worst outcomes at once. A name
                    // is not a number and has no reason to be right-aligned or boxed; given the
                    // whole width and no line cap it simply fits.
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Organization").font(.system(size: 13)).foregroundStyle(p.sub)
                        Text(o).font(.system(size: 13, weight: .medium)).foregroundStyle(p.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    // MARK: signed-out
    @ViewBuilder private func signedOut(_ p: Palette, _ coral: Color) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Spacer()
                VStack(spacing: 10) {
                    FlameMark(size: 32).opacity(0.6)
                    Text("Not signed in").font(.system(size: 17, weight: .semibold, design: .serif)).foregroundStyle(p.ink)
                    Text("Connect your Claude account to see real limits.")
                        .font(.system(size: 12)).foregroundStyle(p.sub).multilineTextAlignment(.center)
                    Text(kTrustSentence).font(.system(size: 11)).foregroundStyle(p.faint)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    Button {
                        authResult = nil; codeText = ""; onStartSignIn()
                        withAnimation(.emberEase(Dur.d240)) { signInStep = true }
                    } label: {
                        Text("Sign in with Claude").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).frame(height: 30).background(Capsule().fill(coral))
                    }.buttonStyle(.plain).help("Opens claude.ai in your browser to approve access.")
                }
                Spacer()
            }.padding(.vertical, 8)
        }
    }

    // MARK: OAuth flow
    @ViewBuilder private func oauthFlow(_ p: Palette, _ coral: Color) -> some View {
        // Tri-state stepper: active = the paste step until a result lands.
        let active = 2
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 0) {
                ForEach(Array(["Approve in browser", "Copy the code", "Paste it here"].enumerated()), id: \.offset) { i, label in
                    OAuthStep(index: i, label: label, state: i < active ? .done : (i == active ? .active : .upcoming), p: p, accent: coral)
                    if i < 2 { Rectangle().fill(p.divider).frame(height: 1).frame(maxWidth: .infinity) }
                }
            }
            Text("Approve in the browser, copy the code it shows, then paste it here:")
                .font(.system(size: 11.5)).foregroundStyle(p.sub).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                TextField("Paste your code", text: $codeText)
                    .textFieldStyle(.plain).font(.system(size: 13, design: .monospaced))
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(p.track))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(coral.opacity(codeText.isEmpty ? 0 : 0.6), lineWidth: 1))
                Button {
                    guard !authBusy, !codeText.isEmpty else { return }
                    authBusy = true; authResult = nil
                    onFinishSignIn(codeText) { ok in
                        authBusy = false
                        withAnimation(.emberEase(Dur.d240)) { authResult = ok }
                        if ok { codeText = ""; DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { withAnimation { signInStep = false } } }
                    }
                } label: {
                    HStack(spacing: 4) {
                        if authBusy { ProgressView().controlSize(.mini).scaleEffect(0.7) }
                        Text(authBusy ? "Connecting\u{2026}" : "Connect").font(.system(size: 12, weight: .medium))
                    }.padding(.horizontal, 12).padding(.vertical, 6)
                        .background(Capsule().fill(codeText.isEmpty ? p.sub.opacity(0.35) : coral)).foregroundStyle(.white)
                }.buttonStyle(.plain).disabled(codeText.isEmpty || authBusy)
            }
            HStack(spacing: 12) {
                HoverUnderline("Open sign-in again", size: 11, color: p.sub) { onStartSignIn() }
                HoverUnderline("Cancel", size: 11, color: p.sub) { withAnimation { signInStep = false }; codeText = ""; authResult = nil }
                Spacer()
            }
            if authResult == true {
                Text("Signed in. Your usage is updating.").font(.system(size: 11.5)).foregroundStyle(p.live)
            } else if authResult == false {
                Text("That code did not work. Open sign-in again, approve, and paste the fresh code.")
                    .font(.system(size: 11.5)).foregroundStyle(p.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The Appearance live glass preview + AA contrast readout. Shows the current glass
/// settings over a checker + a warm/cool sample, with sample text, and reports the WCAG contrast of
/// `ink` against the synthetic worst-case backing (white in light, black in dark) at the chosen
/// opacity, warning below 4.5:1.
struct GlassPreview: View {
    @ObservedObject var settings: AppSettings
    var p: Palette
    var scheme: ColorScheme
    private var effOpacity: Double { max(0.55, settings.glassOpacity / 100) }   // clamped to the legibility floor
    private var contrast: Double {
        // Worst-case desktop showing through, blended with the palette backing at the glass opacity.
        let worst = NSColor(white: scheme == .dark ? 0 : 1, alpha: 1)
        let tint: NSColor = {
            switch settings.glassTint {
            case .none:   return NSColor(p.bg)
            case .theme:  return NSColor(p.bg)
            case .accent: return NSColor(hex: settings.accentHex) ?? NSColor(p.bg)
            }
        }()
        let backing = NSColor(p.bg).blended(to: tint, CGFloat(settings.glassTintIntensity / 100 * 0.5))
        let effective = worst.blended(to: backing, CGFloat(effOpacity))
        return NSColor.wcagContrast(NSColor(p.ink), effective)
    }
    var body: some View {
        let ok = contrast >= 4.5
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                // checker + a warm/cool wash, so the glass has something to sit over
                Checker().opacity(0.5)
                LinearGradient(colors: [Color(hex: "6B8CC7"), Color(hex: "C77E5B")], startPoint: .leading, endPoint: .trailing).opacity(0.5)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(p.bg.opacity(effOpacity))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(p.divider, lineWidth: 1))
                    .padding(8)
                    .overlay(
                        HStack {
                            Text("46%").font(.system(size: 20, weight: .semibold, design: .serif)).foregroundStyle(p.ink)
                            Spacer()
                            Text("Sample").font(.system(size: 11)).foregroundStyle(p.sub)
                        }.padding(.horizontal, 20)
                    )
            }
            .frame(height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
            HStack(spacing: 5) {
                if !ok { Image(systemName: "exclamationmark.triangle").font(.system(size: 9)).foregroundStyle(p.warning) }
                Text(String(format: "AA %.1f:1", contrast))
                    .font(.system(size: 11, weight: .medium, design: .monospaced)).monospacedDigit()
                    .foregroundStyle(ok ? p.sub : p.warning)
                Text(ok ? "text stays legible" : "clamped to the 55% floor for legibility")
                    .font(.system(size: 10.5)).foregroundStyle(p.faint)
                Spacer()
            }
        }
    }
}

/// A small light/dark checkerboard used behind the glass preview.
struct Checker: View {
    var body: some View {
        GeometryReader { g in
            let s: CGFloat = 10
            let cols = Int(g.size.width / s) + 1, rows = Int(g.size.height / s) + 1
            Canvas { ctx, _ in
                for r in 0..<rows { for c in 0..<cols where (r + c) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: CGFloat(c) * s, y: CGFloat(r) * s, width: s, height: s)), with: .color(.gray.opacity(0.5)))
                } }
            }
        }
    }
}

/// A small daily-cost bar sparkline: 14-day API spend history, session clay.
struct DailyCostSpark: View {
    var values: [Double]; var color: Color
    var body: some View {
        GeometryReader { g in
            let mx = max(values.max() ?? 1, 0.0001)
            let n = max(values.count, 1)
            let gap: CGFloat = 2
            let bw = max(1.5, (g.size.width - gap * CGFloat(n - 1)) / CGFloat(n))
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(Array(values.enumerated()), id: \.offset) { _, v in
                    Capsule().fill(color)
                        .frame(width: bw, height: max(1.5, g.size.height * CGFloat(v / mx)))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .accessibilityElement()
        .accessibilityLabel("14 day spend history")
    }
}

/// A quiet text button that underlines on hover ("Sign out" etc.).
struct HoverUnderline: View {
    let title: String; var size: CGFloat; var color: Color; var action: () -> Void
    @State private var hover = false
    init(_ title: String, size: CGFloat, color: Color, action: @escaping () -> Void) {
        self.title = title; self.size = size; self.color = color; self.action = action
    }
    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: size)).foregroundStyle(color).underline(hover)
        }.buttonStyle(.plain).onHover { hover = $0 }
    }
}

/// One OAuth step dot: 18pt circle, tri-state, with its label beneath.
struct OAuthStep: View {
    enum State { case upcoming, active, done }
    var index: Int; var label: String; var state: State; var p: Palette; var accent: Color
    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                switch state {
                case .upcoming:
                    Circle().fill(p.track).frame(width: 18, height: 18)
                    Text("\(index + 1)").font(.system(size: 10)).foregroundStyle(p.faint)
                case .active:
                    Circle().fill(accent).frame(width: 18, height: 18)
                    Circle().strokeBorder(accent.opacity(0.3), lineWidth: 1).frame(width: 24, height: 24)
                    Text("\(index + 1)").font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                case .done:
                    Circle().fill(p.live).frame(width: 18, height: 18)
                    Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                }
            }.frame(width: 24, height: 24)
            Text(label).font(.system(size: 10.5)).foregroundStyle(state == .upcoming ? p.faint : p.sub)
                .fixedSize().multilineTextAlignment(.center)
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(index + 1): \(label)")
        .accessibilityValue(state == .done ? "done" : state == .active ? "current" : "upcoming")
    }
}

// The Settings window is a native sidebar layout: pick a category on the left, see its
// controls on the right. Keeps the surface calm while keeping the high-value controls
// (menu-bar style, transparency, chart ranges) one click away, never buried.
enum SettingsTab: String, CaseIterable, Identifiable {
    // Declaration order IS the sidebar order (allCases drives the list). The raw values are the
    // case names and MUST NOT change: `settings.pendingTab` deep links pass "data" (the chart
    // gear) and "general", and the CUB_TAB QA switch accepts every one of them by name.
    case general, menuBar, popover, data, companions, appearance, alerts
    var id: String { rawValue }
    var label: String {
        switch self {
        case .general:    return "General"
        case .menuBar:    return "Menu Bar"
        case .popover:    return "Popover"
        case .data:       return "Charts"
        case .companions: return "Companions"
        case .appearance: return "Appearance"
        case .alerts:     return "Alerts"
        }
    }
    var icon: String {
        switch self {
        case .general:    return "gearshape"
        case .menuBar:    return "menubar.rectangle"
        case .popover:    return "rectangle.portrait.on.rectangle.portrait"
        case .data:       return "chart.xyaxis.line"
        case .companions: return "macwindow.on.rectangle"
        case .appearance: return "paintpalette"
        case .alerts:     return "bell.badge"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var engine: UsageEngine
    @ObservedObject var live: LiveActivity
    var loginInitially: Bool
    var onLogin: (Bool) -> Void
    var onResetData: () -> Void = {}
    @Environment(\.colorScheme) private var scheme
    @State private var login = false
    @State private var tab: SettingsTab? = SettingsTab(rawValue: ProcessInfo.processInfo.environment["CUB_TAB"] ?? "") ?? .general
    @State private var confirmReset = false
    @State private var exportNote: String?
    @State private var testNote: String?
    @ObservedObject private var updater = Updater.shared
    // Bumped when the app re-activates so the Accessibility card re-checks after a trip to
    // System Settings; reading it in body makes the check re-run on the bump.
    @State private var axRecheck = 0
    @State private var galleryLive = false            // chart gallery previews: sample data or my data

    var body: some View {
        let p = Palette.of(scheme)
        // Custom sidebar (plain Buttons drive a @State selection) instead of NavigationSplitView's
        // List(selection:), which silently failed to switch panes on click.
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(SettingsTab.allCases) { t in sidebarRow(t, p) }
                Spacer()
            }
            .padding(.top, 16).padding(.horizontal, 10)
            .frame(width: 176)
            .frame(maxHeight: .infinity)
            .background(p.track.opacity(0.4))

            Divider()

            Group {
                if ProcessInfo.processInfo.environment["CUB_NOSCROLL"] != nil {
                    // QA only: render the whole pane without a ScrollView so ImageRenderer captures it.
                    VStack(alignment: .leading, spacing: 16) { pane(tab ?? .general, p) }
                        .padding(22)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            pane(tab ?? .general, p)
                        }
                        .padding(22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(p.bg)
        }
        // CUB_PANE_MEASURE leaves the height unconstrained so the layout reports its OWN ideal
        // height, which is what docs/measure-panes.sh reads. Measuring it off the pixels instead
        // meant deciding what counts as ink, and the answer to "how tall is this pane" is a number
        // SwiftUI already knows.
        .frame(width: 660)
        .frame(height: ProcessInfo.processInfo.environment["CUB_PANE_MEASURE"] != nil ? nil
                   : (ProcessInfo.processInfo.environment["CUB_NOSCROLL"] != nil
                      ? qaPaneHeight(tab ?? .general) : 640))
        .onAppear {
            login = loginInitially
            if let t = settings.pendingTab.flatMap({ SettingsTab(rawValue: $0) }) { tab = t; settings.pendingTab = nil }
        }
        .onChange(of: settings.pendingTab) { v in
            if let t = v.flatMap({ SettingsTab(rawValue: $0) }) { tab = t; settings.pendingTab = nil }
        }
        .onChange(of: settings.menuBarShow) { show in
            if !settings.menuBarStyle.supports(show) {
                settings.menuBarStyle = MenuBarStyle.allCases.first { $0.supports(show) } ?? .pulse
            }
        }
        .alert("Reset chart history and logs?", isPresented: $confirmReset) {
            Button("Reset", role: .destructive) { onResetData() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This permanently clears your stored usage history and the on-disk diagnostic log. Your Claude account, limits, and settings are not affected, and live tracking keeps running.")
        }
    }

    /// QA only. CUB_NOSCROLL swaps the ScrollView for a fixed-height pane so a documentation
    /// capture shows the whole thing at once; this is how tall each pane needs to be. The
    /// drawers-open figures are larger because CUB_OPEN_DRAWERS expands every AdvancedCard.
    /// Measured from the rendered PNGs, not estimated. If a pane grows, re-measure rather than
    /// padding the number: too much slack leaves dead space at the bottom of a marketing shot.
    private func qaPaneHeight(_ t: SettingsTab) -> CGFloat { qaSettingsPaneHeight(t) }

    private var updateFailed: Bool { if case .failed = updater.state { return true }; return false }

    @ViewBuilder private func updateButton(_ p: Palette, _ coral: Color) -> some View {
        switch updater.state {
        case .checking, .verifying, .readyToRelaunch:
            ProgressView().controlSize(.small)
        case .downloading:
            Text("Downloading").font(.system(size: 12)).foregroundStyle(p.sub)
        case .available(let rel):
            Button { updater.downloadAndInstall() } label: {
                Text("Update to \(rel.version)").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(coral))
            }.buttonStyle(.plain).fixedSize()
                .help("Downloads the release, checks it against its published checksum, installs it in place, and restarts Burndown.")
        default:
            Button { updater.check() } label: {
                Text("Check now").font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().stroke(coral, lineWidth: 1)).foregroundStyle(coral)
            }.buttonStyle(.plain).fixedSize()
                .help("Asks GitHub for the newest Burndown release and compares it to this build.")
        }
    }

    private func sidebarRow(_ t: SettingsTab, _ p: Palette) -> some View {
        let on = (tab ?? .general) == t
        let coral = Color(hex: settings.accentHex)
        return Button { tab = t } label: {
            HStack(spacing: 9) {
                Image(systemName: t.icon).font(.system(size: 13)).frame(width: 19)
                Text(t.label).font(.system(size: 13, weight: on ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(on ? coral : p.ink)
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(on ? coral.opacity(0.15) : Color.clear))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false)
    }

    // MARK: - Panes

    @ViewBuilder private func pane(_ tab: SettingsTab, _ p: Palette) -> some View {
        switch tab {
        case .general:    generalPane(p)
        case .menuBar:    menuBarPane(p)
        case .popover:    popoverPane(p)
        case .data:       dataPane(p)
        case .companions: companionsPane(p)
        case .appearance: appearancePane(p)
        case .alerts:     alertsPane(p)
        }
    }

    /// The dock follower's Accessibility recovery card: shown only while docking is ON and the
    /// permission is missing (the follower silently falls back to slow polling in that state,
    /// which used to be invisible). One click prompts; the other opens the exact Settings pane.
    /// Re-activation of the app re-checks, so granting makes the card disappear on return.
    private func axPermissionCard(_ p: Palette) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hand.raised.fill").font(.system(size: 13)).foregroundStyle(p.warning)
            VStack(alignment: .leading, spacing: 3) {
                Text("Accessibility permission needed").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.ink)
                Text("Without it the widget cannot follow the Claude window instantly and falls back to slower tracking. Grant it once and the follower turns event-driven.")
                    .font(.system(size: 11)).foregroundStyle(p.sub).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Grant access") {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary)
                    }
                    Button("Open System Settings") {
                        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(u)
                        }
                    }
                }.controlSize(.small).padding(.top, 3)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.warning.opacity(0.08)))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            axRecheck += 1
        }
    }

    @ViewBuilder private func generalPane(_ p: Palette) -> some View {
        let coral = Color(hex: settings.accentHex)
        header("General", p)
        card(p) {
            row("Open at login", p) {
                // Ignore no-op writes: a SwiftUI rebuild that re-sends the current value must never
                // reach onLogin, because turning this OFF removes a login item from disk.
                Toggle("", isOn: Binding(get: { login },
                                         set: { v in guard v != login else { return }; login = v; onLogin(v) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            div(p)
            row("Show Dock icon", p, info: "Also show Burndown in the Dock and app switcher. Off keeps it menu-bar only.") {
                Toggle("", isOn: Binding(get: { settings.showDockIcon }, set: { v in
                    settings.showDockIcon = v
                    NSApp.setActivationPolicy(v ? .regular : .accessory)
                })).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            div(p)
            row("Live usage from Claude", p, info: "When on, Burndown reads your real limits from Claude's usage API using your signed-in account. When off, it shows an estimate from your local logs only and never contacts Claude's servers.") {
                Toggle("", isOn: $settings.usageAPI).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            div(p)
            row("Refresh every", p, info: "How often to ask Claude for your limits. One minute is plenty: the live burn animation rides a separate fast tracker, so a slower poll costs nothing visually and is gentler on the rate-limited usage API. Claude is never asked more often than every 20 seconds, whatever is chosen here.") {
                Segmented(options: [("2s", 2), ("5s", 5), ("10s", 10), ("30s", 30), ("1m", 60), ("5m", 300)],
                          selection: $settings.refreshSeconds, p: p)
            }
            div(p)
            row("Smart refresh", p, info: "Speeds the local readings (burn rate, tokens, cost) up to about 2 seconds while tokens are flowing, then settles back to your interval. Your limits are still fetched from Claude no more often than that interval. Off keeps your chosen interval exactly.") {
                Toggle("", isOn: $settings.smartRefresh).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
        }
        subhead("Updates", p)
        card(p) {
            row("Check for updates automatically", p, info: "Looks for a newer Burndown on the schedule below. The check is a version lookup at github.com; nothing about you or your usage is sent.") {
                Toggle("", isOn: $settings.autoUpdateCheck).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            if settings.autoUpdateCheck {
                div(p)
                row("How often", p, info: "How much time passes between automatic checks. Burndown also checks a few seconds after it starts.") {
                    DropPicker(options: UpdateCadence.allCases.map { ($0.label, $0) },
                               selection: $settings.updateCadence, p: p)
                }
                div(p)
                row("When one is found", p, info: settings.updateAction.blurb) {
                    DropPicker(options: UpdateAction.allCases.map { ($0.label, $0) },
                               selection: $settings.updateAction, p: p)
                }
                if settings.updateAction == .install {
                    Text("Burndown restarts itself to finish an install, so it waits until no chats are burning.")
                        .font(.system(size: 11)).foregroundStyle(p.sub)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 6)
                }
            }
            div(p)
            // The release notes were being downloaded with every check and then shown to nobody:
            // the field was parsed, stored and never read anywhere in the app. An update is a
            // request to replace software someone is running, and "trust me" is not an answer.
            if let rel = updater.availableRelease, !rel.notes.isEmpty {
                AdvancedCard(title: "What's new in \(rel.version)", p: p, spacing: 0) {
                    ScrollView {
                        // Plain text on purpose. This is Markdown written by whoever cut the
                        // release, i.e. server-supplied content: it is shown as characters and
                        // nothing in it is followed, opened or executed.
                        Text(releaseNotesPlain(rel.notes))
                            .font(.system(size: 11.5)).foregroundStyle(p.sub)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    }
                    .frame(maxHeight: 200)
                }
                div(p)
            }
            HStack(spacing: 8) {
                Text("Burndown \(kAppVersion)").font(.system(size: 13)).foregroundStyle(p.ink)
                Text(updater.statusLine)
                    .font(.system(size: 11)).foregroundStyle(updateFailed ? Color(hex: kDangerHex) : p.sub)
                    .lineLimit(2).minimumScaleFactor(0.8).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                updateButton(p, coral)
            }.frame(minHeight: 32)
            if case .downloading(let f) = updater.state {
                ProgressView(value: f).progressViewStyle(.linear).tint(coral).padding(.bottom, 8)
            }
            div(p)
            Button {
                if let u = URL(string: "https://github.com/\(Updater.repo)/releases") { NSWorkspace.shared.open(u) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.forward.square").font(.system(size: 11))
                    Text("Releases and source on GitHub").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }.foregroundStyle(p.ink).frame(height: 36)
            }.buttonStyle(.plain)
                .help("Opens the Burndown project page, where every release and all of the source code live.")
        }
        subhead("Your data", p)
        card(p) {
            Text("Your usage history is kept on this Mac and survives restarts. Export it for your own analysis, or clear it. Your Claude account, limits, and settings are not affected.")
                .font(.system(size: 11)).foregroundStyle(p.sub).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7)
            div(p)
            Button {
                if let u = live.exportCSV() {
                    NSWorkspace.shared.activateFileViewerSelecting([u])
                    exportNote = "Saved \(u.lastPathComponent) to Downloads"
                } else { exportNote = "Could not write the file." }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 11))
                    Text("Export history as CSV").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }.foregroundStyle(p.ink).frame(height: 36)
            }.buttonStyle(.plain)
            if let n = exportNote {
                Text(n).font(.system(size: 11)).foregroundStyle(p.sub).padding(.bottom, 6)
            }
            div(p)
            Button { confirmReset = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash").font(.system(size: 11))
                    Text("Reset chart history and logs…").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }.foregroundStyle(Color(hex: kDangerHex)).frame(height: 36)
            }.buttonStyle(.plain)
        }
    }

    // Extra places Burndown can live besides the menu bar: the floating card, the widget
    // that rides the Claude window, and the screen-edge ember line. Each leads with its own
    // on/off switch; the deep styling sits below it.
    // Extra places Burndown can live besides the menu bar: the floating card, the widget
    // that rides the Claude window, and the screen-edge ember line. Each leads with its own
    // on/off switch; the deep styling sits below it.
    @ViewBuilder private func companionsPane(_ p: Palette) -> some View {
        let coral = Color(hex: settings.accentHex)
        header("Companions", p)
        Text("Extra places Burndown can live, besides the menu bar.")
            .font(.system(size: 11.5)).foregroundStyle(p.sub).frame(maxWidth: .infinity, alignment: .leading)
        subhead("Floating window", p)
        card(p) {
            row("Floating window", p, info: "Shows the card as a floating window that stays on top, so you can watch usage without clicking the menu bar. The menu bar calls this Show / Hide Floating Window.") {
                Toggle("", isOn: $settings.floatingShown).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            if settings.floatingShown {
                div(p)
                row("Window title bar", p, info: "Show the floating window's title bar with its close button and name. Turn it off for a clean, chrome-free card.") {
                    Toggle("", isOn: $settings.floatingChrome).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
            }
        }
        subhead("Docked widget", p)
        card(p) {
            row("Attach to the Claude window", p, info: "Attaches a usage widget to an edge of the Claude Desktop window and follows it. Turn it on, then pick the edge below. The first time, macOS asks for Accessibility permission; that is what lets the widget follow the window instantly instead of lagging behind it.") {
                Toggle("", isOn: Binding(get: { settings.dockEdge != .off },
                                         // Restores the edge the user actually chose. This used to
                                         // read a @State that starts at Bottom and is only written
                                         // by the edge picker, so a widget docked to the Left came
                                         // back on the Bottom after one off/on, and after a restart
                                         // every edge came back as Bottom.
                                         set: { on in settings.dockEdge = on ? settings.dockEdgeLast : .off }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            if settings.dockEdge != .off, axRecheck >= 0, !AXIsProcessTrusted() {
                div(p)
                axPermissionCard(p)
            }
            if settings.dockEdge != .off {
                div(p)
                row("Edge", p, info: "Which edge of the Claude window the widget attaches to: a slim bar on Top or Bottom, a card on Left or Right.") {
                    Segmented(options: [("Top", DockEdge.top), ("Bottom", .bottom), ("Left", .left), ("Right", .right)],
                              selection: Binding(get: { settings.dockEdge == .off ? .bottom : settings.dockEdge },
                                                 set: { settings.dockEdge = $0 }), p: p)
                }
                div(p)
                row("Place inside the window", p, info: "Tuck the widget just inside the window edge instead of just outside it. Combine with Position to sit it snugly in a corner, like the bottom right.") {
                    Toggle("", isOn: $settings.dockInside).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
                div(p)
                row("Position", p, info: "Where the widget sits along the edge. You can also drag it; it then keeps a fixed distance from that corner when the window resizes.") {
                    Segmented(options: [(settings.dockEdge.horizontal ? "Left" : "Top", 0), ("Center", 1), (settings.dockEdge.horizontal ? "Right" : "Bottom", 2)],
                              selection: Binding(get: { settings.edgePx < 0 ? 1 : (settings.edgeFromEnd ? 2 : 0) },
                                                 set: { v in if v == 1 { settings.edgePx = -1 } else { settings.edgeFromEnd = (v == 2); settings.edgePx = 0 } }),
                              p: p)
                }
                div(p)
                row("Widget style", p, info: "The look of the docked widget.") {
                    DropPicker(options: WidgetStyle.allCases.map { ($0.label, $0) }, selection: $settings.widgetStyle, p: p)
                }
                div(p)
                gslider("Widget size", p, Binding(get: { settings.widgetScale * 100 }, set: { settings.widgetScale = $0 / 100 }),
                        70...180, "%", "Scales the docked widget larger or smaller.")
            }
        }
        subhead("Ember line", p)
        card(p) {
            row("Ember line", p, info: "A quiet ember line along a screen edge, on every display. The bright span is what remains of your limit (the 5-hour session, or the week on a plan with no session limit); the glowing tip is the burn front, breathing faster as you burn hotter and turning red near the limit.") {
                Toggle("", isOn: $settings.tideLine).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            if settings.tideLine {
                div(p)
                row("Edge", p, info: "Which screen edge the ember line hugs. It appears on all connected displays and follows when you add, remove, or rearrange screens.") {
                    Segmented(options: [("Top", DockEdge.top), ("Bottom", .bottom), ("Left", .left), ("Right", .right)],
                              selection: $settings.tideEdge, p: p)
                }
                div(p)
                row("Style", p, info: "How the ember line draws: the default Ember Line, a thin Filament, dashed Segmented, a Comet tail, a brightness Taper, Pulse Beads, Spark Front, or a Minimal Node at the burn front.") {
                    DropPicker(options: EmberLineStyle.allCases.map { ($0.label, $0) }, selection: $settings.tideStyle, p: p)
                }
            }
        }
        if settings.tideLine {
            AdvancedCard(title: "Fine-tune the line", p: p, spacing: 0) {
                row("Flames at the front", p, info: "Little flame licks dancing at the burn front (Ember Line style).") {
                    Segmented(options: [("Off", 0), ("1", 1), ("2", 2), ("3", 3)], selection: $settings.tideFlames, p: p)
                }
                div(p)
                row("Glow", p, info: "How brightly the ember line glows.") {
                    Segmented(options: [("Low", 0.7), ("Standard", 1.0), ("High", 1.3)], selection: $settings.tideGlow, p: p)
                }
                div(p)
                row("Thickness", p, info: "How thick the line is drawn.") {
                    Segmented(options: TideThickness.allCases.map { ($0.label, $0) }, selection: $settings.tideThickness, p: p)
                }
                div(p)
                row("Sparks", p, info: "Embers lifting off the burn front.") {
                    Segmented(options: TideSparks.allCases.map { ($0.label, $0) }, selection: $settings.tideSparks, p: p)
                }
                div(p)
                row("Smoke", p, info: "A thin wisp of smoke rising from the burn front when tokens are flowing.") {
                    Toggle("", isOn: $settings.tideSmoke).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
                div(p)
                gslider("Length", p, Binding(get: { settings.tideLength * 100 }, set: { settings.tideLength = $0 / 100 }),
                        40...100, "%", "How much of the edge the line spans, centered.")
                div(p)
                gslider("Transparency", p, Binding(get: { settings.tideOpacity * 100 }, set: { settings.tideOpacity = $0 / 100 }),
                        30...100, "%", "How solid the line is. Lower is more see-through.")
                div(p)
                row("Displays", p, info: "Which screens carry the ember line: all connected displays, the main display only, or whichever display currently holds the Claude window.") {
                    Segmented(options: TideDisplays.allCases.map { ($0.label, $0) }, selection: $settings.tideDisplays, p: p)
                }
                div(p)
                row("Peek readout", p, info: "Hover the line to see remaining percent and time left in a small capsule. The line stays click-through.") {
                    Toggle("", isOn: $settings.tidePeek).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
            }
        }
    }

    @ViewBuilder private func alertsPane(_ p: Palette) -> some View {
        let coral = Color(hex: settings.accentHex)
        header("Alerts", p)
        card(p) {
            row("Usage alerts", p, info: "macOS notifications when usage crosses your levels. You'll be asked to allow notifications the first time.") {
                Toggle("", isOn: $settings.alertsEnabled).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
        }
        if settings.alertsEnabled {
            // Four groups, in the order you would set them up: where to draw the line, what else
            // is worth a warning, how the warning arrives, and a way to prove it works.
            // Each trigger is one row: "Off" plus its levels inline; pick a level to enable it.
            subhead("Levels", p)
            // A level that has nothing to watch says so, instead of offering a setting that can
            // never fire. Decided from what the account is really reporting, and only once a live
            // reading has arrived, so nothing is greyed out on a guess.
            let snap = engine.snapshot
            let noSession: String? = snap.sessionLimitAbsent ? "No session limit on this plan" : nil
            let noCaps: String? = (snap.isLive && snap.modelLimits.isEmpty) ? "No model has its own limit on this plan" : nil
            let noOpus: String? = (snap.isLive && snap.apiOpus == nil) ? "Not reported for your account" : nil
            let noSonnet: String? = (snap.isLive && snap.apiSonnet == nil) ? "Not reported for your account" : nil
            card(p) {
                row("Session", p, info: "Alert when the 5-hour session crosses this level, and again at 100%. Off disables it.", locked: noSession) {
                    pctAlertControl(p, on: $settings.alertSession, level: $settings.alertSessionAt, levels: [0.75, 0.9, 0.95])
                }
                div(p)
                row("Weekly", p, info: "Alert when the weekly window crosses this level, and again at 100%.") {
                    pctAlertControl(p, on: $settings.alertWeekly, level: $settings.alertWeeklyAt, levels: [0.6, 0.9, 0.95])
                }
                div(p)
                row("Model limits", p, info: "Alert when a model that has its own weekly limit (Fable, for example) crosses this level, and again at 100%. Covers every model your plan caps separately.", locked: noCaps) {
                    pctAlertControl(p, on: $settings.alertModelCaps, level: $settings.alertModelCapsAt, levels: [0.75, 0.9, 0.95])
                }
                div(p)
                row("Opus (weekly)", p, info: "Alert when Opus weekly usage crosses this level. Claude only reports this number for some accounts; a model with its own limit is covered by Model limits above.", locked: noOpus) {
                    pctAlertControl(p, on: $settings.alertOpus, level: $settings.alertOpusAt, levels: [0.75, 0.9, 0.95])
                }
                div(p)
                row("Sonnet (weekly)", p, info: "Alert when Sonnet weekly usage crosses this level. Claude only reports this number for some accounts; a model with its own limit is covered by Model limits above.", locked: noSonnet) {
                    pctAlertControl(p, on: $settings.alertSonnet, level: $settings.alertSonnetAt, levels: [0.75, 0.9, 0.95])
                }
                div(p)
                row("Burn spike", p, info: "Alert when the token burn rate jumps above this (re-arms after it settles).") {
                    Segmented(options: [("Off", -1.0), ("30k", 30_000), ("60k", 60_000), ("100k", 100_000)],
                              selection: Binding(get: { settings.alertBurn ? settings.alertBurnAt : -1 },
                                                 set: { v in if v < 0 { settings.alertBurn = false } else { settings.alertBurn = true; settings.alertBurnAt = v } }), p: p)
                }
                div(p)
                row("Forecast", p, info: "Alert when you're within this much time of the session limit at the current pace.", locked: noSession) {
                    Segmented(options: [("Off", -1.0), ("30m", 30), ("1h", 60), ("2h", 120)],
                              selection: Binding(get: { settings.alertForecast ? settings.alertForecastMin : -1 },
                                                 set: { v in if v < 0 { settings.alertForecast = false } else { settings.alertForecast = true; settings.alertForecastMin = v } }), p: p)
                }
            }
            subhead("Extra warnings", p)
            card(p) {
                row("Budget alert", p, info: "Warn when your spend or tokens approach the budget you set in the Insights window (right-click the menu bar icon, Insights).") {
                    Toggle("", isOn: $settings.alertBudget).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
                div(p)
                row("Runaway burn alert", p, info: "Warn when the burn rate suddenly runs far above your own recent normal, which usually means a loop or a runaway agent. The threshold adapts to how you actually work.") {
                    Toggle("", isOn: $settings.alertRunaway).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
                div(p)
                row("Window reset", p, info: engine.snapshot.sessionLimitAbsent ? "Notify when a fresh weekly window starts." : "Notify when a fresh session or weekly window starts.") {
                    Toggle("", isOn: $settings.alertOnReset).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
                div(p)
                row("Weekly digest", p, info: "A single Monday summary of what you burned last week. Off by default.") {
                    Toggle("", isOn: $settings.weeklyDigest).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
            }
            subhead("Delivery", p)
            card(p) {
                row("Repeat while over", p, info: "Re-alert at this interval while still over a level. Once = a single alert per window.") {
                    Segmented(options: [("Once", 0.0), ("15m", 15), ("30m", 30), ("1h", 60)], selection: $settings.alertRepeatMin, p: p)
                }
                div(p)
                row("Sound", p, info: "Play a sound with each alert.") {
                    Toggle("", isOn: $settings.alertSound).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
                if settings.alertSound {
                    div(p)
                    row("Sound style", p, info: "Which sound plays with each alert. Selecting one previews it.") {
                        DropPicker(options: AppSettings.soundOptions, selection: $settings.alertSoundName, p: p)
                            .onChange(of: settings.alertSoundName) { v in previewAlertSound(v) }
                    }
                }
                div(p)
                row("Quiet hours", p, info: "No alerts at all during these hours. Anything crossed while quiet is not announced later, so a threshold passed overnight is simply not mentioned; the numbers themselves are always current in the card.") {
                    Toggle("", isOn: $settings.quietHours).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
                }
                if settings.quietHours {
                    div(p)
                    row("Quiet from", p) { DropPicker(options: hourOptions, selection: $settings.quietFrom, p: p) }
                    div(p)
                    row("Quiet to", p) { DropPicker(options: hourOptions, selection: $settings.quietTo, p: p) }
                }
            }
            subhead("Test", p)
            card(p) {
                Button {
                    NotificationCenter.default.post(name: .fireTestAlert, object: nil)
                    testNote = "Test sent. If no banner appears: System Settings, Notifications, Burndown, set the alert style to Banners or Alerts (not None), and turn off Focus / Do Not Disturb."
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bell.badge").font(.system(size: 11))
                        Text("Send a test alert").font(.system(size: 12.5, weight: .medium))
                        Spacer()
                    }.foregroundStyle(coral).frame(height: 36)
                }.buttonStyle(.plain)
                if let n = testNote {
                    Text(n).font(.system(size: 10.5)).foregroundStyle(p.sub).fixedSize(horizontal: false, vertical: true).padding(.bottom, 4)
                }
            }
        }
    }

    @ViewBuilder private func menuBarPane(_ p: Palette) -> some View {
        header("Menu Bar", p)
        // A plan with no session limit always shows the week (see updateStatusItem), so the picker
        // is drawn on Weekly and locked rather than left holding a choice the menu bar ignores.
        let weeklyOnly = engine.snapshot.sessionLimitAbsent
        card(p) {
            row("Menu bar shows", p, locked: weeklyOnly ? "This plan has only the weekly limit" : nil) {
                Segmented(options: [("Session", MenuBarShow.session), ("Weekly", .weekly), ("Both", .both)],
                          selection: weeklyOnly ? .constant(MenuBarShow.weekly) : $settings.menuBarShow, p: p)
            }
        }
        // The curated Core set is the visible layer; the rest of the library lives one click
        // down in "All styles". Nothing is cut, and the drawer opens itself when the style in
        // use is one of the deeper ones, so a choice already made is never hidden.
        let show: MenuBarShow = weeklyOnly ? .weekly : settings.menuBarShow
        let core = MenuBarStyle.allCases.filter { $0.isCore && !$0.isRetired && $0.supports(show) }
        HStack(spacing: 6) {
            subhead("Style", p)
            InfoDot(text: "Sample shows the styles with example numbers so they always look good. Live shows your real usage right now.",
                    p: p, accent: Color(hex: settings.accentHex))
            Spacer()
            Text("Preview with").font(.system(size: 11)).foregroundStyle(p.faint)
            Segmented(options: [("Sample", false), ("Live", true)], selection: $settings.chipLivePreview, p: p)
        }
        if !core.isEmpty { glyphGrid(core, p) }
        Text(settings.menuBarStyle.desc(settings.menuBarShow))
            .font(.system(size: 11.5)).foregroundStyle(p.sub)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 2)
        styleAdjust(p)
        AdvancedCard(title: "All styles", p: p, startOpen: !settings.menuBarStyle.isCore, spacing: 0) {
            ForEach(MenuBarStyle.Family.allCases) { fam in
                let items = MenuBarStyle.allCases.filter { $0.family == fam && !$0.isCore && !$0.isRetired && $0.supports(show) }
                if !items.isEmpty { miniHead(fam.rawValue, p); glyphGrid(items, p) }
            }
        }
        AdvancedCard(title: "Digits and format", p: p, spacing: 0) {
            row("Number format", p, info: "How the menu-bar number reads: with a percent sign, or bare.") {
                Segmented(options: MenuNumberFormat.offered.map { ($0.label, $0) }, selection: $settings.menuNumberFormat, p: p)
            }
            div(p)
            row("Percentage", p, info: "Show the percent number. Off makes the Flame style flame-only (the glyph carries the tier).") {
                Segmented(options: [("On", true), ("Off", false)], selection: $settings.menuShowPct, p: p)
            }
            div(p)
            row("Digit weight", p, info: "The weight of the menu-bar digits.") {
                Segmented(options: [("Regular", false), ("Semibold", true)], selection: $settings.menuBoldDigits, p: p)
            }
            div(p)
            row("Time to reset", p, info: "Append a short reset countdown to the fire styles (Hearth, Burnfront, Flame).",
                locked: settings.menuBarStyle.supportsTimeToReset ? nil : "Only the Hearth, Burnfront and Flame icons show it") {
                Toggle("", isOn: $settings.menuTimeToReset).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Color(hex: settings.accentHex))
            }
        }
    }

    // The tuning panel for whichever style is selected, if it has one. Kept as a visible
    // card rather than a drawer: it only ever appears for the style already in use.
    @ViewBuilder private func styleAdjust(_ p: Palette) -> some View {
        if settings.menuBarStyle == .flame {
            subhead("Flame adjust", p)
            card(p) {
                row("Size", p, info: "How big the flame is drawn. 1.0x is the standard size. Above that the flame grows until it fills the menu bar, which physically caps its height, so the largest sizes mainly help at low usage.") {
                    HStack(spacing: 8) {
                        Slider(value: $settings.flameSize, in: 0.8...2.0)
                            .frame(width: 132).controlSize(.small).tint(Color(hex: settings.accentHex))
                        Text(String(format: "%.2fx", settings.flameSize))
                            .font(.system(size: 11, design: .monospaced)).monospacedDigit()
                            .foregroundStyle(p.sub).frame(width: 42, alignment: .trailing)
                    }
                }
                div(p)
                row("Sparks", p, info: "Redline is the design's spark policy (sparks only near your limit). Always keeps two embers rising at every tier.") {
                    Segmented(options: FlameSparks.allCases.map { ($0.label, $0) }, selection: $settings.flameSparks, p: p)
                }
                div(p)
                row("Smoke", p, info: "A thin wisp drifting off the flame tip. Not in the design; on because a bare flame reads as a blob at this size.") {
                    Segmented(options: [("Off", false), ("On", true)], selection: $settings.flameSmoke, p: p)
                }
            }
        }
        if settings.menuBarStyle == .smolder {
            subhead("Hearth adjust", p)
            card(p) {
                row("Intensity", p, info: "How bright the ember glow burns. The tier caps still hold.") {
                    Segmented(options: [("Soft", 0.75), ("Standard", 1.0), ("Bright", 1.25)], selection: $settings.smolderIntensity, p: p)
                }
                div(p)
                row("Breath", p, info: "How fast the ember breathes.") {
                    Segmented(options: [("Slow", true), ("Standard", false)], selection: $settings.smolderBreathSlow, p: p)
                }
                div(p)
                row("Warmth", p, info: "A wandering hotspot drifts inside the digits, or stays fixed.") {
                    Segmented(options: [("Fixed", false), ("Wander", true)], selection: $settings.smolderWarmthWander, p: p)
                }
            }
        }
        if settings.menuBarStyle == .beacon {
            subhead("Beacon adjust", p)
            card(p) {
                row("Preset", p, info: settings.matchingBeaconPreset?.blurb
                    ?? "Named tunes for the seven knobs below. Picking one applies it right away; nudge any slider afterwards and this reads Custom again.") {
                    DropPicker(options: [("Custom", BeaconPreset?.none)] + BeaconPreset.allCases.map { ($0.label, BeaconPreset?.some($0)) },
                               selection: Binding(get: { settings.matchingBeaconPreset },
                                                  set: { if let np = $0 { settings.applyBeaconPreset(np) } }), p: p)
                }
                div(p)
                row("Mark", p, info: settings.beaconMark.blurb) {
                    DropPicker(options: BeaconMark.allCases.map { ($0.label, $0) }, selection: $settings.beaconMark, p: p)
                }
                div(p)
                row("Wink", p, info: settings.beaconCurve.blurb) {
                    DropPicker(options: BeaconCurve.allCases.map { ($0.label, $0) }, selection: $settings.beaconCurve, p: p)
                }
                div(p)
                // Deliberately wide ranges: the useful discovery is where it stops registering at BOTH
                // ends, so the sliders run past tasteful in either direction rather than fencing it in.
                beaconSlider("Every", p, $settings.beaconEvery, 0.3...60, "%.1fs",
                             "Seconds between winks. Under ~1s it reads as a strobe; past ~20s you will miss most of them.")
                div(p)
                beaconSlider("Randomness", p, $settings.beaconJitter, 0...1, "%.0f%%", scale: 100,
                             "How much the gap wanders. 0% is a metronome (the eye learns it and stops seeing it); 100% swings from instant to double the gap.")
                div(p)
                beaconSlider("Length", p, $settings.beaconLength, 0.03...4, "%.2fs",
                             "How long one wink lasts. Below ~0.08s it starts to vanish between screen refreshes; above ~1s it stops being a wink and becomes a colour change.")
                div(p)
                beaconSlider("Strength", p, $settings.beaconStrength, 0...1, "%.0f%%", scale: 100,
                             "How far the colour travels toward your accent. Around 25-40% is 'only if you happen to be looking'.")
                div(p)
                beaconSlider("Glow", p, $settings.beaconGlow, 0...1, "%.0f%%", scale: 100,
                             "A soft halo behind the mark at the peak. Costs one gradient, and only while lit.")
                div(p)
                row("Rhythm", p, info: "Steady keeps your cadence always. Follows burn winks up to 4x faster while tokens are flowing and settles back when idle, so the rhythm itself tells you Claude is working.") {
                    Segmented(options: [("Steady", false), ("Follows burn", true)], selection: $settings.beaconFollowsBurn, p: p)
                }
                div(p)
                row("Wink colour", p, info: "Accent always winks your accent colour. By usage makes the colour carry the reading: a warm accent deepens toward rust as you approach the cap, and a cool accent jumps to amber the moment the ramp engages, then deepens to rust - so the hue itself says how close you are.") {
                    Segmented(options: [("Accent", false), ("By usage", true)], selection: $settings.beaconUsageColor, p: p)
                }
                div(p)
                row("Near the limit", p, info: "Switches the wink to a double blink once you pass your alert threshold, so a glance is enough to know you are close.") {
                    Segmented(options: [("Same", false), ("Double wink", true)], selection: $settings.beaconAlertBeat, p: p)
                }
                div(p)
                row("Try it", p, info: "Fires one wink right now with the current settings, so you can judge a change without waiting out the cadence.") {
                    Button("Wink now") { NotificationCenter.default.post(name: .beaconWinkNow, object: nil) }
                        .buttonStyle(.bordered).controlSize(.small)
                }
                Text("Every knob applies live - watch the menu bar as you drag.")
                    .font(.system(size: 10.5)).foregroundStyle(p.sub).padding(.top, 4)
            }
        }
    }

    // One Beacon knob: slider + live readout, in the same shape as the Flame size row.
    @ViewBuilder private func beaconSlider(_ name: String, _ p: Palette, _ v: Binding<Double>,
                                           _ range: ClosedRange<Double>, _ fmt: String,
                                           scale: Double = 1, _ info: String) -> some View {
        row(name, p, info: info) {
            HStack(spacing: 8) {
                Slider(value: v, in: range).frame(width: 132).controlSize(.small).tint(Color(hex: settings.accentHex))
                Text(String(format: fmt, v.wrappedValue * scale))
                    .font(.system(size: 11, design: .monospaced)).monospacedDigit()
                    .foregroundStyle(p.sub).frame(width: 44, alignment: .trailing)
            }
        }
    }

    private func glyphGrid(_ styles: [MenuBarStyle], _ p: Palette) -> some View {
        let coral = Color(hex: settings.accentHex)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(styles) { st in
                StyleChip(name: st.label, preview: previewGlyph(st), selected: settings.menuBarStyle == st,
                          coral: coral, p: p, live: st.isLive) { settings.menuBarStyle = st }
            }
        }
    }

    @ViewBuilder private func appearancePane(_ p: Palette) -> some View {
        header("Appearance", p)
        card(p) {
            row("Color palette", p, info: "Recolors the whole app. Pick one that suits your desktop or matches Claude.") {
                DropPicker(options: PalettePreset.allCases.map { ($0.label, $0) }, selection: $settings.palette, p: p,
                           swatch: { [scheme] in PaletteSwatch.image($0, scheme) })
            }
            div(p)
            row("Theme", p) {
                Segmented(options: [("System", AppTheme.system), ("Light", .light), ("Dark", .dark)],
                          selection: $settings.theme, p: p)
            }
            div(p)
            row("Accent color", p) {
                HStack(spacing: 8) {
                    Button { settings.accentHex = kDefaultAccent } label: {
                        Circle().fill(Color(hex: kDefaultAccent)).frame(width: 16, height: 16)
                            .overlay(Circle().stroke(p.ink.opacity(settings.accentHex.uppercased() == kDefaultAccent ? 0.55 : 0), lineWidth: 1.5))
                            .overlay(Circle().stroke(p.divider, lineWidth: 0.5))
                    }.buttonStyle(.plain).help("Reset to Claude orange")
                    ColorPicker("", selection: Binding(get: { Color(hex: settings.accentHex) },
                                                       set: { settings.accentHex = NSColor($0).hexString })).labelsHidden()
                }
            }
            div(p)
            row("Tint by usage", p, info: "Adaptive tints the readout toward red as you near your limit. Solid keeps one fixed color. None uses the system menu bar tint.") {
                Segmented(options: ColorMode.allCases.map { ($0.label, $0) }, selection: $settings.colorMode, p: p)
            }
            div(p)
            row("Menu bar number", p, info: "Draw the number in the menu bar the same colour as the clock, so it stays readable over any wallpaper. The dot, arc and glow keep their colour either way, because that is what makes them readable as a gauge.") {
                Segmented(options: [("System", true), ("Themed", false)], selection: $settings.menuBarSystemNumber, p: p)
            }
            div(p)
            row("Live indicator", p, info: "The LIVE badge color: follow the palette, use the accent, a fixed green, or no color.") {
                Segmented(options: [("Theme", LiveColor.theme), ("Accent", .accent), ("Green", .green), ("None", .off)], selection: $settings.liveColor, p: p)
            }
        }
        subhead("Background", p)
        card(p) {
            // A live glass preview over a checker + sample, and an AA contrast readout that
            // computes ink-on-backing against the synthetic worst case (white in light, black in dark).
            GlassPreview(settings: settings, p: p, scheme: scheme)
            div(p)
            row("Style", p, info: "Liquid Glass uses the real macOS 26 glass that refracts the desktop; Frosted is a classic blur; Clear shows the desktop through just the tint. Applies to the popover and floating window.") {
                Segmented(options: GlassStyle.allCases.map { ($0.label, $0) }, selection: $settings.glassStyle, p: p)
            }
            div(p)
            HStack(spacing: 6) {
                Text("Presets").font(.system(size: 13)).foregroundStyle(p.ink)
                InfoDot(text: "One-tap looks, in chip order. Liquid is the macOS 26 glass; Crystal stays clear but readable; Frosted is a soft blur; Vivid is saturated and tinted; Minimal is fully clear.", p: p, accent: Color(hex: settings.accentHex))
                Spacer()
                ForEach(AppSettings.glassPresets, id: \.self) { name in
                    Button { settings.applyGlassPreset(name) } label: {
                        Text(name).font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(p.track.opacity(0.7)))
                            .foregroundStyle(p.sub)
                    }.buttonStyle(.plain).focusable(false)
                }
            }.padding(.vertical, 7)
        }
        // The presets above cover the everyday need; these are the individual knobs behind them.
        AdvancedCard(title: "Fine-tune background", p: p, spacing: 0) {
            if settings.glassStyle == .frosted {
                row("Material", p, info: "The frosted-glass material used for the Frosted style.") {
                    DropPicker(options: GlassMaterial.allCases.map { ($0.label, $0) }, selection: $settings.glassMaterial, p: p)
                }
                div(p)
            }
            gslider("Glass opacity", p, $settings.glassOpacity, 55...100, "%", "How opaque the glass layer is behind text. Clamped at 55 percent so text stays legible over any desktop.")
            div(p)
            gslider("Blur radius", p, $settings.glassBlur, 0...40, "pt", "Extra blur on top of the material. 0 keeps the material's native blur; higher softens the backdrop more.")
            div(p)
            gslider("Saturation", p, $settings.glassSaturation, 0...100, "%", "Boosts the color of whatever shows through the glass. 0 is normal.")
            div(p)
            row("Tint", p, info: "A color wash over the glass. None stays fully clear; Theme or Accent tint it and lift text contrast.") {
                Segmented(options: GlassTint.allCases.map { ($0.label, $0) }, selection: $settings.glassTint, p: p)
            }
            if settings.glassTint != .none {
                div(p)
                gslider("Tint intensity", p, $settings.glassTintIntensity, 0...100, "%", "How strong the tint wash is.")
            }
            div(p)
            gslider("Border opacity", p, $settings.glassBorderOpacity, 0...100, "%", "Visibility of a hairline border around the glass edge.")
            div(p)
            gslider("Border width", p, $settings.glassBorderWidth, 0...6, "pt", "Thickness of the glass-edge border. 0 hides it.")
            div(p)
            gslider("Corner radius", p, $settings.glassCornerRadius, 0...28, "pt", "Roundness of the glass corners. 0 is fully square.")
            div(p)
            gslider("Shadow", p, $settings.glassShadow, 0...100, "%", "Depth of the soft drop shadow under the floating window.")
            div(p)
            gslider("Overall transparency", p,
                    Binding(get: { (1 - settings.windowOpacity) / (1 - kMinWindowAlpha) * 100 },
                            set: { settings.windowOpacity = 1 - ($0 / 100) * (1 - kMinWindowAlpha) }),
                    0...100, "%", "How see-through the whole window is (fades everything, including text). Separate from the glass Opacity above.")
            div(p)
            Button { settings.resetGlass() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 11))
                    Text("Reset to defaults").font(.system(size: 12.5, weight: .medium))
                    Spacer()
                }.foregroundStyle(Color(hex: settings.accentHex)).frame(height: 36)
            }.buttonStyle(.plain)
        }
        subhead("Numbers", p)
        card(p) {
            row("Number animation", p, info: "How numbers transition when they change (percentages, cost, tokens). The chart is unaffected. Tap Shuffle below to preview.") {
                DropPicker(options: NumberStyle.allCases.map { ($0.label, $0) }, selection: $settings.numberStyle, p: p)
            }
            div(p)
            NumberDemoRow(settings: settings, p: p)
        }
    }

    @ViewBuilder private func popoverPane(_ p: Palette) -> some View {
        let coral = Color(hex: settings.accentHex)
        header("Popover", p)
        card(p) {
            gslider("Popover size", p, Binding(get: { settings.textScale * 100 }, set: { settings.textScale = $0 / 100 }),
                    70...160, "%", "Scales the whole popover and floating window - text, numbers, chart, and spacing - from compact to large. Separate from this zoom, the card's bottom-right grip RESIZES the window at the same type size: drag sideways for a wider card, down for taller charts, double-click to reset. (Widget size is under Companions.)")
            div(p)
            // Was the last row inside the collapsed "Fine-tune" drawer at the bottom of this pane,
            // where it was reported as missing rather than found. It controls the marks a reader
            // meets FIRST in the card, so it belongs at the top of the pane that owns the card.
            row("Explain each section", p, info: "Shows a small info mark beside each section and chart title in the popover. Click one for a plain-English explanation of what you are looking at.") {
                Toggle("", isOn: $settings.popoverExplain).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
        }
        subhead("Sections", p)
        Text("Drag to reorder the panels in the popover. Use the eye to hide any you do not need. The app name stays pinned at the bottom.")
            .font(.system(size: 11.5)).foregroundStyle(p.sub).frame(maxWidth: .infinity, alignment: .leading)
        sectionsEditor(p, coral)
        // Per-element visibility: grouped eye toggles. Each hides one popover element and
        // the card content-hugs to a shorter height with no gaps.
        subhead("Session", p)
        // A plan with no session limit draws no Session section on the card, so nothing in this
        // group can change anything. Each row says so instead of offering a switch that is ignored.
        let noSession: String? = engine.snapshot.sessionLimitAbsent ? "No session limit on this plan" : nil
        card(p) {
            row("Estimated cost", p, info: "Show the estimated pay-as-you-go API price of this session's tokens (what it would cost without a subscription) on the Session line. An estimate, not a bill.", locked: noSession) {
                Toggle("", isOn: $settings.showCost).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            div(p)
            row("Token rate", p, info: "Show the live tokens-per-minute burn rate beside the cost on the Session line.", locked: noSession) {
                Toggle("", isOn: $settings.showTokens).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
            }
            div(p)
            visRow("Time ring", $settings.showTimeRing, "The reset-countdown ring beside the session number.", p, coral,
                   locked: noSession); div(p)
            visRow("Forecast line", $settings.showForecastLine, "The time-to-limit / status line under the session number.", p, coral,
                   locked: noSession)
        }
        subhead("This week", p)
        card(p) {
            visRow("Week percentage", $settings.showWeekPercent, "The large weekly percentage and its bar.", p, coral); div(p)
            visRow("Last 7 days", $settings.showLast7Days, "The seven small daily-usage bars.", p, coral); div(p)
            visRow("Week resets", $settings.showWeekResets, "When the weekly window resets.", p, coral); div(p)
            visRow("By model breakdown", $settings.showOpusShare, "The BY MODEL split showing each model's share of the week. Per-model weekly limits stay visible either way: they are limits, not a breakdown.", p, coral)
        }
        subhead("Chart & chats", p)
        card(p) {
            visRow("Chart section", $settings.showBurnChart, "The chart card. Off hides the whole chart section and its divider. Pick which charts it shows in the Charts tab.", p, coral); div(p)
            // "Chats burning now" is not a row here any more: it is a SECTION, so it is shown,
            // hidden and repositioned in the Sections editor above like every other panel. Two
            // switches for one thing is how they end up disagreeing.
            visRow("Chats expanded", $settings.chatsExpanded, "Show the chat rows expanded. The popover remembers whichever way you leave it.", p, coral); div(p)
            row("Chat name truncation", p, info: "How a long chat name is shortened in the card. Middle keeps the start AND the end, which is usually what tells two chats apart; End keeps the start only. Either way, hovering a row shows the full name, and Full simply skips the shortening.") {
                DropPicker(options: ChatTruncation.allCases.map { ($0.label, $0) }, selection: $settings.chatTruncation, p: p)
            }
        }
        subhead("Developer API", p)
        card(p) {
            visRow("Developer API line", $settings.showDeveloperApiLine, "Show your pay-as-you-go API spend as one line at the bottom, when an Admin key is connected.", p, coral)
        }
        AdvancedCard(title: "Fine-tune", p: p, spacing: 0) {
            visRow("Section dividers", $settings.popoverDividers, "The hairlines between sections. Off leaves the spacing alone to separate them.", p, coral); div(p)
            visRow("Section eyebrows", $settings.popoverEyebrows, "The small uppercase labels (SESSION, THIS WEEK).", p, coral); div(p)
            visRow("Compact spacing", $settings.popoverCompact, "Tighten the vertical spacing to fit more in less height.", p, coral)
        }
    }

    // One eye/switch visibility row for the Popover pane.
    @ViewBuilder private func visRow(_ label: String, _ bind: Binding<Bool>, _ info: String, _ p: Palette, _ coral: Color, locked: String? = nil) -> some View {
        row(label, p, info: info, locked: locked) {
            Toggle("", isOn: bind).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(coral)
        }
    }

    /// The chart gallery data context: sample data (deterministic, always looks alive) or the user's
    /// real data, per the toggle. Hover is off so previews stay calm, and `preview` tells the charts
    /// they are in a fixed-height tile (hover alone cannot say that: it is also a user setting).
    private func galleryCtx(_ p: Palette) -> ChartCtx {
        let accent = Color(hex: settings.accentHex)
        if galleryLive {
            return ChartCtx(burnSamples: live.burnSamples, usageSamples: live.usageSamples,
                            weeklySamples: live.weeklySamples, records: engine.records,
                            sessionPct: engine.snapshot.sessionPct, weeklyPct: engine.snapshot.weeklyPct,
                            sessionResetAt: engine.snapshot.sessionResetAt,
                            sessionLimitAbsent: engine.snapshot.sessionLimitAbsent,
                            weeklyResetAt: engine.snapshot.weeklyResetAt,
                            modelLimits: engine.snapshot.modelLimits,
                            accent: accent, secondary: kSlate, p: p, style: settings.chartStyle,
                            window: settings.burnSpan.seconds, days: settings.chartDays, hover: false,
                            preview: true, currentRate: live.rate)
        }
        let series = StyleSheet.qaSampleSeries()
        return ChartCtx(burnSamples: series.burn, usageSamples: series.usage, weeklySamples: series.weekly,
                        records: StyleSheet.qaChartRecords(),
                        sessionPct: 0.46, weeklyPct: 0.13,
                        sessionResetAt: Date().addingTimeInterval(2.5 * 3600),
                        weeklyResetAt: Date().addingTimeInterval(3 * 86400),
                        modelLimits: [ScopedLimit(label: "Fable", pct: 0.74, resetAt: nil, active: true, severity: "warning"),
                                      ScopedLimit(label: "Opus", pct: 0.18, resetAt: nil, active: false, severity: "normal")],
                        accent: accent, secondary: kSlate, p: p, style: settings.chartStyle,
                        window: 6 * 3600, days: 14, hover: false, preview: true, currentRate: 54_000)
            // The sample numbers have a session, the card on a weekly-only account does not. The
            // gallery is where the card's charts are chosen, so it draws and names them the way the
            // card will, not the way the sample data could.
            .with(sessionLimitAbsent: engine.snapshot.sessionLimitAbsent)
    }

    private static let kMaxPopoverCharts = 6

    /// One gallery card: name, live preview, one-line description, and its slot number when selected.
    private func chartCard(_ k: ChartKind, _ p: Palette, ctx: ChartCtx) -> some View {
        let coral = Color(hex: settings.accentHex)
        let slot = settings.chartKinds.firstIndex(of: k)
        let on = slot != nil
        // At the limit, a card that is not already chosen cannot be added, and the card said
        // nothing about it: the plus sign still invited a click and the click did nothing at all.
        // A control that refuses silently reads as broken, so it says why instead.
        let atLimit = !on && settings.chartKinds.count >= Self.kMaxPopoverCharts
        // The card never draws the session burndown on a plan with no session limit (chartSection
        // filters it out), so adding it here would be a choice with no effect. It can still be
        // removed if it was chosen before the plan changed. This is about the PLAN, so it holds
        // for the sample preview too: the sample has a session, the card on this account does not.
        let noSession = k == .sessionBurndown && engine.snapshot.sessionLimitAbsent
        return Button {
            if let i = settings.chartKinds.firstIndex(of: k) {
                guard settings.chartKinds.count > 1 else { return }   // the popover always shows at least one
                settings.chartKinds.remove(at: i)
            } else {
                guard !noSession else { return }
                guard settings.chartKinds.count < Self.kMaxPopoverCharts else { return }
                settings.chartKinds.append(k)
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(k.label(sessionLimitAbsent: ctx.sessionLimitAbsent)).font(.system(size: 12, weight: .semibold)).foregroundStyle(p.ink)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength: 4)
                    if let i = slot {
                        // The slot number doubles as the order the popover stacks them in.
                        Text("\(i + 1)")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(coral))
                            .help("Shown in the popover, position \(i + 1). Click to remove.")
                    } else {
                        Image(systemName: atLimit || noSession ? "nosign" : "plus")
                            .font(.system(size: 9, weight: .semibold)).foregroundStyle(p.faint)
                            .frame(width: 16, height: 16)
                            .background(Circle().stroke(p.divider, lineWidth: 1))
                            .help(noSession
                                  ? "Your plan has no session limit, so the card has nothing to draw here."
                                  : atLimit
                                  ? "The card is showing the most charts it can (\(Self.kMaxPopoverCharts)). Remove one to add this."
                                  : "Click to show this chart in the popover.")
                    }
                }
                ChartBodyView(kind: k, ctx: ctx)
                    // No live indicator in a preview, so the stat line under it should not leave
                    // a hole where one would go and truncate its own caption to make room.
                    .environment(\.chartHasCadence, false)
                    .allowsHitTesting(false)
                    .padding(.top, 6)   // room for top axis labels and the avg annotation
                    .frame(height: 104, alignment: .top)
                    .clipped()
                Text(noSession ? "Your plan has no session limit, so the card leaves this chart out."
                               : k.blurb(sessionLimitAbsent: ctx.sessionLimitAbsent))
                    // Was 9.5pt in `faint`, which is the palette's lowest-contrast tone: too pale
                    // to read comfortably at that size, and the audit in docs/contrast-audit.csv
                    // shows it failing 4.5:1 outright. `sub` at 10 is the informative-text pairing.
                    .font(.system(size: 10)).foregroundStyle(p.sub)
                    // Three, not two. Every blurb fits three lines at this width with room to
                    // spare (measured, worst case holds down to a 185pt card), so nothing is cut
                    // off mid-sentence, and reserving the space keeps the cards a matched height.
                    .lineLimit(3, reservesSpace: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .opacity(atLimit || (noSession && !on) ? 0.55 : 1)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.track.opacity(on ? 0.55 : 0.3)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(on ? coral.opacity(0.75) : p.divider, lineWidth: on ? 1.5 : 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityLabel(k.label(sessionLimitAbsent: ctx.sessionLimitAbsent))
        .accessibilityValue(noSession ? "Not drawn: your plan has no session limit" : on ? "Shown in the popover" : "Not shown")
        .accessibilityHint(k.blurb(sessionLimitAbsent: ctx.sessionLimitAbsent))
    }

    @ViewBuilder private func dataPane(_ p: Palette) -> some View {
        let coral = Color(hex: settings.accentHex)
        let ctx = galleryCtx(p)
        header("Charts", p)
        // ── The gallery: every chart, drawn for real, click to choose what the popover shows ──
        Text("Click a chart to show it in the popover; click again to remove it. The number is its position, top to bottom. You can show up to \(Self.kMaxPopoverCharts) at once.")
            .font(.system(size: 11.5)).foregroundStyle(p.sub)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            Text(settings.chartKinds.count == 1 ? "1 chart in the popover" : "\(settings.chartKinds.count) charts in the popover")
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(coral)
            Spacer()
            Text("Preview with").font(.system(size: 11)).foregroundStyle(p.faint)
            Segmented(options: [("Sample", false), ("My data", true)], selection: $galleryLive, p: p)
        }
        ForEach(ChartKind.groupOrder, id: \.self) { g in
            subhead(g, p)
            let items = ChartKind.allCases.filter { $0.group == g }
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { i in
                HStack(alignment: .top, spacing: 8) {
                    chartCard(items[i], p, ctx: ctx)
                    if i + 1 < items.count {
                        chartCard(items[i + 1], p, ctx: ctx)
                    } else {
                        Color.clear.frame(maxWidth: .infinity)
                    }
                }
            }
        }
        subhead("Chart options", p)
        card(p) {
            row("Chart style", p, info: "The look of the line and area charts, where it applies. \(settings.chartStyle.blurb)") {
                DropPicker(options: ChartStyle.allCases.map { ($0.label, $0) }, selection: $settings.chartStyle, p: p)
            }
            div(p)
            windowPicker("Time window", p, $settings.burnSpan,
                         "How far back the rolling charts reach, from 30 minutes up to all of your retained history. Applies to Burn rate, Burn steps, Volume bars, Cumulative tokens, Burn distribution, Session + week %, By model, By project, Top chats, Model mix, Project mix, Cache efficiency, and Input vs output.")
            div(p)
            row("Day span", p, info: "How many days the day-scale charts cover: Cost per day, Hour of day, Day of week, Tokens per day, Session blocks, Spend to date, and the Activity heatmap (the heatmap always shows the most recent 7).") {
                DropPicker(options: [("7 days", 7), ("14 days", 14), ("30 days", 30), ("90 days", 90)],
                           selection: $settings.chartDays, p: p)
            }
            div(p)
            row("Hover readout", p, info: "Point at the chart to read the exact value under the cursor, tagged on the chart itself. Turn off for a static chart.") {
                Toggle("", isOn: $settings.chartHover).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Color(hex: settings.accentHex))
            }
            div(p)
            row("Refresh countdown", p, info: "The small pulsing dot and interval on the chart card showing that data is live and how often it refreshes. Turn off to hide it.") {
                Toggle("", isOn: $settings.showCountdownRing).labelsHidden().toggleStyle(.switch).controlSize(.mini).tint(Color(hex: settings.accentHex))
            }
        }
    }

    // MARK: - Building blocks

    private func header(_ title: String, _ p: Palette) -> some View {
        Text(title).font(.system(size: 24, weight: .semibold, design: .serif)).foregroundStyle(p.ink)
    }
    /// THE section heading, used by every pane. One style, so a group always reads as a group.
    /// The padding sits on top of the pane VStack's own 16pt spacing, which is why it is 12 and
    /// not the larger figure the plan quoted: 12 + 16 already lands at a generous 28pt of air.
    private func subhead(_ title: String, _ p: Palette) -> some View {
        Text(title.uppercased()).font(.system(size: 10.5, weight: .semibold)).tracking(1.2)
            .foregroundStyle(p.faint).padding(.top, 12).padding(.bottom, 2)
    }
    private func card<C: View>(_ p: Palette, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, 12).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 11).fill(p.track.opacity(0.45)))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(p.divider, lineWidth: 0.5))
    }
    private func row<C: View>(_ title: String, _ p: Palette, locked: String? = nil, @ViewBuilder _ control: @escaping () -> C) -> some View {
        SettingRow(title: title, lockedReason: locked, accent: Color(hex: settings.accentHex), p: p, control: control)
    }
    private func row<C: View>(_ title: String, _ p: Palette, info: String, locked: String? = nil, @ViewBuilder _ control: @escaping () -> C) -> some View {
        SettingRow(title: title, info: info, lockedReason: locked, accent: Color(hex: settings.accentHex), p: p, control: control)
    }
    private func div(_ p: Palette) -> some View { Rectangle().fill(p.divider).frame(height: 1) }

    // The nested heading, one level quieter than `subhead`: used for the style families inside
    // the "All styles" drawer, where a full-weight eyebrow would compete with the pane's own.
    private func miniHead(_ t: String, _ p: Palette) -> some View {
        Text(t.uppercased()).font(.system(size: 9.5, weight: .bold)).tracking(0.8).foregroundStyle(p.faint)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 11).padding(.bottom, 3)
    }

    // A percent-threshold alert control: "Off" + levels in one segmented, bound to an on-flag + level.
    private func pctAlertControl(_ p: Palette, on: Binding<Bool>, level: Binding<Double>, levels: [Double]) -> some View {
        let opts: [(String, Double)] = [("Off", -1.0)] + levels.map { ("\(Int($0 * 100))%", $0) }
        // Snap a stored/migrated level to the nearest offered chip so the control always shows exactly
        // one selection. A legacy threshold like 0.8 is not one of the chips and would highlight none.
        func snap(_ v: Double) -> Double { levels.min(by: { abs($0 - v) < abs($1 - v) }) ?? v }
        return Segmented(options: opts,
                         selection: Binding(get: { on.wrappedValue ? snap(level.wrappedValue) : -1 },
                                            set: { v in if v < 0 { on.wrappedValue = false } else { on.wrappedValue = true; level.wrappedValue = v } }),
                         p: p)
    }
    private func hourLabel(_ h: Int) -> String {
        h == 0 ? "12 AM" : h < 12 ? "\(h) AM" : h == 12 ? "12 PM" : "\(h - 12) PM"
    }
    private var hourOptions: [(String, Double)] { (0..<24).map { (hourLabel($0), Double($0)) } }

    // A full window picker (30m … all) as one unified, equal-width 5x2 grid in a single track.
    private func windowPicker(_ title: String, _ p: Palette, _ sel: Binding<ChartSpan>, _ info: String) -> some View {
        let opts = ChartSpan.allCases
        let cols = 5
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 13)).foregroundStyle(p.ink)
                InfoDot(text: info, p: p, accent: Color(hex: settings.accentHex))
                Spacer()
            }
            VStack(spacing: 2) {
                ForEach(0..<((opts.count + cols - 1) / cols), id: \.self) { r in
                    HStack(spacing: 2) {
                        ForEach(0..<cols, id: \.self) { c in
                            let idx = r * cols + c
                            if idx < opts.count {
                                let o = opts[idx]; let on = sel.wrappedValue == o
                                Text(o.tiny).font(.system(size: 11, weight: on ? .semibold : .regular))
                                    .frame(maxWidth: .infinity).padding(.vertical, 4)
                                    .background(on ? p.bg : .clear).foregroundStyle(on ? p.ink : p.sub)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 0.5)
                                    .contentShape(Rectangle())
                                    .onTapGesture { sel.wrappedValue = o }
                            } else {
                                Color.clear.frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }.padding(2).background(p.track).clipShape(RoundedRectangle(cornerRadius: 8))
        }.padding(.vertical, 7)
    }

    private func slider(_ title: String, _ p: Palette, _ value: Binding<Double>, info: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 13)).foregroundStyle(p.ink)
                InfoDot(text: info, p: p, accent: Color(hex: settings.accentHex))
                Spacer()
                Text("\(Int(value.wrappedValue.rounded()))").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(p.sub)
            }
            Slider(value: value, in: 0...100).controlSize(.small).tint(Color(hex: settings.accentHex))
        }.padding(.vertical, 7)
    }

    // Slider with an explicit range and a unit suffix in the readout (used by the glass tuning panel).
    private func gslider(_ title: String, _ p: Palette, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ unit: String, _ info: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(title).font(.system(size: 13)).foregroundStyle(p.ink)
                InfoDot(text: info, p: p, accent: Color(hex: settings.accentHex))
                Spacer()
                Text("\(Int(value.wrappedValue.rounded()))\(unit)").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(p.sub)
            }
            Slider(value: value, in: range).controlSize(.small).tint(Color(hex: settings.accentHex))
        }.padding(.vertical, 7)
    }

    // Drag-to-reorder list of popover modules, with an eye to hide each.
    private func sectionsEditor(_ p: Palette, _ coral: Color) -> some View {
        List {
            ForEach(settings.sectionOrder, id: \.self) { raw in
                if let sec = CardSection(rawValue: raw) {
                    let hidden = settings.isHidden(sec)
                    // The card draws no Session section on a plan with no session limit, whatever
                    // the eye says. The row stays (its place in the order still matters if the plan
                    // changes) and says why it is not on the card.
                    let absent = sec == .session && engine.snapshot.sessionLimitAbsent
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal").font(.system(size: 11)).foregroundStyle(p.faint)
                        Text(sec.label).font(.system(size: 13)).foregroundStyle(hidden || absent ? p.faint : p.ink)
                        if absent {
                            Text("No session limit on this plan").font(.system(size: 11.5)).foregroundStyle(p.sub)
                        }
                        Spacer()
                        Button { settings.toggleHidden(sec) } label: {
                            Image(systemName: hidden ? "eye.slash.circle" : "eye.circle.fill").font(.system(size: 16))
                        }.buttonStyle(.plain).foregroundStyle(hidden || absent ? p.faint : coral)
                            .disabled(absent).opacity(absent ? 0.45 : 1)
                    }
                    .listRowInsets(EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }
            .onMove { from, to in settings.sectionOrder.move(fromOffsets: from, toOffset: to) }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDisabled(true)
        // 28pt is what a row actually occupies (13pt label + the 5pt insets above and below).
        // The old 38 left a dead band under the last row that read as a layout mistake.
        .frame(height: CGFloat(settings.sectionOrder.count) * 28 + 10)
        .background(RoundedRectangle(cornerRadius: 10).fill(p.track.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(p.divider, lineWidth: 0.5))
    }

    // MARK: - Menu-bar chip preview (sample data, or the user's real live data)

    private func previewGlyph(_ style: MenuBarStyle) -> NSImage {
        MenuBarRenderer.image(style: style, baseGlyph())
    }
    private func baseGlyph() -> GlyphData {
        let accent = NSColor(hex: settings.accentHex) ?? NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        let mode = settings.colorMode
        let sec = (mode == .system) ? NSColor.labelColor : secondaryNSColor(accent: accent, mode: mode)
        func uc(_ pct: Double) -> NSColor { (mode == .system) ? .labelColor : usageNSColor(pct: pct, over: false, accent: accent, mode: mode) }
        // Same rule as the card's hero, so the menu bar and the popover never disagree about
        // whether a session has started.
        func pctStr(_ x: Double) -> String { heroPercent(x) + "%" }
        var g: GlyphData
        if settings.chipLivePreview {
            let s = engine.snapshot
            let sP = s.primaryPct, wP = s.weeklyPct
            switch s.sessionLimitAbsent ? .weekly : settings.menuBarShow {
            case .session: g = GlyphData(pct: sP, pctText: pctStr(sP), primary: uc(sP), secFrac: 0.9, secText: s.sessionResetAt.map { weekLeftString($0) } ?? "-", secondary: sec, pLabel: "", sLabel: "")
            case .weekly:  g = GlyphData(pct: wP, pctText: pctStr(wP), primary: uc(wP), secFrac: 0.6, secText: s.weeklyResetAt.map { weekLeftString($0) } ?? "-", secondary: sec, pLabel: "", sLabel: "")
            case .both:    g = GlyphData(pct: sP, pctText: pctStr(sP), primary: uc(sP), secFrac: wP, secText: pctStr(wP), secondary: uc(wP), pLabel: "S", sLabel: "W")
            }
            g.tokText = "≈" + fmtTok(s.sessionFresh)
            g.needle = min(1, live.rate / LiveActivity.RATE_FULL); g.active = live.active; g.rollPhase = 1
            g.hasSecondary = (!s.sessionLimitAbsent && settings.menuBarShow == .both)
            if let r = s.weeklyResetAt { g.weekLeftText = weekLeftString(r) }
            g.spark = live.history.isEmpty ? [0.1, 0.2, 0.15, 0.3, 0.25, 0.4] : live.history
            g.accent = accent; g.beacon = 1   // the chip shows Beacon mid-wink; resting it is just system ink
            return g
        }
        // The sample chips show what this account's menu bar can show: the week alone on a plan
        // with no session limit, whatever the (locked) picker above was last left on.
        let sampleShow: MenuBarShow = engine.snapshot.sessionLimitAbsent ? .weekly : settings.menuBarShow
        switch sampleShow {
        case .session: g = GlyphData(pct: 0.46, pctText: "46%", primary: uc(0.46), secFrac: 0.9, secText: "4h31m", secondary: sec, pLabel: "", sLabel: "")
        case .weekly:  g = GlyphData(pct: 0.13, pctText: "13%", primary: uc(0.13), secFrac: 0.6, secText: "3d", secondary: sec, pLabel: "", sLabel: "")
        case .both:    g = GlyphData(pct: 0.46, pctText: "46%", primary: uc(0.46), secFrac: 0.13, secText: "13%", secondary: sec, pLabel: "S", sLabel: "W")
        }
        g.tokText = "≈3.0M"; g.needle = 0.62; g.active = true; g.rollPhase = 1
        g.hasSecondary = (sampleShow == .both)
        g.weekLeftText = "3d 4h"
        g.spark = [0.05, 0.12, 0.08, 0.22, 0.18, 0.4, 0.32, 0.55, 0.6, 0.5, 0.78, 0.7]
        g.accent = accent; g.beacon = 1   // the chip shows Beacon mid-wink; resting it is just system ink
        return g
    }
}

// A small info affordance - CLICK the ⓘ to open a native popover with the explanation
// (instant; also opens on a brief hover). Replaces the slow, non-clickable `.help()` tooltip.
// A live preview of the number-change animation (numbers rarely change, so this lets you try styles).
struct NumberDemoRow: View {
    @ObservedObject var settings: AppSettings
    var p: Palette
    @State private var demo = 46
    var body: some View {
        HStack {
            Text("Preview").font(.system(size: 13)).foregroundStyle(p.ink)
            Spacer()
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(demo)").font(.system(size: 22, weight: .semibold, design: .serif)).foregroundStyle(Color(hex: settings.accentHex))
                    .monospacedDigit().numberAnim(settings.numberStyle, demo)
                Text("%").font(.system(size: 12, weight: .medium)).foregroundStyle(Color(hex: settings.accentHex).opacity(0.7))
            }
            Button("Shuffle") { demo = (demo + 23) % 100 }
                .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Color(hex: settings.accentHex)).padding(.leading, 12)
        }.frame(height: 42)
    }
}

// The one unified settings row: a 46pt baseline, label 13.5/medium with an optional info-dot and
// description, control right-aligned, and a 4% ink hover tint. Replaces the old 34pt ad-hoc rows so
// every pane shares one rhythm.
/// The title of the settings row a control is sitting in.
///
/// Controls in this window are drawn bare, with their meaning carried entirely by the row's label
/// beside them. A sighted user reads the two together; a screen reader, handed the control on its
/// own, gets a set of anonymous options. Rather than repeat the label at forty call sites and
/// watch them drift apart from the visible one, the row hands its own title down and the controls
/// name themselves with it.
private struct RowTitleKey: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    var settingRowTitle: String {
        get { self[RowTitleKey.self] }
        set { self[RowTitleKey.self] = newValue }
    }
}

struct SettingRow<C: View>: View {
    let title: String
    var desc: String? = nil
    var info: String? = nil
    /// Set when the switch cannot do anything right now (a style or plan it does not apply to).
    /// The reason takes the `desc` line, the title quietens and the control is dimmed and disabled,
    /// so the row says why it is inert instead of silently doing nothing. Keep it to one line.
    var lockedReason: String? = nil
    var accent: Color = Color(hex: kDefaultAccent)
    let p: Palette
    @ViewBuilder let control: () -> C
    @State private var hover = false
    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(title).font(.system(size: 13.5, weight: .medium)).foregroundStyle(lockedReason == nil ? p.ink : p.sub)
                    if let info { InfoDot(text: info, p: p, accent: accent) }
                }
                if let line = lockedReason ?? desc {
                    Text(line).font(.system(size: 11.5)).foregroundStyle(p.sub).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            control().environment(\.settingRowTitle, title)
                .disabled(lockedReason != nil)
                .opacity(lockedReason != nil ? 0.45 : 1)
        }
        .frame(minHeight: 46)
        .contentShape(Rectangle())
        .background(hover ? p.ink.opacity(0.04) : Color.clear)
        .onHover { hover = $0 }
    }
}

/// ONE reusable info affordance, identical everywhere. A 13pt circle with a 1px `faint`
/// border and an 8.5pt sans semibold "i" in `sub` (NOT an SF Symbol), help cursor; click opens a
/// 240ms card (radius 10, `raisedBg`, max 240pt, body 11.5 / line spacing 1.5). It replaces every
/// ad-hoc info glyph in Settings and Account. Budget: 3 per card, about 20 app-wide.
struct InfoDot: View {
    var text: String; var p: Palette
    var accent: Color = Color(hex: kDefaultAccent)
    /// Gated by "Explain each section" where the card uses it. Always on elsewhere.
    var on: Bool = true
    @State private var show = false
    @State private var hover = false

    /// ONE size, everywhere, matching the chart gear it sits beside in the card header: the gear
    /// is an SF Symbol at 10.5, so the dot is 10.5 across. No per-context sizing - two marks doing
    /// the same job at two different sizes is the inconsistency this component exists to end.
    private static let d: CGFloat = 10.5

    var body: some View {
        if on { dot }
    }
    private var dot: some View {
        ZStack {
            Circle().strokeBorder(show ? accent : (hover ? p.sub : p.faint), lineWidth: 1)
            Text("i").font(.system(size: Self.d * 0.65, weight: .semibold))
                .foregroundStyle(show ? accent : (hover ? p.sub : p.faint))
        }
        .frame(width: Self.d, height: Self.d)
        // Quieter at rest. There are around nine of these on a full card, and at half opacity the
        // whole thing looked dotted with circles competing with the numbers they annotate. They
        // still come fully forward on hover and when open, so nothing is harder to find.
        .opacity(show || hover ? 1 : 0.35)
        // This mark is a SYMBOL, not text. In a `.firstTextBaseline` stack SwiftUI would otherwise
        // align it by the baseline of the tiny "i" inside it, which sits lower than the label's
        // own baseline and drops the dot a couple of points - visible next to "THIS WEEK" but not
        // next to "SESSION", because those two rows use different stack alignments. Report the
        // baseline from the mark's centre instead, so it lands level with the label either way.
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + Self.d * 0.35 }
        // A 10.5pt circle is the smallest target in the card, on its most-used affordance. The
        // VISUAL stays 10.5; the clickable area is padded out to 18, inside the component, so all
        // nine dots inherit it and none of them shifts by a pixel.
        .padding((18 - Self.d) / 2)
        .contentShape(Circle())
        // Negative padding puts the LAYOUT footprint back to 10.5 after the hit area has been
        // taken. Without it every dot would occupy 18 points and nudge the label beside it.
        .padding(-(18 - Self.d) / 2)
        .onTapGesture { withAnimation(.emberEase(Dur.d240)) { show.toggle() } }
        // Tell the app to pin the card open while this bubble is up. The observer for this has
        // existed since the marks were built, but nothing ever posted to it, so the card was one
        // stray click away from vanishing underneath its own explanation.
        .onChange(of: show) { NotificationCenter.default.post(name: .explainBubble, object: $0) }
        // Same as the card's "?" marks: click to open, and hover only lifts the colour a little.
        // No cursor swap.
        .onHover { hover = $0 }
        .animation(.easeInOut(duration: 0.15), value: hover)
        .accessibilityLabel("More information")
        .accessibilityValue(text)
        .accessibilityAddTraits(.isButton)
        .popover(isPresented: $show, arrowEdge: .bottom) {
            Text(text)
                .font(.system(size: 11.5)).lineSpacing(1.5).foregroundStyle(p.ink)
                .frame(maxWidth: 240, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(11)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.raisedBg))
        }
    }
}

/// One line of "chats burning now": dot, name, rate.
///
/// Two things the old inline version could not do. The full name lived in a `.help` tooltip, and
/// AppKit does not run tooltips inside a popover, so the name was simply unreachable once
/// truncated - including under the "Full on hover" setting, which had nothing behind it at all.
/// And renaming was right-click only, with no sign anywhere that it existed. Hovering a row now
/// The rename affordance, in one place so a chat row reads the same wherever it appears.
///
/// It used to be a bare 10pt `pencil` glyph on a faint swatch. At that size the symbol reads as a
/// stray tick rather than a pencil, and an unlabelled icon has to be guessed at: the owner could
/// not tell what it was or what it would do, and after pressing it could not tell that anything had
/// happened. It says the word now, and the pressed state says the field is live.
struct RenameButton: View {
    let p: Palette
    var editing = false
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: editing ? "pencil.circle.fill" : "square.and.pencil")
                    .font(.system(size: 11, weight: .semibold))
                Text(editing ? "Editing" : "Rename").font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(editing ? Color(hex: kAccentHex) : (hover ? p.ink : p.sub))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(hover ? p.ink.opacity(0.10) : p.track))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(p.divider, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hover = $0 }
        .help("Give this chat your own name. It is stored on this Mac and never leaves it.")
        .accessibilityLabel("Rename this chat")
    }
}

/// shows the whole name in a quiet bubble and reveals a pencil; right-click still works.
struct ChatRow: View {
    let tok: Int
    let rank: Int
    let p: Palette
    /// Shown under the name, where there is room for it.
    var project: String = ""
    let truncation: ChatTruncation
    let display: String
    let renamed: Bool
    let editing: Bool
    @Binding var renameText: String
    let onBeginRename: () -> Void
    let onCommitRename: () -> Void
    let onReset: () -> Void

    @State private var hover = false
    @State private var showName = false
    @State private var hoverToken = 0

    /// "Full on hover" is the setting that asks for this outright, so it answers almost at once.
    /// Otherwise the bubble waits long enough that reading down the list never triggers it.
    private var delay: Double { truncation == .full ? 0.15 : 0.9 }

    var body: some View {
        // Two lines, not one.
        //
        // The rate used to sit on the same line as the name, so a 264pt card gave the name maybe
        // half its width and every real chat title arrived as "Burndo...redesign". The name is the
        // thing being identified, so it gets the whole line; the rate, the project and the pencil
        // go underneath, where there is room for all three.
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                Circle().fill(p.session.opacity(rank == 0 ? 1.0 : 0.55)).frame(width: 5, height: 5)
                if editing {
                    TextField("", text: $renameText, onCommit: onCommitRename)
                        .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(p.ink)
                } else {
                    Text(display).font(.system(size: 12.5)).foregroundStyle(p.ink)
                        .lineLimit(1).truncationMode(truncation == .end ? .tail : .middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // The bubble hangs off the name, beside the text it is completing.
                        .popover(isPresented: $showName, arrowEdge: .bottom) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(display).font(.system(size: 11.5)).foregroundStyle(p.ink)
                                    .frame(maxWidth: 260, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(renamed ? "Renamed by you" : isGeneratedTitle(display) ? "Named automatically until this chat has a title" : "Click the pencil to rename")
                                    .font(.system(size: 9.5)).foregroundStyle(p.faint)
                            }
                            .padding(11)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.raisedBg))
                        }
                }
            }
            if !editing {
                HStack(spacing: 6) {
                    Text("\(fmtTok(tok))/min").font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(p.sub).monospacedDigit()
                    if !project.isEmpty {
                        Text("\u{00B7}").foregroundStyle(p.faint).font(.system(size: 10.5))
                        Text(project).font(.system(size: 10.5)).foregroundStyle(p.faint)
                            // Middle, like every other project name in the app: the tail of a path
                            // is the part that identifies it.
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    // Was a 9.5pt symbol, which at this size reads as a stray dash rather than a
                    // pencil. Bigger, and on its own row where there is room for it.
                    // Not offered for a chat we auto-labelled. Those labels ("Untitled chat, Aug
                    // 5") are generated from the date and CHANGE FORMAT after midnight, so an alias
                    // keyed to one of them silently detaches from its own chat overnight and the
                    // rename appears to have been lost. Renaming becomes possible as soon as the
                    // conversation has a real title.
                    // RESERVED, not inserted. Rendering it only on hover reflowed the row under
                    // the pointer: the button is ~62pt wide, so the project name it shares the
                    // line with jumped left the moment the row was hovered, which reads as the
                    // row twitching away from the cursor. The slot is always there and only its
                    // paint changes.
                    RenameButton(p: p, action: onBeginRename)
                        .opacity(hover ? 1 : 0)
                        .allowsHitTesting(hover && !isGeneratedTitle(display))
                }
                .padding(.leading, 12)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Rename") { onBeginRename() }
            if renamed { Button("Reset to original") { onReset() } }
        }
        .onHover { inside in
            withAnimation(.easeInOut(duration: 0.12)) { hover = inside }
            // Each hover carries a token, so a bubble scheduled by a pointer that has already moved
            // on never opens behind it.
            hoverToken += 1
            let mine = hoverToken
            if inside {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if mine == hoverToken, hover, !editing { showName = true }
                }
            } else {
                showName = false
            }
        }
        // Same pin as the explanation marks: the card is transient, and a bubble opening inside it
        // would otherwise be read as a click elsewhere and take the card down with it.
        .onChange(of: showName) { NotificationCenter.default.post(name: .explainBubble, object: $0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(display)
        .accessibilityValue("\(fmtTok(tok)) tokens per minute")
        // Renaming a chat was reachable only by hovering the row and clicking the pencil that
        // appears, which is nothing a keyboard or a screen reader can do, and flattening the row
        // hid even that control. An action puts it on the rotor, where it can actually be invoked.
        // Reset is there for the same reason: a renamed chat could not be put back either.
        .accessibilityActions { if !isGeneratedTitle(display) { Button("Rename this chat", action: onBeginRename) } }
        .accessibilityActions { if renamed { Button("Use the original name", action: onReset) } }
    }
}

/// A row of mutually exclusive choices, used throughout Settings.
///
/// Every option is a real button as far as assistive technology is concerned. Drawn as plain Text
/// with a tap gesture, which is what this was, the whole control is invisible: VoiceOver announces
/// static labels with no hint that they can be chosen, no way to activate them, and no indication
/// of which one is currently selected. That is not a rough edge, it is a control the user cannot
/// operate at all, repeated in every pane of the window.
struct Segmented<T: Equatable>: View {
    var options: [(String, T)]
    @Binding var selection: T
    var p: Palette
    /// What this control chooses, for the screen reader ("Theme", "Budget period"). Left empty it
    /// takes the title of the settings row it sits in, which is the label a sighted user reads
    /// beside it, so the two can never say different things.
    var label: String = ""
    @Environment(\.settingRowTitle) private var rowTitle
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { i in
                let on = options[i].1 == selection
                Button { selection = options[i].1 } label: {
                    Text(options[i].0)
                        .font(.system(size: 11, weight: on ? .semibold : .regular))
                        .lineLimit(1).fixedSize()
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(on ? p.bg : .clear)
                        .foregroundStyle(on ? p.ink : p.sub)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1, y: 0.5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(options[i].0)
                // .isSelected is what makes VoiceOver say "selected" for the active option, which
                // is the only way to hear the control's current value.
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(2).background(p.track).clipShape(RoundedRectangle(cornerRadius: 8)).fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label.isEmpty ? rowTitle : label)
    }
}

// A compact dropdown for when there are too many options for a segmented control.
struct DropPicker<T: Hashable>: View {
    var options: [(String, T)]
    @Binding var selection: T
    var p: Palette
    var recommended: T? = nil    // appends "· Recommended" to this option in the menu
    /// A small picture drawn beside each option's name in the open menu, never instead of it.
    /// nil (the default) leaves the menu exactly as every other picker has it.
    var swatch: ((T) -> NSImage)? = nil
    private var current: String { options.first { $0.1 == selection }?.0 ?? "-" }
    var body: some View {
        Menu {
            if let swatch {
                // An inline Picker, not hand-made buttons: the hand-made version marks the chosen
                // item by putting a checkmark where the icon goes, and with a swatch in that place
                // there would be no room left for the tick. The Picker gives the native tick in
                // its own column, so the swatch and the mark are both visible.
                Picker(selection: $selection) {
                    ForEach(options, id: \.1) { opt in
                        Label {
                            Text(opt.1 == recommended ? "\(opt.0)  ·  Recommended" : opt.0)
                        } icon: {
                            Image(nsImage: swatch(opt.1)).renderingMode(.original)
                        }
                        .tag(opt.1)
                    }
                } label: { EmptyView() }
                .pickerStyle(.inline).labelsHidden()
            } else {
                ForEach(options, id: \.1) { opt in
                    Button { selection = opt.1 } label: {
                        let label = opt.1 == recommended ? "\(opt.0)  ·  Recommended" : opt.0
                        if opt.1 == selection { Label(label, systemImage: "checkmark") } else { Text(label) }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(current).font(.system(size: 11, weight: .medium)).foregroundStyle(p.ink)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(p.faint)
            }
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 7).fill(p.track))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
}

/// The swatch beside each name in the Color palette menu: one rounded pill in three bands, the
/// preset's background, session and weekly colours, as the app really draws them in this scheme.
/// A hairline outline keeps a near-white background visible on a white menu, and the image is
/// not a template, so the menu shows its colours instead of tinting it grey. Cached, because the
/// menu asks for all of them every time it opens.
enum PaletteSwatch {
    private static var cache: [String: NSImage] = [:]
    static func image(_ preset: PalettePreset, _ scheme: ColorScheme) -> NSImage {
        let key = "\(preset.rawValue)|\(scheme == .dark)"
        if let hit = cache[key] { return hit }
        let pal = Palette.of(preset, scheme)
        let bands = [NSColor(pal.bg), NSColor(pal.session), NSColor(pal.weekly)]
        let outline = scheme == .dark ? NSColor.white.withAlphaComponent(0.35) : NSColor.black.withAlphaComponent(0.25)
        let size = NSSize(width: 30, height: 12)
        let img = NSImage(size: size, flipped: false) { r in
            let pill = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
            NSGraphicsContext.saveGraphicsState()
            pill.addClip()
            let w = r.width / CGFloat(bands.count)
            for (i, c) in bands.enumerated() {
                c.setFill()
                NSRect(x: r.minX + CGFloat(i) * w, y: r.minY, width: w, height: r.height).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            outline.setStroke()
            pill.lineWidth = 0.5
            pill.stroke()
            return true
        }
        img.isTemplate = false
        cache[key] = img
        return img
    }
}

// A real menu-bar-like translucent material (so the style chips sit on a surface that
// matches the actual menu bar instead of a flat gray swatch).
struct MenuBarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView(); v.material = .menu; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

struct StyleChip: View {
    var name: String; var preview: NSImage; var selected: Bool; var coral: Color; var p: Palette; var live = false; var action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    MenuBarMaterial().clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(p.divider, lineWidth: 0.5))
                    Image(nsImage: preview)
                }.frame(height: 24)
                // A small real-time dot marks the live (token-reactive) styles vs the static ones.
                .overlay(alignment: .topTrailing) { if live { Circle().fill(coral).frame(width: 4, height: 4).padding(3) } }
                Text(name).font(.system(size: 9, weight: selected ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(selected ? coral : p.sub)
            }
            .padding(5)
            .background(RoundedRectangle(cornerRadius: 9).fill(selected ? coral.opacity(0.15) : p.track.opacity(0.5)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? coral.opacity(0.6) : .clear, lineWidth: 1))
        }.buttonStyle(.plain).focusable(false)
    }
}

// MARK: - Popover host (display only - settings live in their own window)

// Frosted-glass backing (a real NSVisualEffectView behind the window). Used by the card
// surfaces so the Frosted-glass slider can blend from solid (today's look) to full frost.
func nsMaterial(_ g: GlassMaterial) -> NSVisualEffectView.Material {
    switch g {
    case .popover:     return .popover
    case .menu:        return .menu
    case .hud:         return .hudWindow
    case .sidebar:     return .sidebar
    case .fullScreen:  return .fullScreenUI
    case .underWindow: return .underWindowBackground
    }
}

struct GlassBG: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material; v.blendingMode = .behindWindow; v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) { v.material = material }
}

/// Hosts the real macOS 26 glass (or the frosted fallback) and keeps its corner radius agreeing
/// with the card's. See applyShape for what is and is not known about how this view clips.
///
/// The frosted and clear styles never come through here; SwiftUI masks an NSVisualEffectView
/// correctly, so those paths are untouched.
final class GlassHostView: NSView {
    var radius: CGFloat = 14
    /// nil when this OS has no NSGlassEffectView and the frosted fallback is standing in.
    private var glass: NSView?

    init(fallback: NSVisualEffectView.Material) {
        super.init(frame: .zero)
        let v: NSView
        if let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let g = cls.init(frame: .zero)
            g.wantsLayer = true
            glass = g
            v = g
        } else {
            let ve = NSVisualEffectView()
            ve.material = fallback; ve.blendingMode = .behindWindow; ve.state = .active
            v = ve
        }
        v.autoresizingMask = [.width, .height]
        addSubview(v)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        subviews.first?.frame = bounds
        applyShape()
    }

    /// Tell the native view the card's own corner radius.
    ///
    /// ⚠️ MEASURED, so nobody re-derives it from first principles: on macOS 26.0 the SwiftUI
    /// `.clipShape` around this view DOES clip NSGlassEffectView. A controlled A/B on the real
    /// screen (same desktop plate, card at the same position, glass shaped vs left at its
    /// defaults) came back pixel-identical on the floating host and differed only by live chart
    /// data on the menu host, and the card's lit region was exactly its 660px window width in both.
    /// So this is belt and braces, not a fix: it makes the view's DECLARED shape agree with the
    /// clip that is actually doing the work, which is what a future OS would need if it ever
    /// stopped honouring the mask. Do not add private SPI here on a hunch; `_setPath:` exists and
    /// was tried, and it bought nothing.
    func applyShape() {
        guard let g = glass, bounds.width > 0, bounds.height > 0 else { return }
        if g.responds(to: Selector(("setCornerRadius:"))) { g.setValue(radius, forKey: "cornerRadius") }
    }
}

// True macOS 26 "Liquid Glass": reach the real NSGlassEffectView via the ObjC runtime (the build SDK
// predates it, but the OS at runtime has it). It refracts and reflects the desktop behind the window
// instead of just blurring it. On anything older, it transparently falls back to the frosted material.
struct LiquidGlassBG: NSViewRepresentable {
    var fallback: NSVisualEffectView.Material = .underWindowBackground
    /// The card's own radius, passed in rather than assumed: see GlassHostView.applyShape.
    var radius: CGFloat = 14
    func makeNSView(context: Context) -> GlassHostView { GlassHostView(fallback: fallback) }
    func updateNSView(_ v: GlassHostView, context: Context) {
        v.radius = radius
        v.applyShape()
    }
}

// The themed surface for the popover / floating card, honoring the Frosted-glass slider + material.
// glassiness 0 = solid theme background (unchanged); 1 = full frosted material.
struct CardSurface: View {
    @ObservedObject var settings: AppSettings
    var p: Palette
    /// Where the menu card's peak points, in the surface's own coordinates. nil everywhere else.
    ///
    /// The notch has to be part of what CLIPS the material, not something drawn on top of it: this
    /// view hosts an NSVisualEffectView, and a peak painted over it would be a flat triangle of
    /// some approximated colour sitting next to real glass, obviously not the same surface.
    var notchX: CGFloat? = nil
    /// The peak's SIZE, passed in for the same reason its position is: the card is drawn at
    /// textScale, so the host scales these, and a surface that assumed the unscaled constants wore
    /// a peak of a different size from the one the content was clipped to at any zoom but 1.
    var notchW: CGFloat = kMenuNotchW
    var notchH: CGFloat = kMenuNotchH
    var body: some View {
        let s = settings
        let tint: Color = {
            switch s.glassTint {
            case .none:   return .clear
            case .theme:  return p.bg
            case .accent: return Color(hex: s.accentHex)
            }
        }()
        let shape = CardShape(radius: s.glassCornerRadius, notchX: notchX, notchW: notchW, notchH: notchH)
        ZStack {
            // The material (refraction/blur), with adjustable extra blur + saturation applied to the
            // composited backdrop. Clear = no material, just the tint scrim over the live desktop.
            Group {
                switch s.glassStyle {
                // The native glass is told the card's radius as well as being clipped by it; see
                // GlassHostView.applyShape for which of the two is actually doing the work.
                case .liquid:  LiquidGlassBG(radius: s.glassCornerRadius)
                case .frosted: GlassBG(material: nsMaterial(s.glassMaterial))
                case .clear:   Color.clear
                }
            }
            .saturation(1 + s.glassSaturation / 100)
            .blur(radius: s.glassBlur)
            // Tint scrim: tints the glass and lifts text contrast over busy wallpapers.
            tint.opacity(min(1, s.glassTintIntensity / 100 * 0.7))
        }
        .opacity(max(0.05, min(1, s.glassOpacity / 100)))
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.ink.opacity(s.glassBorderOpacity / 100), lineWidth: s.glassBorderWidth))
        .shadow(color: .black.opacity(s.glassShadow / 100 * 0.45), radius: s.glassShadow / 100 * 22, y: 6)
    }
}

struct BlurMod: ViewModifier { var r: CGFloat; func body(content: Content) -> some View { content.blur(radius: r) } }
struct FlipMod: ViewModifier { var a: Double; func body(content: Content) -> some View { content.rotation3DEffect(.degrees(a), axis: (x: 1, y: 0, z: 0)) } }

// Replaces the view on value change so an insertion/removal transition runs (for non-numericText styles).
struct NumChange<C: View>: View {
    var value: AnyHashable; var t: AnyTransition; var anim: Animation
    @ViewBuilder var content: C
    var body: some View { ZStack { content.id(value).transition(t) }.animation(anim, value: value) }
}

// Animate a changing number per the chosen style (used on the popover's big numbers, not the chart).
extension View {
    @ViewBuilder func numberAnim(_ style: NumberStyle, _ value: some Equatable & Hashable) -> some View {
        switch style {
        case .none:      self
        case .roll:      self.contentTransition(.numericText()).animation(.snappy(duration: 0.45), value: value)
        case .counter:   self.contentTransition(.numericText(countsDown: false)).animation(.easeOut(duration: 0.7), value: value)
        case .fade:      NumChange(value: AnyHashable(value), t: .opacity, anim: .easeInOut(duration: 0.35)) { self }
        case .scale:     NumChange(value: AnyHashable(value), t: .scale.combined(with: .opacity), anim: .spring(response: 0.4, dampingFraction: 0.7)) { self }
        case .pop:       NumChange(value: AnyHashable(value), t: .scale(scale: 0.5).combined(with: .opacity), anim: .spring(response: 0.3, dampingFraction: 0.5)) { self }
        case .bounce:    NumChange(value: AnyHashable(value), t: .scale(scale: 1.5).combined(with: .opacity), anim: .spring(response: 0.45, dampingFraction: 0.45)) { self }
        case .slideUp:   NumChange(value: AnyHashable(value), t: .asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)), anim: .spring(response: 0.4, dampingFraction: 0.85)) { self }
        case .slideDown: NumChange(value: AnyHashable(value), t: .asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .move(edge: .bottom).combined(with: .opacity)), anim: .spring(response: 0.4, dampingFraction: 0.85)) { self }
        case .push:      NumChange(value: AnyHashable(value), t: .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .move(edge: .leading).combined(with: .opacity)), anim: .easeInOut(duration: 0.4)) { self }
        case .blur:      NumChange(value: AnyHashable(value), t: .modifier(active: BlurMod(r: 7), identity: BlurMod(r: 0)).combined(with: .opacity), anim: .easeOut(duration: 0.4)) { self }
        case .flip:      NumChange(value: AnyHashable(value), t: .modifier(active: FlipMod(a: 90), identity: FlipMod(a: 0)).combined(with: .opacity), anim: .spring(response: 0.4, dampingFraction: 0.7)) { self }
        case .zoom:      NumChange(value: AnyHashable(value), t: .scale(scale: 2.4).combined(with: .opacity), anim: .spring(response: 0.35, dampingFraction: 0.6)) { self }
        }
    }
}

// Redline: a warm glow that rises over the popover as the session nears its cap -
// a smoldering border + heat blooming up from the top where the big Session % sits. 0 below 85%.
/// The redline recipe: a 1pt `overLimit` border at 35 percent and a bloom fading 8 -> 0
/// percent over 110pt, the bloom BREATHING 8 to 12 percent on the redline tier's 2.4s period.
/// The colour is the `overLimit` role token, never a hardcoded hex.
struct RedlineOverlay: View {
    var heat: Double
    var radius: CGFloat
    var p: Palette
    /// Same peak as the card's edge. The redline traces that edge, so without this the notch would
    /// stand outside the warning ring, which is the one thing on the card that must not be vague
    /// about where the card ends.
    var notchX: CGFloat? = nil
    /// Scaled by the host, like every other consumer of the card's outline.
    var notchW: CGFloat = kMenuNotchW
    var notchH: CGFloat = kMenuNotchH
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        let anger = p.overLimit
        let on = heat > 0.001
        // The bloom rides 8 -> 12 percent on the redline period, as a REAL CABasicAnimation
        // (see BreathingBloom). SwiftUI's `.repeatForever` looks like a hand-off to the render server
        // but is not one: it keeps a display link alive and re-lays out the whole window every frame.
        ZStack {
            BreathingBloom(color: anger, peak: 0.12 * heat,
                           lo: 0.667, hi: 1.0,       // 0.12 * (0.667...1.0) == the spec's 8 -> 12 percent
                           period: BurnTier.redline.period,
                           cornerRadius: radius, endRadius: 110, still: reduce)
                // The overlay's bounds include the notch headroom band, which is transparent card
                // and not card at all. The bloom is a plain rounded rectangle, so it painted a
                // straight-edged glow across that band, outside the outline the stroke below
                // traces. Inset by the headroom and it starts where the card starts.
                // Inset, never masked: nothing here may touch layer properties (see the crash-trap
                // note on the floating panel).
                .padding(.top, notchX == nil ? 0 : notchH)
            CardShape(radius: radius, notchX: notchX, notchW: notchW, notchH: notchH)
                .strokeBorder(anger.opacity(0.35 * heat), lineWidth: 1)
        }
        .allowsHitTesting(false)
        .opacity(on ? 1 : 0)
        .animation(.emberEase(Dur.d480), value: heat)
    }
}

// MARK: - Corner resize grip (popover + floating card)

/// AppKit half of the grip. Classic screen-coordinate mouse tracking, so the math is immune to the
/// window resizing and repositioning under the cursor mid-drag (a SwiftUI DragGesture is not: its
/// coordinate space moves with the very view the drag is changing). Also owns the resize cursor,
/// and refuses window-background dragging so grabbing the grip never MOVES the floating panel.
/// NEVER put this (or any NSViewRepresentable) inside DetailCard: the ImageRenderer screenshot
/// pipeline renders DetailCard and would paint a placeholder where the representable sits.
final class GripNSView: NSView {
    var began: () -> Void = {}
    var changed: (_ dx: Double, _ dy: Double) -> Void = { _, _ in }
    var ended: () -> Void = {}
    var reset: () -> Void = {}
    var hover: (_ inside: Bool) -> Void = { _ in }
    private var start = NSPoint.zero
    /// The most recent cursor delta, and whether a delivery is already scheduled for this frame.
    ///
    /// Mouse-moved events arrive far faster than the card can lay itself out, and each one used to
    /// drive a FULL cycle synchronously: SwiftUI re-layout of every chart, a new preferred content
    /// size, and an AppKit window resize. Events then queued up behind that work, so the card
    /// rendered sizes the cursor had already left and lurched trying to catch up. Only the newest
    /// delta in a gesture can matter, so intermediate ones are dropped rather than drawn.
    private var pending: (dx: Double, dy: Double)?
    private var deliveryScheduled = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: Self.cursor) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { reset(); return }
        start = NSEvent.mouseLocation
        pending = nil
        began()
    }
    override func mouseDragged(with event: NSEvent) {
        let l = NSEvent.mouseLocation
        // Screen y grows upward; the card grows DOWNWARD from its anchored top, so down = growth.
        pending = (Double(l.x - start.x), Double(start.y - l.y))
        scheduleDelivery()
    }
    override func mouseUp(with event: NSEvent) {
        // Deliver the last position before ending, so letting go never leaves the card a frame
        // behind where the cursor actually stopped.
        flush()
        ended()
    }

    /// Coalesce to at most one layout per runloop turn.
    private func scheduleDelivery() {
        guard !deliveryScheduled else { return }
        deliveryScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.deliveryScheduled = false
            self.flush()
        }
    }

    private func flush() {
        guard let p = pending else { return }
        pending = nil
        changed(p.dx, p.dy)
    }

    static let cursor: NSCursor = {
        if #available(macOS 15.0, *) { return .frameResize(position: .bottomRight, directions: .all) }
        return .crosshair
    }()
}

private struct GripHost: NSViewRepresentable {
    var began: () -> Void
    var changed: (Double, Double) -> Void
    var ended: () -> Void
    var reset: () -> Void
    var hover: (Bool) -> Void
    func makeNSView(context: Context) -> GripNSView { GripNSView() }
    func updateNSView(_ v: GripNSView, context: Context) {
        v.began = began; v.changed = changed; v.ended = ended; v.reset = reset; v.hover = hover
    }
}

/// The visible grip: three faint diagonal strokes in the card's bottom-trailing corner, the
/// classic grow box. Nearly silent at rest, brightens on hover, resize cursor over the hit area.
struct ResizeGrip: View {
    var p: Palette
    var began: () -> Void
    var changed: (Double, Double) -> Void
    var ended: () -> Void
    var reset: () -> Void
    @State private var hovering = false

    var body: some View {
        ZStack {
            Path { path in
                for i in 0..<3 {
                    let o = CGFloat(4 + i * 4)
                    path.move(to: CGPoint(x: 15 - o, y: 15))
                    path.addLine(to: CGPoint(x: 15, y: 15 - o))
                }
            }
            // Rest state raised from 0.55/1pt. Sampled on the rendered card, the darkest stroke
            // pixel was 2.2:1 against the plate, under the 3:1 floor a non-text control has to
            // clear: the one affordance that says the card can be resized was invisible until the
            // pointer happened to land on it. Still quiet, now findable.
            .stroke((hovering ? p.sub : p.faint).opacity(hovering ? 0.95 : 0.75),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
            GripHost(began: began, changed: changed, ended: ended, reset: reset,
                     hover: { hovering = $0 })
        }
        .frame(width: 17, height: 17)
        .contentShape(Rectangle())
        .help("Drag sideways for a wider card, down for taller charts. Double-click to reset.")
        .accessibilityLabel("Resize card")
    }
}

/// Wraps the card in a scroller only when it is taller than the screen allows.
///
/// Written as a modifier rather than an `if` in the body so the branch swaps ONE wrapper around
/// identical content. Branching in the body would give SwiftUI two different view identities, and
/// every piece of card state (open drawers, hidden series, selections) would reset each time the
/// card crossed the threshold.
struct ScrollWhenTall: ViewModifier {
    let active: Bool
    let height: CGFloat
    /// False when the card has no visible surface (see AppSettings.surfaceIsVisible): the fade is
    /// black, so with nothing under it it stops reading as an edge of the card and becomes a dark
    /// band laid straight over the desktop. The scroller thumb still says "there is more".
    var fade = true
    func body(content: Content) -> some View {
        if active {
            ScrollView(.vertical, showsIndicators: true) { content }
                .frame(height: height)
                .scrollContentBackgroundHidden()
                // macOS hides overlay scrollers until you actually scroll, so a capped card would
                // otherwise just look truncated mid-chart. A short fade at the bottom edge says
                // "this continues" without adding a permanent piece of chrome.
                .overlay(alignment: .bottom) {
                    if fade {
                        LinearGradient(colors: [.black.opacity(0), .black.opacity(0.28)],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 22)
                            .allowsHitTesting(false)
                    }
                }
        } else {
            content
        }
    }
}

private extension View {
    /// The ScrollView must not paint its own backing over the card's glass.
    @ViewBuilder func scrollContentBackgroundHidden() -> some View {
        if #available(macOS 13.0, *) { self.scrollContentBackground(.hidden) } else { self }
    }
}

/// The width every chart title row reserves on its trailing edge, whether or not it draws anything
/// there. Only the first row carries the gear, and without a reserved slot that row's span chip sat
/// a gear's width further left than all the others, so the chips read as a ragged edge instead of a
/// column. Sized to the 10.5pt gearshape glyph.
let kChartTitleTrailingSlot: CGFloat = 14

/// The chart section's raised plate reaches OUT of the card's 16pt padding by this much, so the
/// charts inside it get more width. What is left, 16 - 9 = 7pt, is the bare card surface down each
/// side of the plate. There is no matching margin UNDER it: when the plate is the card's last
/// element it runs flush to the bottom edge (see plateIsLast).
let kPlateOutset: CGFloat = 9

/// The bare card surface left down each side of the plate. Named because the resize grip has to
/// step inside it to sit on the plate rather than on that strip, which is the only real surface at
/// the card's bottom corner once the plate is flush (see MenuCard's grip overlay).
let kPlateSideMargin: CGFloat = 16 - kPlateOutset

/// The chart plate's outline. Square bottom corners when the plate meets the card's bottom edge.
///
/// Rounding both would put one corner inside the other with a sliver of pale card surface trapped
/// between them, which is the double-corner look this whole arrangement exists to kill. The card
/// clips its own content to CardShape, so the outer rounding is applied there and the plate must
/// not draw a second one. Unflushed it is exactly `RoundedRectangle(cornerRadius:)`, circular
/// style, as it has always been.
struct PlateShape: Shape {
    var radius: CGFloat = 12
    var squareBottom = false

    func path(in rect: CGRect) -> Path {
        guard squareBottom else { return RoundedRectangle(cornerRadius: radius).path(in: rect) }
        guard rect.width > 0, rect.height > 0 else { return Path() }
        let r = max(0, min(radius, min(rect.width, rect.height) / 2))
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: r)
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                 tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: r)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// The peak that points the menu card at its status icon.
let kMenuNotchW: CGFloat = 12
let kMenuNotchH: CGFloat = 6

/// Where the menu card's peak points, published so the card can follow the panel.
///
/// The panel is centred under the status icon until it cannot be: a wide card near the right end
/// of the menu bar gets clamped back inside the screen, and from then on the icon is no longer
/// above the card's middle. The offset is therefore computed WHERE the clamping happens
/// (placeMenuPanel and pinMenuPanel) and handed to the card, rather than the card assuming.
final class MenuAnchor: ObservableObject {
    /// Icon centre in the panel's own coordinates, or nil when there is no panel to point from.
    @Published var notchX: CGFloat? = nil
}

/// The card's outline: a rounded rectangle, plus an optional peak on the top edge.
///
/// ONE shape for everything that traces the card's edge, because a notch drawn by some of them and
/// not the others is not a notch, it is a mismatch: the glass clip, the border stroke, the redline,
/// and the clip on the card's own content all take this.
///
/// With no notch it returns exactly `RoundedRectangle(style: .continuous)`, so the floating card
/// and every offscreen render are unchanged to the pixel. The notched variant draws its corners as
/// circular arcs rather than Apple's continuous curve: at a 12pt radius the two differ by about a
/// pixel, and only the menu card, which is gaining a peak anyway, is ever drawn with it.
struct CardShape: InsettableShape {
    var radius: CGFloat
    /// Centre of the peak in the shape's own coordinates. nil is a plain rounded rect.
    var notchX: CGFloat?
    var notchW: CGFloat = kMenuNotchW
    var notchH: CGFloat = kMenuNotchH
    var inset: CGFloat = 0

    func inset(by amount: CGFloat) -> CardShape {
        var c = self; c.inset += amount; return c
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return Path() }
        guard let nx = notchX, notchW > 0, notchH > 0 else {
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: r)
        }
        let rad = max(0, min(radius, min(r.width, r.height) / 2))
        // The body hangs below the notch band; the peak rises into it.
        let top = r.minY + notchH
        let tl = CGPoint(x: r.minX, y: top), tr = CGPoint(x: r.maxX, y: top)
        let br = CGPoint(x: r.maxX, y: r.maxY), bl = CGPoint(x: r.minX, y: r.maxY)
        // Kept clear of both corner arcs, so a card clamped hard against a screen edge gets a peak
        // at the end of its top edge rather than one merged into the rounding.
        let w = max(0, min(notchW, r.width - 2 * rad - 2))
        let cx = min(max(nx, r.minX + rad + w / 2 + 1), r.maxX - rad - w / 2 - 1)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + rad, y: top))
        if w > 0 {
            let l = CGPoint(x: cx - w / 2, y: top)
            let tip = CGPoint(x: cx, y: r.minY)
            let rt = CGPoint(x: cx + w / 2, y: top)
            p.addLine(to: l)
            // Cubics on both flanks: the controls round the tip AND soften where the peak meets the
            // top edge, so it reads as the card swelling toward the icon rather than a triangle
            // stuck onto it.
            p.addCurve(to: tip,
                       control1: CGPoint(x: l.x + w * 0.30, y: l.y),
                       control2: CGPoint(x: tip.x - w * 0.28, y: tip.y))
            p.addCurve(to: rt,
                       control1: CGPoint(x: tip.x + w * 0.28, y: tip.y),
                       control2: CGPoint(x: rt.x - w * 0.30, y: rt.y))
        }
        p.addArc(tangent1End: tr, tangent2End: br, radius: rad)
        p.addArc(tangent1End: br, tangent2End: bl, radius: rad)
        p.addArc(tangent1End: bl, tangent2End: tl, radius: rad)
        p.addArc(tangent1End: tl, tangent2End: tr, radius: rad)
        p.closeSubpath()
        return p
    }
}

/// The card's height ceiling on a given screen. The maths lives in CardResize, where it is
/// Foundation-pure and covered by run-cardresize-tests.sh; this only supplies the screen.
func cardHeightCeiling(scale: CGFloat, screen: NSScreen?) -> CGFloat {
    let vis = (screen ?? NSScreen.main)?.visibleFrame.height ?? 900
    return CGFloat(CardResize.heightCeiling(visible: Double(vis), scale: Double(scale)))
}

struct MenuCard: View {
    @ObservedObject var engine: UsageEngine
    @ObservedObject var settings: AppSettings
    @ObservedObject var live: LiveActivity
    var onRefresh: () -> Void
    var floating = false                      // true for the floating window (adds pin + right-click menu)
    var onSettings: () -> Void = {}
    var onHideFloating: () -> Void = {}
    var onSignIn: () -> Void = {}
    var onOpenLogs: () -> Void = {}
    var onResizing: (Bool) -> Void = { _ in }   // popover kills its size animation during a grip drag
    /// The card's measured height, reported when it actually moves. The hosts recompute the window
    /// shadow on it: AppKit caches that shadow against the content's outline and never revisits it.
    var onHeight: (CGFloat) -> Void = { _ in }
    /// The display this card is showing on, so the height ceiling matches the screen the user is
    /// actually looking at rather than whichever one macOS calls main.
    var hostScreen: NSScreen? = nil
    /// Where the status icon is, for the menu card's peak. The floating card passes nothing and
    /// keeps its plain rounded rect: it hangs from nothing and has nothing to point at.
    @ObservedObject var anchor: MenuAnchor = MenuAnchor()
    @Environment(\.colorScheme) private var scheme
    @State private var natH: CGFloat = 500
    // Corner-drag resize (reflow, not zoom): sideways drives settings.cardWidth, down drives
    // settings.cardChartBoost. The anchor holds both values at mouse-down so the drag is absolute.
    /// Anchor for a grip drag: the width and boost at mouse-down, plus the largest boost this
    /// drag may reach. All three are fixed for the whole gesture.
    @State private var dragStart: (w: Double, boost: Double, maxBoost: Double)? = nil
    /// Pending settle: the one real relayout that happens if the grip stops moving mid-drag.
    @State private var settleWork: DispatchWorkItem? = nil

    /// How long the grip has to be still before the charts settle to their true layout.
    ///
    /// Long enough that it never fires during a drag (cursor deltas arrive far closer together
    /// than this), short enough to feel like the card catching up the moment you stop to look.
    private static let settleAfter = 0.2

    /// Restart the stillness countdown. Called on every cursor delta, so a moving grip keeps
    /// pushing the settle out ahead of itself and it can only land in a genuine pause.
    private func armSettle() {
        settleWork?.cancel()
        let work = DispatchWorkItem { settings.settleCardResize() }
        settleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleAfter, execute: work)
    }

    /// Drop any pending settle. Every path that ends a drag calls this, so a settle can never
    /// land after the release that made it meaningless. (settleCardResize refuses to run without
    /// a gesture in flight as well, because a cancel can always lose a race.)
    private func cancelSettle() {
        settleWork?.cancel()
        settleWork = nil
    }
    // The 7-day cost spark is O(records) with per-record price lookups; cache it so a card re-render
    // (the floating window redraws on every live update) does NOT recompute it every frame.
    // What it was worked out from is kept beside it: see CostSparkKey.
    @State private var spark: [Double] = []
    @State private var sparkKey: CostSparkKey? = nil

    var body: some View {
        let p = Palette.of(scheme)
        let scale = max(0.7, min(1.6, settings.textScale))
        let cw = CardResize.clampW(settings.cardWidth)
        // Vertical drag needs the visible plot count so the card's bottom edge tracks the cursor
        // 1:1 (each chart grows by boost, so the card grows by charts x boost).
        let chartCount = (settings.showBurnChart && settings.visibleSections().contains(.chart))
            ? max(1, settings.chartKinds.count) : 0
        // Redline heat: the whole card smolders as the primary gauge (the session, or the week
        // on a plan without one) nears its cap.
        let s = engine.snapshot
        let heat = s.primaryOver ? 1.0 : max(0, (min(1, s.primaryPct) - 0.85) / 0.15)
        // The card may not grow past the bottom of the screen. Under the ceiling nothing changes
        // at all: same card, no scroller, content-sized as always. Over it, the card stops at the
        // ceiling and scrolls, which is the only way the sections past the fold are reachable.
        let ceiling = cardHeightCeiling(scale: scale, screen: hostScreen)
        let overflows = natH > ceiling + 0.5
        let shownH = min(natH, ceiling)
        // Where the card's real bottom surface is. With the chart plate flush it IS that surface,
        // and it stops kPlateSideMargin short of the card's side edges, so the grip has to step in
        // by the same amount to sit on it (see the grip overlay below).
        let plateFlush = chartPlateIsLast(settings: settings, live: live,
                                          signedIn: engine.isSignedIn(), loading: !engine.ready,
                                          apiSpend: engine.apiSpend,
                                          sessionLimitAbsent: engine.snapshot.sessionLimitAbsent)
        // The peak, and the transparent band it needs above the card to live in. Menu host only:
        // the floating card hangs from nothing, so it has nothing to point at and keeps the plain
        // rounded rect it has always had. Everything is in screen points, like the outer frame
        // below, because the whole card is already scaled by then.
        let notchX: CGFloat? = floating ? nil : anchor.notchX
        let notchH = notchX == nil ? 0 : kMenuNotchH * scale
        let shape = CardShape(radius: settings.glassCornerRadius, notchX: notchX,
                              notchW: kMenuNotchW * scale, notchH: notchH)
        return DetailCard(snapshot: engine.snapshot, settings: settings, live: live,
                   refreshAnchor: engine.refreshAnchor, heartbeat: engine.heartbeat,
                   period: engine.refreshPeriod,
                   signedIn: engine.isSignedIn(), loading: !engine.ready,
                   dailySpark: spark, records: engine.records, historyLoading: engine.historyLoading,
                   apiSpend: engine.apiSpend,
                   onRefresh: onRefresh, onSignIn: onSignIn, onOpenLogs: onOpenLogs)
            .frame(width: cw)
            // ⚠️ THE RUNAWAY GUARD. Without fixedSize the card takes the PROPOSED height, and the
            // proposal comes from the outer frame below (natH * scale). Greedy spacers fill it, so
            // the measurement returns natH * scale, which becomes the next natH: with textScale
            // exactly 1.0 that is a harmless equilibrium, but at 1.0229 (or any value off 1) it
            // compounds every layout pass until the card is thousands of points tall, blank, and
            // finally asks AppKit for a 1e10 frame and aborts the app (2026-08-01).
            // fixedSize pins the measurement to the content's IDEAL height, so no proposal can
            // ever feed back into it.
            .fixedSize(horizontal: false, vertical: true)
            .background(GeometryReader { g in Color.clear.preference(key: ContentHeightKey.self, value: g.size.height) })
            // Only when it overflows. A ScrollView here unconditionally would put a scroller on
            // every card and, worse, propose its own height back into the measurement that the
            // fixedSize above exists to protect.
            // The fade is skipped when there is no surface to fade INTO; see ScrollWhenTall.
            .modifier(ScrollWhenTall(active: overflows, height: shownH, fade: settings.surfaceIsVisible))
            .scaleEffect(scale, anchor: .topLeading)
            // min(6000, natH): the measured height passes through @State on its way to a WINDOW
            // frame (the hosting view sizes the popover and floating panel from this). A single
            // garbage measurement during rapid reflow once reached AppKit as height=1e10 and
            // aborted the app (frame outside INT bounds, 2026-08-01). 6000pt is beyond any real
            // card and far inside AppKit's limits; both the write (onPreferenceChange) and this
            // read clamp, so no transient can ever become a window frame.
            .frame(width: cw * scale, height: min(6000, shownH) * scale, alignment: .topLeading)
            // Transparent headroom for the peak, so it is inside the window's bounds and not
            // clipped away by them. The card body starts below it, and placeMenuPanel gives the
            // panel back the same 6pt at the top, so the content stays exactly where it was.
            .padding(.top, notchH)
            // ⚠️ THE CARD'S OWN EDGE. Everything above this is content, and content does not know
            // the card has rounded corners: when the card overflows its ceiling, ScrollWhenTall's
            // bottom fade painted a full-width square band whose corners stuck out past the
            // rounding (measured: corner pixel at 28 percent alpha, exactly the fade's own value,
            // on both hosts). Clipping the CONTENT fixes that class outright. It is deliberately
            // not an outer mask over the whole thing: the shadow is drawn by CardSurface below, as
            // a background, so it stays outside this clip and survives.
            .clipShape(shape)
            // The surface and the redline get the SAME peak dimensions the clip above was built
            // with. They used to take the unscaled constants, so at any textScale but 1 the glass,
            // the border and the warning ring each wore a slightly different peak.
            .background(CardSurface(settings: settings, p: p, notchX: notchX,
                                    notchW: kMenuNotchW * scale, notchH: notchH))
            .overlay(RedlineOverlay(heat: heat, radius: settings.glassCornerRadius, p: p, notchX: notchX,
                                    notchW: kMenuNotchW * scale, notchH: notchH))
            // Corner-drag resize. The grip lives HERE, not in DetailCard, so the ImageRenderer
            // screenshot pipeline (which renders DetailCard) never meets the NSViewRepresentable.
            .overlay(alignment: .bottomTrailing) {
                ResizeGrip(p: p,
                    began: {
                        // The height ceiling is turned into a boost limit ONCE, here, from the
                        // state at mouse-down. Recomputing it per frame from the live height and
                        // the live boost (which is what the first version did) made the limit
                        // chase its own tail: the card stopped tracking the cursor and crept in
                        // odd jumps instead of following the drag one to one.
                        let b = CardResize.clampB(settings.cardChartBoost)
                        let room = CardResize.boostHeadroom(currentHeight: Double(natH),
                                                            ceiling: Double(ceiling), charts: chartCount)
                        dragStart = (cw, b, min(CardResize.maxBoost, b + room))
                        // Hold the geometry in memory for the gesture: no disk write per frame, no
                        // menu bar repaint per frame (see the objectWillChange sink in main), and
                        // the charts frozen at this width and boost (see MonitorChart.stretch).
                        settings.beginCardResize()
                        onResizing(true)
                    },
                    changed: { dx, dy in
                        guard let a = dragStart else { return }
                        // Cursor deltas arrive in screen points; divide the zoom back out so the
                        // reflow happens in design points. Both hosts are panels pinned at their
                        // top-left, so the delta needs no per-host correction on top of that.
                        settings.cardWidth = CardResize.width(start: a.w, dx: dx / scale)
                        // Absolute from the anchor, clamped by a limit fixed at mouse-down, so the
                        // bottom edge follows the cursor exactly until it reaches the screen.
                        settings.cardChartBoost = min(a.maxBoost,
                            CardResize.boost(start: a.boost, dy: dy / scale, charts: chartCount))
                        armSettle()
                    },
                    ended: {
                        dragStart = nil
                        cancelSettle()
                        settings.commitCardGeometry()
                        onResizing(false)
                    },
                    reset: {
                        dragStart = nil
                        cancelSettle()
                        settings.cardResizeInFlight = false
                        settings.cardResizeStart = nil   // no gesture left to freeze the charts against
                        settings.cardWidth = CardResize.minWidth
                        settings.cardChartBoost = 0
                    })
                    .padding(4)
                    // Inside the plate's corner when the plate is the card's bottom edge, so the
                    // grip always has a real surface under it instead of the bare strip beside the
                    // plate, which on a see-through card is bare desktop. Scaled like every other
                    // consumer of the card's geometry: this overlay is outside the scaleEffect, and
                    // the margin it is stepping over is a design-point measurement inside it.
                    // Layout, not style: the grip keeps one home per layout in every glass style.
                    .padding(.trailing, plateFlush ? kPlateSideMargin * scale : 0)
            }
            // Floating window: a soft usage-colored halo around the card (calm clay normally,
            // warming as the session climbs) - it reads "alive" against any desktop.
            //
            // ONLY when the card actually has a surface. A SwiftUI shadow is cast by whatever is
            // opaque, so on a transparent card (Clear glass, or the glass turned right down) the
            // halo stops being a glow behind the card and becomes a free-floating warm smear
            // around the one solid thing left, the chart plate: a pale ledge under it and a faint
            // band above it, both hanging in empty space with no card visible to justify them.
            .shadow(color: floating && settings.surfaceIsVisible
                        ? Color(hex: kAccentHex).opacity(0.16 + 0.30 * heat) : .clear,
                    radius: floating && settings.surfaceIsVisible ? 16 : 0)
            // Guard against a preference-change render loop: only update when the height really moved.
            .onPreferenceChange(ContentHeightKey.self) { let h = min(6000, max(80, $0)); if abs(h - natH) > 0.5 { natH = h; onHeight(h) } }
            // Recompute the cost spark only when the record list changes or a new day begins (not
            // every render). The key costs one look at the calendar per render; the bars cost a
            // pass over every record.
            .onChange(of: CostSparkKey(engine.records)) { k in if k != sparkKey { sparkKey = k; spark = dailyCostSpark(engine.records) } }
            .onAppear { let k = CostSparkKey(engine.records); if k != sparkKey { sparkKey = k; spark = dailyCostSpark(engine.records) } }
            // Floating window actions live in a right-click menu (no overlaid pin button: the card is
            // reorderable, so any fixed corner would collide with whatever section sits there).
            .contextMenu {
                if floating {
                    Button(settings.pinnedOnTop ? "Unpin from top" : "Pin on top") { settings.pinnedOnTop.toggle() }
                    Button("Refresh now") { onRefresh() }
                    Divider()
                    Button("Settings…") { onSettings() }
                    Button("Hide floating window") { onHideFloating() }
                }
            }
    }
}
