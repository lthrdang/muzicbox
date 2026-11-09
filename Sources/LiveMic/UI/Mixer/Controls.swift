import AppKit
import LiveMicCore
import SwiftUI

// Console-style controls: rotary knob, fader, LED meter, lit buttons.
// No @State (see LiveMicApp.swift): drag start values live in `DragMemory`.

enum Console {
    static let background = Color(red: 0.09, green: 0.10, blue: 0.11)
    static let strip = Color(red: 0.15, green: 0.16, blue: 0.18)
    static let stripEdge = Color.white.opacity(0.07)
    static let stripSelected = Color(red: 0.20, green: 0.21, blue: 0.24)
    static let off = Color(white: 0.45)
    static let mon = Color(red: 0.55, green: 0.75, blue: 1.0)
    static let fx = Color(red: 0.98, green: 0.70, blue: 0.35)
    static let screen = Color(red: 0.05, green: 0.06, blue: 0.07)
    static let label = Color.white.opacity(0.55)
    static let value = Color.white.opacity(0.92)

    static let input = Color(red: 0.95, green: 0.75, blue: 0.25)
    static let hpf = Color(red: 0.30, green: 0.80, blue: 0.80)
    static let gate = Color(red: 0.35, green: 0.75, blue: 0.95)
    static let preamp = Color(red: 1.0, green: 0.60, blue: 0.25)
    static let app = Color(red: 0.95, green: 0.50, blue: 0.80)
    static let sub = Color(red: 0.75, green: 0.85, blue: 0.30)
    static let feedback = Color(red: 0.98, green: 0.45, blue: 0.35)
    static let tune = Color(red: 0.75, green: 0.55, blue: 1.0)
    static let eq = Color(red: 0.45, green: 0.85, blue: 0.40)
    static let comp = Color(red: 0.40, green: 0.60, blue: 1.0)
    static let insert = Color(red: 0.70, green: 0.70, blue: 0.70)
    static let delay = Color(red: 0.98, green: 0.80, blue: 0.30)
    static let reverb = Color(red: 0.35, green: 0.85, blue: 0.75)
    static let main = Color(red: 0.95, green: 0.35, blue: 0.40)
}

/// Value at the start of the current drag, per control. Main thread only.
@MainActor
enum DragMemory {
    static var start: [String: Float] = [:]
    static var fine: Bool { NSEvent.modifierFlags.contains(.option) }
}

// MARK: - Knob

