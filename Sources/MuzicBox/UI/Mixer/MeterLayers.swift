import AppKit
import MuzicBoxCore
import QuartzCore
import SwiftUI

// Meters drawn with Core Animation layers and animated by one shared display link, outside SwiftUI.
// A SwiftUI-drawn meter makes the whole window re-run layout on every frame (~30 % of a core);
// these only move a few layer frames, and only when a drawn value changes.

/// Instant attack, linear release in units per second.
struct MeterRelease {
    var value: Double
    var perSecond: Double

    mutating func step(to target: Double, dt: Double) -> Double {
        value = target >= value ? target : max(target, value - perSecond * max(0, dt))
        return value
    }
}

/// Instant attack, held for `holdSeconds`, then a linear fall in units per second.
struct MeterPeakHold {
    var value: Double
    var perSecond: Double
    var holdSeconds: Double
    private var held = 0.0

    init(value: Double, perSecond: Double, holdSeconds: Double = 1.5) {
        self.value = value
        self.perSecond = perSecond
        self.holdSeconds = holdSeconds
    }

    mutating func step(to target: Double, dt: Double) -> Double {
        if target >= value {
            value = target
            held = 0
            return value
        }
        let before = held
        held += max(0, dt)
        let falling = held - max(before, holdSeconds)
        if falling > 0 { value = max(target, value - perSecond * falling) }
        return value
    }
}

enum MeterBallistics {
    static let releaseDbPerSecond = 20.0
    static let holdSeconds = 1.5
    /// Bar fractions: a level bar spans −60…0 dBFS, a gain-reduction bar 0…20 dB.
    static let levelFallPerSecond = releaseDbPerSecond / 60
    static let grFallPerSecond = releaseDbPerSecond / 20
    static let maxFrameRate: Float = 60
    /// With nothing moving the display link pauses and a slow timer watches for the next change.
    static let idlePollRate = 15.0
    static let idleAfterSeconds = 0.5
}

/// Drives every visible meter layer from one display link on the screen of a visible meter.
@MainActor
final class MeterTicker: NSObject {
    static let shared = MeterTicker()
    private var views = NSHashTable<AnyObject>.weakObjects()
    private var link: CADisplayLink?
    private var linkDisplay: CGDirectDisplayID?
    private var idleTimer: Timer?
    private var lastTimestamp: CFTimeInterval?
    private var lastChange: CFTimeInterval = 0
    private var windowShown: [ObjectIdentifier: Bool] = [:]

    func add(_ v: MeterTicking) {
        views.add(v)
        wake()
    }

    /// (Re)starts the display link; it stops itself when no meter is on screen.
    func wake() {
        guard !views.allObjects.isEmpty else { return }
        let visible = visibleScreen()
        let display = visible.flatMap(Self.displayID)
        if link != nil {
            if visible == nil || display == linkDisplay { resume(); return }
        }
        guard let screen = visible ?? NSScreen.main else { return }
        stop()
        let l = screen.displayLink(target: self, selector: #selector(frame(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: MeterBallistics.maxFrameRate,
                                                     preferred: MeterBallistics.maxFrameRate)
        l.add(to: .main, forMode: .common)
        link = l
        linkDisplay = Self.displayID(screen)
        lastChange = CACurrentMediaTime()
    }

    func remove(_ v: MeterTicking) {
        views.remove(v)
        if views.allObjects.isEmpty { stop() }
    }

