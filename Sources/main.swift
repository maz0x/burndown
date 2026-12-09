import AppKit
import SwiftUI
import Combine
import ApplicationServices
import UserNotifications
import ServiceManagement

// MARK: - Tide line (the Ember Line)

let kTideThick: CGFloat = 12   // Ember Line canvas: a ~2.5pt meter line at the edge + room for the burn-front cluster

/// UserDefaults key AppKit persists the floating card's frame under. Named once because a grip
/// drag turns it off and back on (see AppDelegate.floatingResize), and the two spellings have to
/// match or the window forgets where it was.
let kFloatingFrameAutosave = "ClaudeMonitorFloating"

/// A luminous filament hugging a chosen screen edge, spanning the FULL edge. The whole line is
/// always drawn (a dim warm track) so it reads edge-to-edge; the BRIGHT segment = remaining session
/// budget and recedes as you drain. Hue warms with burn rate and reddens near the cap. Click-through.
/// `horizontal` = top/bottom edges (fills along X); otherwise left/right (fills along Y).
// The Ember Line: the fuse of the burning-number identity along the screen edge. The line
// nearly disappears (ash track); the burn front is the jewel. Overlays use the DARK-scheme role values
// (emissive-token rule) blended with the theme-independent fire palette.
// The Ember Line: eight edge-meter styles with a breathing burn-front cluster.
// Drawing is done in a normalized space (the line runs left->right along the bottom, interior upward);
// a per-edge context transform maps it to whichever screen edge the panel hugs.
final class TideLineView: NSView {
    var remaining: CGFloat = 1
    var heat: CGFloat = 0
    var redline: CGFloat = 0
    var horizontal = true
    var edge: DockEdge = .top
    var phase: Double = 0
    var clockPeriod: TimeInterval = 8
    var style: EmberLineStyle = .emberLine
    var flames = 2
    var glowMul: CGFloat = 1.0
    var thickness: CGFloat = 2.5     // Hairline / Standard / Bold
    var sparkRate: Double = 1.0      // Off(0) / Calm(1) / Lively(2.2)
    var smoke = true                 // smoke wisps off the burn front
    var sessionCol: NSColor = NSColor(hex: "DB7551") ?? .orange   // session (dark value)
    var overCol: NSColor = NSColor(hex: "D2553A") ?? .red         // overLimit (dark value)
    override var isOpaque: Bool { false }

    // Only the burn front breathes; the rest of the line is a static fill. Advancing the breath
    // therefore invalidates ONLY a small strip around the front (plus over-limit's leading ember),
    // not the whole full-screen-width panel - that difference is the app's active CPU.
    func advanceBreath(phase newPhase: Double, period: TimeInterval) {
        phase = newPhase; clockPeriod = period
        let m: CGFloat = 40                              // covers drift + cluster + spark/smoke spread
        let over = redline >= 1 || remaining <= 0.0001
        if horizontal {
            let fx = over ? 24 : bounds.width * max(0, min(1, remaining))
            setNeedsDisplay(NSRect(x: max(0, fx - m), y: 0, width: over ? 40 : m * 2, height: bounds.height))
        } else {
            let fy = over ? 24 : bounds.height * max(0, min(1, remaining))
            setNeedsDisplay(NSRect(x: 0, y: max(0, fy - m), width: bounds.width, height: over ? 40 : m * 2))
        }
    }

    private let fGlow = NSColor(hex: "F0A05A") ?? .orange
    private let fCore = NSColor(hex: "FFE2C2") ?? .white
    private let fWhite = NSColor(hex: "FFF4E4") ?? .white
    private let inkDark = NSColor(hex: "F2EFE8") ?? .white   // ash track
    private let bgDark = NSColor(hex: "1A1917") ?? .black    // core keyline

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let b = bounds
        ctx.saveGState()
        var L = b.width, T = b.height
        switch edge {
        case .top:
            ctx.translateBy(x: 0, y: b.height); ctx.scaleBy(x: 1, y: -1); L = b.width; T = b.height
        case .bottom, .off:
            L = b.width; T = b.height
        case .left:
            ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)); L = b.height; T = b.width
        case .right:
            ctx.translateBy(x: b.width, y: 0); ctx.scaleBy(x: -1, y: 1)
            ctx.concatenate(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)); L = b.height; T = b.width
        }
        drawEmber(L, T)
        ctx.restoreGState()
    }

    private func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: NSColor) {
        c.setFill(); NSBezierPath(rect: NSRect(x: x, y: y, width: max(0, w), height: max(0, h))).fill()
    }
    private func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: NSColor) {
        c.setFill(); NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: r * 2, height: r * 2)).fill()
    }

    private func drawEmber(_ L: CGFloat, _ T: CGFloat) {
        let r = min(1, max(0, redline)), h = min(1, max(0, heat)), g = glowMul
        let base = sessionCol.blended(to: fGlow, 0.6 * h).blended(to: overCol, r)
        let breath = 0.75 + 0.25 * CGFloat((sin(phase * 2 * .pi / max(1, clockPeriod)) + 1) / 2)
        let frac = max(0, min(1, remaining))
        let mt = min(T, thickness)   // configured line thickness
        let fx = max(0.5, min(L - 0.5, L * frac))
        let coreCol = base.blended(to: .white, 0.4 + 0.3 * h).withAlphaComponent(0.95)

        if r >= 1 || frac <= 0.0001 {   // over limit: ember-red band + dying ember (all styles)
            fill(0, 0, L, mt, overCol.withAlphaComponent(0.18))
            fill(0, 0, 24, mt, overCol.blended(to: fCore, 0.3).withAlphaComponent(0.30 * breath))
            return
        }

        switch style {
        case .emberLine:
            fill(0, 0, L, mt, inkDark.withAlphaComponent(0.07))
            fill(0, 0, fx, mt, base.withAlphaComponent(0.62))
            fill(0, mt / 2 - 0.5, fx, 1, base.blended(to: .white, 0.25).withAlphaComponent(0.20))
            NSGradient(colors: [base.withAlphaComponent(0), base.withAlphaComponent((0.45 + 0.35 * h) * breath * g)], atLocations: [0, 1], colorSpace: .sRGB)?
                .draw(in: NSRect(x: max(0, fx - 16), y: 0, width: min(16, fx), height: mt), angle: 0)
            emberCap(fx, mt, coreCol, breath)
            cluster(fx, mt, base, h, breath, g)
        case .filament:
            fill(0, mt / 2 - 0.75, fx, 1.5, base.blended(to: .white, 0.3).withAlphaComponent(0.9))
            emberCap(fx, mt, coreCol, breath)
        case .segmented:
            var x: CGFloat = 0; let seg: CGFloat = 7, gap: CGFloat = 3
            while x < fx { fill(x, 0, min(seg, fx - x), mt, base.withAlphaComponent(0.7)); x += seg + gap }
            emberCap(fx, mt, coreCol, breath)
        case .comet:
            NSGradient(colors: [base.withAlphaComponent(0), base.withAlphaComponent(0.7 * g)], atLocations: [0, 1], colorSpace: .sRGB)?
                .draw(in: NSRect(x: 0, y: 0, width: fx, height: mt), angle: 0)
            emberCap(fx, mt, coreCol.blended(to: fWhite, r), breath)
        case .taper:
            NSGradient(colors: [base.withAlphaComponent(0.25), base.withAlphaComponent(0.85 * g)], atLocations: [0, 1], colorSpace: .sRGB)?
                .draw(in: NSRect(x: 0, y: 0, width: fx, height: mt), angle: 0)
            emberCap(fx, mt, coreCol, breath)
        case .pulseBeads:
            var x: CGFloat = 2; var i = 0; let step: CGFloat = 6
            while x < fx {
                dot(x, mt / 2, mt * 0.5, base.withAlphaComponent((0.4 + 0.5 * CGFloat((sin(phase * 2 + Double(i) * 0.6) + 1) / 2)) * g))
                x += step; i += 1
            }
            emberCap(fx, mt, coreCol, breath)
        case .sparkFront:
            fill(0, mt / 2 - 0.5, fx, 1, base.withAlphaComponent(0.5))
            emberCap(fx, mt, coreCol, breath)
            for i in 0..<3 {
                let t = ((phase * 1.1) + Double(i) * 0.7).truncatingRemainder(dividingBy: 2.1) / 2.1
                let sy = mt + CGFloat(t) * (T - mt) * 0.7
                let sx = fx + CGFloat(sin(phase * 3 + Double(i))) * 1.5
                dot(sx, sy, 0.8 - 0.3 * CGFloat(t), fCore.withAlphaComponent(max(0, (1 - CGFloat(t)) * 0.7 * g)))
            }
        case .minimalNode:
            let rr = (2.0 + 1.0 * h) * breath
            dot(fx, mt / 2, rr * 2, base.withAlphaComponent(0.25 * g))
            dot(fx, mt / 2, rr, coreCol)
        }
    }

    private func emberCap(_ fx: CGFloat, _ mt: CGFloat, _ core: NSColor, _ breath: CGFloat) {
        let cl = 3 + 1.5 * breath
        fill(fx - cl, 0, cl, 0.5, bgDark.withAlphaComponent(0.6))
        fill(fx - cl, mt - 0.5, cl, 0.5, bgDark.withAlphaComponent(0.6))
        fill(fx - cl, 0.5, cl, mt - 1, core)
    }

    private func cluster(_ fx: CGFloat, _ mt: CGFloat, _ base: NSColor, _ h: CGFloat, _ breath: CGFloat, _ g: CGFloat) {
        guard flames > 0 else { return }
        base.blended(to: fGlow, 0.5).withAlphaComponent(0.18 * g * breath).setFill()   // ground glow
        NSBezierPath(ovalIn: NSRect(x: fx - 4, y: mt - 2, width: 8, height: 4)).fill()
        for i in 0..<min(3, flames) {
            let fxo = fx + CGFloat(i - 1) * 2.2
            let sway = CGFloat(sin(phase * 2.0 + Double(i) * 1.3)) * 1.2 * breath
            let fh = (3.5 + 3.0 * h) * breath + CGFloat(i % 2) * 1.2
            let p = NSBezierPath()
            p.move(to: NSPoint(x: fxo - 1.5, y: mt))
            p.curve(to: NSPoint(x: fxo + sway, y: mt + fh), controlPoint1: NSPoint(x: fxo - 1.5, y: mt + fh * 0.5), controlPoint2: NSPoint(x: fxo - 0.5 + sway, y: mt + fh * 0.85))
            p.curve(to: NSPoint(x: fxo + 1.5, y: mt), controlPoint1: NSPoint(x: fxo + 0.5 + sway, y: mt + fh * 0.85), controlPoint2: NSPoint(x: fxo + 1.5, y: mt + fh * 0.5))
            p.close()
            base.blended(to: fGlow, 0.45).withAlphaComponent(0.6 * breath).setFill(); p.fill()
            let p2 = NSBezierPath()
            p2.move(to: NSPoint(x: fxo - 0.6, y: mt))
            p2.curve(to: NSPoint(x: fxo + sway * 0.6, y: mt + fh * 0.6), controlPoint1: NSPoint(x: fxo - 0.6, y: mt + fh * 0.3), controlPoint2: NSPoint(x: fxo - 0.2 + sway * 0.6, y: mt + fh * 0.5))
            p2.curve(to: NSPoint(x: fxo + 0.6, y: mt), controlPoint1: NSPoint(x: fxo + 0.2 + sway * 0.6, y: mt + fh * 0.5), controlPoint2: NSPoint(x: fxo + 0.6, y: mt + fh * 0.3))
            p2.close()
            fCore.withAlphaComponent(0.7 * breath).setFill(); p2.fill()
        }
        // Lifting sparks off the burn front, count/liveliness from the Sparks control.
        if sparkRate > 0 {
            let n = sparkRate >= 2 ? 3 : 2
            for i in 0..<n {
                let t = ((phase * (0.7 + 0.5 * sparkRate)) + Double(i) * 0.6).truncatingRemainder(dividingBy: 1)
                let sy = mt + CGFloat(t) * (3.5 + 4.0 * h)
                let sx = fx + CGFloat(sin(phase * 3 + Double(i))) * 1.4
                dot(sx, sy, 0.7 - 0.3 * CGFloat(t), fCore.withAlphaComponent(max(0, (1 - CGFloat(t)) * 0.7 * breath)))
            }
        }
        if smoke, h > 0.3 {   // thin rising smoke (Smoke toggle)
            dot(fx + CGFloat(sin(phase)) * 1.5, mt + (4 + 4 * h) * breath, 1.0, inkDark.withAlphaComponent(0.10 * breath))
        }
    }
}

// Peek readout capsule: "46% left · 4h 30m" over the Ember Line.
struct TidePeekView: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium, design: .rounded)).monospacedDigit()
            .foregroundStyle(Color(hex: "F2EFE8"))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(Color(hex: "1A1917").opacity(0.92)))
            .overlay(Capsule().strokeBorder(Color(hex: "F0A05A").opacity(0.3), lineWidth: 1))
    }
}

// MARK: - Edge-dock window helpers (file scope so the CUB_EDGE diagnostic exercises the real code)

/// The Claude Desktop window to dock against, in AppKit (bottom-left origin) coords, or nil.
/// Among normal (layer 0), reasonably sized Claude windows we pick the one with the largest
/// area that is actually VISIBLE on some screen, so a remembered off-screen or secondary
/// display window can never win and push the widget off-screen.
func claudeDockWindowRect(bundleID: String) -> NSRect? {
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated }) else { return nil }
    let pid = Int(app.processIdentifier)
    let primaryH = NSScreen.screens.first(where: { $0.frame.origin == .zero })?.frame.height
                 ?? NSScreen.main?.frame.height ?? 0
    let screens = NSScreen.screens.map { $0.frame }
    guard let infos = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
    // The REAL Claude window can sit at a NON-zero window level (Electron / Cowork runs it at
    // layer 3, while layer-0 entries are off-screen ghosts), so we must NOT filter by layer == 0.
    // Pick the Claude window that is actually visible: on-screen, sizable, overlapping a display,
    // choosing the largest visible area. If nothing reports on-screen (flag unavailable), fall
    // back to best screen overlap.
    func pick(requireOnScreen: Bool) -> NSRect? {
        var best: NSRect?; var bestVisible: CGFloat = 0
        for w in infos {
            guard (w[kCGWindowOwnerPID as String] as? Int) == pid,
                  (w[kCGWindowLayer as String] as? Int ?? 0) < 100,                 // skip system overlays (layer 1000)
                  let bd = w[kCGWindowBounds as String] as? NSDictionary,
                  let cg = CGRect(dictionaryRepresentation: bd as CFDictionary),
                  cg.width > 300, cg.height > 300 else { continue }                 // a real content window
            if requireOnScreen, (w[kCGWindowIsOnscreen as String] as? Bool) != true { continue }
            let rect = NSRect(x: cg.minX, y: primaryH - cg.minY - cg.height, width: cg.width, height: cg.height)
            let visible = screens.reduce(CGFloat(0)) { acc, sf in
                let i = sf.intersection(rect); return acc + (i.isNull ? 0 : i.width * i.height)
            }
            if visible > bestVisible { bestVisible = visible; best = rect }          // most-visible window wins
        }
        return bestVisible > 0 ? best : nil
    }
    return pick(requireOnScreen: true) ?? pick(requireOnScreen: false)
}

/// Keep a panel rect fully on the screen that best contains `anchor` (the docking edge point),
/// so quirky window geometry (off-screen edges, disconnected displays) can never hide the widget.
func clampToScreen(_ rect: NSRect, near anchor: NSPoint) -> NSRect {
    let frame = NSScreen.screens.first(where: { $0.frame.contains(anchor) })?.frame
              ?? NSScreen.screens.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })?.frame
              ?? NSScreen.main?.frame ?? rect
    var r = rect
    if r.width <= frame.width  { r.origin.x = min(max(r.origin.x, frame.minX), frame.maxX - r.width) }
    if r.height <= frame.height { r.origin.y = min(max(r.origin.y, frame.minY), frame.maxY - r.height) }
    return r
}

extension Notification.Name {
    static let openChartSettings = Notification.Name("com.maz.burndown.openChartSettings")
    static let fireTestAlert = Notification.Name("com.maz.burndown.fireTestAlert")
    static let beaconWinkNow = Notification.Name("com.maz.burndown.beaconWinkNow")
    static let burndownDidSignIn = Notification.Name("com.maz.burndown.didSignIn")
    static let burndownDidSignOut = Notification.Name("com.maz.burndown.didSignOut")
    static let showWelcomeTour = Notification.Name("com.maz.burndown.showWelcomeTour")
    /// Open a document bundled with the app in the reader window. userInfo: "name" (the file,
    /// without .md) and "title" (the window title).
    static let showBundledDoc = Notification.Name("com.maz.burndown.showBundledDoc")
    /// The Insights window closed, so it can hand back the full history it was holding.
    static let insightsClosed = Notification.Name("com.maz.burndown.insightsClosed")
    /// An explanation bubble in the card opened (object: true) or closed (object: false).
    /// The menu card closes on any click outside itself, and a bubble is its own window, so
    /// opening one would take the card down with it. The click monitors treat the card as pinned
    /// while a bubble is up (menuPinnedOpen), and the close path resets the pin.
    static let explainBubble = Notification.Name("com.maz.burndown.explainBubble")
}

// Lightweight notification-path tracing → ~/.config/burndown/notif-debug.log
// Private to the user (0600) and size-capped like the live-debug log.
func notifLog(_ s: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/burndown/notif-debug.log")
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(s)\n"
    guard let d = line.data(using: .utf8) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
       size > 1_000_000, let all = try? Data(contentsOf: url) {
        try? all.suffix(all.count / 4).write(to: url)
    }
    if !FileManager.default.fileExists(atPath: url.path) { writePrivate(Data(), to: url) }
    // Throwing API: the legacy seekToEndOfFile/write pair raises an Objective-C exception on a
    // write failure, which Swift cannot catch and which terminates the process. Same reason as the
    // engine's diagnostic log.
    if let h = try? FileHandle(forWritingTo: url) {
        defer { try? h.close() }
        do { try h.seekToEnd(); try h.write(contentsOf: d) } catch { }
    } else { writePrivate(d, to: url) }
}