/// Rotary knob: drag up/down (⌥ = fine), double-click = default value.
struct Knob: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var defaultValue: Float?
    var unit = ""
    var log = false
    var step: Float = 0
    var color: Color = .white
    var size: CGFloat = 38
    var format: ((Float) -> String)?
    /// Custom quantization (e.g. the 1/12-octave frequency grid); replaces `step`.
    var snap: ((Float) -> Float)?

    private var id: String { "knob.\(label).\(unit).\(range)" }

    var body: some View {
        VStack(spacing: 2) {
            Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(Console.label).lineLimit(1)
            ZStack {
                Circle().fill(LinearGradient(colors: [Color(white: 0.30), Color(white: 0.14)], startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                    .padding(5)
                ArcShape(from: 0, to: 1).stroke(Color.white.opacity(0.10), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                ArcShape(from: originFraction, to: fraction)
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                Rectangle().fill(Color.white).frame(width: 2, height: size * 0.26)
                    .offset(y: -size * 0.2)
                    .rotationEffect(.degrees(-135 + 270 * Double(fraction)))
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .gesture(drag)
            .onTapGesture(count: 2) { if let d = defaultValue { value = d } }
            .help("Kéo lên/xuống để chỉnh (giữ ⌥ để chỉnh tinh). Nhấp đúp = mặc định.")
            Text(text).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(Console.value).lineLimit(1)
        }
        .frame(minWidth: size + 14)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { g in
                let start = DragMemory.start[id] ?? position(of: value)
                if DragMemory.start[id] == nil { DragMemory.start[id] = start }
                let sensitivity: Float = DragMemory.fine ? 0.0007 : 0.005
                let p = min(1, max(0, start - Float(g.translation.height) * sensitivity))
                set(position: p)
            }
            .onEnded { _ in DragMemory.start[id] = nil }
    }

    private var fraction: CGFloat { CGFloat(position(of: value)) }
    /// Arc starts at 0 for unipolar ranges, at the centre (0) for bipolar ones.
    private var originFraction: CGFloat {
        range.lowerBound < 0 && range.upperBound > 0 && !log ? CGFloat(position(of: 0)) : 0
    }

    private func position(of v: Float) -> Float {
        let v = min(range.upperBound, max(range.lowerBound, v))
        if log {
            return (log2(v) - log2(range.lowerBound)) / (log2(range.upperBound) - log2(range.lowerBound))
        }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func set(position p: Float) {
        var v = log ? exp2(log2(range.lowerBound) + p * (log2(range.upperBound) - log2(range.lowerBound)))
                    : range.lowerBound + p * (range.upperBound - range.lowerBound)
        if let snap { v = snap(v) } else if step > 0 { v = (v / step).rounded() * step }
        value = min(range.upperBound, max(range.lowerBound, v))
    }

    private var text: String {
        if let format { return format(value) }
        return Fmt.value(value, unit: unit)
    }
}

/// Small knob without captions (the strip row shows label and value): drag up/down (⌥ = fine),
/// double-click = default. `taper` maps the value like a fader (send levels −∞…+10 dB), otherwise linear.
struct MiniKnob: View {
    let id: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    var taper: FaderTaper?
    var defaultValue: Float?
    var step: Float = 0.5
    var color: Color = .white
    var size: CGFloat = 18
    var help = ""

    var body: some View {
        let p = CGFloat(position(of: value))
        let origin: CGFloat = taper == nil && range.lowerBound < 0 && range.upperBound > 0 ? CGFloat(position(of: 0)) : 0
        // Proportions scale with `size` (18 pt in the screen's send grid, 22…44 pt in the strips).
        let line = max(2.5, size * 0.09)
        ZStack {
            Circle().fill(LinearGradient(colors: [Color(white: 0.30), Color(white: 0.14)], startPoint: .top, endPoint: .bottom))
                .overlay(Circle().stroke(Color.black.opacity(0.6), lineWidth: 1))
                .padding(line + max(1, size * 0.06))
            ArcShape(from: 0, to: 1, inset: line / 2).stroke(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: line, lineCap: .round))
            ArcShape(from: origin, to: p, inset: line / 2).stroke(color, style: StrokeStyle(lineWidth: line, lineCap: .round))
            Capsule().fill(Color.white).frame(width: max(1.5, size * 0.06), height: size * 0.26)
                .offset(y: -size * 0.17)
                .rotationEffect(.degrees(-135 + 270 * Double(p)))
        }
        .frame(width: size, height: size)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { g in
                    let key = "mini.\(id)"
                    let start = DragMemory.start[key] ?? position(of: value)
                    if DragMemory.start[key] == nil { DragMemory.start[key] = start }
                    let sensitivity: Float = DragMemory.fine ? 0.0007 : 0.006
                    set(position: min(1, max(0, start - Float(g.translation.height) * sensitivity)))
                }
                .onEnded { _ in DragMemory.start["mini.\(id)"] = nil }
        )
        .onTapGesture(count: 2) { if let d = defaultValue { value = d } }
        .help(help.isEmpty ? "Kéo lên/xuống (giữ ⌥ để chỉnh tinh). Nhấp đúp = mặc định." : help)
    }

    private func position(of v: Float) -> Float {
        if let taper { return Float(taper.position(of: v)) }
        let v = min(range.upperBound, max(range.lowerBound, v))
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    private func set(position p: Float) {
        var v = taper.map { $0.value(at: CGFloat(p)) } ?? (range.lowerBound + p * (range.upperBound - range.lowerBound))
        if step > 0 { v = (v / step).rounded() * step }
        value = min(range.upperBound, max(range.lowerBound, v))
    }
}

/// Tiny lit toggle for strip rows (PRE, Ø, indicators).
struct TinyToggle: View {
    let title: String
    let lit: Bool
    var color: Color = .green
    var width: CGFloat = 20
    var height: CGFloat = 14
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 8, weight: .heavy))
                .lineLimit(1).minimumScaleFactor(0.7)
                .foregroundStyle(lit ? Color.black : Console.label)
                .frame(width: width, height: height)
                .background(RoundedRectangle(cornerRadius: 3).fill(lit ? color : Color.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.black.opacity(0.6), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

enum Fmt {
    static func value(_ v: Float, unit: String) -> String {
        switch unit {
        case "Hz": return v >= 1000 ? String(format: v >= 10_000 ? "%.0fk" : "%.1fk", v / 1000) : String(format: "%.0f", v)
        case "dB": return String(format: abs(v) < 10 ? "%+.1f" : "%+.0f", v)
        case "ms": return v >= 100 ? String(format: "%.0fms", v) : String(format: "%.1fms", v)
        case "%": return String(format: "%.0f%%", v)
        case ":1": return String(format: "%.1f:1", v)
        default: return String(format: "%.1f%@", v, unit)
        }
    }

    /// Frequency the way Yamaha consoles show it: 3 significant figures (e.g. 125, 1.00k, 10.0k).
    static func peqHz(_ f: Float) -> String {
        if f >= 10_000 { return String(format: "%.1fk", f / 1000) }
        if f >= 1000 { return String(format: "%.2fk", f / 1000) }
        if f >= 100 { return String(format: "%.0f", f) }
        return String(format: "%.1f", f)
    }

    static func hz(_ f: Float) -> String { f >= 1000 ? String(format: "%.2f kHz", f / 1000) : String(format: "%.0f Hz", f) }

    static func db(_ v: Float) -> String { v <= -89.9 ? "−∞" : String(format: "%+.1f", v) }

    /// Compact dB for strip rows: "−∞", "−12", "+3.5".
    static func shortDb(_ v: Float) -> String {
        if v <= -89.9 { return "−∞" }
        return String(format: abs(v) < 10 ? "%+.1f" : "%+.0f", v)
    }

    /// −1…+1 balance as "C", "L40", "R100".
    static func pan(_ v: Float) -> String {
        let p = Int((v * 100).rounded())
        return p == 0 ? "C" : (p < 0 ? "L\(-p)" : "R\(p)")
    }

    /// Meter fraction for −60…0 dBFS.
    static func meterFraction(_ db: Float) -> CGFloat { CGFloat(min(1, max(0, (db + 60) / 60))) }
}

/// Arc of the knob ring; fractions 0…1 map to −135°…+135° from the top.
struct ArcShape: Shape {
    var from: CGFloat
    var to: CGFloat
    /// Distance of the arc from the frame's edge (half the stroke width keeps the stroke inside).
    var inset: CGFloat = 2

    func path(in rect: CGRect) -> Path {
        let lo = min(from, to), hi = max(from, to)
        var p = Path()
        p.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2 - inset,
                 startAngle: .degrees(135 + 270 * Double(lo)), endAngle: .degrees(135 + 270 * Double(hi)), clockwise: false)
        return p
    }
}

// MARK: - Fader

/// Fader law: (value, position 0…1) points, interpolated linearly in between.
struct FaderTaper {
    let points: [(value: Float, pos: CGFloat)]
    var marks: [(value: Float, label: String)]

    func position(of v: Float) -> CGFloat {
        guard let first = points.first, let last = points.last else { return 0 }
        if v <= first.value { return first.pos }
        if v >= last.value { return last.pos }
        for (a, b) in zip(points, points.dropFirst()) where v <= b.value {
            return a.pos + (b.pos - a.pos) * CGFloat((v - a.value) / (b.value - a.value))
        }
        return last.pos
    }

    func value(at p: CGFloat) -> Float {
        guard let first = points.first, let last = points.last else { return 0 }
        if p <= first.pos { return first.value }
        if p >= last.pos { return last.value }
        for (a, b) in zip(points, points.dropFirst()) where p <= b.pos {
            return a.value + (b.value - a.value) * Float((p - a.pos) / (b.pos - a.pos))
        }
        return last.value
    }

    /// Channel fader −∞…+10 dB, 0 dB at ~3/4.
    static let channel = FaderTaper(
        points: [(-90, 0), (-60, 0.06), (-40, 0.18), (-30, 0.30), (-20, 0.45), (-10, 0.62), (-5, 0.71), (0, 0.80), (5, 0.90), (10, 1)],
        marks: [(10, "+10"), (5, "+5"), (0, "0"), (-5, "5"), (-10, "10"), (-20, "20"), (-30, "30"), (-40, "40"), (-60, "60"), (-90, "∞")])
    /// Master −60…0 dB.
    static let master = FaderTaper(
        points: [(-60, 0), (-50, 0.08), (-40, 0.20), (-30, 0.35), (-20, 0.55), (-10, 0.76), (-5, 0.88), (0, 1)],
        marks: [(0, "0"), (-5, "5"), (-10, "10"), (-20, "20"), (-30, "30"), (-40, "40"), (-50, "50"), (-60, "60")])
    static func linear(_ r: ClosedRange<Float>, marks: [Float], unit: String = "") -> FaderTaper {
        FaderTaper(points: [(r.lowerBound, 0), (r.upperBound, 1)], marks: marks.map { ($0, String(format: "%.0f%@", $0, unit)) })
    }
}

/// Vertical fader. Drag anywhere on it (relative, so a click never jumps the level), ⌥ = fine,
/// double-click = `defaultValue` (if any).
struct Fader: View {
    let id: String
    @Binding var value: Float
    let taper: FaderTaper
    var defaultValue: Float?
    var color: Color = .white
    var step: Float = 0.5

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let travel = h - 30
            let capY = 15 + (1 - taper.position(of: value)) * travel
            ZStack(alignment: .topLeading) {
                // Scale
                ForEach(Array(taper.marks.enumerated()), id: \.offset) { _, m in
                    let y = 15 + (1 - taper.position(of: m.value)) * travel
                    Text(m.label).font(.system(size: 8).monospacedDigit()).foregroundStyle(Console.label)
                        .frame(width: 22, alignment: .trailing)
                        .position(x: 11, y: y)
                    Rectangle().fill(Color.white.opacity(m.label == "0" ? 0.5 : 0.18))
                        .frame(width: 8, height: 1).position(x: 28, y: y)
                }
                // Slot
                RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.75))
                    .frame(width: 5, height: travel).position(x: 44, y: h / 2)
                RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.6))
                    .frame(width: 3, height: max(0, h - 15 - capY)).position(x: 44, y: (capY + h - 15) / 2)
                // Cap
                RoundedRectangle(cornerRadius: 3)
                    .fill(LinearGradient(colors: [Color(white: 0.78), Color(white: 0.45), Color(white: 0.70)], startPoint: .top, endPoint: .bottom))
                    .overlay(Rectangle().fill(Color.black.opacity(0.8)).frame(height: 2))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.black.opacity(0.6), lineWidth: 1))
                    .frame(width: 30, height: 22)
                    .shadow(radius: 2, y: 1)
                    .position(x: 44, y: capY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        let key = "fader.\(id)"
                        let start = DragMemory.start[key] ?? Float(taper.position(of: value))
                        if DragMemory.start[key] == nil { DragMemory.start[key] = start }
                        let scale: CGFloat = DragMemory.fine ? 0.15 : 1
                        let p = min(1, max(0, CGFloat(start) - g.translation.height * scale / travel))
                        var v = taper.value(at: p)
                        if step > 0 { v = (v / step).rounded() * step }
                        value = v
                    }
                    .onEnded { _ in DragMemory.start["fader.\(id)"] = nil }
            )
            .onTapGesture(count: 2) { if let d = defaultValue { value = d } }
        }
        .frame(width: 62)
        .help("Kéo để chỉnh (giữ ⌥ để chỉnh tinh)\(defaultValue != nil ? ". Nhấp đúp = mặc định." : "")")
    }
}