    private static func displayID(_ s: NSScreen) -> CGDirectDisplayID? {
        (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    private func stop() {
        link?.invalidate()
        link = nil
        linkDisplay = nil
        idleTimer?.invalidate()
        idleTimer = nil
        lastTimestamp = nil
    }

    private func resume() {
        guard let link, link.isPaused else { return }
        idleTimer?.invalidate()
        idleTimer = nil
        link.isPaused = false
    }

    private func rest() {
        guard let link, !link.isPaused else { return }
        link.isPaused = true
        let t = Timer(timeInterval: 1 / MeterBallistics.idlePollRate, repeats: true) { _ in
            MainActor.assumeIsolated { MeterTicker.shared.tick(at: CACurrentMediaTime()) }
        }
        t.tolerance = 0.02
        RunLoop.main.add(t, forMode: .common)
        idleTimer = t
    }

    private func visibleScreen() -> NSScreen? {
        for case let v as MeterTicking in views.allObjects {
            if let w = v.window, AppModel.isOnScreen(w), !v.isHiddenOrHasHiddenAncestor { return w.screen ?? NSScreen.main }
        }
        return nil
    }

    @objc private func frame(_ l: CADisplayLink) { tick(at: l.timestamp) }

    private func tick(at now: CFTimeInterval) {
        let dt = lastTimestamp.map { now - $0 } ?? 1
        lastTimestamp = now
        windowShown.removeAll(keepingCapacity: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Only meters the user can see: a closed menu-bar panel keeps its views in an ordered-out window.
        var shown = 0, changed = false
        for case let v as MeterTicking in views.allObjects {
            guard let w = v.window else { continue }
            let id = ObjectIdentifier(w)
            let onScreen: Bool
            if let known = windowShown[id] { onScreen = known } else {
                onScreen = AppModel.isOnScreen(w)
                windowShown[id] = onScreen
            }
            guard onScreen, !v.isHiddenOrHasHiddenAncestor else { continue }
            if v.refresh(dt: dt) { changed = true }
            shown += 1
        }
        CATransaction.commit()
        // Nothing on screen: stop until a window/panel shows up again (AppModel calls wake()).
        if shown == 0 { stop(); return }
        if changed {
            lastChange = now
            resume()
        } else if now - lastChange > MeterBallistics.idleAfterSeconds {
            rest()
        }
    }
}

@MainActor
protocol MeterTicking: NSView {
    /// Returns whether anything was redrawn.
    @discardableResult func refresh(dt: Double) -> Bool
}

private func cg(_ c: Color) -> CGColor { NSColor(c).cgColor }

// LED-segment look shared by both meters. Colours are resolved once; a tick only moves frames and
// swaps these cached references.
private enum MeterPaint {
    /// −12 and −3 dBFS on the −60…0 scale of `Fmt.meterFraction`.
    static let midStart = 0.8, hotStart = 0.95
    static let locations: [NSNumber] = [0, NSNumber(value: midStart), NSNumber(value: midStart),
                                        NSNumber(value: hotStart), NSNumber(value: hotStart), 1]
    static let ok = cg(Console.ok), mid = cg(Console.meterMid), hot = cg(Console.mute)
    /// Green to −12 dBFS, amber to −3, red above (hard steps).
    static let level: [CGColor] = [ok, ok, mid, mid, hot, hot]
    /// "Signal present but muted": the same scale without colour.
    static let ghost: [CGColor] = [0.42, 0.42, 0.52, 0.52, 0.62, 0.62].map { CGColor(gray: $0, alpha: 1) }
    static let ghostFlat = CGColor(gray: 0.45, alpha: 1)
    static let unlit = CGColor(gray: 0.067, alpha: 1)
    static let edge = CGColor(gray: 0, alpha: 1)
    static let holdLine = cg(Console.value)
    /// Opacity of the scale behind the bar, so unlit segments stay faintly visible.
    static let dimOpacity: Float = 0.14
    static let segment: CGFloat = 4, gap: CGFloat = 1

    /// 1 pt gaps every 5 pt along the meter, from its zero end.
    static func gaps(size: CGSize, vertical: Bool) -> CGPath {
        let path = CGMutablePath()
        let length = vertical ? size.height : size.width
        var at = segment
        while at < length {
            path.addRect(vertical ? CGRect(x: 0, y: at, width: size.width, height: gap)
                                  : CGRect(x: at, y: 0, width: gap, height: size.height))
            at += segment + gap
        }
        return path
    }
}

// MARK: - Vertical level meter (RMS bar, peak bar, hold line, clip outline)

final class VMeterLayerView: NSView, MeterTicking {
    var read: () -> MeterReading = { .silent }
    /// Desaturated grey fill ("signal present but muted").
    var ghost = false { didSet { if ghost != oldValue { applyColors() } } }
    private let minDb: Float = -60
    private let track = CALayer(), dim = CAGradientLayer(), outline = CALayer()
    private let rms = CAGradientLayer(), peak = CAGradientLayer(), hold = CALayer(), segments = CAShapeLayer()
    private let rmsMask = CALayer(), peakMask = CALayer()
    private struct Drawn: Equatable {
        var rms, peak, hold: CGFloat
        var holdOn, holdHot, clipped: Bool
    }
    private var last: Drawn?
    private var gapsSize = CGSize.zero
    private var rmsFall = MeterRelease(value: -60, perSecond: MeterBallistics.releaseDbPerSecond)
    private var peakFall = MeterRelease(value: -60, perSecond: MeterBallistics.releaseDbPerSecond)
    private var holdFall = MeterPeakHold(value: -60, perSecond: MeterBallistics.releaseDbPerSecond,
                                         holdSeconds: MeterBallistics.holdSeconds)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        track.backgroundColor = MeterPaint.unlit
        track.cornerRadius = 1
        track.masksToBounds = true
        layer?.addSublayer(track)
        for g in [dim, rms, peak] {
            g.locations = MeterPaint.locations
            g.startPoint = CGPoint(x: 0.5, y: 0)   // layer y grows up (non-flipped view)
            g.endPoint = CGPoint(x: 0.5, y: 1)
            track.addSublayer(g)
        }
        dim.opacity = MeterPaint.dimOpacity
        peak.opacity = 0.55
        rmsMask.backgroundColor = NSColor.black.cgColor
        peakMask.backgroundColor = NSColor.black.cgColor
        rms.mask = rmsMask
        peak.mask = peakMask
        hold.backgroundColor = MeterPaint.holdLine
        track.addSublayer(hold)
        segments.fillColor = MeterPaint.edge
        track.addSublayer(segments)
        // 1 px edge; a clip turns it red with a glow (the engine holds `clipped` for ~2 s).
        outline.cornerRadius = 1
        outline.borderWidth = 1
        outline.borderColor = MeterPaint.edge
        outline.shadowColor = MeterPaint.hot
        outline.shadowRadius = 3
        outline.shadowOffset = .zero
        outline.shadowOpacity = 0
        layer?.addSublayer(outline)
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func applyColors() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for g in [dim, rms, peak] { g.colors = ghost ? MeterPaint.ghost : MeterPaint.level }
        CATransaction.commit()
        last = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { MeterTicker.shared.add(self); layoutLayers(); refresh(dt: 0) } else { MeterTicker.shared.remove(self) }
    }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        track.frame = b
        outline.frame = b
        for g in [dim, rms, peak] { g.frame = b }
        segments.frame = b
        if b.size != gapsSize {
            gapsSize = b.size
            segments.path = MeterPaint.gaps(size: b.size, vertical: true)
        }
        CATransaction.commit()
        last = nil   // force a redraw at the new size
    }

    private func f(_ db: Double) -> CGFloat { CGFloat(min(1, max(0, (db - Double(minDb)) / -Double(minDb)))) }

    @discardableResult func refresh(dt: Double) -> Bool {
        let raw = read()
        let floor = Double(minDb)
        let peakDb = peakFall.step(to: max(floor, Double(raw.peakDb)), dt: dt)
        let rmsDb = rmsFall.step(to: max(floor, Double(raw.rmsDb)), dt: dt)
        let holdDb = holdFall.step(to: max(floor, Double(raw.peakDb)), dt: dt)
        let scale = window?.backingScaleFactor ?? 2
        let h = track.bounds.height, w = track.bounds.width
        func px(_ db: Double) -> CGFloat { (h * f(db) * scale).rounded() / scale }
        let d = Drawn(rms: px(rmsDb), peak: px(peakDb), hold: px(holdDb), holdOn: holdDb > floor,
                      holdHot: holdDb > -3, clipped: raw.clipped)
        guard d != last else { return false }
        last = d
        rmsMask.frame = CGRect(x: 0, y: 0, width: w, height: d.rms)
        peakMask.frame = CGRect(x: 0, y: 0, width: w, height: d.peak)
        hold.frame = CGRect(x: 0, y: d.hold - 1, width: w, height: 2)
        hold.opacity = d.holdOn ? 1 : 0
        hold.backgroundColor = d.holdHot ? MeterPaint.hot : MeterPaint.holdLine
        outline.borderColor = d.clipped ? MeterPaint.hot : MeterPaint.edge
        outline.shadowOpacity = d.clipped ? 0.9 : 0
        return true
    }
}

/// Drop-in for `VMeter`: same look, animated outside SwiftUI.
struct FastVMeter: NSViewRepresentable {
    let read: () -> MeterReading
    var width: CGFloat = 8
    /// Desaturated grey fill: signal present on a muted strip.
    var ghost = false