/// A panel that is ALLOWED to become key. Borderless windows answer canBecomeKey with false, and
/// two things break quietly on top of that: becomesKeyOnlyIfNeeded never engages (it is a promise
/// about WHEN to take key status, which a window that cannot take it never keeps), and SwiftUI's
/// gesture machinery drops taps delivered to a window that cannot become key, while raw NSView
/// mouseDown keeps working. The result is a card whose resize grip drags but whose buttons are
/// dead. Both cards use this; .nonactivatingPanel still keeps a click from stealing app focus.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    // Show alert banners even when the app is frontmost (e.g. Settings open), so the test alert + live alerts actually appear.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        notifLog("willPresent: \(notification.request.content.title)")
        completionHandler([.banner, .list, .sound])
    }
    // Handle the banner buttons (Snooze / Open) and a plain click on the banner.
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        notifLog("didReceive: \(response.actionIdentifier)")
        switch response.actionIdentifier {
        case UsageAlerts.actionSnooze:
            alerts.snooze(15)
        case UsageAlerts.actionUpdateInstall:
            DispatchQueue.main.async { Updater.shared.downloadAndInstall() }
        case UsageAlerts.actionUpdateNotes:
            // Straight to the Updates card in General, where the notes now live. The default
            // action opens the popover, which is the wrong place for this one.
            DispatchQueue.main.async { [weak self] in self?.openUpdateSettings() }
        case UsageAlerts.actionOpen, UNNotificationDefaultActionIdentifier:
            // An update notification tapped on its body should also land on the update, not on the
            // usage card: the notification is what the person is responding to.
            if response.notification.request.content.categoryIdentifier == UsageAlerts.updateCategory {
                DispatchQueue.main.async { [weak self] in self?.openUpdateSettings() }
            } else {
                DispatchQueue.main.async { [weak self] in self?.openFromNotification() }
            }
        default: break
        }
        completionHandler()
    }
    private func openFromNotification() {
        NSApp.activate(ignoringOtherApps: true)
        if menuPanel == nil { togglePopover() }
    }
    let engine = UsageEngine()
    // CUB_SANDBOX boots the app against a throwaway defaults suite instead of the user's own.
    // Verifying anything about the REAL popover (its height ceiling, its scroller) means opening
    // the real thing, and doing that with the owner's settings would mean either mutating them or
    // photographing his data. Neither is acceptable, so QA gets its own domain.
    let settings: AppSettings = {
        guard ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil else { return AppSettings() }
        let suite = "com.maz.burndown.sandbox"
        // appDefaults resolves the same suite and refuses to fall back to the real domain, so the
        // "?? .standard" that used to be here, the one path by which a QA run could have written
        // into the owner's settings, is gone.
        appDefaults.removePersistentDomain(forName: suite)
        // CUB_DEFAULTS=key=value;key=[a,b,c] seeds the wiped suite BEFORE AppSettings reads it, so a
        // QA run can wear a REAL profile rather than the defaults plus whatever hooks happen to
        // exist. That difference is not academic: every card capture in this branch was taken on the
        // default frosted glass while the owner runs LIQUID, which is a different rendering path
        // entirely, and the corner bug lived only on his side of it. Seeding beats one hook per
        // setting because it reaches settings no hook was written for.
        if let raw = ProcessInfo.processInfo.environment["CUB_DEFAULTS"] {
            for pair in raw.split(separator: ";") {
                let bits = pair.split(separator: "=", maxSplits: 1).map(String.init)
                guard bits.count == 2 else { continue }
                let (k, v) = (bits[0].trimmingCharacters(in: .whitespaces), bits[1])
                if v.hasPrefix("["), v.hasSuffix("]") {
                    let inner = String(v.dropFirst().dropLast())
                    appDefaults.set(inner.isEmpty ? [] : inner.split(separator: ",").map(String.init), forKey: k)
                } else if let d = Double(v) {
                    appDefaults.set(d, forKey: k)
                } else if v == "true" || v == "false" {
                    appDefaults.set(v == "true", forKey: k)
                } else {
                    appDefaults.set(v, forKey: k)
                }
            }
        }
        let s = AppSettings(defaults: appDefaults)
        if let m = ProcessInfo.processInfo.environment["CUB_CHARTMODE"] {
            let kinds = m.split(separator: ",").compactMap { ChartKind(rawValue: String($0)) }
            if !kinds.isEmpty { s.chartKinds = kinds }
        }
        // CUB_THEME=light|dark pins the appearance, so a shot of either palette does not depend on
        // what the machine's own appearance happens to be when the run starts.
        if let t = ProcessInfo.processInfo.environment["CUB_THEME"].flatMap(AppTheme.init(rawValue:)) {
            s.theme = t
        }
        // Same name and meaning as the offscreen renderer's hook (StyleSheet.qaSettings): the Alerts
        // pane is mostly hidden until alerts are switched on, and that is how it is documented and
        // how docs/measure-panes.sh measures it. Without this the live settings window could only be
        // photographed with alerts on by running against the OWNER's real settings.
        if ProcessInfo.processInfo.environment["CUB_ALERTS"] != nil { s.alertsEnabled = true }
        // CUB_SECTIONS=<ordered,list>: the card's visible sections, in order, everything else
        // hidden. Which section draws LAST decides the card's bottom edge (a chart plate last runs
        // flush to it, anything else keeps the 16pt margin), and "last" is otherwise at the mercy
        // of whether a real chat happens to be streaming on this machine while the shot is taken.
        if let secs = ProcessInfo.processInfo.environment["CUB_SECTIONS"] {
            let want = secs.split(separator: ",").map(String.init).filter { CardSection(rawValue: $0) != nil }
            if !want.isEmpty {
                s.sectionOrder = want + CardSection.allCases.map { $0.rawValue }.filter { !want.contains($0) }
                s.sectionsHidden = CardSection.allCases.map { $0.rawValue }.filter { !want.contains($0) }
            }
        }
        // The float drag sim needs its subject on screen, and the sandbox wipe above has just
        // cleared any pre-seeded value, so the flag is the only way to ask for it.
        if let f = ProcessInfo.processInfo.environment["CUB_QA_FLOATPIN"], f != "menu" {
            s.floatingShown = true
        }
        // Card geometry, so a QA run can photograph the REAL hosts at a chosen size. The same two
        // names the offscreen popover renderer uses. A card tall enough to overflow its ceiling and
        // one short enough not to are different code paths (ScrollWhenTall), and both have to be
        // looked at.
        if let cw = ProcessInfo.processInfo.environment["CUB_CARDWIDTH"].flatMap(Double.init) { s.cardWidth = cw }
        if let cb = ProcessInfo.processInfo.environment["CUB_CARDBOOST"].flatMap(Double.init) { s.cardChartBoost = cb }
        // Same name and same meaning as the offscreen renderer's hook (Snapshot.swift), which the
        // live panels never saw: the sandbox wipe clears textScale, and every measurement of where
        // the card's edges land has to be repeatable at a scale other than 1 (rounding at 1.3 is
        // where an off-by-a-point margin shows itself).
        if let ts = ProcessInfo.processInfo.environment["CUB_TEXTSCALE"].flatMap(Double.init) { s.textScale = ts }
        if ProcessInfo.processInfo.environment["CUB_SNAP_HOSTS"] != nil { s.floatingShown = true }
        return s
    }()
    let liveActivity = LiveActivity()

    private var statusItem: NSStatusItem!
    // The menu card hangs from the status item in a borderless panel, NOT an NSPopover. A popover
    // fights interactive resizing: it tracks the cursor as a drag/detach gesture, animates itself
    // back toward its anchor between events, and re-centres on every content-size change, so the
    // corner grip could never move the dragged edge 1:1. A panel is pinned by its top-left corner
    // exactly like the floating card, where the same grip already works. Built fresh on each open
    // and torn down on close, so a closed card costs nothing.
    private var menuPanel: NSPanel?
    /// The corner the menu panel hangs from: fixed for every resize, drag or content change alike.
    /// Without it an AppKit window grows UP from its bottom-left, i.e. over the menu bar.
    private var menuTopLeft: NSPoint = .zero
    /// Set for the duration of a grip drag, so the drag's own starting corner wins over `menuTopLeft`.
    private var menuResizePin: NSPoint?
    /// Where the menu card's peak points. Owned here because only this side knows where the panel
    /// ended up after clamping; the card observes it.
    let menuAnchor = MenuAnchor()
    /// Mouse-down watchers that give the panel the popover's transient behavior. Torn down on close.
    private var menuClickMonitors: [Any] = []
    /// An explanation bubble is showing, so an outside click must not take the card down with it.
    private var menuPinnedOpen = false
    /// QA: keep the card up whatever is clicked. Two hooks need that: CUB_OPEN_POPOVER, which
    /// profiles the card's steady-state cost, and CUB_SNAP_HOSTS, which photographs it and would
    /// otherwise have the card close under the shot. Read once: the environment cannot change
    /// under a running process.
    private let menuPinAlways = ProcessInfo.processInfo.environment["CUB_OPEN_POPOVER"] != nil
        || ProcessInfo.processInfo.environment["CUB_SNAP_HOSTS"] != nil
    /// CUB_OPEN_POPOVER on its own. The measurement hooks that ride on it (the height ceiling, the
    /// tap test, the resize harness) belong to a profiling run and not to a screenshot run.
    private let menuProfileRun = ProcessInfo.processInfo.environment["CUB_OPEN_POPOVER"] != nil
    private var settingsWindow: NSWindow!
    private var floatingPanel: NSPanel?
    // While the floating card's corner grip is dragged, hold this top-left corner still so the
    // panel grows DOWN-RIGHT under the cursor (an AppKit window otherwise grows from bottom-left).
    private var floatResizePin: NSPoint?

    /// Begin or end a grip drag on the floating card.
    ///
    /// Two things have to happen for the length of the gesture, and both used to be spelled out at
    /// each caller: pin the top-left corner, and stop AppKit persisting the frame.
    /// `setFrameAutosaveName` writes the frame to UserDefaults after EVERY resize, and a drag
    /// resizes the panel on every mouse-moved event, so the floating card was paying for a disk
    /// write per frame on top of the deferred re-pin's second window move. The name is cleared for
    /// the gesture and the frame saved once, explicitly, when the grip comes up. Clearing the name
    /// does not move the window (only setFrameUsingName reads a saved frame back).
    ///
    /// The pin is released BEFORE the panel guard on purpose. A grip drag whose panel closed under
    /// the cursor would otherwise leave floatResizePin set for the rest of the session, and
    /// windowDidResize re-pins to that stale corner on every later content-driven resize.
    func floatingResize(_ active: Bool) {
        if !active { floatResizePin = nil }
        guard let panel = floatingPanel else { return }
        if active {
            floatResizePin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
            _ = panel.setFrameAutosaveName("")
        } else {
            _ = panel.setFrameAutosaveName(kFloatingFrameAutosave)
            panel.saveFrame(usingName: kFloatingFrameAutosave)
        }
    }
    /// Everything the floating card's grip does when it comes UP, in one place.
    ///
    /// Named rather than left inline in the host's `onResizing` closure so the QA drag sim can
    /// exercise the real site. The sim used to reach past it and call commitCardGeometry directly,
    /// which skipped both the autosave restore and the shadow refresh: the drag-end shadow site is
    /// the load-bearing one and it was the one site no harness touched.
    func floatingResizeEnded() {
        floatingResize(false)
        // Belt and braces on the in-flight flag, exactly as the menu host already does it. A drag
        // that ends without its mouse-up (the panel closing under the cursor, a cancelled tracking
        // loop) would otherwise leave the flag set for the rest of the session, and with it the
        // card's geometry unwritten and the menu bar frozen.
        settings.commitCardGeometry()
        // Once per gesture, not per frame: the flag above is still set until commitCardGeometry
        // clears it, which is what holds this off during the drag.
        refreshCardShadows("drag-end")
    }
    private var edgePanel: NSPanel?          // small widget docked to the Claude Desktop window edge
    let edgeState = EdgeState()               // shared lost/rescan state for the widget
    private var tidePanels: [NSPanel] = []   // screen-edge tide line, one overlay per display
    // Peek: a hover readout. The tide panels are click-through, so a global mouse monitor watches
    // for the cursor entering the line's band and shows a tiny capsule; the line itself never eats clicks.
    private var tidePeekPanel: NSPanel?
    private var tidePeekMonitor: Any?
    private var edgeTimer: Timer?            // tracks the Claude window position while docked
    private var edgeTimerInterval: TimeInterval = 0   // current poll cadence (60fps fallback vs 2s AX reconcile)
    private var edgeDragging = false         // user is hand-dragging the widget → don't fight it
    private var edgeDragAt = Date(timeIntervalSince1970: 0)
    private var lastEdgeOrigin = NSPoint.zero  // last origin WE set (to tell our moves from the user's)
    private var axObserver: AXObserver?       // event-driven window tracking (zero lag) when Accessibility is granted
    private var axPID: pid_t = 0
    /// The window element the move/resize notifications are currently attached to.
    private var axWindowEl: AXUIElement?
    private var axPrompted = false
    private let claudeBundleID = "com.anthropic.claudefordesktop"
    private var cancellables = Set<AnyCancellable>()
    private let alerts = UsageAlerts()
    private var fullTimer: Timer?
    private var liveTimer: Timer?
    private var usageTimer: Timer?            // coarse ~60s sampler for the Usage chart series

    // Menu-bar animation state (for the live styles).
    private var animTimer: Timer?
    private var displayNeedle: Double = 0      // eased toward liveActivity.norm
    private var animPhase: Double = 0          // ever-advancing seconds (flame flicker / spark motion)
    private var burnClock = BurnClock()        // the One Pulse clock: elapsed + tier + breath
    private var lastAnimUptime: TimeInterval = 0   // monotonic, for real-dt frame advance (adaptive rate)
    private var glyphLayer: CALayer?          // the menu-bar glyph, driven via CA (never button.image)
    /// Everything the menu bar picture now showing was drawn from, for the styles where a frame
    /// that would be the same picture is skipped (see updateStatusItem). nil for the other styles.
    private struct GlyphFrame: Equatable {
        let data: GlyphData
        let style: MenuBarStyle
        let template: Bool
        let appAppearance: String, barAppearance: String
        let scale: CGFloat
        let bounds: NSSize
    }
    private var lastGlyphFrame: GlyphFrame?
    private var lastTideUptime: TimeInterval = 0   // the full-width tide redraws at its own slow cap
    private var displayHeat: Double = BurnTier.idle.heat   // lerps toward tier.heat at 0.06/frame
    private var beaconClock = BeaconClock()    // Beacon's wink: a 3-5s timer, advanced off animPhase
    private var beaconEnv: Double = 0          // this frame's wink envelope (the clock advances once/frame)
    private var lastBeaconKey = ""             // every input the Beacon glyph draws from
    private var lastTokText = ""
    private var rollFrom = ""
    private var rollPhase: Double = 1          // 1 = settled
    private var lastQuick = Date(timeIntervalSince1970: 0)
    private var activeRefresh = false          // are we currently in the fast (active) cadence?
    private let activePeriod: Double = 2       // refresh cadence while tokens are flowing
    private var liveInterval: Double = 30       // current backoff interval (Smart refresh)

    /// Clear this app's OWN quarantine flag, if it still carries one.
    ///
    /// Releases are ad-hoc signed until a Developer ID certificate lands, so a downloaded copy is
    /// quarantined, and macOS answers a quarantined app that it cannot verify with a dialog whose
    /// default button is "Move to Trash". The install instructions tell the reader to clear the
    /// flag by hand and the updater clears it after every swap, but a flag can arrive later than
    /// either of those: a fresh download over the top, a restore from a backup, or a Gatekeeper
    /// re-assessment. The result is an app that opened yesterday and today offers to delete itself.
    ///
    /// This is deliberately narrow. It runs only after the user has already allowed this launch, so
    /// it bypasses no check that has not already been satisfied; it touches nothing but this
    /// bundle; and it is exactly the command the README asks the reader to type. It cannot rescue
    /// an app that is being blocked right now, because a blocked app never gets to run: it stops
    /// the flag accumulating so that day never arrives.
    private func clearOwnQuarantine() {
        // Resolve the BUNDLE, not whatever Bundle.main happens to report. Running the executable
        // directly rather than through LaunchServices can leave bundlePath pointing at a directory
        // that is not the .app, and clearing a flag on the wrong path silently does nothing, which
        // is the failure this whole routine exists to avoid.
        var url = URL(fileURLWithPath: Bundle.main.executablePath ?? Bundle.main.bundlePath)
        while url.pathExtension != "app" && url.path != "/" { url = url.deletingLastPathComponent() }
        guard url.pathExtension == "app" else { return }
        let path = url.path
        if ProcessInfo.processInfo.environment["CUB_QUARANTINE_DEBUG"] != nil {
            print("quarantine self-heal target: \(path)"); fflush(stdout)
        }
        // Ask first, so the common case costs one syscall and no subprocess at all.
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        probe.arguments = ["-p", "com.apple.quarantine", path]
        probe.standardOutput = Pipe(); probe.standardError = Pipe()
        guard (try? probe.run()) != nil else { return }
        probe.waitUntilExit()
        guard probe.terminationStatus == 0 else { return }   // no flag, nothing to do

        let clear = Process()
        clear.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        clear.arguments = ["-dr", "com.apple.quarantine", path]
        clear.standardOutput = Pipe(); clear.standardError = Pipe()
        try? clear.run()
        clear.waitUntilExit()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        clearOwnQuarantine()
        UNUserNotificationCenter.current().delegate = self   // so alert banners show (incl. when foreground)
        registerNotificationCategory()
        setupStatusItem()
        applyTheme()
        bind()
        // Escape / Cmd+W close whichever auxiliary window is key. An LSUIElement app has no main
        // menu, so Cmd+W has no File > Close to route to and both were dead keys; every aux
        // window could only be closed with the mouse. Escape defers to an active text editor
        // first (field editors are NSTextView), so it still cancels editing before closing.
        keyDismissMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, let win = NSApp.keyWindow,
                  [self.settingsWindow, self.accountWindow, self.insightsWindow,
                   self.aboutWindow, self.welcomeWindow, self.docWindow].contains(where: { $0 === win }) else { return e }
            // The document reader has nothing to edit, but selecting text in it makes a text view
            // the first responder, which the editing exception below would read as "still typing"
            // and Escape would stop closing the window. So the reader always closes on Escape.
            let esc = e.keyCode == 53 && (win === self.docWindow || !(win.firstResponder is NSTextView))
            let cmdW = e.keyCode == 13 && e.modifierFlags.contains(.command)
            if esc || cmdW { win.performClose(nil); return nil }
            return e
        }
        // QA (CUB_OPEN_POPOVER=1): open the card and PIN it open (menuPinAlways suppresses the
        // outside-click close), so its steady-state cost can be profiled with `top`/`sample`.
        //
        // Two optional knobs, so the card can be measured on a SETTLED app instead of during
        // launch, when the first scans are still running and every number is inflated:
        //   CUB_OPEN_POPOVER_DELAY=<seconds>  wait this long before opening (default 1.5)
        //   CUB_OPEN_POPOVER_HOLD=<seconds>   close it again after this long, then open it once
        //                                     more after the same pause (open, closed, open: the
        //                                     three states a memory reading has to compare)
        if menuProfileRun {
            let env = ProcessInfo.processInfo.environment
            let qaDelay = max(0, Double(env["CUB_OPEN_POPOVER_DELAY"] ?? "") ?? 1.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + qaDelay) { [weak self] in self?.togglePopover() }
            if let qaHold = Double(env["CUB_OPEN_POPOVER_HOLD"] ?? ""), qaHold > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + qaDelay + qaHold) { [weak self] in self?.togglePopover() }
                DispatchQueue.main.asyncAfter(deadline: .now() + qaDelay + qaHold * 2) { [weak self] in self?.togglePopover() }
            }
            // Prove the height ceiling holds, in the ONLY place it can be proved: the real card
            // with real settings on a real screen. Prints the card's content height beside the
            // ceiling it must respect, so a regression is a failed comparison and not a squint at
            // a screenshot.
            DispatchQueue.main.asyncAfter(deadline: .now() + qaDelay + 2) { [weak self] in
                guard let self else { return }
                let vis = Double(self.statusItem.button?.window?.screen?.visibleFrame.height
                                 ?? NSScreen.main?.visibleFrame.height ?? 0)
                let ceiling = CardResize.heightCeiling(visible: vis, scale: self.settings.textScale)
                // The panel's content is the card PLUS the transparent headroom the peak points
                // through, and the ceiling is the card's. Comparing the two directly reported OVER
                // at exactly the boundary the guard exists to police, which is the one reading it
                // has to get right.
                let peak = self.menuAnchor.notchX == nil ? 0 : Double(kMenuNotchH) * self.settings.textScale
                let h = Double(self.menuPanel?.contentView?.frame.height ?? 0) - peak
                print("CUB_POP_HEIGHT=\(Int(h)) CEILING=\(Int(ceiling)) VISIBLE=\(Int(vis)) PEAK=\(Int(peak)) "
                      + "CHARTS=\(self.settings.chartKinds.count) VERDICT=\(h <= ceiling + 1 ? "within" : "OVER")")
                // The panel's own rectangle, so a synthesized click can be BOUNDS-CHECKED against
                // it before it is posted. The card hangs from the status item, so its x moves with
                // whatever else is in the menu bar: a coordinate found by searching a screenshot
                // has to be proven to be inside our own window before anything clicks there.
                if Self.tapLog, let f = self.menuPanel?.frame {
                    print("CUB_TAP panel=\(Int(f.minX)),\(Int(f.minY)),\(Int(f.width)),\(Int(f.height)) "
                          + "screenH=\(Int(NSScreen.screens.first?.frame.height ?? 0))")
                }
                fflush(stdout)
                self.runTapTest()
            }
            // QA (CUB_QA_POPRESIZE=<width>x<boost>): prove the live reflow path end to end with no
            // mouse. Prints the card's content size before and after a runtime width + chart-boost
            // change (the exact settings a grip drag drives) plus the window id, so
            // `screencapture -l` can shoot it.
            // The frame's minX and maxY are printed on both lines because they are the claim being
            // tested: the panel hangs from its TOP-LEFT corner, so a width change must move the
            // RIGHT edge and nothing else. A popover kept its centre still instead, which is what
            // made the dragged edge lag the cursor by half.
            // ⚠️ cardWidth/cardChartBoost PERSIST: the QA runner must restore the user's values
            // afterwards (`defaults write com.maz.burndown cardWidth <saved>` etc).
            if let qa = ProcessInfo.processInfo.environment["CUB_QA_POPRESIZE"] {
                // Same guard as the two newer settings-writing hooks. This one predates them and
                // had none, so a run against the owner's real defaults left the card at whatever
                // width the simulation stopped at.
                guard ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil else {
                    fatalError("CUB_QA_POPRESIZE writes settings and must be run with CUB_SANDBOX set.")
                }
                let parts = qa.split(separator: "x").compactMap { Double($0) }
                let w = parts.count > 0 ? parts[0] : 380, b = parts.count > 1 ? parts[1] : 0
                func frameNote(_ f: NSRect?) -> String {
                    f.map { " winX=\(Int($0.minX)) winY=\(Int($0.minY)) winMaxX=\(Int($0.maxX)) winMaxY=\(Int($0.maxY))" } ?? ""
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    guard let self else { return }
                    let s0 = self.menuPanel?.contentView?.frame.size ?? .zero
                    print("CUB_POP_BEFORE=\(Int(s0.width))x\(Int(s0.height)) w=\(self.settings.cardWidth) boost=\(self.settings.cardChartBoost)"
                          + frameNote(self.menuPanel?.frame))
                    self.settings.cardWidth = CardResize.clampW(w)
                    self.settings.cardChartBoost = CardResize.clampB(b)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        let s1 = self.menuPanel?.contentView?.frame.size ?? .zero
                        print("CUB_POP_AFTER=\(Int(s1.width))x\(Int(s1.height)) w=\(self.settings.cardWidth) boost=\(self.settings.cardChartBoost)"
                              + frameNote(self.menuPanel?.frame))
                        if let win = self.menuPanel {
                            print("CUB_POP_WINID=\(win.windowNumber) frame=\(Int(win.frame.width))x\(Int(win.frame.height))")
                        }
                        fflush(stdout)   // the QA runner reads these mid-run from a redirected pipe
                    }
                }
            }
        }

        // QA (CUB_QA_FLOATPIN=1): reproduce a grip drag on the floating card with no mouse.
        // Pins the top-left exactly like ResizeGrip.began, then steps cardWidth like drag ticks.
        // This crashed with a re-entrant setFrameOrigin before the windowDidResize defer fix
        // (three identical SIGABRTs on 2026-08-01); it must print survived after.
        // QA (CUB_QA_DEMODATA=1, sandbox only): stand the SAME deterministic sample data the
        // offscreen renderers use in front of the live numbers, so a photograph of the REAL card is
        // publishable.
        //
        // The sandbox suite is a throwaway SETTINGS domain; it says nothing about the data. The card
        // reads `engine.snapshot`, `engine.records` and `liveActivity`, all three of which come from
        // this machine's own Claude logs and OAuth session, so a capture of the real panel would
        // publish the operator's usage, chat titles and project names. That is exactly why the
        // published card art used to be rendered offscreen over a flat colour, and why it could
        // therefore never show the card's surface, peak, plate or grip. Seeding here is what lets
        // the documentation photograph the real thing instead.
        //
        // Deliberately NOT scoped to one capture hook: it applies to `CUB_SNAP_HOSTS` (cacheDisplay)
        // and to `CUB_OPEN=popover` (a real `screencapture -l` of the panel, shadow and all) alike.
        // Re-applied on a tick rather than set once, because the app's own refresh would otherwise
        // put the real numbers back between the seed and the shot.
        if ProcessInfo.processInfo.environment["CUB_QA_DEMODATA"] != nil {
            guard ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil else {
                fatalError("CUB_QA_DEMODATA drives the real app's state and must be run with CUB_SANDBOX set.")
            }
            let seedDemo: () -> Void = { [weak self] in
                guard let self else { return }
                // Stop the refresh loop first. Overwriting the snapshot is not enough on its own:
                // `liveTick` re-fetches, re-scans AND appends a real burn sample, and a tick landing
                // between the last seed and the shot put a spike of this machine's real traffic into
                // the published chart (the bar chart's ceiling moved between otherwise identical
                // runs, which is how it was caught). Nothing reschedules these once they are dead,
                // so the card holds the sample data still.
                self.liveTimer?.invalidate(); self.liveTimer = nil
                self.fullTimer?.invalidate(); self.fullTimer = nil
                // LiveActivity runs its OWN log-tailing timer, independent of liveTick, and it is
                // the one that publishes `rate`, `active` and `activeStreams` (real chat and project
                // names, read straight off this machine's session files). Left running it beat the
                // seed to the shot: the burn line read the operator's real tokens per minute, and an
                // idle moment turned the card's live indicator to "paused".
                self.liveActivity.stop()
                // The once-a-minute usage sampler too: it starts after this seed, so the first
                // re-seed tick stops it. It would append demo points to the chart series every
                // minute of a long QA run.
                self.usageTimer?.invalidate(); self.usageTimer = nil
                var s = UsageSnapshot()
                s.apiSession = WindowState(pct: 0.46, resetAt: Date().addingTimeInterval(4 * 3600 + 31 * 60))
                s.apiWeekly = WindowState(pct: 0.13, resetAt: Date().addingTimeInterval(3 * 86400 + 4 * 3600))
                s.apiOpus = WindowState(pct: 0.31, resetAt: nil)
                s.apiSonnet = WindowState(pct: 0.22, resetAt: nil)
                s.modelLimits = [ScopedLimit(label: "Fable", pct: 0.32,
                                             resetAt: Date().addingTimeInterval(3 * 86400),
                                             active: true, severity: "normal")]
                s.modelUsage = [ModelUse(label: "Fable", cost: 384, share: 0.40),
                                ModelUse(label: "Opus", cost: 288, share: 0.30),
                                ModelUse(label: "Sonnet", cost: 240, share: 0.25),
                                ModelUse(label: "Haiku", cost: 48, share: 0.05)]
                s.sessionFresh = 3_000_000; s.sessionCost = 112
                s.weeklyFresh = 29_000_000; s.weeklyCost = 960
                s.plan = "Max"
                s.liveUpdated = Date()
                self.engine.snapshot = s
                self.engine.records = StyleSheet.qaChartRecords()
                self.engine.apiSpend = APISpend()   // no developer-API line, whatever this Mac has
                self.engine.ready = true
                self.liveActivity.seedForPreview(
                    history: [0.05, 0.12, 0.08, 0.22, 0.18, 0.4, 0.32, 0.55,
                              0.6, 0.5, 0.78, 0.7, 0.62, 0.84, 0.7, 0.9],
                    rate: 14_000, active: true)
            }
            // The sample account is a live-mode account, and Settings > General shows that switch.
            // It used to come out "on" only because the owner's own files made the wiped suite
            // look like an existing install; a QA run no longer inherits that (see AppSettings), so
            // the demo says it outright. No request follows: a sandboxed fetch is refused.
            // CUB_DEFAULTS still wins when a run sets usageAPI itself.
            if !(ProcessInfo.processInfo.environment["CUB_DEFAULTS"] ?? "").contains("usageAPI=") {
                settings.usageAPI = true
            }
            seedDemo()
            let tick = Timer(timeInterval: 0.1, repeats: true) { _ in seedDemo() }
            RunLoop.main.add(tick, forMode: .common)
        }

        // QA (CUB_SNAP_HOSTS=/dir): photograph BOTH live hosts and quit.
        //
        // The offscreen renderers draw DetailCard over a flat colour, deliberately: they exist to
        // force app STATES. They therefore cannot see anything about the card's real surface, which
        // is where the glass, the clip shape and the panel live, so every bug in that layer is
        // invisible to them. This goes through the panels' own view hierarchy instead. cacheDisplay
        // rather than screencapture, because screencapture returns a black frame whenever the
        // display happens to be locked, and a black frame is not evidence of anything.
        if let dir = ProcessInfo.processInfo.environment["CUB_SNAP_HOSTS"] {
            guard ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil else {
                fatalError("CUB_SNAP_HOSTS drives the real windows and must be run with CUB_SANDBOX set.")
            }
            // Open the menu card itself. The hook advertises that it photographs BOTH live hosts,
            // and it had no way to raise one: run on its own it printed `missing=menu` and wrote
            // only the floating card, so the host with the peak, the anchor and the ceiling was
            // the one host it never shot. Same 1.5s as the profiling path, and menuPinAlways keeps
            // it up for the rest of the run.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.menuPanel == nil else { return }
                self.togglePopover()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
                guard let self else { exit(1) }
                func shoot(_ panel: NSPanel?, _ name: String) {
                    guard let v = panel?.contentView,
                          let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else {
                        print("CUB_SNAP_HOSTS missing=\(name)"); return
                    }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    guard let png = rep.representation(using: .png, properties: [:]) else { return }
                    try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
                    print("CUB_SNAP_HOSTS wrote=\(name) size=\(Int(v.bounds.width))x\(Int(v.bounds.height))")
                }
                // CUB_NOTCHX=<pt> forces where the peak points, so the clamped case (a wide card
                // pushed back inside the screen, icon no longer above its middle) can be looked at
                // without dragging the real status item to the end of the menu bar.
                if let nx = ProcessInfo.processInfo.environment["CUB_NOTCHX"].flatMap(Double.init) {
                    self.menuAnchor.notchX = CGFloat(nx)
                }
                // A forced hover (CUB_QA_HOVER, see HoverCatcher) lands 0.4s after the chart's first
                // layout and is driven from inside the view, so the shot waits for it here rather
                // than photographing the card the instant it is asked to.
                let hoverDelay = ProcessInfo.processInfo.environment["CUB_QA_HOVER"] == nil ? 0.0 : 1.5
                DispatchQueue.main.asyncAfter(deadline: .now() + hoverDelay) {
                    shoot(self.menuPanel, "menu")
                    shoot(self.floatingPanel, "float")
                    // The About window too, KEY and active, because the thing worth looking at
                    // there is whether a control has taken first responder and drawn a focus ring.
                    // An offscreen ImageRenderer pass cannot answer that: it has no window and no
                    // responder chain, so it shows no ring whether or not the bug is present.
                    self.showAbout()
                    // WAIT for key rather than assume it after a fixed delay. A window that is not
                    // key draws no focus ring whether or not the bug is present, so a shot taken
                    // before it became key answers the question with the wrong picture and says
                    // nothing about which. Polled for about a second, activating once, and the key
                    // state it actually captured under is printed beside the file.
                    var tries = 0
                    func shootAbout() {
                        if self.aboutWindow?.isKeyWindow != true, tries < 10 {
                            if tries == 0 {
                                self.aboutWindow?.makeKeyAndOrderFront(nil)
                                NSApp.activate(ignoringOtherApps: true)
                            }
                            tries += 1
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { shootAbout() }
                            return
                        }
                        if let v = self.aboutWindow?.contentView,
                           let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                            v.cacheDisplay(in: v.bounds, to: rep)
                            if let png = rep.representation(using: .png, properties: [:]) {
                                try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("about.png"))
                                print("CUB_SNAP_HOSTS wrote=about key=\(self.aboutWindow?.isKeyWindow == true) "
                                      + "waited=\(tries * 100)ms")
                            }
                        }
                        fflush(stdout)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { shootAbout() }
                }
            }
        }

        // QA (CUB_QA_SHADOW=1, sandbox only): change one setting that redraws the card's OUTLINE, so
        // the settings call site can be seen firing. The window shadow is drawn outside the view
        // tree and no in-process capture contains it, so "the shadow is right" is not a thing a
        // screenshot can answer; that each call site fires when it should is.
        if Self.shadowLog, ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                guard let self else { return }
                self.settings.glassCornerRadius += 1
            }
        }

        if ProcessInfo.processInfo.environment["CUB_QA_FLOATPIN"] != nil {
            // This hook drives a simulated resize by WRITING settings, so it must never run against
            // the owner's real defaults: it would leave the card at whatever width the simulation
            // stopped at. CUB_SANDBOX is what routes settings to a throwaway suite, so require it.
            guard ProcessInfo.processInfo.environment["CUB_SANDBOX"] != nil else {
                fatalError("CUB_QA_FLOATPIN writes settings and must be run with CUB_SANDBOX set.")
            }
            // Marker file so a headless runner can tell "survived" from "died" without parsing
            // stdout. Defaults under the app's own config dir; CUB_QA_FLOATPIN_OUT overrides it.
            let markPath = ProcessInfo.processInfo.environment["CUB_QA_FLOATPIN_OUT"]
                ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(".config/burndown/floatpin.state").path
            let mark: (String) -> Void = { try? Data($0.utf8).write(to: URL(fileURLWithPath: markPath)) }
            mark("armed")
            // WAIT for the host, do not assume it at a fixed moment. This used to fire once at
            // T+3s, read the panel, and return silently when it was nil: on the menu host that
            // raced CUB_OPEN_POPOVER's own opening, so a run that lost the race printed no
            // CUB_DRAGSIM line at all and simply sat there. That looked like a hang and was
            // recorded as an unexplained recurring flake for several sessions. It polls now, and
            // when the host genuinely never appears it says so on stdout rather than only in a
            // marker file nobody was reading.
            let onMenu = ProcessInfo.processInfo.environment["CUB_QA_FLOATPIN"] == "menu"
            func awaitHost(_ tries: Int, _ body: @escaping (NSPanel) -> Void) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self else { mark("no-panel"); return }
                    if let p = onMenu ? self.menuPanel : self.floatingPanel { body(p); return }
                    if tries <= 0 {
                        mark("no-panel")
                        print("CUB_DRAGSIM host=\(onMenu ? "menu" : "float") ABORT=host-never-appeared"
                              + (onMenu ? " (open it with CUB_OPEN_POPOVER=1)" : ""))
                        fflush(stdout)
                        return
                    }
                    awaitHost(tries - 1, body)
                }
            }
            awaitHost(48) { panel in   // up to 12s, well past the 1.5s the menu host opens at
                // Enter the gesture through the SAME calls the grip makes, or the sim measures a
                // path the app does not have: the floating host's frame-autosave suspension lives
                // in floatingResize, and timing it without that is timing different code.
                if onMenu { self.menuResizePin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY) }
                else { self.floatingResize(true) }
                // Mirror a REAL drag: geometry stays in memory for the gesture (no defaults write
                // and no menu bar repaint per step) and the charts freeze at the start geometry,
                // committed once at the end. Same call the grip's `began` makes.
                self.settings.beginCardResize()
                let pin = NSPoint(x: panel.frame.minX, y: panel.frame.maxY)
                // Press, THEN move. A real grip drag gets its `began` on mouse-down and its first
                // cursor delta some time later, so the render that mouse-down causes is finished
                // before any movement is asked for. Starting the clock in the same breath as
                // `began` charged that render to the first moving frame and reported it as drag
                // lag, which is the harness measuring itself rather than the gesture.
                // No capture list: `self` is already held strongly by the closure this one sits in
                // (its own `guard let self`), and re-declaring it weak here was a compiler warning.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let t0 = Date()
                var ticks = 0, worstGap = 0.0, driftX = 0.0, driftY = 0.0
                // The two worst MOVING gaps and the steps they landed on. Two, because a single
                // worst number hides everything behind it, and this sim has one frame (the first
                // movement, which engages the freeze) that is legitimately dearer than the rest.
                var worstAt = 0, gap2 = 0.0, gap2At = 0
                var lastFire = Date()
                var w = CardResize.minWidth
                var b = 0.0
                // The deliberate stillness, so a headless run exercises settle-on-pause instead of
                // only ever measuring continuous movement. Held long enough to clear the 0.2s the
                // grip waits for, with room for the settle's own relayout to finish inside it.
                var pauseStart: Date? = nil
                var pausedFor = 0.0
                var inPause = false
                var settleGap = 0.0
                var settles = 0
                var settleWork: DispatchWorkItem? = nil
                var shotPause = false
                var shotEarly = false
                // CUB_QA_FLOATPIN_SHOT=/dir writes the card mid-movement, mid-pause and after
                // release. Through the VIEW, not screencapture: this is a change to how a resize
                // looks, so it has to be looked at, and screencapture returns a black frame
                // whenever the display happens to be locked. cacheDisplay does not care.
                let shotDir = ProcessInfo.processInfo.environment["CUB_QA_FLOATPIN_SHOT"]
                func shoot(_ name: String) {
                    guard let dir = shotDir, let v = panel.contentView,
                          let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
                    v.cacheDisplay(in: v.bounds, to: rep)
                    guard let png = rep.representation(using: .png, properties: [:]) else { return }
                    try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
                }
                // Arm the settle exactly the way MenuCard's grip does, on every step, so the sim
                // measures the app's own timing rather than a second implementation of it.
                var armSettle: () -> Void = {}
                armSettle = {
                    settleWork?.cancel()
                    let work = DispatchWorkItem { if self.settings.settleCardResize() { settles += 1 } }
                    settleWork = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
                }
                Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { t in
                    let nowT = Date()
                    // Every gap is attributed to the state the PREVIOUS tick left the sim in, so the
                    // stall that a moving frame caused can never be filed under the pause.
                    let gap = nowT.timeIntervalSince(lastFire)
                    if inPause { settleGap = max(settleGap, gap) }
                    else if gap > worstGap { gap2 = worstGap; gap2At = worstAt; worstGap = gap; worstAt = ticks }
                    else if gap > gap2 { gap2 = gap; gap2At = ticks }
                    lastFire = nowT
                    // Drift of the pinned corner, the thing the re-pin exists to hold still.
                    driftX = max(driftX, abs(panel.frame.minX - pin.x))
                    driftY = max(driftY, abs(panel.frame.maxY - pin.y))
                    if ticks == 20, pauseStart == nil { pauseStart = nowT; inPause = true }
                    if let ps = pauseStart, nowT.timeIntervalSince(ps) < 0.45 {
                        pausedFor = nowT.timeIntervalSince(ps)   // dead time, subtracted from elapsed
                        // Both ends of the pause, at IDENTICAL geometry: early, before the 0.2s
                        // stillness has elapsed, the card is still the stretched transform; late,
                        // after the settle's relayout has landed, it is the true layout. Same width,
                        // same height, so any difference between the two frames is the settle.
                        if pausedFor > 0.05 && !shotEarly { shotEarly = true; shoot("2a-paused-stretched") }
                        if pausedFor > 0.40 && !shotPause { shotPause = true; shoot("2b-paused-settled") }
                        return                                   // hold the geometry: no step, no re-arm
                    }
                    inPause = false
                    ticks += 1
                    w += 3; b += 2
                    if w > 380 {
                        t.invalidate()
                        settleWork?.cancel()   // a settle must never land after the release
                        // Release through the app's OWN end-of-gesture path, not a second
                        // implementation of it, so the drag-end shadow refresh is exercised.
                        if onMenu {
                            self.menuResizePin = nil
                            self.settings.commitCardGeometry()
                        } else {
                            self.floatingResizeEnded()
                        }
                        // Deliberate dead time is not the card being slow, so it comes out of
                        // elapsed. It is printed too: a number nobody can check is not evidence.
                        let ms = (Date().timeIntervalSince(t0) - pausedFor) * 1000
                        let ideal = Double(ticks) * 1000.0 / 60.0
                        // The verdict a human cares about: did the 60Hz sim keep 60Hz while it was
                        // actually moving, and did the pinned corner hold. worstGap is the longest
                        // stall between two MOVING frames; settleGap is the longest one inside the
                        // pause, which is where the settle's full-detail relayout lands.
                        print("CUB_DRAGSIM host=\(onMenu ? "menu" : "float") ticks=\(ticks) "
                              + "elapsed=\(Int(ms))ms ideal=\(Int(ideal))ms "
                              + "worstGap=\(Int(worstGap * 1000))ms@\(worstAt) gap2=\(Int(gap2 * 1000))ms@\(gap2At) "
                              + "settleGap=\(Int(settleGap * 1000))ms "
                              + "paused=\(Int(pausedFor * 1000))ms "
                              + "driftX=\(Int(driftX)) driftY=\(Int(driftY))")
                        print("CUB_SETTLE count=\(settles)")
                        fflush(stdout)
                        // After the release the card has had its one full-detail relayout.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { shoot("4-released") }
                        mark("survived")
                        return
                    }
                    // Both axes, like a real diagonal drag: width reflows, boost changes HEIGHT
                    // (the natH preference -> outer frame path, which a width-only sim missed).
                    self.settings.cardWidth = w
                    self.settings.cardChartBoost = min(CardResize.maxBoost, b)
                    armSettle()
                    if ticks == 12 { shoot("1-moving-stretched") }
                    if ticks == 30 { shoot("3-moving-after-settle") }
                }
                }
            }
        }

        engine.usageEnabled = settings.usageAPI   // honor the opt-in gate before any live fetch
        engine.recordDays = settings.deepestChartDays   // depth follows the greediest chart on the card
        UsageEngine.cliBootstrapAllowed = settings.borrowCLI   // consent gate for the CLI credential
        // Sign-in/out lifecycle: completing OAuth counts as opting in to live usage; signing out
        // revokes both the live opt-in and the CLI-borrow consent, so it sticks.
        NotificationCenter.default.addObserver(forName: .burndownDidSignIn, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if !self.settings.usageAPI { self.settings.usageAPI = true }
        }
        NotificationCenter.default.addObserver(forName: .burndownDidSignOut, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.settings.usageAPI { self.settings.usageAPI = false }
            if self.settings.borrowCLI { self.settings.borrowCLI = false }
        }
        // QA: CUB_UPDATE_NOW=1 forces a foreground check + install and narrates each state, so
        // run-update-e2e.sh can verify the whole download/verify/swap path against a real release.
        if ProcessInfo.processInfo.environment["CUB_UPDATE_NOW"] != nil {
            print("E2E current=\(kAppVersion) dev=\(Updater.shared.isDevBuild)")
            Updater.shared.$state
                .removeDuplicates()
                .sink { st in print("E2E state=\(st)"); fflush(stdout) }
                .store(in: &cancellables)
            Updater.shared.check {
                if case .available = Updater.shared.state { Updater.shared.downloadAndInstall() }
                else { print("E2E no-update-available"); fflush(stdout); exit(3) }
            }
        }

        // Updates: one quiet check a few seconds after launch (if enabled and due), then the
        // 10-minute housekeeping timer re-tests the chosen interval. Never on a dev checkout.
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self else { return }
            Updater.shared.checkInBackgroundIfDue(enabled: self.settings.autoUpdateCheck,
                                                  cadence: self.settings.updateCadence, atLaunch: true)
        }
        // What to DO about a version once one is found: announce it once, or install it quietly.
        // Watching the updater's own state rather than hooking the check means this fires however
        // the update was discovered, including a manual "Check now".
        Updater.shared.$state
            .receive(on: RunLoop.main)
            .sink { [weak self] st in
                guard let self, case .available(let rel) = st else { return }
                self.handleAvailableUpdate(rel)
            }
            .store(in: &cancellables)
        // First run: the welcome tour introduces the app and hosts the connect choices.
        if !settings.onboarded {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.showWelcome() }
        }
        NotificationCenter.default.addObserver(forName: .showWelcomeTour, object: nil, queue: .main) { [weak self] _ in
            self?.showWelcome()
        }
        NotificationCenter.default.addObserver(forName: .showBundledDoc, object: nil, queue: .main) { [weak self] n in
            guard let name = n.userInfo?["name"] as? String else { return }
            self?.showBundledDoc(name, title: n.userInfo?["title"] as? String ?? kAppName)
        }
        engine.fullScan()
        engine.fetchLive()
        engine.refreshAPISpend()   // developer-API spend, if an Admin key was saved
        engine.logPlanFields()
        engine.publishAccount()
        refreshInstalledGauge()
        liveActivity.start()
        rescheduleTimers()
        startUsageSampler()
        syncFloating()   // restore the on-screen monitor if it was left open
        // QA only: open a window on launch so the window-activation fix can be verified headlessly.
        if let o = ProcessInfo.processInfo.environment["CUB_OPEN"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self else { return }
                switch o {
                case "account":  self.showAccount()
                case "insights": self.showInsights()
                case "popover":  self.togglePopover()
                case "doc-notes":   self.showBundledDoc("RELEASE_NOTES", title: "What's new")
                case "doc-privacy": self.showBundledDoc("PRIVACY", title: "Privacy")
                default:         self.openSettings()
                }
                let w = (o == "account") ? self.accountWindow
                      : (o == "insights") ? self.insightsWindow
                      : (o == "popover") ? self.menuPanel
                      : (o.hasPrefix("doc-")) ? self.docWindow
                      : self.settingsWindow
                // CUB_TALL=<points> grows the window for documentation captures, so a long
                // settings pane can be photographed whole instead of scrolled.
                if let t = ProcessInfo.processInfo.environment["CUB_TALL"], let h = Double(t) {
                    w?.setContentSize(NSSize(width: w?.contentView?.frame.width ?? 660, height: h))
                }
                if ProcessInfo.processInfo.environment["CUB_ONSCREEN"] == nil {
                    w?.setFrameOrigin(NSPoint(x: -4000, y: 300))   // QA: render off the user's screen
                }
                // Photograph an INACTIVE window, every time. Opening a window activates the app and
                // makes the window key, and whether that lands before the capture was a race: a key
                // window is drawn with a red close button and a blue focus ring, so the same command
                // gave two different pictures. Here the app is sent to the background, the window
                // gives up key and keyboard focus, and CUB_WINID is printed only once that state has
                // held for a few checks in a row. A late activation is undone the same way, so it
                // cannot slip in between the id and the capture. QA only: openSettings() itself is
                // unchanged. The menu card (popover) is left alone: it has no title bar or focus
                // ring, and it is built to close when it stops being key.
                // CUB_ONSCREEN means someone is going to look at the window and click in it, so it
                // has to be allowed to become key: with the calming on, a menu could not be opened.
                let interactive = ProcessInfo.processInfo.environment["CUB_ONSCREEN"] != nil
                let calm: () -> Void = {
                    guard o != "popover", !interactive else { return }
                    if NSApp.isActive { NSApp.deactivate() }
                    w?.makeFirstResponder(nil)
                    if w?.isKeyWindow == true { w?.resignKey() }
                }
                if o != "popover" {
                    _ = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                               object: nil, queue: .main) { _ in calm() }
                }
                var steady = 0, tries = 0
                func waitThenPrint() {
                    calm()
                    let settled = o == "popover" || interactive || (!NSApp.isActive && w?.isKeyWindow != true)
                    steady = settled ? steady + 1 : 0
                    tries += 1
                    // Three calm checks 0.1 s apart, or give up after 5 s and print anyway with the
                    // measured state, so the script can refuse the shot instead of hanging.
                    if steady < 3 && tries < 50 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitThenPrint() }
                        return
                    }
                    if let n = w?.windowNumber {
                        print("CUB_WINID=\(n) key=\(w?.isKeyWindow == true ? 1 : 0) active=\(NSApp.isActive ? 1 : 0)")
                        fflush(stdout)
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { waitThenPrint() }
            }
        }
        // Show/hide the docked edge widget the instant Claude Desktop activates/deactivates.
        let wc = NSWorkspace.shared.notificationCenter
        wc.addObserver(self, selector: #selector(claudeActivationChanged),
                       name: NSWorkspace.didActivateApplicationNotification, object: nil)
        wc.addObserver(self, selector: #selector(claudeActivationChanged),
                       name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
        syncEdgeDock()   // start the edge-dock widget if it was left enabled
        syncTideLine()   // restore the screen-edge tide line if it was left enabled
        // Rebuild tide overlays when displays are added/removed/resized or rearranged.
        NotificationCenter.default.addObserver(self, selector: #selector(tideScreensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        // Chart gear → open Settings on the Charts & Data tab.
        NotificationCenter.default.addObserver(forName: .openChartSettings, object: nil, queue: .main) { [weak self] _ in
            self?.settings.pendingTab = "data"; self?.openSettings()
        }
        NotificationCenter.default.addObserver(forName: .fireTestAlert, object: nil, queue: .main) { [weak self] _ in
            notifLog("observer: fireTestAlert received")
            self?.alerts.fireTest(soundName: self?.settings.alertSoundName ?? "")
        }
        // Settings "Wink now": fire one immediately so a long cadence isn't a minute of waiting.
        NotificationCenter.default.addObserver(forName: .beaconWinkNow, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.beaconClock.fireNow(at: self.animPhase, length: self.settings.beaconLength)
            self.ensureAnimating()
        }
    }

    // Register the Snooze / Open buttons that appear on every Burndown alert banner.
    private func registerNotificationCategory() {
        let snooze = UNNotificationAction(identifier: UsageAlerts.actionSnooze, title: "Snooze 15 min", options: [])
        let open = UNNotificationAction(identifier: UsageAlerts.actionOpen, title: "Open Burndown", options: [.foreground])
        let cat = UNNotificationCategory(identifier: UsageAlerts.category, actions: [snooze, open],
                                         intentIdentifiers: [], options: [])
        let notes = UNNotificationAction(identifier: UsageAlerts.actionUpdateNotes, title: "What's new",
                                         options: [.foreground])
        let install = UNNotificationAction(identifier: UsageAlerts.actionUpdateInstall, title: "Install now",
                                           options: [.foreground])
        let updateCat = UNNotificationCategory(identifier: UsageAlerts.updateCategory, actions: [notes, install],
                                               intentIdentifiers: [], options: [])
        // BOTH categories in one call. setNotificationCategories REPLACES the whole set, so
        // registering the update category on its own would silently unregister Snooze and Open on
        // every usage alert.
        UNUserNotificationCenter.current().setNotificationCategories([cat, updateCat])
    }

    // MARK: - Edge dock (a small widget glued to a side of the Claude Desktop window)

    @objc private func claudeActivationChanged(_ n: Notification) { setupAXTracking(); retuneEdgeTimer(); updateEdgeDock() }

    // While docking is enabled, run a steady tracker. The widget shows itself only when a Claude
    // Desktop window is actually visible on a display (decided in updateEdgeDock) and follows it.
    // No longer gated on Claude being frontmost, which made it feel like it never appeared.
    private func syncEdgeDock() {
        guard settings.dockEdge != .off else {
            edgeTimer?.invalidate(); edgeTimer = nil; edgeTimerInterval = 0
            // Released, not merely hidden. Ordering the panel out left the whole widget alive with
            // its SwiftUI content still subscribed to the engine, so a companion the user had
            // switched OFF went on re-rendering for the rest of the session, invisibly.
            edgePanel?.orderOut(nil)
            edgePanel?.contentView = nil
            edgePanel = nil
            teardownAX()
            return
        }
        setupAXTracking()   // upgrade to instant, event-driven tracking if Accessibility is granted
        retuneEdgeTimer()
        updateEdgeDock()
    }

    /// The poll is the FALLBACK, not the engine: 60fps only while AX event delivery is absent.
    /// Once the observer is live it drops to a 2s reconcile that catches what AX cannot see
    /// (silent observer death, Claude quitting, display reconfiguration). Polling at 60Hz on top
    /// of working AX events re-derived the same frame sixty times a second for nothing.
    private func retuneEdgeTimer() {
        guard settings.dockEdge != .off else { return }
        // 60fps is the fallback for tracking a window that is MOVING. With no Claude running there
        // is no window to track, and the observer is absent for that reason rather than because
        // permission was refused, so the app would spin a core sixty times a second to re-derive
        // "still not there". A slow reconcile finds it again the moment it launches.
        let claudeRunning = NSRunningApplication
            .runningApplications(withBundleIdentifier: claudeBundleID).contains { !$0.isTerminated }
        let want: TimeInterval = axObserver != nil ? 2.0 : (claudeRunning ? 1.0 / 60.0 : 1.0)
        guard edgeTimerInterval != want || edgeTimer == nil else { return }
        edgeTimer?.invalidate()
        let t = Timer(timeInterval: want, repeats: true) { [weak self] _ in self?.updateEdgeDock() }
        RunLoop.main.add(t, forMode: .common); edgeTimer = t; edgeTimerInterval = want
    }

    // Event-driven window tracking: when the user has granted Accessibility, observe Claude's
    // window-moved / resized events and reposition the widget the instant they fire (zero lag).
    // If permission is absent we never create the observer, so behavior is exactly the 60fps timer.
    private func setupAXTracking() {
        guard settings.dockEdge != .off,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundleID).first(where: { !$0.isTerminated })
        else { return }
        let pid = app.processIdentifier
        if axObserver != nil && axPID == pid { return }   // already observing this Claude instance
        teardownAX()
        guard AXIsProcessTrusted() else {
            if !axPrompted {   // ask once; macOS opens System Settings > Privacy > Accessibility
                axPrompted = true
                _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary)
            }
            return   // fall back to the 60fps timer until granted
        }
        // Synchronous callback on the main run loop (no dispatch hop = no added latency).
        let cb: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(refcon).takeUnretainedValue()
            // Focus moved to a different window, so the move and resize notifications have to
            // follow it. They were attached to whichever window happened to be focused when
            // tracking started and never moved again, so opening a second Claude window silently
            // dropped back to the 2 second reconcile: the widget lagged behind that window for the
            // rest of the session, and it looked like the Accessibility permission had failed.
            let name = notification as String
            if name == kAXFocusedWindowChangedNotification || name == kAXMainWindowChangedNotification
                || name == kAXApplicationActivatedNotification {
                me.subscribeFocusedWindow()
            }
            me.updateEdgeDock()
        }
        var obs: AXObserver?
        guard AXObserverCreate(pid, cb, &obs) == .success, let observer = obs else { return }
        let appEl = AXUIElementCreateApplication(pid)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // App-level: re-resolve which window to follow on focus / activation changes.
        for n in [kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXApplicationActivatedNotification] {
            AXObserverAddNotification(observer, appEl, n as CFString, refcon)
        }
        // THE fix: add to .commonModes. With .defaultMode, AX notifications are queued (not
        // delivered) during a live window drag (event-tracking run-loop mode) → that was the lag.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        axObserver = observer; axPID = pid
        subscribeFocusedWindow()   // window-level move/resize, re-bound whenever focus moves
    }

    /// Point the window-level move and resize notifications at whichever Claude window has focus
    /// now, dropping the previous one. Called at setup and again on every focus change.
    private func subscribeFocusedWindow() {
        guard let observer = axObserver, axPID != 0 else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        if let old = axWindowEl {
            AXObserverRemoveNotification(observer, old, kAXWindowMovedNotification as CFString)
            AXObserverRemoveNotification(observer, old, kAXWindowResizedNotification as CFString)
            axWindowEl = nil
        }
        let appEl = AXUIElementCreateApplication(axPID)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let we = winRef, CFGetTypeID(we) == AXUIElementGetTypeID() else { return }
        let winEl = we as! AXUIElement   // safe: typeID checked above
        AXObserverAddNotification(observer, winEl, kAXWindowMovedNotification as CFString, refcon)
        AXObserverAddNotification(observer, winEl, kAXWindowResizedNotification as CFString, refcon)
        axWindowEl = winEl
    }
    private func teardownAX() {
        if let o = axObserver {
            if let w = axWindowEl {
                AXObserverRemoveNotification(o, w, kAXWindowMovedNotification as CFString)
                AXObserverRemoveNotification(o, w, kAXWindowResizedNotification as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)   // must match the add mode
        }
        axObserver = nil; axPID = 0; axWindowEl = nil
    }

    // MARK: - Tide line: a luminous filament hugging a chosen screen edge, on EVERY
    // screen. It spans the full edge; the bright segment = REMAINING session budget (recedes as you
    // drain), warming with burn rate and reddening near the cap. Rebuilds when displays change.
    private func syncTideLine() {
        if settings.tideLine { rebuildTidePanels() }
        else { clearTidePanels() }
        updateTidePeek()
        ensureAnimating()   // the tide breath is driven by the shared animator (starts/stops it)
    }

    private func clearTidePanels() {
        for p in tidePanels { p.orderOut(nil) }
        tidePanels.removeAll()
    }

    private func makeTidePanel() -> NSPanel {
        let view = TideLineView(frame: NSRect(x: 0, y: 0, width: 100, height: kTideThick))
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = view
        panel.isFloatingPanel = true
        // Above the menu bar so the TOP edge sits flush at the very top of the screen, not under the bar.
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true                       // pure overlay, never steals clicks
        return panel
    }

    // Frame flush to the given edge of a screen. `length` spans a centered fraction of the edge.
    private func tideFrame(_ edge: DockEdge, _ f: NSRect, length: CGFloat = 1) -> NSRect {
        let t = kTideThick, len = max(0.4, min(1, length))
        switch edge {
        case .top:    let w = f.width * len;  return NSRect(x: f.midX - w / 2, y: f.maxY - t, width: w, height: t)
        case .bottom: let w = f.width * len;  return NSRect(x: f.midX - w / 2, y: f.minY, width: w, height: t)
        case .left:   let h = f.height * len; return NSRect(x: f.minX, y: f.midY - h / 2, width: t, height: h)
        case .right:  let h = f.height * len; return NSRect(x: f.maxX - t, y: f.midY - h / 2, width: t, height: h)
        case .off:    return .zero
        }
    }

    /// Displays picker: which screens carry the Ember Line.
    private func tideShows(_ screen: NSScreen) -> Bool {
        switch settings.tideDisplays {
        case .all:    return true
        case .main:   return screen == NSScreen.main
        case .claude:
            guard let r = claudeDockWindowRect(bundleID: claudeBundleID) else { return screen == NSScreen.main }
            return NSPointInRect(NSPoint(x: r.midX, y: r.midY), screen.frame)
        }
    }

    // (Re)create exactly one overlay per screen. Called on enable, edge change, and display changes.
    private func rebuildTidePanels() {
        clearTidePanels()
        guard settings.tideLine, settings.tideEdge != .off else { return }
        for _ in NSScreen.screens { tidePanels.append(makeTidePanel()) }
        updateTideLine()
        for p in tidePanels { p.orderFront(nil) }
    }

    private func updateTideLine() {
        guard settings.tideLine, settings.tideEdge != .off else { clearTidePanels(); return }
        let screens = NSScreen.screens
        if tidePanels.count != screens.count { rebuildTidePanels(); return }   // display set changed
        let edge = settings.tideEdge
        let s = engine.snapshot
        // The primary gauge: the session, or the week on a plan that has no session limit.
        let rem = CGFloat(max(0, 1 - s.primaryPct))
        let heat = CGFloat(liveActivity.active ? max(0, min(1, liveActivity.norm)) : 0)
        let red = CGFloat(s.primaryOver ? 1 : max(0, (min(1, s.primaryPct) - 0.85) / 0.15))
        for (i, screen) in screens.enumerated() {
            let panel = tidePanels[i]
            panel.setFrame(tideFrame(edge, screen.frame, length: CGFloat(settings.tideLength)), display: false)
            panel.alphaValue = tideShows(screen) ? CGFloat(settings.tideOpacity) : 0   // displays + transparency
            if let v = panel.contentView as? TideLineView {
                v.horizontal = edge.horizontal
                v.edge = edge
                v.style = settings.tideStyle
                v.flames = settings.tideFlames
                v.glowMul = CGFloat(settings.tideGlow)
                v.thickness = settings.tideThickness.points
                v.sparkRate = settings.tideSparks.rate
                v.smoke = settings.tideSmoke
                v.remaining = rem; v.heat = heat; v.redline = red
                // All elements share phase EXCEPT the tide line, which lags 0.25 phase
                // as a deliberate echo. This is the only sanctioned offset in the product.
                v.phase = animPhase - 0.25 * burnClock.period
                v.clockPeriod = burnClock.period
                v.sessionCol = NSColor(Palette.of(.dark).session)   // emissive-token rule: DARK role values
                v.overCol = NSColor(Palette.of(.dark).overLimit)
                v.needsDisplay = true
            }
        }
    }

    // Displays added / removed / resized (or resolution/arrangement change) → rebuild every overlay.
    @objc private func tideScreensChanged() {
        if settings.tideLine { rebuildTidePanels() }
    }

    // Peek readout: install/remove the global hover monitor based on the setting.
    func updateTidePeek() {
        let want = settings.tideLine && settings.tidePeek && settings.tideEdge != .off
        if want, tidePeekMonitor == nil {
            tidePeekMonitor = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
                self?.tidePeekTick()
            }
        } else if !want, let m = tidePeekMonitor {
            NSEvent.removeMonitor(m); tidePeekMonitor = nil
            tidePeekPanel?.orderOut(nil)
        }
    }

    private func tidePeekTick() {
        let edge = settings.tideEdge
        guard edge != .off else { tidePeekPanel?.orderOut(nil); return }
        let mouse = NSEvent.mouseLocation                    // global, bottom-left origin
        guard let screen = NSScreen.screens.first(where: { NSPointInRect(mouse, $0.frame) }), tideShows(screen) else {
            tidePeekPanel?.orderOut(nil); return
        }
        let f = screen.frame, band: CGFloat = 14
        let near: Bool
        switch edge {
        case .top:    near = mouse.y >= f.maxY - band
        case .bottom: near = mouse.y <= f.minY + band
        case .left:   near = mouse.x <= f.minX + band
        case .right:  near = mouse.x >= f.maxX - band
        case .off:    near = false
        }
        guard near else { tidePeekPanel?.orderOut(nil); return }
        let s = engine.snapshot
        let pct = Int(((1 - min(1, s.primaryPct)) * 100).rounded())
        let left = s.primaryResetAt.map { weekLeftString($0) } ?? "--"
        showTidePeek("\(pct)% left · \(left)", at: mouse, edge: edge, screen: screen)
    }

    private func showTidePeek(_ text: String, at mouse: NSPoint, edge: DockEdge, screen: NSScreen) {
        let panel: NSPanel
        if let p = tidePeekPanel { panel = p }
        else {
            panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 160, height: 22),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.isFloatingPanel = true; panel.level = .statusBar; panel.hasShadow = true
            panel.backgroundColor = .clear; panel.isOpaque = false; panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            tidePeekPanel = panel
        }
        // The hosting view is built ONCE and its text updated after that. This ran on a global
        // mouse-moved monitor, so every pointer movement anywhere on the machine tore down a whole
        // SwiftUI hosting hierarchy and stood up another one, purely to change two numbers inside
        // it. Reusing the view is what makes this cheap enough to hang off a global monitor at all.
        let host: NSHostingView<TidePeekView>
        if let existing = panel.contentView as? NSHostingView<TidePeekView> {
            host = existing
            if host.rootView.text != text { host.rootView = TidePeekView(text: text) }
        } else {
            host = NSHostingView(rootView: TidePeekView(text: text))
            host.frame = NSRect(x: 0, y: 0, width: 168, height: 24)
            panel.contentView = host
        }
        let w: CGFloat = 168, h: CGFloat = 24, pad: CGFloat = 8
        var x = mouse.x - w / 2, y = mouse.y
        switch edge {
        case .top:    y = screen.frame.maxY - h - pad - kTideThick
        case .bottom: y = screen.frame.minY + pad + kTideThick
        case .left:   x = screen.frame.minX + pad + kTideThick; y = mouse.y - h / 2
        case .right:  x = screen.frame.maxX - w - pad - kTideThick; y = mouse.y - h / 2
        case .off:    break
        }
        x = max(screen.frame.minX + 4, min(screen.frame.maxX - w - 4, x))
        panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        panel.orderFront(nil)
    }

    private func ensureEdgePanel() -> NSPanel {
        if let p = edgePanel { return p }
        edgeState.onRescan = { [weak self] in self?.updateEdgeDock() }
        let host = NSHostingController(rootView: EdgeDockView(engine: engine, settings: settings, edgeState: edgeState))
        host.sizingOptions = [.preferredContentSize]   // panel hugs the widget (resizes when orientation changes)
        let panel = NSPanel(contentViewController: host)
        panel.styleMask = [.borderless, .nonactivatingPanel]
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)  // sit above Claude's own window level
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                 // the SwiftUI card draws its own shadow
        panel.ignoresMouseEvents = false        // receive drags so the user can slide it along the edge
        panel.isMovableByWindowBackground = true
        panel.delegate = self                   // windowDidMove → recompute the along-edge offset
        panel.appearance = themeAppearance()
        panel.alphaValue = settings.windowOpacity
        edgePanel = panel
        return panel
    }

    private func onAnyScreen(_ rect: NSRect) -> Bool {
        let c = NSPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.contains { $0.frame.contains(c) }
    }

    // The Claude Desktop window we should dock to, in AppKit coords (or nil). Delegates to a
    // file-scope helper that prefers the most on-screen window (never a remembered off-screen one).
    private func claudeWindowRect() -> NSRect? { claudeDockWindowRect(bundleID: claudeBundleID) }

    private func updateEdgeDock() {
        guard settings.dockEdge != .off else { edgePanel?.orderOut(nil); return }
        guard let win = claudeWindowRect() else {
            // Lost state: if Claude is running but its window can't be found, show the
            // "not found / click to re-scan" plaque at the last position rather than vanishing.
            // If Claude is not running at all, hide entirely.
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundleID).contains { !$0.isTerminated }
            if running {
                edgeState.lost = true
                let panel = ensureEdgePanel()
                // The remembered origin can belong to a display that has since been unplugged, and
                // an unreachable plaque saying "click to re-scan" is worse than no plaque: the one
                // affordance for fixing the situation sits where the pointer cannot go.
                let remembered = NSRect(origin: lastEdgeOrigin, size: panel.frame.size)
                let onAScreen = lastEdgeOrigin != .zero
                    && NSScreen.screens.contains { $0.visibleFrame.intersects(remembered) }
                if onAScreen { panel.setFrameOrigin(lastEdgeOrigin) }
                else if let sc = NSScreen.main { panel.setFrameOrigin(NSPoint(x: sc.frame.midX - 80, y: sc.frame.midY)) }
                if !panel.isVisible { panel.orderFront(nil) }
            } else {
                edgePanel?.orderOut(nil)
            }
            return
        }
        edgeState.lost = false
        let panel = ensureEdgePanel()
        if !panel.isVisible { panel.orderFront(nil) }
        if settings.dockLocked { return }   // locked, so stay where the user placed it
        // While the user is hand-dragging it, leave it where they put it; resume tracking shortly after.
        if edgeDragging {
            if Date().timeIntervalSince(edgeDragAt) > 0.35 { edgeDragging = false } else { return }
        }
        let placed = clampToScreen(edgeFrame(for: win, panel.frame.size), near: edgeAnchor(for: win))
        lastEdgeOrigin = placed.origin          // record BEFORE moving so windowDidMove ignores our own move
        panel.setFrameOrigin(placed.origin)
    }

    // Where the widget should sit, honoring inside/outside and the along-edge offset (0..1).
    private func edgeFrame(for win: NSRect, _ size: NSSize) -> NSRect {
        let w = size.width, h = size.height, pad = kEdgePad
        let inside = settings.dockInside, px = settings.edgePx, fromEnd = settings.edgeFromEnd
        var origin = NSPoint.zero
        switch settings.dockEdge {
        case .right, .left:
            let x: CGFloat = (settings.dockEdge == .right)
                ? (inside ? win.maxX - w + pad : win.maxX - pad)
                : (inside ? win.minX - pad : win.minX - w + pad)
            // Fixed point distance from the anchored corner so a window resize never moves it.
            let y: CGFloat = px < 0 ? (win.midY - h / 2)
                : (fromEnd ? win.minY + px : win.maxY - h - px)
            origin = NSPoint(x: x, y: y)
        case .top, .bottom:
            let y: CGFloat = (settings.dockEdge == .top)
                ? (inside ? win.maxY - h + pad : win.maxY - pad)
                : (inside ? win.minY - pad : win.minY - h + pad)
            let x: CGFloat = px < 0 ? (win.midX - w / 2)
                : (fromEnd ? win.maxX - w - px : win.minX + px)
            origin = NSPoint(x: x, y: y)
        case .off: break
        }
        return NSRect(origin: origin, size: size)
    }
    private func edgeAnchor(for win: NSRect) -> NSPoint {
        switch settings.dockEdge {
        case .right:  return NSPoint(x: win.maxX, y: win.midY)
        case .left:   return NSPoint(x: win.minX, y: win.midY)
        case .top:    return NSPoint(x: win.midX, y: win.maxY)
        case .bottom: return NSPoint(x: win.midX, y: win.minY)
        case .off:    return NSPoint(x: win.midX, y: win.midY)
        }
    }

    // User dragged the widget → convert its new position into an along-edge offset (0..1) and save.
    func windowDidMove(_ notification: Notification) {
        guard let panel = notification.object as? NSWindow, panel === edgePanel,
              let win = claudeWindowRect() else { return }
        let o = panel.frame.origin
        // Ignore our own programmatic moves (they match lastEdgeOrigin).
        if abs(o.x - lastEdgeOrigin.x) < 2 && abs(o.y - lastEdgeOrigin.y) < 2 { return }
        let w = panel.frame.width, h = panel.frame.height
        // Store a FIXED distance from whichever corner is nearer, so resizing the window keeps it put.
        if settings.dockEdge.horizontal {
            let fromLeft = o.x - win.minX, fromRight = win.maxX - (o.x + w)
            if fromRight < fromLeft { settings.edgeFromEnd = true;  settings.edgePx = max(0, fromRight) }
            else                    { settings.edgeFromEnd = false; settings.edgePx = max(0, fromLeft) }
        } else {
            let fromBottom = o.y - win.minY, fromTop = win.maxY - (o.y + h)
            if fromBottom < fromTop { settings.edgeFromEnd = true;  settings.edgePx = max(0, fromBottom) }
            else                    { settings.edgeFromEnd = false; settings.edgePx = max(0, fromTop) }
        }
        edgeDragging = true; edgeDragAt = Date()
    }

    // A coarse, refresh-independent sampler that records the session % once a minute,
    // so the Usage chart builds a clean ~1/60s, 6-hour curve no matter how fast or slow
    // the live refresh runs. (recordUsage self-throttles, so this never over-samples.)
    private func startUsageSampler() {
        liveActivity.recordUsage(session: engine.snapshot.recordedSessionPct, weekly: engine.snapshot.weeklyPct)   // seed an immediate point
        let t = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.liveActivity.recordUsage(session: self.engine.snapshot.recordedSessionPct, weekly: self.engine.snapshot.weeklyPct)
            self.engine.liveBurnPerMin = self.liveActivity.rate
        }
        RunLoop.main.add(t, forMode: .common); usageTimer = t
    }

    // MARK: - Floating "always on screen" monitor (same card as the popover)

    private func syncFloating() {
        if settings.floatingShown {
            if floatingPanel == nil { showFloating() }
        } else {
            floatingPanel?.close()   // → windowWillClose nils it
        }
    }

    /// Build and show the floating card's panel.
    ///
    /// Idempotent. TWO startup paths reach here: the restore in applicationDidFinishLaunching
    /// (syncFloating) and the `settings.$floatingShown` sink installed by bind(), which delivers
    /// the current value as soon as the main runloop turns. A second call built a second panel and
    /// hosting controller over the first, leaking the original along with its live subscriptions.
    /// The chrome-toggle path deliberately nils `floatingPanel` before calling, so it still builds.
    private func showFloating() {
        guard floatingPanel == nil else { floatingPanel?.orderFront(nil); return }
        let host = NSHostingController(rootView: MenuCard(
            engine: engine, settings: settings, live: liveActivity,
            onRefresh: { [weak self] in self?.manualRefresh() },
            floating: true,
            onSettings: { [weak self] in self?.openSettings() },
            onHideFloating: { [weak self] in self?.settings.floatingShown = false },
            onSignIn: { [weak self] in self?.showAccount() },
            onOpenLogs: { [weak self] in self?.openLogs() },
            onResizing: { [weak self] active in
                guard let self else { return }
                if active { self.floatingResize(true) } else { self.floatingResizeEnded() }
            },
            // Every content-height change reaches the window as a new outline; see
            // refreshCardShadows for why AppKit will not notice on its own.
            onHeight: { [weak self] _ in self?.refreshCardShadows("height") },
            hostScreen: floatingPanel?.screen ?? NSScreen.main))
        host.sizingOptions = [.preferredContentSize]   // panel hugs the card
        // KeyablePanel for the same reason as the menu panel: in the chrome-free (borderless)
        // configuration a plain NSPanel cannot become key, which silently drops SwiftUI tap
        // gestures and locks the rename field out of focus. Titled chrome never had the problem,
        // and answering true costs it nothing.
        let panel = KeyablePanel(contentViewController: host)
        if settings.floatingChrome {
            panel.styleMask = [.titled, .closable, .utilityWindow, .nonactivatingPanel]
            panel.title = kAppName
        } else {
            panel.styleMask = [.borderless, .nonactivatingPanel]   // clean, chrome-free card
        }
        panel.isFloatingPanel = true
        panel.level = settings.pinnedOnTop ? .floating : .normal   // pin = stay above other windows
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]  // follow across Spaces
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        // ⚠️ hasShadow stays at its DEFAULT (true) deliberately. Setting it false (2026-08-01,
        // chasing a stacked-shadow cosmetic) coincided with intermittent aborts inside
        // -[NSWindow _reallySetFrame:] on this panel's data-driven resizes; the borderless +
        // transparent + nonactivating + constraint-sized combination is exactly where AppKit's
        // server-side shadow bookkeeping is fragile. The doubled shadow is cosmetic; the crash
        // was not. If the cosmetic bothers again, test any change with a LONG soak (the abort
        // takes 1-2 minutes and needs live data resizes), not a quick drag.
        // ⚠️ Do NOT set wantsLayer on the content view here. It is an NSHostingView that manages
        // its own layer configuration; forcing it made every constraint-driven panel resize throw
        // inside -[NSWindow _reallySetFrame:] (the 2026-08-01 grip-drag crash), and it did not
        // change the glass compositing anyway (that difference is behind-window vibrancy).
        panel.delegate = self
        panel.setFrameAutosaveName(kFloatingFrameAutosave)
        // First open (or off-screen) → tuck under the menu bar, top-right.
        if panel.frame.origin == .zero || !NSScreen.screens.contains(where: { $0.frame.intersects(panel.frame) }) {
            if let vf = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: vf.maxX - panel.frame.width - 16, y: vf.maxY - panel.frame.height - 16))
            }
        }
        panel.appearance = themeAppearance()
        panel.isOpaque = false                     // let the frosted-glass slider show through
        panel.backgroundColor = .clear
        panel.alphaValue = settings.windowOpacity
        floatingPanel = panel
        panel.orderFront(nil)
        // The shadow this panel is showing right now was computed before SwiftUI drew anything into
        // it. `settle` catches the case where the first real layout lands after the window does.
        refreshCardShadows("show-floating", settle: true)
    }

    func windowDidResize(_ notification: Notification) {
        // Grip drag on the floating card: re-pin the top-left corner after each content-driven
        // resize, so growth goes down-right, matching the cursor at the bottom-right grip.
        // ⚠️ DEFERRED on purpose. This notification arrives INSIDE -[NSWindow _reallySetFrame:]
        // while the constraint engine is mid-modification; a synchronous setFrameOrigin re-enters
        // the engine and AppKit aborts with an uncaught exception (three identical crash logs,
        // 2026-08-01, reproduced headless by CUB_QA_FLOATPIN). One runloop hop later the layout
        // pass is finished and the re-pin is safe.
        if let pin = floatResizePin, let w = notification.object as? NSWindow, w === floatingPanel {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.floatResizePin != nil, let panel = self.floatingPanel else { return }
                panel.setFrameOrigin(NSPoint(x: pin.x, y: pin.y - panel.frame.height))
            }
        }
        // The menu card hangs from the menu bar, so its top-left is fixed for EVERY resize, not
        // only a grip drag: switching on another chart would otherwise grow the panel upward, over
        // the menu bar. Deferred for the same re-entrancy reason as the floating card above.
        if let w = notification.object as? NSWindow, w === menuPanel {
            DispatchQueue.main.async { [weak self] in self?.pinMenuPanel() }
        }
        // The window shadow, whose outline this resize just invalidated (see refreshCardShadows).
        if let w = notification.object as? NSWindow, w === floatingPanel || w === menuPanel {
            refreshCardShadows("resize")
        }
    }

    /// Recompute both card panels' window shadows so the shadow matches the card on screen NOW.
    ///
    /// A TRANSPARENT window's shadow is computed from its content's outline and is then CACHED:
    /// AppKit never revisits it when the content is resized, restyled or simply drawn for the first
    /// time. So the card wore the outline of whatever it looked like at that first computation,
    /// which shows up as a pale rounded ledge around a see-through card, worst along the bottom
    /// edge where the shadow is widest. Resize was only one of the ways in; first display, a
    /// content-height change and a change to the glass settings are the others.
    ///
    /// Deferred one runloop hop because every caller runs either before the first layout pass or
    /// inside one, and a shadow computed then is of the outline being replaced. `settle` adds a
    /// second pass half a second later for the display path, where SwiftUI's first REAL layout can
    /// land after the window is already on screen.
    ///
    /// Cheap enough to call freely, but not per frame: a grip drag changes the height on every
    /// mouse-moved event, so the in-flight flag holds it off until the drag ends (the mouse-up path
    /// clears the flag and then asks again, so nothing is left stale).
    func refreshCardShadows(_ site: String, settle: Bool = false) {
        guard !settings.cardResizeInFlight else { return }
        if Self.shadowLog { print("CUB_SHADOW site=\(site) menu=\(menuPanel != nil) float=\(floatingPanel != nil)"); fflush(stdout) }
        let hit = { [weak self] in
            guard let self else { return }
            self.menuPanel?.invalidateShadow()
            self.floatingPanel?.invalidateShadow()
        }
        DispatchQueue.main.async(execute: hit)
        if settle { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: hit) }
    }

    /// The glass settings that decide the card's OUTLINE or how much of it is see-through, as one
    /// comparable value. The settings sink fires for every setting there is, and only these four can
    /// leave the cached window shadow describing a card that is no longer on screen.
    private var cardOutlineSignature: String {
        "\(settings.glassStyle.rawValue)|\(settings.glassOpacity)|\(settings.glassCornerRadius)|\(settings.windowOpacity)"
    }
    /// The signature as of the last time the shadows were refreshed for it. Seeded where the
    /// settings sink is installed, so the app's own launch values are never mistaken for a change.
    private var lastCardOutlineSig = ""

    func windowWillClose(_ notification: Notification) {
        let w = notification.object as? NSWindow
        if w === floatingPanel {
            floatingPanel = nil
            if settings.floatingShown { settings.floatingShown = false }   // user closed it → remember
        } else if w === menuPanel {
            teardownMenuPanel()   // however it closed, the monitors and the pinned flag go with it
        } else if w === settingsWindow {
            NSApp.setActivationPolicy(settings.showDockIcon ? .regular : .accessory)   // menu-bar-only unless the Dock icon is on
        } else if w === welcomeWindow {
            settings.onboarded = true   // closing the tour counts as done; reopen from About any time
            // Rebuilt on the next open. The window was cached with its view state intact, so the
            // tour reopened still saying "Connected" from a previous visit, or still sitting on
            // whichever page it was left on.
            w?.contentViewController = nil
            welcomeWindow = nil
        } else if w === aboutWindow || w === accountWindow {
            // These two are cached so reopening is instant, and their SwiftUI content stayed
            // attached and subscribed to the engine the whole time, redrawing behind a closed
            // window on every live tick. They are rebuilt on demand instead; both are cheap.
            w?.contentViewController = nil
            if w === aboutWindow { aboutWindow = nil } else { accountWindow = nil }
        } else if w === docWindow {
            // Same reasoning as About: rebuilt on the next open rather than kept attached.
            w?.contentViewController = nil
            docWindow = nil
        } else if w === insightsWindow {
            // Hand back the full history. The window is kept alive so reopening it is instant, and
            // the price of that was holding every record ever parsed, tens of megabytes of them,
            // for the rest of the session after a single visit. The scan cache makes rebuilding it
            // fast, which is the whole reason that cache exists.
            NotificationCenter.default.post(name: .insightsClosed, object: nil)
        }
    }

    @objc private func toggleFloating() { settings.floatingShown.toggle() }
    @objc private func togglePinnedOnTop() { settings.pinnedOnTop.toggle() }

    private func themeAppearance() -> NSAppearance? {
        switch settings.theme {
        case .system: return nil
        case .light:  return NSAppearance(named: .aqua)
        case .dark:   return NSAppearance(named: .darkAqua)
        }
    }

    // Apply the chosen theme to EVERY surface at once, so toggling it instantly
    // repaints the popover, Settings, the floating monitor, and About.
    private func applyTheme() {
        let a = themeAppearance()
        menuPanel?.appearance = a
        settingsWindow?.appearance = a
        floatingPanel?.appearance = a
        aboutWindow?.appearance = a
        docWindow?.appearance = a
        welcomeWindow?.appearance = a
        edgePanel?.appearance = a
        accountWindow?.appearance = a
    }

    // MARK: - Menu bar item

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.action = #selector(statusClick)
            button.target = self
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            // Per-frame glyph goes into our OWN CALayer, never button.image. Setting button.image
            // runs a full Auto Layout intrinsic-content-size invalidation cascade + notifications on
            // EVERY call (measured: ~5ms, i.e. ~15% CPU at 30fps - it dwarfed the 90us of actual
            // drawing). A layer's `contents` is a plain CA property: the render server composites it,
            // costing the app nothing, so the fire can run buttery at 30fps.
            button.wantsLayer = true
            let l = CALayer()
            l.contentsGravity = .center
            l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]  // no implicit fades
            button.layer?.addSublayer(l)
            glyphLayer = l
            updateStatusItem(engine.snapshot)
            // Display scale can change under a running status item (moving the bar between a
            // Retina and a 1x display, or a resolution switch). The glyph layer's contentsScale
            // is read per render, so one immediate re-render adopts the new scale; without this
            // the glyph stays soft or oversharp until the next data tick.
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification,
                                                   object: nil, queue: .main) { [weak self] n in
                guard let self, let w = n.object as? NSWindow,
                      w === self.statusItem.button?.window else { return }
                self.updateStatusItem(self.engine.snapshot)
            }
        }

        observeExplainBubble()
        // The card's panel is built on show and TORN DOWN on close (closeMenuPanel). The MenuCard
        // observes live token flow and runs breathing TimelineViews; left resident, it re-rendered
        // continuously while HIDDEN - pinning a core during any active burn. A closed card costs
        // nothing, which is why nothing is created here.
    }

    private func makeMenuHost() -> NSViewController {
        let h = NSHostingController(rootView: MenuCard(
            engine: engine, settings: settings, live: liveActivity,
            onRefresh: { [weak self] in self?.manualRefresh() },
            onSignIn: { [weak self] in self?.showAccount() },
            onOpenLogs: { [weak self] in self?.openLogs() },
            // Grip drag: hold the panel's TOP-LEFT corner still for the whole gesture, so the width
            // it gains lands on the right edge and the dragged corner stays under the cursor.
            // (.preferredContentSize sizing does the actual resizing.)
            onResizing: { [weak self] active in
                guard let self else { return }
                if active {
                    self.menuResizePin = self.menuPanel.map { NSPoint(x: $0.frame.minX, y: $0.frame.maxY) }
                } else {
                    self.menuResizePin = nil
                }
                // Belt and braces on the in-flight flag. While it is set, the menu bar stops
                // repainting on setting changes and the card's geometry stops being written to
                // disk; if a drag ever ended without its mouse-up (the window closing under the
                // cursor, a cancelled tracking loop) both would stay switched off for the rest of
                // the session, silently. Clearing it on every end-of-resize means the flag cannot
                // outlive the gesture that set it.
                if !active { self.settings.commitCardGeometry() }
                // Once per gesture, not per frame: the flag above is still set until
                // commitCardGeometry clears it, which is what holds this off during the drag.
                if !active { self.refreshCardShadows("drag-end") }
            },
            // Every content-height change reaches the window as a new outline; see
            // refreshCardShadows for why AppKit will not notice on its own.
            onHeight: { [weak self] _ in self?.refreshCardShadows("height") },
            // The screen the status item lives on, so the height ceiling is measured against the
            // display the card actually appears on rather than whichever one macOS calls main.
            hostScreen: statusItem.button?.window?.screen,
            anchor: menuAnchor
        ).noFocusRing())
        h.sizingOptions = [.preferredContentSize]   // the panel grows/shrinks to fit the card
        return h
    }

    /// Hang the card under the menu bar icon: top edge a few points clear of the bar, centred on
    /// the icon, then pulled back inside the screen so a wide card at the right-hand end of the bar
    /// does not run off the edge.
    private func placeMenuPanel() {
        guard let panel = menuPanel, let anchor = statusItem.button?.window?.frame else { return }
        let screen = statusItem.button?.window?.screen ?? NSScreen.main
        var x = anchor.midX - panel.frame.width / 2
        // Flush under the menu bar. The card used to be hung 6pt clear of it; that 6pt now belongs
        // to the peak, which lives inside the card's own bounds, so the panel goes right up to the
        // bar and the card BODY still starts where it always did.
        let top = anchor.minY   // the status item's window bottom IS the menu bar's bottom
        if let vf = screen?.visibleFrame {
            x = min(max(x, vf.minX + 8), max(vf.minX + 8, vf.maxX - panel.frame.width - 8))
        }
        menuTopLeft = NSPoint(x: x, y: top)
        panel.setFrameOrigin(NSPoint(x: x, y: top - panel.frame.height))
        aimMenuNotch(panelX: x)
    }

    /// Point the card's peak at the status icon, in the panel's own coordinates.
    ///
    /// Computed HERE, at both places that decide the panel's x, because the panel is only centred
    /// under the icon until it cannot be: a wide card near the end of the menu bar is clamped back
    /// inside the screen, and after that the icon is nowhere near the card's middle. A card that
    /// assumed centre would point its peak at empty menu bar exactly when the offset matters most.
    private func aimMenuNotch(panelX: CGFloat) {
        guard let iconMid = statusItem.button?.window?.frame.midX else { return }
        let x = iconMid - panelX
        // Only real movement: this runs from pinMenuPanel, which runs on every resize.
        if let cur = menuAnchor.notchX, abs(cur - x) < 0.5 { return }
        menuAnchor.notchX = x
    }

    /// Put the panel's top-left back where it belongs after a resize, whatever drove the resize.
    private func pinMenuPanel() {
        guard let panel = menuPanel else { return }
        let pin = menuResizePin ?? menuTopLeft
        var x = pin.x
        if let vf = (panel.screen ?? NSScreen.main)?.visibleFrame {
            x = min(max(x, vf.minX + 8), max(vf.minX + 8, vf.maxX - panel.frame.width - 8))
        }
        panel.setFrameOrigin(NSPoint(x: x, y: pin.y - panel.frame.height))
        menuTopLeft = NSPoint(x: x, y: pin.y)
        if menuResizePin != nil { menuResizePin = menuTopLeft }   // the clamp wins for the rest of the drag
        aimMenuNotch(panelX: x)   // a resize can re-clamp the panel, which moves the icon off centre
    }

    private func showMenuPanel() {
        guard let button = statusItem.button else { return }
        // Activate so Core Animation runs the card at full frame rate (accessory apps get
        // throttled animations while inactive).
        NSApp.activate(ignoringOtherApps: true)
        // The card is being opened: if it has no numbers for want of a sign-in, look for one now.
        engine.userIsLooking()
        let panel = KeyablePanel(contentViewController: makeMenuHost())
        panel.styleMask = [.borderless, .nonactivatingPanel]
        // Renaming a chat needs key input, and SwiftUI TAP GESTURES need the window to be ABLE to
        // become key. A borderless NSPanel answers canBecomeKey with false, which quietly breaks
        // both: becomesKeyOnlyIfNeeded can never engage (the panel it is set on refuses key
        // status), and SwiftUI's gesture machinery drops clicks in a window that cannot become
        // key, while raw NSView mouseDown (the resize grip) keeps working. That is exactly the
        // shape of the reported bug: the grip drags fine, the LIVE badge's tap does nothing.
        // KeyablePanel answers true; becomesKeyOnlyIfNeeded still keeps a plain click from
        // stealing focus from the frontmost app.
        panel.becomesKeyOnlyIfNeeded = true
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        // ⚠️ hasShadow stays at its DEFAULT (true) and wantsLayer is never set on the content view.
        // Both were tried on the floating panel and both coincided with aborts inside
        // -[NSWindow _reallySetFrame:] during data-driven resizes; see showFloating for the detail.
        panel.delegate = self
        panel.appearance = themeAppearance()
        panel.isOpaque = false                     // let the frosted-glass slider show through
        panel.backgroundColor = .clear
        panel.alphaValue = settings.windowOpacity
        menuPanel = panel
        placeMenuPanel()
        panel.orderFrontRegardless()
        // Same first-display shadow as the floating card. This panel is rebuilt on every open, so
        // it gets a fresh (and equally premature) shadow every time it is shown.
        refreshCardShadows("show-menu", settle: true)
        button.highlight(true)   // the status item stays pressed while the card is up
        installMenuMonitors()
    }

    private func closeMenuPanel() {
        guard let panel = menuPanel else { return }
        teardownMenuPanel()
        panel.close()
        panel.contentViewController = nil   // stop the hidden card from rendering
    }

    /// Everything that must come apart whether the close was ours or AppKit's.
    private func teardownMenuPanel() {
        menuPanel?.delegate = nil
        menuPanel = nil
        menuResizePin = nil
        menuPinnedOpen = false   // a bubble can never leave the card pinned into the next open
        removeMenuMonitors()
        statusItem.button?.highlight(false)
    }

    /// The transient behavior an NSPopover gave for free: a click anywhere else takes the card down.
    /// A click on the status item is left alone, because statusClick is already the toggle and
    /// closing here first would make the click reopen the card it just closed.
    private func installMenuMonitors() {
        removeMenuMonitors()
        let outside: (NSEvent) -> Bool = { [weak self] e in
            guard let self, let panel = self.menuPanel, !self.menuPinnedOpen, !self.menuPinAlways else { return false }
            if let w = e.window {
                if w === panel || w === self.statusItem.button?.window { return false }
                // A window ordered ABOVE the card is something the card itself put there: the time
                // chip's menu, a right-click menu, an explanation bubble. Clicking one is using the
                // card, not leaving it. Anything the user actually moved to (another window of
                // ours, another app) sits at or below the normal level.
                if w.level.rawValue > panel.level.rawValue { return false }
            }
            return true
        }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                          handler: { [weak self] e in
            if outside(e) { self?.closeMenuPanel() }
        }) { menuClickMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown],
                                                        handler: { [weak self] e in
            if outside(e) { self?.closeMenuPanel() }
            return e
        }) { menuClickMonitors.append(local) }
        // Escape closes it, matching every other window in the app.
        if let key = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] e in
            guard let self, self.menuPanel != nil, e.keyCode == 53,
                  !(self.menuPanel?.firstResponder is NSTextView) else { return e }
            self.closeMenuPanel()
            return nil
        }) { menuClickMonitors.append(key) }
    }

    private func removeMenuMonitors() {
        menuClickMonitors.forEach { NSEvent.removeMonitor($0) }
        menuClickMonitors.removeAll()
    }

    /// Pin the card open while an explanation bubble is showing, then hand the transient behavior
    /// back. Without this, opening a bubble is a click outside the panel and the card disappears
    /// the moment you press a "?" - which is the whole point of pressing it.
    /// CUB_OPEN_POPOVER pins the card deliberately for profiling; leave that alone.
    private func observeExplainBubble() {
        guard !menuPinAlways else { return }
        NotificationCenter.default.addObserver(forName: .explainBubble, object: nil, queue: .main) { [weak self] note in
            guard let self, let up = note.object as? Bool else { return }
            self.menuPinnedOpen = up
        }
    }

    // MARK: - Settings window (separate window - keeps the popover display-only)

    @objc private func openSettings() {
        if settingsWindow == nil {
            let view = SettingsView(
                settings: settings, engine: engine, live: liveActivity,
                loginInitially: isLoginInstalled(),
                onLogin: { [weak self] on in self?.setLogin(on) },
                onResetData: { [weak self] in self?.resetData() }
            )
            let hosting = NSHostingController(rootView: view)
            // Fixed-size sidebar Settings window (the SwiftUI root frames itself to match).
            let win = NSWindow(contentViewController: hosting)
            win.styleMask = [.titled, .closable]
            win.title = kAppName
            win.isReleasedWhenClosed = false
            win.setContentSize(NSSize(width: 660, height: 640))
            win.appearance = themeAppearance()
            win.center()
            win.delegate = self
            settingsWindow = win
        }
        NSApp.setActivationPolicy(.regular)   // foreground app while Settings is open so controls respond on the first click
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow.makeKeyAndOrderFront(nil)
        settingsWindow.orderFrontRegardless()   // accessory app: force the window above the active app
    }

    // Resize the Settings window to fit its content (capped to the screen), keeping the
    // top edge fixed and animating - so collapse/expand of Advanced feels graceful.
    private func resizeSettings(to contentHeight: CGFloat) {
        guard let win = settingsWindow, win.isVisible else { return }
        let cap = (NSScreen.main?.visibleFrame.height ?? 900) * 0.88
        let target = win.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 360, height: min(max(160, contentHeight), cap))).size
        if abs(win.frame.height - target.height) < 1.5 { return }
        var f = win.frame
        f.origin.y += f.size.height - target.height   // keep the top edge anchored
        f.size = target
        if let vf = NSScreen.main?.visibleFrame {      // keep fully on-screen as it grows
            if f.maxY > vf.maxY { f.origin.y = vf.maxY - f.height }
            if f.minY < vf.minY { f.origin.y = vf.minY }
        }
        win.setFrame(f, display: true, animate: true)
    }

    // MARK: - Account window (sign-in lives here now, not in Settings)

    private var accountWindow: NSWindow?
    private var insightsWindow: NSWindow?
    @objc private func showAccount() {
        if accountWindow == nil {
            let view = AccountView(
                engine: engine,
                settings: settings,
                onStartSignIn: { [weak self] in
                    if let url = self?.engine.signInURL() { NSWorkspace.shared.open(url) }
                },
                onFinishSignIn: { [weak self] code, done in
                    guard let self else { done(false); return }
                    self.engine.completeSignIn(code, completion: done)
                },
                onOpenLogs: { [weak self] in self?.openLogs() }
            )
            let host = NSHostingController(rootView: view.noFocusRing())
            host.sizingOptions = [.preferredContentSize]   // window hugs the content
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable]
            w.title = "Account"
            w.isReleasedWhenClosed = false
            w.appearance = themeAppearance()
            w.center()
            w.delegate = self   // so windowWillClose lets the content go instead of redrawing it unseen
            accountWindow = w
        }
        // Opening the Account window re-checks the plan, so a plan change (e.g. Pro -> Max) is
        // picked up without a restart. The usage numbers are refreshed too when the user's interval
        // allows it. It used to force a fetch on every open, past the interval and past a 429
        // backoff, which made opening a window one more way to get rate limited.
        engine.logPlanFields()
        engine.userIsLooking()   // no sign-in in use: look for one now (it does its own fetch then)
        engine.fetchLive()
        NSApp.activate(ignoringOtherApps: true)
        accountWindow?.makeKeyAndOrderFront(nil)
        accountWindow?.orderFrontRegardless()
    }

    @objc private func toggleDemo() {
        liveActivity.setDemo(!liveActivity.demo)
        ensureAnimating()
        updateStatusItem(engine.snapshot)
        updateTideLine()
    }

    // MARK: - Claude Code terminal gauge (Symbiosis v1)
    // A statusline script that renders Burndown's LIVE numbers inside every Claude Code session,
    // fed from ~/.config/burndown/burndown-live.json (already written on each refresh).
    // Fully reversible: settings.json is backed up once before the first install, and Remove
    // deletes only the statusLine key we added.

    private var claudeSettingsURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/settings.json")
    }
    private var gaugeScriptURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/burndown/statusline.sh")
    }

    private func gaugeInstalled() -> Bool {
        guard let d = try? Data(contentsOf: claudeSettingsURL),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let sl = o["statusLine"] as? [String: Any],
              let cmd = sl["command"] as? String else { return false }
        return cmd.contains("burndown")
    }

    @objc private func toggleGauge() {
        if gaugeInstalled() { removeGauge() } else { installGauge() }
    }

    /// The statusline script, as one constant, so an installed copy can be compared with it.
    private static let gaugeScript = """
        #!/bin/sh
        # Burndown terminal gauge - your live Claude limits in the Claude Code statusline.
        # Installed by Burndown.app (menu > Install Terminal Gauge). Data: burndown-live.json.
        # gauge-version: 2
        # Brand-mapped xterm-256. Compose segments with BURNDOWN_STATUSLINE (default bar,pct,resets,week):
        #   bar,pct,resets,week,caps,cost,rate  ·  BURNDOWN_ASCII=1 swaps the flame for * and cells for # / -.
        # On a plan with a weekly limit and no five-hour session, the week drives the bar and the
        # percentage, and the separate week segment is dropped because it would repeat it.
        exec /usr/bin/python3 - <<'PY'
        import json, os, datetime
        p = os.path.expanduser("~/.config/burndown/burndown-live.json")
        try:
            d = json.load(open(p))
        except Exception:
            print("Burndown: no live data (open the Burndown app)"); raise SystemExit
        ascii_m = os.environ.get("BURNDOWN_ASCII") == "1"
        s = d.get("sessionPct") or 0.0
        w = d.get("weeklyPct") or 0.0
        weekly_only = d.get("sessionLimitAbsent") is True
        if weekly_only: s = w
        primary = "week" if weekly_only else "session"
        thr = 0.85
        rst = "\\033[0m"; bold = "\\033[1m"; track = "38;5;240"
        def hue():
            if s >= 1.0: return "38;5;124"   # overLimit A0341A -> 124
            if s >= thr: return "38;5;172"   # warning B8801C -> 172
            return "38;5;173"                # session C25A35 -> 173
        def paint(code, text): return "\\033[" + code + "m" + text + rst
        def left(iso):
            if not iso: return ""
            try:
                t = datetime.datetime.fromisoformat(iso.replace("Z", "+00:00"))
                secs = (t - datetime.datetime.now(datetime.timezone.utc)).total_seconds()
                if secs <= 0: return ""
                dd = int(secs // 86400); h = int(secs % 86400 // 3600); m = int(secs % 3600 // 60)
                if dd: return str(dd) + "d " + str(h) + "h"
                return (str(h) + "h " + ("%02d" % m) + "m") if h else (str(m) + "m")
            except Exception: return ""
        def bar():
            n = 10; k = int(round(min(1, max(0, s)) * n))
            fill = "#" if ascii_m else "\\u2593"; empt = "-" if ascii_m else "\\u2591"
            return paint(hue(), fill * k) + paint(track, empt * (n - k))
        def seg(name):
            if name == "bar": return ("bar", bar())
            if name == "pct":
                val = paint(hue(), bold + str(int(round(s*100))) + "%")
                sess = (bold + primary + rst) if s >= thr else primary
                return ("pct", val + " " + sess)
            if name == "resets":
                r = left(d.get("weeklyResetAt" if weekly_only else "sessionResetAt"))
                return ("resets", "resets " + r) if r else None
            if name == "week":
                if weekly_only: return None
                return ("week", "week " + bold + str(int(round(w*100))) + "%" + rst)
            if name == "caps":
                caps = [c for c in (d.get("modelLimits") or []) if c.get("label")]
                if not caps: return None
                return ("caps", "  ".join(c["label"] + " " + bold + str(int(round((c.get("pct") or 0)*100))) + "%" + rst for c in caps))
            if name == "cost":
                v = d.get("sessionCost")
                return ("cost", bold + "$" + str(int(round(v))) + rst) if v else None
            if name == "rate":
                v = d.get("burnPerMin")
                if not v: return None
                r = (str(int(round(v/1000))) + "k") if v >= 1000 else str(int(round(v)))
                return ("rate", bold + r + rst + " tok/min")
            return None
        order = os.environ.get("BURNDOWN_STATUSLINE", "bar,pct,resets,week").split(",")
        parts = [x for x in (seg(n.strip()) for n in order) if x]
        flame = "*" if ascii_m else "\\U0001F525"
        line = flame + " "
        for i, (kind, text) in enumerate(parts):
            if i == 0:
                line += text
            else:
                line += (" " if parts[i-1][0] == "bar" else " \\u00b7 ") + text
        print(line)
        PY
        """

    /// The line that says which generation of the script a file is. Raise the number in the
    /// script AND here whenever the script changes in a way installed copies should receive.
    private static let gaugeMarker = "# gauge-version: 2"

    /// Bring an INSTALLED gauge up to date with the script this build carries.
    ///
    /// The script is copied to disk when the gauge is installed and nothing rewrote it afterwards,
    /// so a fix to it only reached people who removed the gauge and installed it again. On a plan
    /// with no session limit that meant "0% session" in the terminal for as long as the old copy
    /// lived, whatever the app itself showed. Only our own file is touched, only when the gauge is
    /// installed, and never on a QA run.
    ///
    /// Decided by the generation marker, not by comparing text: a copy already on this generation
    /// is left alone even if someone has edited it by hand, so an edit is replaced at most once
    /// per generation rather than on every launch. What was there is kept beside it as
    /// statusline.sh.bak first.
    private func refreshInstalledGauge() {
        guard ProcessInfo.processInfo.environment["CUB_SANDBOX"] == nil, gaugeInstalled() else { return }
        guard let onDisk = try? String(contentsOf: gaugeScriptURL, encoding: .utf8),
              !onDisk.contains(Self.gaugeMarker) else { return }
        try? onDisk.write(to: gaugeScriptURL.appendingPathExtension("bak"), atomically: true, encoding: .utf8)
        do {
            try Self.gaugeScript.write(to: gaugeScriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gaugeScriptURL.path)
            notifLog("gauge script refreshed to this build's version")
        } catch { notifLog("gauge script refresh failed: \(error.localizedDescription)") }
    }

    private func installGauge() {
        let script = Self.gaugeScript
        do {
            try script.write(to: gaugeScriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gaugeScriptURL.path)
            // An existing settings.json that will not parse is a hard stop, never an empty
            // object: merging into {} and writing it back would replace every setting the user
            // has with a lone statusLine key. Better to install nothing than to eat their file.
            var obj: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: claudeSettingsURL.path) {
                guard let d = try? Data(contentsOf: claudeSettingsURL),
                      let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
                    notifLog("gauge install aborted: ~/.claude/settings.json is not readable JSON")
                    try? FileManager.default.removeItem(at: gaugeScriptURL)
                    return
                }
                obj = o
            }
            // One-time backup of the pre-Burndown settings (never overwritten on reinstall).
            let bak = claudeSettingsURL.deletingLastPathComponent().appendingPathComponent("settings.json.pre-burndown.bak")
            if FileManager.default.fileExists(atPath: claudeSettingsURL.path),
               !FileManager.default.fileExists(atPath: bak.path) {
                try? FileManager.default.copyItem(at: claudeSettingsURL, to: bak)
            }
            obj["statusLine"] = ["type": "command", "command": gaugeScriptURL.path]
            let out = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
            try out.write(to: claudeSettingsURL)
            notifLog("gauge installed")
        } catch { notifLog("gauge install failed: \(error.localizedDescription)") }
    }

    private func removeGauge() {
        guard let d = try? Data(contentsOf: claudeSettingsURL),
              var o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        // Only remove what we added - if the user switched to their own statusline, leave it be.
        if let sl = o["statusLine"] as? [String: Any], let cmd = sl["command"] as? String, cmd.contains("burndown") {
            o.removeValue(forKey: "statusLine")
            if let out = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) {
                try? out.write(to: claudeSettingsURL)
            }
        }
        try? FileManager.default.removeItem(at: gaugeScriptURL)
        notifLog("gauge removed")
    }

    @objc private func showInsights() {
        if insightsWindow == nil {
            let host = NSHostingController(rootView: InsightsView(engine: engine, settings: settings))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .resizable]
            w.title = "Insights"
            w.isReleasedWhenClosed = false
            w.appearance = themeAppearance()
            // Was 420 wide, which is a column, not a window: numbers wrapped onto two lines and
            // long chat titles were all ellipsis. Twice the width, and it remembers whatever size
            // the user settles on.
            w.setContentSize(NSSize(width: 1160, height: 780))
            w.minSize = NSSize(width: 900, height: 600)
            w.center()
            w.setFrameAutosaveName("BurndownInsights")
            insightsWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        insightsWindow?.makeKeyAndOrderFront(nil)
        insightsWindow?.orderFrontRegardless()
    }

    // Left-click → usage popover. Right/control-click → context menu.
    @objc private func statusClick() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || (e?.modifierFlags.contains(.control) ?? false) {
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func showContextMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()
        func item(_ title: String, _ sel: Selector?, _ key: String = "", _ symbol: String? = nil) -> NSMenuItem {
            let m = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            if sel != nil { m.target = self }
            if let symbol { m.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
            return m
        }
        // Account status line (disabled, informational) - plan + which account.
        let statusTitle: String = {
            guard engine.isSignedIn() else { return "Not signed in" }
            let plan = engine.snapshot.plan.map { "Claude \($0)" } ?? "Signed in"
            if let e = engine.snapshot.accountEmail { return "\(plan) · \(e)" }
            return plan
        }()
        let status = item(statusTitle, nil)
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())
        // An available update gets one calm row at the top; clicking opens Settings, where the
        // card explains what will happen before anything is downloaded.
        // Menus are always built on the main thread; assumeIsolated makes that explicit to the compiler.
        if let v = MainActor.assumeIsolated({ Updater.shared.pendingVersion }) {
            menu.addItem(item("Update to \(v) available\u{2026}", #selector(openUpdateSettings), "", "arrow.down.circle"))
            menu.addItem(.separator())
        }
        menu.addItem(item(settings.floatingShown ? "Hide Floating Window" : "Show Floating Window",
                          #selector(toggleFloating), "", settings.floatingShown ? "rectangle.slash" : "macwindow.on.rectangle"))
        menu.addItem(item("Refresh Now", #selector(refreshNow), "r", "arrow.clockwise"))
        menu.addItem(item(engine.isSignedIn() ? "Account…" : "Sign in…", #selector(showAccount), "", "person.crop.circle"))
        menu.addItem(item("Settings…", #selector(openSettings), ",", "gearshape"))
        menu.addItem(item("Insights…", #selector(showInsights), "i", "chart.bar.xaxis"))
        menu.addItem(.separator())
        // Demo Mode: synthetic burn so every live surface (flame, charts, tide, popover) can be
        // seen in motion without spending real tokens. Checkmark shows it's on; never persisted.
        let demoItem = item("Demo Mode", #selector(toggleDemo), "", "flame")
        demoItem.state = liveActivity.demo ? .on : .off
        menu.addItem(demoItem)
        // Terminal gauge: live limits rendered inside Claude Code's statusline.
        menu.addItem(item(gaugeInstalled() ? "Remove Terminal Gauge" : "Install Terminal Gauge",
                          #selector(toggleGauge), "", "terminal"))
        menu.addItem(.separator())
        // Help & Feedback: one row that opens onto the guide, the welcome tour, and the two
        // places to reach a human. A submenu so it costs no vertical space until it is wanted.
        let helpItem = item("Help & Feedback", nil, "", "questionmark.circle")
        let helpMenu = NSMenu()
        helpMenu.addItem(item("Read the Guide…", #selector(openGuide), "", "book"))
        helpMenu.addItem(item("Show Welcome Tour…", #selector(showWelcome), "", "sparkles"))
        helpMenu.addItem(.separator())
        helpMenu.addItem(item("Ask a Question…", #selector(openDiscussions), "", "bubble.left.and.bubble.right"))
        helpMenu.addItem(item("Report a Problem…", #selector(openIssues), "", "exclamationmark.bubble"))
        helpItem.submenu = helpMenu
        menu.addItem(helpItem)
        menu.addItem(item("About \(kAppName)", #selector(showAbout), "", "info.circle"))
        menu.addItem(item("Quit \(kAppName)", #selector(quitApp), "q", "power"))
        // Open BELOW the menu bar, at the button's bottom edge, the way a native status menu does.
        //
        // This used to ask for `bounds.height + 5`. A status bar button is not flipped, so that is
        // five points ABOVE the top of the menu bar: AppKit cannot put a menu there, so it clamped
        // the menu down and turned the overflow into a scroll arrow, which sat on top of the first
        // row. The account line ("Claude Max 20x · email") was hidden behind that chevron until it
        // was clicked. Reading the origin off the bounds rather than hardcoding zero keeps it right
        // whichever way the view is flipped.
        let below = NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : button.bounds.minY)
        menu.popUp(positioning: nil, at: below, in: button)
    }

    @objc private func openGuide() {
        NSWorkspace.shared.open(URL(string: "https://burndown-app.pages.dev/guide")!)
    }
    @objc private func openDiscussions() {
        NSWorkspace.shared.open(URL(string: "https://github.com/maz0x/burndown/discussions")!)
    }
    @objc private func openIssues() {
        NSWorkspace.shared.open(URL(string: "https://github.com/maz0x/burndown/issues")!)
    }

    private var aboutWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var keyDismissMonitor: Any?   // Escape / Cmd+W closer for the titled aux windows
    @objc func showAbout() {   // non-private: the CUB_SNAP_HOSTS QA hook photographs this window
        if aboutWindow == nil {
            let host = NSHostingController(rootView: AboutView())
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable]
            w.title = "About \(kAppName)"
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 300, height: 360))
            w.appearance = themeAppearance()
            w.center()
            w.delegate = self   // so windowWillClose lets the content go instead of redrawing it unseen
            aboutWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        aboutWindow?.makeKeyAndOrderFront(nil)
        aboutWindow?.orderFrontRegardless()
    }

    /// The reader for the documents bundled with the app ("What's new", "Privacy" in About).
    /// One window, reused: opening the other document while it is up swaps what it shows.
    private var docWindow: NSWindow?
    func showBundledDoc(_ name: String, title: String) {
        let view = BundledDocView(name: name)
        if let w = docWindow {
            // A fresh controller, not a new rootView on the old one: the scroll position belongs
            // to the document that was showing, and the new one should start at its top.
            // Keep the frame across the swap: AppKit resizes the window to the new view's ideal
            // size, which is the SwiftUI minimum, and clears the minimum size, so without this the
            // reader shrank to 380x320 every time a document was opened while it was up.
            let f = w.frame
            w.contentViewController = NSHostingController(rootView: view)
            w.setFrame(f, display: true)
            w.contentMinSize = NSSize(width: 380, height: 320)
            w.title = title
        } else {
            let w = NSWindow(contentViewController: NSHostingController(rootView: view))
            w.styleMask = [.titled, .closable, .resizable]
            w.title = title
            w.isReleasedWhenClosed = false
            w.delegate = self   // so windowWillClose lets the content go
            w.setContentSize(NSSize(width: 460, height: 520))
            w.contentMinSize = NSSize(width: 380, height: 320)
            w.center()   // only when new: a reader the user moved or resized stays where they put it
            docWindow = w
        }
        guard let w = docWindow else { return }
        w.appearance = themeAppearance()
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        w.orderFrontRegardless()
    }

    /// First-run welcome tour. Reopenable from the About window, so it is never a one-shot trap.
    @objc func showWelcome() {
        if welcomeWindow == nil {
            let host = NSHostingController(rootView: WelcomeView(settings: settings, engine: engine,
                                                                 openAccount: { [weak self] in self?.showAccount() }))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable]
            w.title = "Welcome to \(kAppName)"
            w.isReleasedWhenClosed = false
            // 340 was the root of every complaint about this window: a wrapped, truncated
            // organization name, a lock stranded between two lines of a sentence that should be
            // one, and diagnostics values crushed against their labels. Nothing here needs to be
            // narrow.
            w.setContentSize(NSSize(width: kAccountWindowWidth, height: 470))
            w.appearance = themeAppearance()
            w.center()
            w.delegate = self
            welcomeWindow = w
        }
        NSApp.activate(ignoringOtherApps: true)
        welcomeWindow?.makeKeyAndOrderFront(nil)
        welcomeWindow?.orderFrontRegardless()
    }

    @objc private func openUpdateSettings() {
        settings.pendingTab = SettingsTab.general.rawValue
        openSettings()
    }

    /// A newer version exists. Announce it, or install it, per the user's choice.
    ///
    /// Until now the ONLY sign of an available update was one row in the menu bar's right-click
    /// menu, so a person who never right-clicks was never told at all. This is that missing notice,
    /// and it is deliberately once per version: `updateAnnounced` is persisted, so restarting the
    /// app does not re-announce the same release, and it clears itself once that version is running.
    @MainActor private func handleAvailableUpdate(_ rel: UpdateRelease) {
        guard !Updater.shared.isDevBuild else { return }
        // Never mid-flight: the install ends in a forced quit and relaunch. If something is burning
        // the install is refused, and the release then takes the announce path below rather than
        // waiting silently for a check that may be a week away on the weekly cadence.
        if settings.updateAction == .install,
           Updater.shared.installAutomatically(busy: liveActivity.active) { return }
        guard settings.updateAnnounced != rel.version else { return }
        // Stamped only when the notification actually went out. Quiet hours suppress the post, and
        // stamping first meant the release was marked announced to a person who never saw it.
        if alerts.postUpdateAvailable(version: rel.version, summary: updateSummary(rel.notes),
                                      settings: settings) {
            settings.updateAnnounced = rel.version
        }
    }

    /// The first meaningful line of a release's notes, for a notification body.
    ///
    /// The notes are Markdown written by whoever cut the release, so headings, blank lines and
    /// bullet markers are stripped rather than shown raw. Server-supplied text: it is displayed as
    /// plain characters and nothing in it is ever executed or followed.
    private func updateSummary(_ notes: String) -> String {
        for raw in notes.split(separator: "\n", omittingEmptySubsequences: true) {
            var l = raw.trimmingCharacters(in: .whitespaces)
            while l.hasPrefix("#") || l.hasPrefix("-") || l.hasPrefix("*") || l.hasPrefix(">") {
                l.removeFirst(); l = l.trimmingCharacters(in: .whitespaces)
            }
            l = l.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "")
            if l.count >= 12 { return l.count > 160 ? String(l.prefix(160)) + "\u{2026}" : l }
        }
        return ""
    }

    @objc private func refreshNow() { manualRefresh(); engine.fullScan() }
    @objc private func quitApp() { NSApp.terminate(nil) }

    private func compactTime(_ resetAt: Date?, total: TimeInterval) -> (Double, String) {
        guard let r = resetAt else { return (0, "-") }
        let s = max(0, r.timeIntervalSinceNow)
        let frac = min(1.0, s / total)   // time REMAINING - full now, depletes toward reset
        let h = Int(s) / 3600, m = (Int(s) % 3600) / 60
        if h >= 24 { return (frac, "\(h / 24)d\(h % 24)h") }
        if h > 0 { return (frac, "\(h)h\(m)m") }
        return (frac, "\(m)m")
    }

    private func pctStr(_ p: Double) -> String {
        let n = Int((p * 100).rounded())
        return settings.menuNumberFormat == .bare ? "\(n)" : "\(n)%"   // labeled S/W handled in Both mode
    }

    private func updateStatusItem(_ s: UsageSnapshot) {
        guard let button = statusItem.button else { return }
        let mode = settings.colorMode
        // Beacon is exempt from template mode: a template image is tinted wholesale by AppKit, which
        // would erase the wink. It draws the system ink itself (barInk), so "None" still looks native.
        // "System" ink means a template image, EXCEPT where the style's meaning is its colour: a
        // flame rendered as a silhouette is not a restrained flame, it is a smudge.
        let template = (mode == .system) && !settings.menuBarStyle.carriesOwnColor
        let accent = NSColor(hex: settings.accentHex) ?? NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
        // In system/template mode draw in black so macOS tints it like a native icon.
        func usageCol(_ pct: Double, _ over: Bool) -> NSColor {
            template ? .black : usageNSColor(pct: pct, over: over, accent: accent, mode: mode)
        }
        let sec: NSColor = template ? .black : secondaryNSColor(accent: accent, mode: mode)
        // A plan with no session limit has one number, the week, and the menu bar shows it
        // whatever the Session / Weekly / Both setting says: there is no session to show, and
        // "Both" would print the same number twice.
        let show: MenuBarShow = s.sessionLimitAbsent ? .weekly : settings.menuBarShow
        var g: GlyphData
        switch show {
        case .session:
            let (frac, text) = compactTime(s.sessionResetAt, total: 5 * 3600)
            g = GlyphData(pct: s.sessionPct, pctText: pctStr(s.sessionPct), primary: usageCol(s.sessionPct, s.over),
                          secFrac: frac, secText: text, secondary: sec, pLabel: "", sLabel: "")
        case .weekly:
            let (frac, text) = compactTime(s.weeklyResetAt, total: 7 * 24 * 3600)
            g = GlyphData(pct: s.weeklyPct, pctText: pctStr(s.weeklyPct), primary: usageCol(s.weeklyPct, s.weeklyOver),
                          secFrac: frac, secText: text, secondary: sec, pLabel: "", sLabel: "")
        case .both:
            // Weekly shares the usage color family (matches the popover's weekly), so the
            // menu bar doesn't introduce a foreign hue - distinguished by shape, not color.
            let wcol = usageCol(s.weeklyPct, s.weeklyOver)
            g = GlyphData(pct: s.sessionPct, pctText: pctStr(s.sessionPct), primary: usageCol(s.sessionPct, s.over),
                          secFrac: s.weeklyPct, secText: pctStr(s.weeklyPct), secondary: wcol,
                          pLabel: "S", sLabel: "W")
        }
        g.hasSecondary = (show == .both)
        g.digitWeight = settings.menuBoldDigits ? .semibold : .regular      // Semibold / Regular
        g.smolderIntensity = settings.smolderIntensity
        g.smolderBreathSlow = settings.smolderBreathSlow
        g.smolderWarmthWander = settings.smolderWarmthWander
        g.flameSize = settings.flameSize        // FLAME ADJUST
        g.flameSparks = settings.flameSparks
        g.flameSmoke = settings.flameSmoke
        if !settings.menuShowPct, settings.menuBarStyle == .flame { g.pctText = "" }   // area 2: flame-only
        // Time to reset (fire family only): append a short mono countdown, capped at 5 chars.
        if settings.menuTimeToReset, settings.menuBarStyle.supportsTimeToReset {
            let (_, t) = compactTime(s.primaryResetAt, total: s.primaryWindow)
            if !t.isEmpty { g.pctText += " " + String(t.prefix(5)) }
        }
        if let r = s.weeklyResetAt { g.weekLeftText = weekLeftString(r) }   // for the weeklyClock style
        // Live fields for the animated styles (pulse / pace / burn / roll).
        g.tokText = "≈" + fmtTok(s.sessionFresh)
        g.needle = displayNeedle
        g.active = liveActivity.active
        g.rollFrom = rollFrom
        g.rollPhase = rollPhase
        g.spark = liveActivity.history
        g.phase = animPhase          // BurnClock.elapsed: monotonic seconds, what every fire Hz samples
        g.tier = burnClock.tier      // fire tiers ARE the BurnClock tiers
        g.heat = displayHeat         // tier.heat, lerped at 0.06/frame (~1.1s settle)
        // Beacon winks to the theme accent - or, with "By usage" on, to its own usage ramp: a warm
        // accent deepens toward rust as you approach the cap; a cool one jumps to the warm scale
        // (amber -> rust) instead of blending through mud. The COLOUR carries the reading.
        g.accent = settings.beaconUsageColor
            ? beaconUsageNSColor(pct: show == .weekly ? s.weeklyPct : s.sessionPct,
                                 over: show == .weekly ? s.weeklyOver : s.over,
                                 accent: accent)
            : accent
        // The digits take the system's label colour unless the user asked for the themed one.
        //
        // Resolved against the STATUS BUTTON's appearance, not left as the dynamic .labelColor.
        // The glyph is drawn into an offscreen image, and a dynamic colour resolves there against
        // the app's appearance rather than the menu bar's, so on a dark menu bar the number came
        // out the same near-black as everything else and did not match the clock beside it.
        // Not applied in template mode, where AppKit tints the whole glyph anyway.
        if settings.menuBarSystemNumber && !template {
            let appearance = statusItem.button?.effectiveAppearance ?? NSApp.effectiveAppearance
            var resolved = NSColor.labelColor
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor.labelColor.usingColorSpace(.sRGB) ?? .labelColor
            }
            g.numberColor = resolved
        } else {
            g.numberColor = nil
        }
        g.beacon = beaconEnv
        g.beaconMark = settings.beaconMark
        g.beaconGlow = settings.beaconGlow
        // Refresh flare: 1 right after a fetch cycle starts, fading over ~0.9s (drawn by flame).
        g.flare = max(0, 1 - Date().timeIntervalSince(engine.refreshAnchor) / 0.9)
        // Heat: 0 below 85%, ramping to 1 at the cap (over = full). Drives the flame's rage
        // and the Redline state. Keyed to whichever metric the menu bar is showing.
        func heat(_ p: Double, _ over: Bool) -> Double { over ? 1 : max(0, (min(1, p) - 0.85) / 0.15) }
        switch show {
        case .session: g.redline = heat(s.sessionPct, s.over)
        case .weekly:  g.redline = heat(s.weeklyPct, s.weeklyOver)
        case .both:    g.redline = max(heat(s.sessionPct, s.over), heat(s.weeklyPct, s.weeklyOver))
        }
        // Brand-new install with nothing to show: a quiet "--" instead of a burning "0%", so the
        // glyph never claims a live zero it cannot know. Any real data (an estimate
        // from local logs counts) flips it back to numbers.
        if s.sessionPct == 0, s.weeklyPct == 0, !liveActivity.active, !engine.isSignedIn() {
            g.pctText = settings.menuBarStyle == .flame ? "" : "--"
            button.toolTip = "Burndown: nothing to measure yet. Click to connect or just start using Claude."
        } else {
            button.toolTip = nil
        }
        // The same picture as the one already in the menu bar: leave it there. Only for the styles
        // whose picture does not move with the animation clock (MenuBarRenderer.clockInputs), and
        // only while a picture is actually up.
        let frame = MenuBarRenderer.stillKey(style: settings.menuBarStyle, g).map {
            GlyphFrame(data: $0, style: settings.menuBarStyle, template: template,
                       appAppearance: NSApp.effectiveAppearance.name.rawValue,
                       barAppearance: button.effectiveAppearance.name.rawValue,
                       scale: button.window?.backingScaleFactor ?? 2, bounds: button.bounds.size)
        }
        if let frame, frame == lastGlyphFrame, template ? button.image != nil : glyphLayer?.contents != nil { return }
        lastGlyphFrame = frame
        let img = MenuBarRenderer.image(style: settings.menuBarStyle, g, template: template)
        // Template mode ("None" colour) needs AppKit's automatic menu-bar tinting, which only happens
        // via button.image - it is a static, rarely-updating style, so the layout cost is irrelevant
        // there. Every other style takes the fast CA path.
        if template {
            if glyphLayer?.contents != nil { glyphLayer?.contents = nil }
            button.image = img
            return
        }
        if button.image != nil { button.image = nil }
        // Reserve the width via statusItem.length ONLY when it actually changes (this is the part that
        // legitimately needs layout); the per-frame path below touches nothing but layer contents.
        if abs(statusItem.length - img.size.width) > 0.5 { statusItem.length = img.size.width }
        if let l = glyphLayer {
            let scale = button.window?.backingScaleFactor ?? 2
            let r = NSRect(x: (button.bounds.width - img.size.width) / 2,
                           y: (button.bounds.height - img.size.height) / 2,
                           width: img.size.width, height: img.size.height)
            if l.frame != r { l.frame = r }
            if l.contentsScale != scale { l.contentsScale = scale }
            var pr = NSRect(origin: .zero, size: img.size)
            l.contents = img.cgImage(forProposedRect: &pr, context: nil, hints: nil)
        }
    }

    /// The one entry point for the menu card, from the status item and from every QA hook.
    @objc private func togglePopover() {
        if menuPanel != nil { closeMenuPanel() } else { showMenuPanel() }
    }

    // MARK: - Login item
    // SMAppService registers the app bundle by identity, so it survives the app being moved,
    // renamed, or translocated (the raw-plist approach captured the executable path at toggle
    // time and silently broke in all three cases). The legacy plist is still honored
    // as "installed" and removed on toggle-off, and remains the fallback if registration fails
    // (e.g. an unsigned dev build in an unusual location).

    private var loginPlist: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/com.maz.burndown.plist")
    }
    private func isLoginInstalled() -> Bool {
        if SMAppService.mainApp.status == .enabled { return true }
        return FileManager.default.fileExists(atPath: loginPlist.path)
    }
    /// The copy of the app a login item should start.
    ///
    /// `Bundle.main` is the RUNNING copy, which during development is the build inside the project
    /// folder. Registering that meant every login started a build from a Google Drive folder: the
    /// wrong copy, often a stale one, silently broken whenever Drive had not mounted yet, and
    /// impossible to tell apart from the real app once both were sitting in the menu bar. If there
    /// is an installed copy, that is the one that should start at login.
    private var loginTargetExecutable: String {
        let running = Bundle.main.executablePath ?? ""
        let installed = "/Applications/\(kAppName).app/Contents/MacOS/\(kAppName)"
        if running.hasPrefix("/Applications/") { return running }
        if FileManager.default.isExecutableFile(atPath: installed) { return installed }
        return running
    }

    private func setLogin(_ on: Bool) {
        if on {
            do {
                try SMAppService.mainApp.register()
                // A LaunchAgent left by an earlier build would ALSO fire at login, so the machine
                // would start two copies: the exact situation the single-instance guard now catches
                // at launch, but better not created in the first place. Only ours is removed, by
                // the same ownership test the off branch uses.
                removeOwnLoginPlist()
            }
            catch {
                // Fall back to the legacy LaunchAgent so the toggle still works for dev builds.
                let bin = loginTargetExecutable
                let xml = """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0"><dict>
                  <key>Label</key><string>com.maz.burndown</string>
                  <key>ProgramArguments</key><array><string>\(bin)</string></array>
                  <key>RunAtLoad</key><true/><key>KeepAlive</key><false/>
                  <key>ProcessType</key><string>Interactive</string>
                </dict></plist>
                """
                try? xml.write(to: loginPlist, atomically: true, encoding: .utf8)
            }
        } else {
            try? SMAppService.mainApp.unregister()
            removeOwnLoginPlist()
        }
    }

    /// Delete the legacy LaunchAgent, but only when it is actually OURS: one whose ProgramArguments
    /// point at this bundle. Never remove a hand-managed or third-party agent that happens to share
    /// the label, and never leave the user with no login item they did not ask to lose.
    private func removeOwnLoginPlist() {
        if let d = try? Data(contentsOf: loginPlist),
           let plist = try? PropertyListSerialization.propertyList(from: d, options: [], format: nil) as? [String: Any],
           let args = plist["ProgramArguments"] as? [String],
           let first = args.first,
           // Either the copy we would register today, or the running one: an entry written by
           // an earlier build pointing at a development path still has to be removable.
           first == loginTargetExecutable || first == (Bundle.main.executablePath ?? "") {
            try? FileManager.default.removeItem(at: loginPlist)
        }
    }

    private func openLogs() {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/burndown")
        NSWorkspace.shared.open(dir)
        closeMenuPanel()
    }

    // Settings → Charts & Data → Reset: clear stored chart history + truncate the diagnostic log.
    private func resetData() {
        liveActivity.resetHistory()
        let log = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/burndown/live-debug.log")
        try? "".write(to: log, atomically: true, encoding: .utf8)
    }

    // MARK: - Wiring

    private func bind() {
        engine.$snapshot.receive(on: RunLoop.main)
            .sink { [weak self] s in
                guard let self else { return }
                // A plan with no session limit shows the week alone, and seven styles exist only to
                // draw session and week together. One of those, left over from before the plan
                // changed, put the week in the session's slot and its time left where the week
                // goes. Same correction Settings makes when "Menu bar shows" leaves Both.
                if s.sessionLimitAbsent, !self.settings.menuBarStyle.supports(.weekly) {
                    self.settings.menuBarStyle = MenuBarStyle.allCases.first { $0.supports(.weekly) && !$0.isRetired } ?? .pulse
                }
                // Detect a change in the live token figure → kick the odometer roll.
                let t = "≈" + fmtTok(s.sessionFresh)
                if !self.lastTokText.isEmpty && t != self.lastTokText {
                    self.rollFrom = self.lastTokText; self.rollPhase = 0
                }
                self.lastTokText = t
                self.ensureAnimating()
                // For LIVE styles the animator is the sole glyph renderer (setImage recomposites the
                // menu bar, so double-rendering from here + the animator was pinning a core). Static
                // styles have no animator, so they must render on data change.
                if !self.settings.menuBarStyle.isLive { self.updateStatusItem(s) }
                self.updateTideLine()   // data changed (~2s cadence): repaint the static remaining-fill
                if self.settings.alertsEnabled {
                    self.alerts.enable()   // idempotent; prompts for permission the first time
                    self.alerts.check(session: s.sessionPct, weekly: s.weeklyPct,
                                      opus: s.apiOpus?.pct, sonnet: s.apiSonnet?.pct,
                                      // A cap with no reset time of its own resets with the week.
                                      caps: s.modelLimits.map { AlertCap(label: $0.label, pct: $0.pct,
                                                                         reset: $0.resetAt ?? s.weeklyResetAt) },
                                      sessionReset: s.sessionResetAt, weeklyReset: s.weeklyResetAt,
                                      burn: self.liveActivity.rate,
                                      forecastMin: forecastMinutes(self.liveActivity.usageSamples, current: s.sessionPct, resetAt: s.sessionResetAt),
                                      // The DISPLAY name, so an alert names the chat the way the reader sees it everywhere
                                      // else rather than reverting to whatever the log called it.
                                      topChat: self.liveActivity.activeStreams
                                          .max(by: { $0.tok < $1.tok })
                                          .map { ChatNames.shared.display($0.name) },
                                      s: self.settings)
                    self.alerts.checkBudgetRunaway(burn: self.liveActivity.rate,
                                                   records: self.engine.records, s: self.settings)
                    self.alerts.checkWeeklyDigest(records: self.engine.records, s: self.settings)
                }
            }.store(in: &cancellables)

        // Live token flow: redraw (sparkline / idle needle), keep the animator alive,
        // nudge a quick local rescan, and switch to the fast cadence while active.
        liveActivity.objectWillChange
            .sink { [weak self] in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.ensureAnimating()
                    // Live styles render via the animator only (see above); do not also setImage here.
                    if !self.settings.menuBarStyle.isLive { self.updateStatusItem(self.engine.snapshot) }
                    if self.liveActivity.active != self.activeRefresh {
                        self.activeRefresh = self.liveActivity.active
                        // Tokens just started → speed up immediately (don't wait out a long idle tick).
                        if self.liveActivity.active && self.settings.smartRefresh {
                            self.liveInterval = min(self.activePeriod, Double(self.settings.refreshSeconds))
                            self.scheduleLive()
                        }
                    }
                    // (No quickRefresh here: the live loop already refreshes on its own cadence, and
                    // re-scanning the logs on every token-flow tick was redundant CPU.)
                }
            }.store(in: &cancellables)

        // Re-render the menu bar when any setting changes. objectWillChange fires
        // BEFORE the value updates, so defer to the next runloop to read the new value.
        lastCardOutlineSig = cardOutlineSignature
        settings.objectWillChange
            .sink { [weak self] in
                DispatchQueue.main.async {
                    guard let self else { return }
                    // A grip drag changes ONLY the card's own geometry, and this sink cannot tell
                    // that from an accent change, so every mouse-moved event during a resize was
                    // re-applying the theme across seven windows and rebuilding the menu bar glyph
                    // from scratch. None of that can be affected by the card's width. Skipping it
                    // for the length of the drag is most of why resizing used to stutter; the
                    // mouse-up path below repaints once, so nothing can be left stale.
                    guard !self.settings.cardResizeInFlight else { return }
                    self.applyTheme()
                    self.ensureAnimating()
                    self.updateStatusItem(self.engine.snapshot)
                    // Four of those settings redraw the card's own outline or how much of it can be
                    // seen through, and the window shadow is cached against that outline. Compared
                    // rather than acted on, because this sink fires for every setting in the app.
                    let sig = self.cardOutlineSignature
                    if sig != self.lastCardOutlineSig {
                        self.lastCardOutlineSig = sig
                        self.refreshCardShadows("settings")
                    }
                }
            }
            .store(in: &cancellables)

        // dropFirst: a @Published sink is handed the CURRENT value when it subscribes, so this ran at
        // every launch as if the user had just opted in, and forced a second usage fetch a moment
        // after the launch fetch. The launch value is applied where the engine is set up.
        settings.$usageAPI.dropFirst().receive(on: RunLoop.main)
            .sink { [weak self] on in
                guard let self else { return }
                self.engine.usageEnabled = on
                if on { self.engine.fetchLive(force: true) }   // opted in: fetch right away
            }.store(in: &cancellables)

        settings.$refreshSeconds.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rescheduleTimers() }.store(in: &cancellables)

        // How deep the record scan reaches, driven by the GREEDIEST chart on the card rather than
        // by the global day span alone. A per-chart window can now ask for more history than the
        // global setting retains, and a chart drawing a 30-day window against 14 days of records
        // would simply show a short line: indistinguishable, to the reader, from thirty quiet days.
        // Growing the depth triggers a deep scan so the longer chart fills in right away instead of
        // waiting for the next 10-minute pass.
        let applyDepth: () -> Void = { [weak self] in
            guard let self else { return }
            let days = self.settings.deepestChartDays
            let grew = days > self.engine.recordDays
            self.engine.recordDays = days
            if grew { self.engine.fullScan() }
        }
        settings.$chartDays.receive(on: RunLoop.main)
            .sink { _ in DispatchQueue.main.async(execute: applyDepth) }.store(in: &cancellables)
        settings.$chartSpans.receive(on: RunLoop.main)
            .sink { _ in DispatchQueue.main.async(execute: applyDepth) }.store(in: &cancellables)
        settings.$chartDayspans.receive(on: RunLoop.main)
            .sink { _ in DispatchQueue.main.async(execute: applyDepth) }.store(in: &cancellables)
        settings.$chartKinds.receive(on: RunLoop.main)
            .sink { _ in DispatchQueue.main.async(execute: applyDepth) }.store(in: &cancellables)

        settings.$smartRefresh.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rescheduleTimers() }.store(in: &cancellables)

        settings.$floatingShown.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncFloating() }.store(in: &cancellables)

        settings.$floatingChrome.receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.settings.floatingShown else { return }
                let old = self.floatingPanel; self.floatingPanel = nil; old?.close(); self.showFloating()
            }.store(in: &cancellables)

        settings.$pinnedOnTop.receive(on: RunLoop.main)
            .sink { [weak self] on in self?.floatingPanel?.level = on ? .floating : .normal }.store(in: &cancellables)

        settings.$dockEdge.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncEdgeDock() }.store(in: &cancellables)

        settings.$tideLine.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.syncTideLine() }.store(in: &cancellables)

        settings.$tideEdge.receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuildTidePanels(); self?.updateTidePeek() }.store(in: &cancellables)

        // Ember Line style / flames / glow: apply live.
        settings.$tideStyle.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideFlames.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideGlow.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideThickness.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideSparks.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideSmoke.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideLength.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideOpacity.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tideDisplays.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTideLine() }.store(in: &cancellables)
        settings.$tidePeek.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateTidePeek() }.store(in: &cancellables)

        settings.$windowOpacity.receive(on: RunLoop.main)
            .sink { [weak self] v in self?.applyWindowOpacity(v) }.store(in: &cancellables)
    }

    // Apply the overall window-transparency slider to every translucent surface, live.
    private func applyWindowOpacity(_ v: Double) {
        let a = CGFloat(max(0.1, min(1, v)))
        menuPanel?.alphaValue = a
        floatingPanel?.alphaValue = a
        edgePanel?.alphaValue = a
    }

    // The animator is a SELF-RESCHEDULING timer whose rate adapts to what is actually moving, so idle
    // costs almost nothing. A fixed 30fps loop was the app's whole idle CPU: the idle fire breath is a
    // 0.12-0.20 Hz wave (a 5-8s cycle) that looks identical sampled at 2fps. So idle ticks at 2fps,
    // ramping up only while tokens flow or a value is settling, and stopping entirely when a
    // non-breathing style has nothing left to move.
    private func ensureAnimating() {
        if settings.menuBarStyle.isLive || settings.tideLine {
            if animTimer == nil { lastAnimUptime = ProcessInfo.processInfo.systemUptime; scheduleAnimTick(0.03) }
        } else {
            animTimer?.invalidate(); animTimer = nil
            displayNeedle = 0; rollPhase = 1
        }
    }

    private func scheduleAnimTick(_ delay: TimeInterval) {
        animTimer?.invalidate()
        let t = Timer(timeInterval: delay, repeats: false) { [weak self] _ in self?.animFrame() }
        RunLoop.main.add(t, forMode: .common); animTimer = t
    }

    private func animFrame() {
        // Real elapsed time since the last tick, so motion is identical at any tick rate.
        let now = ProcessInfo.processInfo.systemUptime
        let dt = min(0.75, max(0.001, now - lastAnimUptime))
        lastAnimUptime = now
        let frames = dt * 30                                         // "how many 30fps frames' worth"
        animPhase += dt                                             // BurnClock.elapsed: real seconds
        let bs = engine.snapshot
        burnClock.elapsed = animPhase
        // The burn clock rides the primary gauge: the session, or the week where the plan has
        // no session limit, against that gauge's own alert threshold.
        let primaryAt = bs.sessionLimitAbsent ? settings.alertWeeklyAt : settings.alertSessionAt
        burnClock.retier(usage: bs.primaryPct, over: bs.primaryOver, burnRatio: displayNeedle * 2,
                         threshold: primaryAt, tokensFlowing: liveActivity.active)
        // Frame-rate-independent easing (matches the old per-frame constants at 30fps).
        let target = liveActivity.active ? liveActivity.norm : 0.0   // needle falls to rest when idle
        displayNeedle += (target - displayNeedle) * (1 - pow(0.82, frames))   // was 0.18/frame
        if abs(target - displayNeedle) < 0.004 { displayNeedle = target }
        let heatTarget = burnClock.tier.heat                         // ~1.1s settle
        displayHeat += (heatTarget - displayHeat) * (1 - pow(0.94, frames))   // was 0.06/frame
        if abs(heatTarget - displayHeat) < 0.002 { displayHeat = heatTarget }
        if rollPhase < 1 { rollPhase = min(1, rollPhase + 0.07 * frames) }
        // Beacon: advance the wink clock exactly once per frame. Every knob is read live, so dragging a
        // slider in Settings changes the next wink (and the current one's shape) with no restart.
        // "Follows burn": the gap itself becomes the signal - up to 4x faster at full token rate, back to
        // your setting when nothing is flowing. The rhythm tells you Claude is working without you reading
        // a number. (displayNeedle is the eased live rate the other live styles already ride.)
        let every = settings.beaconFollowsBurn ? settings.beaconEvery / (1 + 3 * max(0, min(1, displayNeedle)))
                                               : settings.beaconEvery
        // "Double-wink near the limit": the shape carries the warning, so a glance is enough.
        let hot = bs.primaryOver || bs.primaryPct >= primaryAt
        let curve: BeaconCurve = (settings.beaconAlertBeat && hot) ? .beat : settings.beaconCurve
        beaconEnv = beaconClock.envelope(at: animPhase, every: every, jitter: settings.beaconJitter,
                                         length: settings.beaconLength, curve: curve)
            * max(0, min(1, settings.beaconStrength))

        // The tick RATE is the frame rate now, so render the (small, cheap) glyph every tick - EXCEPT for
        // Beacon, whose glyph is bit-identical between winks. Every input it draws from is in the key
        // below, so an unchanged key means an unchanged image, and recompositing the menu bar 10x a
        // second for the same pixels is the whole idle cost of a breathing style. (Anything NOT in this
        // key must not be able to change the Beacon glyph.)
        var skipGlyph = false
        if settings.menuBarStyle == .beacon {
            let key = [String(Int((beaconEnv * 512).rounded())), String(Int((bs.sessionPct * 1e4).rounded())),
                       String(Int((bs.weeklyPct * 1e4).rounded())), settings.accentHex,
                       settings.menuBarShow.rawValue, settings.menuNumberFormat.rawValue,
                       settings.menuBoldDigits ? "b" : "r",
                       // Sign-in only reaches the glyph through the "--" placeholder, which needs both
                       // metrics at zero. Guarding it keeps isSignedIn() (not free) off the 10fps path.
                       (bs.sessionPct == 0 && bs.weeklyPct == 0) ? (engine.isSignedIn() ? "in" : "out") : "-",
                       liveActivity.active ? "live" : "idle",
                       settings.beaconMark.rawValue, String(Int(settings.beaconGlow * 100)),
                       settings.beaconUsageColor ? "u" : "a",
                       NSApp.effectiveAppearance.name.rawValue].joined(separator: "|")
            skipGlyph = (key == lastBeaconKey)
            lastBeaconKey = key
        }
        if !skipGlyph { updateStatusItem(bs) }
        // The Ember Line breath. Its own motion is slow (flame sway ~0.32 Hz, breath on the tier
        // period), so 10fps is ~30 samples/cycle - continuous to the eye. It invalidates ONLY the
        // burn-front strip; the static remaining-fill repaints on the ~2s data-change sink.
        if settings.tideLine, now - lastTideUptime >= 1.0 / 10.0 {
            lastTideUptime = now
            let tidePhase = animPhase - 0.25 * burnClock.period   // the one sanctioned 0.25 lag
            // Visible panels only. The breath step drove EVERY panel unconditionally, so a tide
            // line hidden on a full-screen space or on a display the user had switched it off for
            // still laid itself out on every frame, forever, to animate something nobody could see.
            for p in tidePanels where p.isVisible {
                (p.contentView as? TideLineView)?.advanceBreath(phase: tidePhase, period: burnClock.period)
            }
        }

        // Pick the next interval from what is moving. Fully settled + nothing that breathes → STOP.
        let settled = !liveActivity.active && displayNeedle == target && rollPhase >= 1
            && abs(heatTarget - displayHeat) < 0.002
        let breathes = settings.menuBarStyle.burnsIdle || settings.tideLine
        if settled && !breathes { animTimer?.invalidate(); animTimer = nil; return }
        // Rate DERIVED from the motion (BurnTier.renderFPS = ~14x the tier's fastest Hz, clamped
        // 10...30). Idle sways at 0.20 Hz with a sub-pixel excursion, so 10fps is already continuous
        // to the eye; a 2.4 Hz redline flick gets the full 30. Smooth everywhere, wasteful nowhere.
        // (A glyph rebuild is ~90us - see CUB_BENCH - so even 30fps is ~0.3%.)
        // A wink is over in under half a second, so sample it at the full rate whatever the tier says -
        // at the idle 10fps the ramp would land in 4 frames and read as a stutter, not a blink.
        let winking = animPhase - beaconClock.firedAt < beaconClock.length + 0.05
        let fps = (settings.menuBarStyle == .beacon && winking) ? 30 : burnClock.tier.renderFPS
        scheduleAnimTick(1.0 / fps)
    }

    // Smart refresh = gradual backoff: snap to the fast cadence the moment tokens flow,
    // then ramp the interval back up (2s → ~3 → 5 → 8 … → your chosen interval) as things
    // stay quiet - so we update live when it matters but don't keep hitting the usage
    // endpoint when nothing's happening. Smart off = the fixed interval, always.
    // (That cadence is for the LOCAL readings: burn, tokens, cost. The usage service is asked no
    // more often than the chosen interval however fast this loop ticks: see FetchSchedule.)
    private func nextLiveInterval() -> Double {
        let base = Double(settings.refreshSeconds)
        if !settings.smartRefresh { return base }
        if liveActivity.active { return min(activePeriod, base) }   // burning → fast
        return min(base, max(activePeriod, liveInterval * 1.6))     // quiet → ramp toward base
    }

    private func scheduleLive() {
        liveTimer?.invalidate()
        engine.refreshPeriod = liveInterval
        engine.refreshAnchor = Date()              // restart the LIVE countdown/fill
        // Land on the moment the usage fetch is allowed again when that comes before the next
        // ordinary tick. A fetch that went out off the beat (a 429 retry, a manual refresh) would
        // otherwise leave the next tick a fraction short of the interval, be refused, and cost a
        // whole extra interval of stale numbers.
        let wait = engine.liveFetchWait
        let due = (wait > 0 && wait < liveInterval) ? wait + 0.05 : liveInterval
        let t = Timer(timeInterval: max(1, due), repeats: false) { [weak self] _ in self?.liveTick() }
        RunLoop.main.add(t, forMode: .common); liveTimer = t
    }

    private func liveTick() {
        engine.fetchLive()                         // usage % (goes out only when the user's interval allows)
        engine.refreshAPISpend()                   // developer-API spend (self-throttled to ≥5m; no-op if no key)
        engine.quickRefresh()                      // local burn / tokens / cost (cheap)
        liveActivity.recordBurn()                  // one Burn point per refresh
        liveActivity.recordUsage(session: engine.snapshot.recordedSessionPct, weekly: engine.snapshot.weeklyPct)   // Usage point (self-throttled to ~1/min)
        liveInterval = nextLiveInterval()          // gradual backoff
        scheduleLive()
    }

    private func rescheduleTimers() {
        fullTimer?.invalidate()
        // The one place the "Refresh every" setting reaches the usage service's polling rate.
        engine.autoFetchInterval = FetchSchedule.minInterval(refreshSeconds: settings.refreshSeconds)
        liveInterval = settings.smartRefresh
            ? (liveActivity.active ? min(activePeriod, Double(settings.refreshSeconds)) : Double(settings.refreshSeconds))
            : Double(settings.refreshSeconds)
        scheduleLive()
        let full = Timer(timeInterval: 600, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.engine.fullScan()
            let auto = self.settings.autoUpdateCheck
            let cadence = self.settings.updateCadence
            DispatchQueue.main.async {
                Updater.shared.checkInBackgroundIfDue(enabled: auto, cadence: cadence)
            }
        }
        RunLoop.main.add(full, forMode: .common); fullTimer = full
    }

    // LIVE pressed → force a refresh and restart the cycle immediately.
    /// QA (CUB_QA_TAPLOG=1): narrate the card's own controls firing.
    ///
    /// A control whose gesture never arrives and a control whose handler ran but changed nothing
    /// visible look identical from outside the app, and "the LIVE badge does nothing" was reported
    /// as the first when it is the second. Reading the code cannot tell them apart either; only a
    /// real click and a line of output can.
    static let tapLog = ProcessInfo.processInfo.environment["CUB_QA_TAPLOG"] != nil

    /// QA (CUB_QA_SHADOW=1): narrate every window-shadow recomputation and where it came from.
    ///
    /// The window shadow is drawn by the window server OUTSIDE the view tree, so cacheDisplay and
    /// every other in-process capture render the card without it. A stale shadow is therefore
    /// invisible to the screenshot harness, and the only thing that can be checked mechanically is
    /// that each call site fires when it should.
    static let shadowLog = ProcessInfo.processInfo.environment["CUB_QA_SHADOW"] != nil

    /// QA (CUB_QA_TAPTEST=x,y[;x,y...]): click points in the menu card from INSIDE the app.
    ///
    /// The obvious test, a synthesized CGEvent at the control's screen position, needs Accessibility
    /// permission that a headless QA runner does not have and cannot be given from here: the events
    /// are dropped silently, so a dead control and a dropped event look identical. This posts the
    /// mouse-down/up into the panel itself, which still goes through AppKit hit-testing and SwiftUI
    /// gesture delivery, and prints what hitTest found on the way so the two can be told apart.
    /// Coordinates are POINTS from the panel's TOP-LEFT; the panel can sit on a second display at a
    /// negative x, where a screenshot of the main display cannot see it at all.
    private func runTapTest() {
        guard let spec = ProcessInfo.processInfo.environment["CUB_QA_TAPTEST"],
              let panel = menuPanel else { return }
        // KEY FIRST, and say so. SwiftUI delivers a tap through the responder chain, and a panel
        // that never became key drops every synthesized down/up on the floor: the harness then
        // reports "the control did nothing" for a control that was never offered the event, which
        // is the one answer it must not give. Asserted rather than assumed, so a run that could
        // not take key is a stated failure and not a silent pass.
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard panel.isKeyWindow else {
            print("CUB_TAP taptest=not-key canKey=\(panel.canBecomeKey) "
                  + "keyWindow=\(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "nil")")
            fflush(stdout)
            return
        }
        for point in spec.split(separator: ";") {
            let n = point.split(separator: ",").compactMap { Double($0) }
            guard n.count == 2 else { print("CUB_TAP taptest=bad-spec \(point)"); continue }
            let loc = NSPoint(x: n[0], y: panel.frame.height - n[1])
            let hit = panel.contentView?.hitTest(loc)
            print("CUB_TAP taptest at=\(n[0]),\(n[1]) "
                  + "hitTest=\(hit.map { String(describing: type(of: $0)) } ?? "nil") "
                  + "key=\(panel.isKeyWindow) canKey=\(panel.canBecomeKey) "
                  + "acceptsFirstMouse=\(hit?.acceptsFirstMouse(for: nil) ?? false)")
            for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let e = NSEvent.mouseEvent(with: t, location: loc, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: panel.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 1,
                                                 pressure: t == .leftMouseDown ? 1 : 0) else { continue }
                panel.sendEvent(e)
            }
            Thread.sleep(forTimeInterval: 0.15)
        }
        fflush(stdout)
    }

    private func manualRefresh() {
        if Self.tapLog { print("CUB_TAP manualRefresh at=\(Date().timeIntervalSince1970)"); fflush(stdout) }
        engine.fetchLive(force: true)
        engine.quickRefresh()
        liveActivity.recordBurn()                  // a manual refresh adds a Burn point too
        liveActivity.recordUsage(session: engine.snapshot.recordedSessionPct, weekly: engine.snapshot.weeklyPct)
        rescheduleTimers()
    }
}

// QA: diagnose notification delivery (auth status + request + add errors), then exit.
if ProcessInfo.processInfo.environment["CUB_NOTIFTEST"] != nil {
    let c = UNUserNotificationCenter.current()
    c.getNotificationSettings { s in
        print("authStatus=\(s.authorizationStatus.rawValue)  (0=notDetermined 1=denied 2=authorized 3=provisional)")
        c.requestAuthorization(options: [.alert, .sound]) { ok, err in
            print("requestAuthorization ok=\(ok) err=\(err.map { String(describing: $0) } ?? "nil")")
            let n = UNMutableNotificationContent(); n.title = "Burndown test"; n.body = "diagnostic"; n.sound = .default
            c.add(UNNotificationRequest(identifier: UUID().uuidString, content: n, trigger: nil)) { e in
                print("add err=\(e.map { String(describing: $0) } ?? "nil")")
            }
        }
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 4))
    exit(0)
}

// QA: render the style sheet and exit, when asked.
if let flamePath = ProcessInfo.processInfo.environment["CUB_SNAP_FLAME"] {
    StyleSheet.renderFlames(to: flamePath)
    exit(0)
}
if let burnPath = ProcessInfo.processInfo.environment["CUB_SNAP_BURN"] {
    StyleSheet.renderBurners(to: burnPath)
    exit(0)
}
if ProcessInfo.processInfo.environment["CUB_BEACON_DIAG"] != nil {
    StyleSheet.beaconDiag()
    exit(0)
}
if let beaconPath = ProcessInfo.processInfo.environment["CUB_SNAP_BEACON"] {
    StyleSheet.renderBeacon(to: beaconPath)
    exit(0)
}
if let fs = ProcessInfo.processInfo.environment["CUB_SNAP_FLAMESIZE"] {
    StyleSheet.renderFlameSizes(to: fs)
    exit(0)
}
if ProcessInfo.processInfo.environment["CUB_BENCH"] != nil {
    StyleSheet.bench()
    exit(0)
}
if ProcessInfo.processInfo.environment["CUB_SCAN_SELFTEST"] != nil {
    print(UsageEngine.scanSelfTest())
    exit(0)
}
// QA: check, by drawing, which menu bar styles may skip a frame that would be the same picture.
if ProcessInfo.processInfo.environment["CUB_GLYPH_SELFTEST"] != nil {
    let report = MenuBarRenderer.stillSelfTest()
    print(report)
    exit(report.hasSuffix("PASS") ? 0 : 1)
}
// QA: run the full-history scan headlessly and report what it found, so the Insights totals can be
// checked against the logs without opening a window. Prints how many records were copies of a
// resumed conversation, which is the number that used to be counted twice.
if ProcessInfo.processInfo.environment["CUB_SCAN_DUMP"] != nil {
    let (recs, sessions) = UsageEngine().scanFilesSync()
    let tokens = recs.reduce(0) { $0 + $1.totalTokens }
    let cost = recs.reduce(0.0) { $0 + $1.cost }
    print(String(format: "records=%ld chats=%ld tokens=%ld cost=%.2f",
                 recs.count, sessions.count, tokens, cost))
    exit(0)
}
if ProcessInfo.processInfo.environment["CUB_MOTION_DIAG"] != nil {
    StyleSheet.motionDiag()
    exit(0)
}
if let solo = ProcessInfo.processInfo.environment["CUB_SNAP_SOLO"],
   let out = ProcessInfo.processInfo.environment["CUB_SOLO_OUT"] {
    MainActor.assumeIsolated { StyleSheet.renderSolo(solo, to: out) }
    exit(0)
}
if let tidePath = ProcessInfo.processInfo.environment["CUB_SNAP_TIDE"] {
    MainActor.assumeIsolated { StyleSheet.renderTide(to: tidePath) }
    exit(0)
}
if let aboutPath = ProcessInfo.processInfo.environment["CUB_SNAP_ABOUT"] {
    MainActor.assumeIsolated { StyleSheet.renderAbout(to: aboutPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil) }
    exit(0)
}
if ProcessInfo.processInfo.environment["CUB_TIDE_DIAG"] != nil {
    // Verify per-screen edge geometry: for every display, print its frame and the tide-line
    // frame for each edge, so we can confirm full-span + flush-to-edge across multiple screens.
    let t = kTideThick
    for (i, s) in NSScreen.screens.enumerated() {
        let f = s.frame
        print("screen[\(i)] frame = \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
        print("   top    = \(Int(f.minX)),\(Int(f.maxY - t)) \(Int(f.width))x\(Int(t))  (spans full width, flush to very top)")
        print("   bottom = \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(t))")
        print("   left   = \(Int(f.minX)),\(Int(f.minY)) \(Int(t))x\(Int(f.height))  (spans full height)")
        print("   right  = \(Int(f.maxX - t)),\(Int(f.minY)) \(Int(t))x\(Int(f.height))")
    }
    exit(0)
}
if let csv = ProcessInfo.processInfo.environment["CUB_CONTRAST"] {
    ContrastAudit.run(to: csv, raw: ProcessInfo.processInfo.environment["CUB_CONTRAST_RAW"] != nil)
    exit(0)
}
if let snapPath = ProcessInfo.processInfo.environment["CUB_SNAP"] {
    StyleSheet.render(to: snapPath)
    exit(0)
}
// One menu-bar glyph on transparency, so the hero composite can show the icon sitting in a real
// menu bar. CUB_SNAP_GLYPH=/path.png [CUB_GLYPH_STYLE=smolder].
if let gPath = ProcessInfo.processInfo.environment["CUB_SNAP_GLYPH"] {
    let style = MenuBarStyle(rawValue: ProcessInfo.processInfo.environment["CUB_GLYPH_STYLE"] ?? "") ?? .smolder
    StyleSheet.renderGlyph(style, to: gPath)
    exit(0)
}
if let popPath = ProcessInfo.processInfo.environment["CUB_SNAP_POP"] {
    MainActor.assumeIsolated { StyleSheet.renderPopover(to: popPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil) }
    exit(0)
}
if let wPath = ProcessInfo.processInfo.environment["CUB_SNAP_WIDGET"] {
    MainActor.assumeIsolated { StyleSheet.renderWidget(to: wPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil) }
    exit(0)
}
if let iPath = ProcessInfo.processInfo.environment["CUB_SNAP_INSIGHTS"] {
    MainActor.assumeIsolated { StyleSheet.renderInsights(to: iPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil) }
    exit(0)
}
if let aPath = ProcessInfo.processInfo.environment["CUB_SNAP_ACCOUNT"] {
    MainActor.assumeIsolated { StyleSheet.renderAccount(to: aPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil) }
    exit(0)
}
if let sPath = ProcessInfo.processInfo.environment["CUB_SNAP_SETTINGS"] {
    MainActor.assumeIsolated { StyleSheet.renderSettings(to: sPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil) }
    exit(0)
}
if let cPath = ProcessInfo.processInfo.environment["CUB_SNAP_CHARTS"] {
    MainActor.assumeIsolated { StyleSheet.renderChartSheet(to: cPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil,
                                                           usage: ProcessInfo.processInfo.environment["CUB_USAGE"] != nil) }
    exit(0)
}
if let wsPath = ProcessInfo.processInfo.environment["CUB_SNAP_WIDGETS"] {
    MainActor.assumeIsolated { StyleSheet.renderWidgetSheet(to: wsPath, dark: ProcessInfo.processInfo.environment["CUB_DARK"] != nil,
                                                            horizontal: ProcessInfo.processInfo.environment["CUB_HORIZ"] != nil) }
    exit(0)
}
if let wPath = ProcessInfo.processInfo.environment["CUB_SNAP_WELCOME"] {
    // QA: render all four welcome-tour pages side by side (CUB_DARK=1 for dark).
    MainActor.assumeIsolated {
        let dark = ProcessInfo.processInfo.environment["CUB_DARK"] != nil
        let settings = StyleSheet.qaSettings()
        let view = HStack(spacing: 12) {
            ForEach(0..<4, id: \.self) { i in
                WelcomeView(settings: settings, engine: UsageEngine(), openAccount: {}, initialPage: i)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.black.opacity(0.15)))
            }
        }
        .padding(14)
        .background(dark ? Color.black.opacity(0.9) : Color(white: 0.93))
        .environment(\.colorScheme, dark ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        // The renderer MUST be told a width. The tour view is sized by its window now (it used to
        // hard-frame itself to 340, which is why the Account window trap kept reappearing), so with
        // nothing proposed each of the four pages expands to fill infinity and the contact sheet
        // came out eight thousand pixels wide. Four pages at the card width, plus the gaps and the
        // padding around them.
        let pageW: CGFloat = 340, pageH: CGFloat = 430
        renderer.proposedSize = ProposedViewSize(width: pageW * 4 + 12 * 3 + 28, height: pageH + 28)
        if let img = renderer.nsImage, let tiff = img.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: wPath))
        }
    }
    exit(0)
}
if ProcessInfo.processInfo.environment["CUB_COST"] != nil {
    UsageEngine().cliDump()
    exit(0)
}
// Troubleshooting flag for the docked widget: prints the frontmost app, the persisted
// dockEdge, and every on-screen window owned by Claude Desktop (pid/layer/bounds), so a
// user can report whether window detection, which drives placement, finds Claude's window.
if ProcessInfo.processInfo.environment["CUB_EDGE"] != nil {
    let bundleID = "com.anthropic.claudefordesktop"
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "nil"
    print("frontmost:", front)
    print("dockEdge setting:", UserDefaults.standard.string(forKey: "dockEdge") ?? "(unset → off)")
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    print("claude instances:", apps.count)
    guard let app = apps.first(where: { !$0.isTerminated }) else { print("→ no running Claude app found"); exit(0) }
    let pid = Int(app.processIdentifier)
    print("claude pid:", pid, "active:", app.isActive)
    // ALL windows (every Space, on and off screen) so we can see windows even when Claude
    // is in the background, and whether they belong to the main pid or an Electron helper.
    let infos = (CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    print("windows total (all spaces):", infos.count)
    var owned = 0, qualified = 0, claudeNamed = 0
    for w in infos {
        let wpid = w[kCGWindowOwnerPID as String] as? Int ?? -1
        let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
        let byMain = wpid == pid
        let byName = owner.lowercased().contains("claude")
        guard byMain || byName else { continue }
        if byMain { owned += 1 }
        if byName { claudeNamed += 1 }
        let layer = w[kCGWindowLayer as String] as? Int ?? -999
        let onScreen = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
        var dims = "?"; var big = false
        if let bd = w[kCGWindowBounds as String] as? NSDictionary, let cg = CGRect(dictionaryRepresentation: bd as CFDictionary) {
            dims = "\(Int(cg.minX)),\(Int(cg.minY)) \(Int(cg.width))x\(Int(cg.height))"
            big = cg.width > 200 && cg.height > 200
        }
        if byMain && layer == 0 && big { qualified += 1 }
        print("  owner='\(owner)' pid=\(wpid) byMainPid=\(byMain) layer=\(layer) onScreen=\(onScreen) bounds=\(dims) big=\(big)")
    }
    print("windows owned by Claude MAIN pid:", owned, "→ qualifying:", qualified, "| windows named Claude (any pid):", claudeNamed)
    // Is the LIVE app (login-agent instance) actually placing the edge panel right now?
    if let me = NSRunningApplication.runningApplications(withBundleIdentifier: kBurndownBundleID)
        .first(where: { !$0.isTerminated && Int($0.processIdentifier) != Int(ProcessInfo.processInfo.processIdentifier) }) {
        let mpid = Int(me.processIdentifier)
        let mine = infos.filter { ($0[kCGWindowOwnerPID as String] as? Int) == mpid }
        print("our LIVE app pid:", mpid, "→ windows:", mine.count)
        for w in mine {
            let layer = w[kCGWindowLayer as String] as? Int ?? -999
            let onScreen = (w[kCGWindowIsOnscreen as String] as? Bool) ?? false
            var dims = "?"
            if let bd = w[kCGWindowBounds as String] as? NSDictionary, let cg = CGRect(dictionaryRepresentation: bd as CFDictionary) {
                dims = "\(Int(cg.minX)),\(Int(cg.minY)) \(Int(cg.width))x\(Int(cg.height))"
            }
            let num = w[kCGWindowNumber as String] as? Int ?? -1
            print("  ours: winid=\(num) layer=\(layer) onScreen=\(onScreen) bounds=\(dims)")
        }
    } else { print("our LIVE app: not found running") }
    print("screens:")
    for s in NSScreen.screens { print("  frame=\(s.frame) isPrimary(origin0)=\(s.frame.origin == .zero)") }
    if let r = claudeDockWindowRect(bundleID: bundleID) {
        let onScr = NSScreen.screens.contains { !$0.frame.intersection(r).isNull }
        print("→ claudeDockWindowRect picked (AppKit):", r, "| on a screen:", onScr)
        // Replicate the right-edge placement + clamp exactly, to see what the live app computes.
        let w: CGFloat = 70, h: CGFloat = 159, pad: CGFloat = 14
        let y = r.midY - h / 2
        let outside = r.maxX - pad, inside = r.maxX - w + pad
        let outOnScreen = NSScreen.screens.contains { $0.frame.contains(NSPoint(x: outside + w / 2, y: y + h / 2)) }
        let ox = outOnScreen ? outside : inside
        let placed = clampToScreen(NSRect(x: ox, y: y, width: w, height: h), near: NSPoint(x: r.maxX, y: r.midY))
        print("→ REPLICATED right placement origin:", placed.origin, "| pre-clamp x:", ox, "| win.maxX:", r.maxX)
    } else {
        print("→ claudeDockWindowRect returned nil (no visible window) → widget hidden")
    }
    exit(0)
}

// Local JSON API: `Burndown --json` prints the live numbers in a stable, versioned
// shape (BurndownLive) read from the live cache, then exits. Lets Raycast / Stream Deck / scripts /
// custom statuslines consume Burndown without the UI.
if CommandLine.arguments.contains("--json") {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let cacheURL = home.appendingPathComponent(".config/burndown/live.json")
    let root = ((try? Data(contentsOf: cacheURL)).flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any]
    func win(_ key: String) -> [String: Any]? { root?[key] as? [String: Any] }
    func pct(_ key: String) -> Double? { (win(key)?["utilization"] as? Double).map { min(1.0, max(0.0, $0 / 100.0)) } }
    func reset(_ key: String) -> String? { win(key)?["resets_at"] as? String }
    let live = BurndownLive(
        schemaVersion: 1,
        generatedAt: ISO8601DateFormatter().string(from: Date()),
        plan: root?["plan"] as? String,
        sessionPct: pct("five_hour") ?? 0,
        weeklyPct: pct("seven_day") ?? 0,
        opusPct: pct("seven_day_opus"),
        sonnetPct: pct("seven_day_sonnet"),
        sessionResetAt: reset("five_hour"),
        weeklyResetAt: reset("seven_day"),
        // A cold read of the cache cannot know a live rate or an in-flight session cost.
        // Null is the contract's "unknown"; the running app writes both into
        // ~/.config/burndown/burndown-live.json, which is what statuslines read.
        burnPerMin: nil,
        sessionCost: nil,
        sessionLimitAbsent: (root?["session_limit_absent"] as? Bool) == true ? true : nil,
        modelLimits: (root?["model_limits"] as? [[String: Any]]).flatMap { rows -> [BurndownLiveCap]? in
            let caps = rows.compactMap { r -> BurndownLiveCap? in
                guard let label = r["label"] as? String, let p = r["pct"] as? Double else { return nil }
                return BurndownLiveCap(label: label, pct: min(1.0, max(0.0, p)), resetAt: r["resets_at"] as? String)
            }
            return caps.isEmpty ? nil : caps
        }
    )
    print(encodeBurndownLive(live))
    exit(0)
}

// QA: `Burndown --sessions` prints the biggest chats (by title), to verify attribution labels.
if CommandLine.arguments.contains("--sessions") {
    let (_, sessions) = UsageEngine().scanFilesSync()
    for s in sessions.sorted(by: { $0.tokens > $1.tokens }).prefix(15) {
        print(String(format: "%14d  $%9.2f  [%@]  %@", s.tokens, s.cost, s.project, s.title))
    }
    exit(0)
}

// An accessory app has no UI state worth restoring, and the crash-restore prompt AppKit raises
// on the launch after a crash is INVISIBLE behind a menu-bar-only app: the main thread parks in
// promptToIgnorePersistentState and the app never finishes launching (seen 2026-08-01, when a
// crash made every relaunch hang as "it will not open"). Opting out of persistent UI removes
// both the prompt and the state writes. First set takes effect on the NEXT launch; the login
// agent restarts on every build, so in practice immediately.
if UserDefaults.standard.object(forKey: "ApplePersistenceIgnoreState") == nil {
    UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")
}

// Last words: macOS crash logs strip ObjC exception reasons and Swift symbol names, which made
// a real crash here (2026-08-01) nearly undiagnosable. Write the name, reason, and symbolicated
// stack to the config dir before dying; 0600 like every other file there.
NSSetUncaughtExceptionHandler { e in
    let msg = "\(Date())\n\(e.name.rawValue): \(e.reason ?? "no reason")\n\(e.callStackSymbols.joined(separator: "\n"))\n"
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/burndown/last-exception.log")
    writePrivate(Data(msg.utf8), to: url)
}

/// The app's bundle identifier, named once. It appears in the login-item registration, the
/// updater's relaunch, and the single-instance guard, and three copies of a string literal is how
/// those three stop agreeing.
let kBurndownBundleID = "com.maz.burndown"

// One Burndown, one menu bar icon.
//
// Nothing prevented a second copy from running. Two identical icons appear, both poll, both write
// the same cache and the same live-contract file, and there is no way to tell which is which or
// which one a click will reach. It happens easily: the login item starts one, then the app is
// opened from Finder or a fresh build is launched, and now there are two. Every other
// NSRunningApplication lookup in this file is about finding Claude Desktop; none was ever about us.
//
// The newcomer yields rather than the incumbent, because the incumbent owns the menu bar item the
// user is already looking at, with its history and its live rate already warm. Bringing it forward
// is all the newcomer can honestly do: telling it to open its card would need a listener that any
// process on the machine could shout at, which is a poor trade for saving one click.
//
// QA runs are exempt: the screenshot and audit passes deliberately run a repo build alongside the
// installed one, and they always set a CUB_ variable. A real launch never does.
if !ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("CUB_") }) {
    let mine = ProcessInfo.processInfo.processIdentifier
    let incumbent = NSRunningApplication
        .runningApplications(withBundleIdentifier: kBurndownBundleID)
        .first { !$0.isTerminated && $0.processIdentifier != mine }
    if let incumbent {
        incumbent.activate(options: [])
        exit(0)
    }
}

let delegate = AppDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(delegate.settings.showDockIcon ? .regular : .accessory)   // Show Dock icon setting
app.run()