// MARK: - Meter

/// Vertical LED meter −60…0 dBFS (+ clip LED). Bar = RMS, bright segment = peak, line = peak hold.
struct VMeter: View {
    let reading: MeterReading
    var width: CGFloat = 8
    private let minDb: Float = -60

    var body: some View {
        VStack(spacing: 3) {
            Circle().fill(reading.clipped ? Color.red : Color.red.opacity(0.15)).frame(width: 7, height: 7)
                .shadow(color: reading.clipped ? .red : .clear, radius: 3)
            GeometryReader { geo in
                let h = geo.size.height
                ZStack(alignment: .bottom) {
                    Rectangle().fill(Color.black.opacity(0.75))
                    gradient.opacity(0.25)
                    gradient.mask(alignment: .bottom) { Rectangle().frame(height: h * f(reading.rmsDb)) }
                    gradient.mask(alignment: .bottom) {
                        Rectangle().frame(height: h * f(reading.peakDb)).opacity(0.55)
                    }
                    Rectangle().fill(reading.holdDb > -3 ? Color.red : Color.white)
                        .frame(height: 2)
                        .offset(y: -h * f(reading.holdDb))
                        .opacity(reading.holdDb > minDb ? 1 : 0)
                    // Segment gaps (one per 2 dB)
                    VStack(spacing: 0) {
                        ForEach(0..<30, id: \.self) { _ in
                            VStack(spacing: 0) { Color.clear; Rectangle().fill(Color.black.opacity(0.55)).frame(height: 1) }
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 1.5))
            }
            .frame(width: width)
        }
    }

    private var gradient: LinearGradient {
        LinearGradient(stops: [.init(color: .green, location: 0), .init(color: .green, location: 0.70),
                               .init(color: .yellow, location: 0.85), .init(color: .red, location: 0.97)],
                       startPoint: .bottom, endPoint: .top)
    }

    private func f(_ db: Float) -> CGFloat { CGFloat(min(1, max(0, (db - minDb) / -minDb))) }
}

/// Small horizontal gain-reduction meter (0 … −maxDb, grows from the right like a console GR meter).
struct GRMeter: View {
    let db: Float
    var maxDb: Float = 20
    var color: Color = .orange

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                Rectangle().fill(Color.black.opacity(0.7))
                Rectangle().fill(color).frame(width: geo.size.width * CGFloat(min(1, max(0, -db / maxDb))))
            }
            .clipShape(RoundedRectangle(cornerRadius: 1.5))
        }
        .frame(height: 5)
    }
}