    func makeNSView(context: Context) -> VMeterLayerView {
        let v = VMeterLayerView()
        v.read = read
        v.ghost = ghost
        return v
    }

    func updateNSView(_ v: VMeterLayerView, context: Context) {
        v.read = read
        v.ghost = ghost
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: VMeterLayerView, context: Context) -> CGSize? {
        CGSize(width: width, height: proposal.height ?? 100)
    }
}

// MARK: - Horizontal bar (gain reduction from the right, level / CPU from the left with a peak line)

final class HBarLayerView: NSView, MeterTicking {
    /// Fraction 0…1 to fill, and an optional peak marker fraction.
    var read: () -> (CGFloat, CGFloat?) = { (0, nil) }
    var fromRight = false
    /// One colour = a plain bar in that colour (GR, gate level). Several = a level scale, drawn with
    /// the console's green / amber / red steps at −12 / −3 dBFS whatever the colours are.
    var fill: [CGColor] = [cg(Console.preamp)]
    /// Desaturated grey fill ("signal present but muted").
    var ghost = false
    private let track = CALayer(), dim = CAGradientLayer(), bar = CAGradientLayer(), barMask = CALayer(), mark = CALayer()
    private let segments = CAShapeLayer(), outline = CALayer()
    private var last: (CGFloat, CGFloat?) = (-1, nil)
    private var gapsSize = CGSize.zero
    private var barFall = MeterRelease(value: 0, perSecond: MeterBallistics.levelFallPerSecond)
    private var markFall = MeterPeakHold(value: 0, perSecond: MeterBallistics.levelFallPerSecond,
                                         holdSeconds: MeterBallistics.holdSeconds)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        track.backgroundColor = MeterPaint.unlit
        track.cornerRadius = 1
        track.masksToBounds = true
        layer?.addSublayer(track)
        for g in [dim, bar] {
            g.startPoint = CGPoint(x: 0, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 0.5)
            track.addSublayer(g)
        }
        dim.opacity = MeterPaint.dimOpacity
        barMask.backgroundColor = NSColor.black.cgColor
        bar.mask = barMask
        mark.backgroundColor = MeterPaint.holdLine
        segments.fillColor = MeterPaint.edge
        track.addSublayer(segments)
        track.addSublayer(mark)
        outline.cornerRadius = 1
        outline.borderWidth = 1
        outline.borderColor = MeterPaint.edge
        layer?.addSublayer(outline)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { MeterTicker.shared.add(self); layout(); refresh(dt: 0) } else { MeterTicker.shared.remove(self) }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let b = bounds
        track.frame = b
        outline.frame = b
        dim.frame = b
        bar.frame = b
        segments.frame = b
        if b.size != gapsSize {
            gapsSize = b.size
            segments.path = MeterPaint.gaps(size: b.size, vertical: false)
        }
        if fill.count > 1 {
            bar.colors = ghost ? MeterPaint.ghost : MeterPaint.level
            bar.locations = MeterPaint.locations
            dim.isHidden = false
        } else {
            let c = ghost ? MeterPaint.ghostFlat : fill[0]
            bar.colors = [c, c]
            bar.locations = nil
            dim.isHidden = true
        }
        dim.colors = bar.colors
        dim.locations = bar.locations
        CATransaction.commit()
        last = (-1, nil)
    }

