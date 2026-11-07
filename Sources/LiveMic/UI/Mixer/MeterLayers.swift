import AppKit
import LiveMicCore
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

private let meterStops: [(Color, CGFloat)] = [(.green, 0), (.green, 0.70), (.yellow, 0.85), (.red, 0.97)]

// MARK: - Vertical level meter (RMS bar, peak bar, hold line, clip LED)

final class VMeterLayerView: NSView, MeterTicking {
    var read: () -> MeterReading = { .silent }
    private let minDb: Float = -60
    private let led = CALayer(), track = CALayer(), dim = CAGradientLayer()
    private let rms = CAGradientLayer(), peak = CAGradientLayer(), hold = CALayer(), segments = CAReplicatorLayer()
    private let rmsMask = CALayer(), peakMask = CALayer()
    private var last: MeterReading?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(led)
        led.cornerRadius = 3.5
        track.backgroundColor = NSColor.black.withAlphaComponent(0.75).cgColor
        track.cornerRadius = 1.5
        track.masksToBounds = true
        layer?.addSublayer(track)
        for g in [dim, rms, peak] {
            g.colors = meterStops.map { cg($0.0) }
            g.locations = meterStops.map { NSNumber(value: Double($0.1)) }
            g.startPoint = CGPoint(x: 0.5, y: 0)   // layer y grows up (non-flipped view)
            g.endPoint = CGPoint(x: 0.5, y: 1)
            track.addSublayer(g)
        }
        dim.opacity = 0.25
        peak.opacity = 0.55
        rmsMask.backgroundColor = NSColor.black.cgColor
        peakMask.backgroundColor = NSColor.black.cgColor
        rms.mask = rmsMask
        peak.mask = peakMask
        hold.backgroundColor = NSColor.white.cgColor
        track.addSublayer(hold)
        // Segment gaps every 2 dB.
        let gap = CALayer()
        gap.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
        segments.addSublayer(gap)
        segments.instanceCount = 30
        track.addSublayer(segments)
    }

    required init?(coder: NSCoder) { fatalError() }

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
        led.frame = CGRect(x: (b.width - 7) / 2, y: b.height - 7, width: 7, height: 7)
        let t = CGRect(x: 0, y: 0, width: b.width, height: max(0, b.height - 10))
        track.frame = t
        for g in [dim, rms, peak] { g.frame = CGRect(origin: .zero, size: t.size) }
        let step = t.height / 30
        segments.frame = CGRect(origin: .zero, size: t.size)
        segments.instanceTransform = CATransform3DMakeTranslation(0, step, 0)
        segments.sublayers?.first?.frame = CGRect(x: 0, y: step - 1, width: t.width, height: 1)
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
        hold.backgroundColor = (r.holdDb > -3 ? NSColor.systemRed : NSColor.white).cgColor
        led.backgroundColor = NSColor.systemRed.withAlphaComponent(r.clipped ? 1 : 0.15).cgColor
        led.shadowColor = NSColor.systemRed.cgColor
        led.shadowOpacity = r.clipped ? 0.9 : 0
        led.shadowRadius = 3
        led.shadowOffset = .zero
    }
}

/// Drop-in for `VMeter`: same look, animated outside SwiftUI.
struct FastVMeter: NSViewRepresentable {
    let read: () -> MeterReading
    var width: CGFloat = 8

    func makeNSView(context: Context) -> VMeterLayerView {
        let v = VMeterLayerView()
        v.read = read
        return v
    }

    func updateNSView(_ v: VMeterLayerView, context: Context) { v.read = read }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: VMeterLayerView, context: Context) -> CGSize? {
        CGSize(width: width, height: proposal.height ?? 100)
    }
}

// MARK: - Horizontal bar (gain reduction from the right, CPU from the left with a peak line)

final class HBarLayerView: NSView, MeterTicking {
    /// Fraction 0…1 to fill, and an optional peak marker fraction.
    var read: () -> (CGFloat, CGFloat?) = { (0, nil) }
    var fromRight = false
    var fill: [CGColor] = [NSColor.systemOrange.cgColor]
    private let track = CALayer(), bar = CAGradientLayer(), barMask = CALayer(), mark = CALayer()
    private var last: (CGFloat, CGFloat?) = (-1, nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        track.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        track.cornerRadius = 2
        track.masksToBounds = true
        track.borderColor = NSColor.white.withAlphaComponent(0.1).cgColor
        track.borderWidth = 0.5
        layer?.addSublayer(track)
        bar.startPoint = CGPoint(x: 0, y: 0.5)
        bar.endPoint = CGPoint(x: 1, y: 0.5)
        barMask.backgroundColor = NSColor.black.cgColor
        bar.mask = barMask
        track.addSublayer(bar)
        mark.backgroundColor = NSColor.white.cgColor
        track.addSublayer(mark)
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
        track.frame = bounds
        bar.frame = bounds
        bar.colors = fill.count > 1 ? fill : [fill[0], fill[0]]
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
    var colors: [Color]
    var height: CGFloat = 5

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
        v.needsLayout = true
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: HBarLayerView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 60, height: height)
    }
}