// MARK: - Buttons

/// Square lit button (ON / MUTE / …).
struct LitButton: View {
    let title: String
    let lit: Bool
    var color: Color = .green
    var width: CGFloat? = nil
    var height: CGFloat = 22
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(lit ? Color.black : Console.label)
                .frame(maxWidth: width == nil ? .infinity : width, minHeight: height)
                .frame(width: width)
                .background(RoundedRectangle(cornerRadius: 4).fill(lit ? color : Color.white.opacity(0.07)))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.black.opacity(0.6), lineWidth: 1))
                .shadow(color: lit ? color.opacity(0.6) : .clear, radius: 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// A row of the channel strip's processing section: [LED on/off] NAME ……… readout. Clicking the name
/// opens the block on the screen.
/// Evaluates its content in its own body. Live engine values (meters, GR, CPU…) read inside only
/// redraw this small view, not the whole strip around it.
struct Live<Content: View>: View {
    let content: () -> Content
    init(@ViewBuilder _ content: @escaping () -> Content) { self.content = content }
    var body: some View { content() }
}

struct SectionRow: View {
    let name: String
    let enabled: Bool
    let color: Color
    /// Evaluated in this row's body (so live readouts redraw only the row).
    let readout: () -> (String, Color)
    var selected = false
    var locked = false
    let toggle: () -> Void
    let select: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(enabled ? color : Color.white.opacity(0.1))
                    .frame(width: 14, height: 14)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.black.opacity(0.6)))
                    .shadow(color: enabled ? color.opacity(0.7) : .clear, radius: 3)
            }
            .buttonStyle(.plain).focusable(false)
            .disabled(locked)
            .help(locked ? "Luôn bật" : (enabled ? "Đang bật — bấm để bypass" : "Đang bypass — bấm để bật"))
            Button(action: select) {
                HStack {
                    Text(name).font(.system(size: 10, weight: .bold)).foregroundStyle(enabled ? Console.value : Console.label)
                    Spacer(minLength: 2)
                    Live {
                        let (text, c) = readout()
                        Text(text).font(.system(size: 10).monospacedDigit()).foregroundStyle(enabled ? c : Console.label).lineLimit(1)
                    }
                }
                .padding(.horizontal, 5)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 3).fill(selected ? color.opacity(0.28) : Color.black.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(selected ? color : Color.clear, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
        }
    }
}

/// Dark panel used for strips.
struct StripPanel<Content: View>: View {
    var width: CGFloat
    var spacing: CGFloat = 6
    var padding: CGFloat = 8
    /// Selected strip: lighter panel + coloured outline.
    var highlight: Color?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: spacing, content: content)
            .padding(padding)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 6).fill(highlight == nil ? Console.strip : Console.stripSelected))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(highlight ?? Console.stripEdge, lineWidth: highlight == nil ? 1 : 2))
    }
}

/// Scribble-strip style channel name.
struct Scribble: View {
    let title: String
    let subtitle: String
    let color: Color

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 13, weight: .heavy)).foregroundStyle(.black)
            Text(subtitle).font(.system(size: 9, weight: .semibold)).foregroundStyle(.black.opacity(0.7)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 34)
        .background(RoundedRectangle(cornerRadius: 4).fill(color))
    }
}

struct SectionCaption: View {
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            Rectangle().fill(Console.label.opacity(0.4)).frame(height: 1)
            Text(text).font(.system(size: 8, weight: .bold)).foregroundStyle(Console.label).fixedSize()
            Rectangle().fill(Console.label.opacity(0.4)).frame(height: 1)
        }
    }
}