    @discardableResult func refresh(dt: Double) -> Bool {
        let v = read()
        let rate = fromRight ? MeterBallistics.grFallPerSecond : MeterBallistics.levelFallPerSecond
        barFall.perSecond = rate
        markFall.perSecond = rate
        let level = barFall.step(to: Double(min(1, max(0, v.0))), dt: dt)
        let isLevelScale = fill.count > 1
        var peak: Double?
        if let p = v.1 {
            let clamped = Double(min(1, max(0, p)))
            peak = isLevelScale ? markFall.step(to: clamped, dt: dt) : clamped
        }
        let scale = window?.backingScaleFactor ?? 2
        let w = bounds.width, h = bounds.height
        func px(_ f: Double) -> CGFloat { (w * CGFloat(f) * scale).rounded() / scale }
        let d = (px(level), peak.map(px))
        guard d.0 != last.0 || d.1 != last.1 else { return false }
        last = d
        barMask.frame = CGRect(x: fromRight ? w - d.0 : 0, y: 0, width: d.0, height: h)
        if let p = d.1 {
            mark.isHidden = false
            mark.frame = CGRect(x: max(0, p - 1), y: 0, width: 2, height: h)
        } else {
            mark.isHidden = true
        }
        return true
    }
}

struct FastHBar: NSViewRepresentable {
    let read: () -> (CGFloat, CGFloat?)
    var fromRight = false
    /// One colour = plain bar; several = the level scale (see `HBarLayerView.fill`).
    var colors: [Color]
    var height: CGFloat = 5
    /// Desaturated grey fill: signal present on a muted strip.
    var ghost = false

