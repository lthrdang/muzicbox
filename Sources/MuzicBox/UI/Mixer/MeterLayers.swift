import AppKit
import MuzicBoxCore
import QuartzCore
import SwiftUI

// Meters drawn with Core Animation layers and animated by one shared 30 Hz timer, outside SwiftUI.
// A SwiftUI-drawn meter makes the whole window re-run layout on every frame (~30 % of a core);
// these only move a few layer frames.

/// Drives every visible meter layer from one timer.
@MainActor
final class MeterTicker {
    static let shared = MeterTicker()
    private var views = NSHashTable<AnyObject>.weakObjects()
    private var timer: Timer?

    func add(_ v: MeterTicking) {
        views.add(v)
        wake()
    }

    /// (Re)starts the timer; it stops itself when no meter is on screen.
    func wake() {
        if timer == nil, !views.allObjects.isEmpty {
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
                MainActor.assumeIsolated { MeterTicker.shared.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func remove(_ v: MeterTicking) {
        views.remove(v)
        if views.allObjects.isEmpty { timer?.invalidate(); timer = nil }
    }

    private func tick() {
        if views.allObjects.isEmpty { timer?.invalidate(); timer = nil; return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Only meters the user can see: a closed menu-bar panel keeps its views in an ordered-out window.
        var shown = 0
        for case let v as MeterTicking in views.allObjects {
            guard let w = v.window, AppModel.isOnScreen(w), !v.isHiddenOrHasHiddenAncestor else { continue }
            v.refresh()
            shown += 1
        }
        // Nothing on screen: stop until a window/panel shows up again (AppModel calls wake()).
        if shown == 0 { timer?.invalidate(); timer = nil }
        CATransaction.commit()
    }
}

@MainActor
protocol MeterTicking: NSView {
    func refresh()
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
    private var last: MeterReading?
    private var gapsSize = CGSize.zero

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
        if window != nil { MeterTicker.shared.add(self); layoutLayers(); refresh() } else { MeterTicker.shared.remove(self) }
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

    private func f(_ db: Float) -> CGFloat { CGFloat(min(1, max(0, (db - minDb) / -minDb))) }

    func refresh() {
        let r = read()
        guard r != last else { return }
        last = r
        let h = track.bounds.height, w = track.bounds.width
        rmsMask.frame = CGRect(x: 0, y: 0, width: w, height: h * f(r.rmsDb))
        peakMask.frame = CGRect(x: 0, y: 0, width: w, height: h * f(r.peakDb))
        hold.frame = CGRect(x: 0, y: h * f(r.holdDb) - 1, width: w, height: 2)
        hold.opacity = r.holdDb > minDb ? 1 : 0
        hold.backgroundColor = r.holdDb > -3 ? MeterPaint.hot : MeterPaint.holdLine
        outline.borderColor = r.clipped ? MeterPaint.hot : MeterPaint.edge
        outline.shadowOpacity = r.clipped ? 0.9 : 0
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
        if window != nil { MeterTicker.shared.add(self); layout(); refresh() } else { MeterTicker.shared.remove(self) }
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

    func refresh() {
        let v = read()
        guard v.0 != last.0 || v.1 != last.1 else { return }
        last = v
        let w = bounds.width, h = bounds.height
        let fw = w * min(1, max(0, v.0))
        barMask.frame = CGRect(x: fromRight ? w - fw : 0, y: 0, width: fw, height: h)
        if let p = v.1 {
            mark.isHidden = false
            mark.frame = CGRect(x: max(0, w * min(1, max(0, p)) - 1), y: 0, width: 2, height: h)
        } else {
            mark.isHidden = true
        }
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
        if window != nil { MeterTicker.shared.add(self); refresh() } else { MeterTicker.shared.remove(self) }
    }

    override func layout() {
        super.layout()
        box.frame = bounds
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
    }

    func refresh() {
        let on = read()
        guard on != shown else { return }
        shown = on
        box.isHidden = !on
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