    func makeNSView(context: Context) -> HBarLayerView {
        let v = HBarLayerView()
        configure(v)
        return v
    }

    func updateNSView(_ v: HBarLayerView, context: Context) { configure(v) }

    private func configure(_ v: HBarLayerView) {
        v.read = read
        v.fromRight = fromRight
        v.fill = colors.map { NSColor($0).cgColor }
        v.ghost = ghost
        v.needsLayout = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HBarLayerView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 60, height: height)
    }
}

// MARK: - Live status tag (CLIP)

/// A status tag that shows only while `read` is true, polled on the shared meter ticker: live meter
/// flags (`engine.live`) are not observed, so SwiftUI never re-renders for them.
final class LiveTagView: NSView, MeterTicking {
    var read: () -> Bool = { false }
    private let box = NSView()
    private let label: NSTextField
    private var shown: Bool?

    init(text: String, color: NSColor) {
        label = NSTextField(labelWithString: text)
        super.init(frame: .zero)
        box.wantsLayer = true
        box.layer?.backgroundColor = color.cgColor
        box.layer?.cornerRadius = 2
        box.layer?.borderWidth = 1
        box.layer?.borderColor = MeterPaint.edge
        label.font = NSFont.systemFont(ofSize: 10, weight: .bold, width: .condensed)
        label.textColor = NSColor(Console.keyText)
        label.alignment = .center
        box.addSubview(label)
        // Hide the inner box, never the view itself: the ticker skips hidden views.
        box.isHidden = true
        addSubview(box)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Clicks go to the scribble strip underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { MeterTicker.shared.add(self); refresh(dt: 0) } else { MeterTicker.shared.remove(self) }
    }

    override func layout() {
        super.layout()
        box.frame = bounds
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
    }

    @discardableResult func refresh(dt: Double) -> Bool {
        let on = read()
        guard on != shown else { return false }
        shown = on
        box.isHidden = !on
        return true
    }
}

/// `CLIP`-style tag driven by an unobserved live flag.
struct FastTag: NSViewRepresentable {
    let text: String
    var color: Color = Console.mute
    let read: () -> Bool

    func makeNSView(context: Context) -> LiveTagView {
        let v = LiveTagView(text: text, color: NSColor(color))
        v.read = read
        return v
    }

    func updateNSView(_ v: LiveTagView, context: Context) { v.read = read }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveTagView, context: Context) -> CGSize? {
        CGSize(width: 30, height: 14)
    }
}
