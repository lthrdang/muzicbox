import AppKit
import MuzicBoxCore
import SwiftUI

// Console-style controls: rotary knob, fader, LED meter, lit buttons.
// No @State (see MuzicBoxApp.swift): drag start values live in `DragMemory`.

/// Design tokens of the "Console" theme (docs/design/ui-redesign.md). Dark only.
enum Console {
    private static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    // Surfaces
    /// Window (`bg`).
    static let background = hex(0x0F0F10)
    /// Strips, editor panel (`s1`).
    static let strip = hex(0x1B1B1C)
    /// Cards, selected strip, editor header (`s2`).
    static let stripSelected = hex(0x242425)
    /// Keys (off), selected chain block.
    static let s3 = hex(0x2F2F31)
    /// Key highlight, dashed outlines.
    static let s4 = hex(0x3F3F42)
    /// Graphs, menus, slots, meter background.
    static let well = hex(0x050505)
    /// 1 px outline of every panel and key.
    static let edge = Color.black
    static let stripEdge = edge
    static let screen = well

    // Text
    /// Primary text, pointer lines (`t1`).
    static let value = hex(0xEAE7E0)
    /// Secondary text, key captions when off (`t2`).
    static let text2 = hex(0xB0ACA3)
    /// Silk-screen labels (`t3`).
    static let label = hex(0x9C9890)
    static let disabled = hex(0x5E5B56)
    /// Text on a lit key or a scribble strip: near-black, never white.
    static let keyText = hex(0x151515)

    // Readouts
    static let lcd = hex(0xF5A623)
    static let lcdBackground = hex(0x150E03)
    static let lcdMutedBackground = hex(0x170504)

    // Section code: one pigment per processing block / bus.
    static let off = hex(0x6A6763)
    static let input = hex(0xE8C547)
    static let app = hex(0xD77BBE)
    static let hpf = hex(0x4FB7C4)
    static let gate = hpf
    static let preamp = hex(0xE8893A)
    static let comp = preamp
    static let feedback = hex(0xD9D5CC)
    static let tune = hex(0xA98BE8)
    static let eq = hex(0x5FBF6A)
    static let mon = hex(0x5B9BE6)
    static let sub = hex(0xA9C24F)
    static let fx = hex(0x3FC1A8)
    static let delay = fx
    static let reverb = fx
    static let insert = text2
    static let main = hex(0xE6E3DC)

    // Status. Red, yellow and green are reserved for these.
    /// MUTE lit, MUTED, clip, error.
    static let mute = hex(0xE8382C)
    /// SOLO lit, PFL.
    static let solo = hex(0xF2C230)
    static let warn = hex(0xF28C28)
    /// START, ON AIR, meter low range.
    static let ok = hex(0x39C25A)
    /// Meter −12…−3 dBFS.
    static let meterMid = hex(0xF0B429)

    /// Unlit part of a knob's value ring.
    static let ringTrack = hex(0x48484B)
    /// Moulded key (off), top to bottom.
    static let keyGradient = LinearGradient(colors: [hex(0x3C3C3F), hex(0x2B2B2D)], startPoint: .top, endPoint: .bottom)

    // Typography: both faces ship with macOS.
    /// Silk-screen labels, keys, scribble strips: condensed SF Pro.
    static func labelFont(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight).width(.condensed)
    }

    /// Values and readouts: SF Mono.
    static func monoFont(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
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
    var color: Color = Console.value
    var size: CGFloat = 38
    var format: ((Float) -> String)?
    /// Custom quantization (e.g. the 1/12-octave frequency grid); replaces `step`.
    var snap: ((Float) -> Float)?

    private var id: String { "knob.\(label).\(unit).\(range)" }

    /// Knob and value side by side, no caption (table rows).
    var inline = false

    var body: some View {
        if inline {
            HStack(spacing: 6) {
                face
                Text(text).font(Console.monoFont(10)).foregroundStyle(Console.value).lineLimit(1)
                    .frame(minWidth: 44, alignment: .leading)
            }
        } else {
            VStack(spacing: 2) {
                Text(label).font(Console.labelFont(10)).tracking(0.6).textCase(.uppercase)
                    .foregroundStyle(Console.label).lineLimit(1)
                face
                Text(text).font(Console.monoFont(10)).foregroundStyle(Console.value).lineLimit(1)
            }
            .frame(minWidth: size + 14)
        }
    }

    private var face: some View {
        KnobFace(position: fraction, origin: originFraction, color: color, size: size)
            .frame(width: size, height: size)
            .contentShape(Rectangle())
            .gesture(drag)
            .onTapGesture(count: 2) { if let d = defaultValue { value = d } }
            .help("Kéo lên/xuống để chỉnh (giữ ⌥ để chỉnh tinh). Nhấp đúp = mặc định.")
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

/// The drawing shared by `Knob` and `MiniKnob`: a 270° value ring in the section colour on a grey
/// track, a black domed cap and a white pointer. `Console.off` as the colour (default value, send off,
/// bypassed block) greys the pointer too.
struct KnobFace: View {
    /// Value position 0…1 and where the ring starts (0, or the centre for bipolar ranges).
    let position: CGFloat
    var origin: CGFloat = 0
    var color: Color = Console.value
    var size: CGFloat = 28

    var body: some View {
        let line = max(size < 22 ? 2.5 : 3, size * 0.07)
        let cap = size - 2 * line
        ZStack {
            ArcShape(from: 0, to: 1, inset: line / 2).stroke(Console.ringTrack, lineWidth: line)
            ArcShape(from: origin, to: position, inset: line / 2).stroke(color, lineWidth: line)
            Circle()
                .fill(RadialGradient(colors: [Color(red: 0.306, green: 0.306, blue: 0.322), Color(red: 0.11, green: 0.11, blue: 0.118)],
                                     center: UnitPoint(x: 0.5, y: 0.28), startRadius: 0, endRadius: cap * 0.6))
                .overlay(Circle().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.2), .clear], startPoint: .top, endPoint: .center),
                                               lineWidth: 1).padding(0.5))
                .overlay(Circle().stroke(Console.edge, lineWidth: 1))
                .frame(width: cap, height: cap)
                .shadow(color: .black.opacity(0.5), radius: 1.5, y: 1.5)
            Rectangle().fill(color == Console.off ? Console.label : Color(red: 0.957, green: 0.945, blue: 0.918))
                .frame(width: size < 22 ? 1.5 : 2, height: size * 0.26)
                .offset(y: -size * 0.23)
                .rotationEffect(.degrees(-135 + 270 * Double(position)))
        }
        .frame(width: size, height: size)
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
    var color: Color = Console.value
    var size: CGFloat = 18
    var help = ""

    var body: some View {
        let p = CGFloat(position(of: value))
        let origin: CGFloat = taper == nil && range.lowerBound < 0 && range.upperBound > 0 ? CGFloat(position(of: 0)) : 0
        KnobFace(position: p, origin: origin, color: color, size: size)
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
    var color: Color = Console.ok
    var width: CGFloat = 20
    var height: CGFloat = 14
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Console.labelFont(10, weight: .bold)).tracking(0.3)
                .lineLimit(1).minimumScaleFactor(0.9)
                .foregroundStyle(lit ? Console.keyText : Console.text2)
                .frame(width: width, height: height)
                .background(KeyFace(lit: lit, color: color, radius: 2, flat: true))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// Background of a key: moulded gradient (or flat `s3` for small keys) with a 1 px black edge and a
/// top highlight; lit = the solid colour, with a slight glow on large keys.
struct KeyFace: View {
    let lit: Bool
    let color: Color
    var radius: CGFloat = 3
    /// Small keys: flat off state, no glow.
    var flat = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        ZStack {
            if lit {
                shape.fill(color).shadow(color: flat ? .clear : color.opacity(0.5), radius: 4)
                shape.fill(LinearGradient(colors: [Color.white.opacity(0.14), .clear, Color.black.opacity(0.10)], startPoint: .top, endPoint: .bottom))
            } else if flat {
                shape.fill(Console.s3)
            } else {
                shape.fill(Console.keyGradient)
            }
            // Top highlight, inside the edge.
            shape.inset(by: 1)
                .stroke(LinearGradient(colors: [Color.white.opacity(lit ? 0.35 : (flat ? 0.07 : 0.12)), .clear],
                                       startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.12)), lineWidth: 1)
            shape.strokeBorder(Console.edge, lineWidth: 1)
        }
    }
}

/// Evenly spaced thin bars: the 1 pt gaps of an LED-segment meter and the ridges of a fader cap.
/// Vertical stacks count from the bottom (meters fill upwards); horizontal ones from the left.
struct StripeShape: Shape {
    var period: CGFloat = 5
    var thickness: CGFloat = 1
    var horizontalRun = false

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard period > 0 else { return p }
        if horizontalRun {
            var x = rect.minX + period - thickness
            while x < rect.maxX { p.addRect(CGRect(x: x, y: rect.minY, width: thickness, height: rect.height)); x += period }
        } else {
            var y = rect.maxY - period
            while y > rect.minY - thickness { p.addRect(CGRect(x: rect.minX, y: y, width: rect.width, height: thickness)); y -= period }
        }
        return p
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

/// Vertical fader: black slot, printed scale (unity emphasised), ridged cap whose centre stripe carries
/// the strip's colour. Drag anywhere on it (relative, so a click never jumps the level), ⌥ = fine,
/// double-click = `defaultValue` (if any).
struct Fader: View {
    let id: String
    @Binding var value: Float
    let taper: FaderTaper
    var defaultValue: Float?
    var color: Color = Console.value
    var step: Float = 0.5
    /// Cap size; shrinks on short faders so some travel is left. MAIN uses 32 × 40.
    var cap = CGSize(width: 26, height: 36)

    /// Scale labels that fit without overlapping: unity first, then the others from the top.
    private func labelled(travel: CGFloat) -> Set<Int> {
        var ys: [CGFloat] = []
        var keep = Set<Int>()
        func place(_ i: Int) {
            let y = (1 - taper.position(of: taper.marks[i].value)) * travel
            if ys.allSatisfy({ abs($0 - y) >= 11 }) { ys.append(y); keep.insert(i) }
        }
        if let unity = taper.marks.firstIndex(where: { $0.value == 0 }) { place(unity) }
        for i in taper.marks.indices { place(i) }
        return keep
    }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let capH = min(cap.height, max(22, (h * 0.26).rounded()))
            let travel = max(1, h - capH)
            let capY = capH / 2 + (1 - taper.position(of: value)) * travel
            let slotX: CGFloat = 44
            let labels = labelled(travel: travel)
            ZStack(alignment: .topLeading) {
                // Scale
                ForEach(Array(taper.marks.enumerated()), id: \.offset) { i, m in
                    let y = capH / 2 + (1 - taper.position(of: m.value)) * travel
                    let unity = m.value == 0
                    if labels.contains(i) {
                        Text(m.label).font(Console.monoFont(9)).foregroundStyle(unity ? Console.value : Console.label)
                            .frame(width: 20, alignment: .trailing)
                            .position(x: 10, y: y)
                    }
                    Rectangle().fill(unity ? Console.value : Console.label.opacity(labels.contains(i) ? 1 : 0.5))
                        .frame(width: unity ? 9 : 6, height: unity ? 2 : 1).position(x: unity ? 27.5 : 26, y: y)
                }
                // Slot
                RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.1))
                    .frame(width: 4, height: max(0, h - capH + 8)).position(x: slotX + 1, y: h / 2)
                RoundedRectangle(cornerRadius: 1).fill(Color.black)
                    .frame(width: 4, height: max(0, h - capH + 8)).position(x: slotX, y: h / 2)
                // Cap
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(red: 0.231, green: 0.231, blue: 0.243))
                    .overlay(StripeShape(period: 4, thickness: 1).fill(Color(red: 0.467, green: 0.467, blue: 0.482)))
                    .overlay(Rectangle().fill(Color.black).frame(height: 6))
                    .overlay(Rectangle().fill(color).frame(height: 4))
                    .clipShape(RoundedRectangle(cornerRadius: 2))
                    .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.35)).frame(height: 1).padding(1) }
                    .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
                    .frame(width: cap.width, height: capH)
                    .shadow(color: .black.opacity(0.6), radius: 3, y: 3)
                    .position(x: slotX, y: capY)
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

/// Vertical LED-segment meter −60…0 dBFS: green to −12, amber to −3, red above. Bar = RMS, dimmer
/// bar = peak, line = peak hold; a clip turns the outline red. (`FastVMeter` is the live version.)
struct VMeter: View {
    let reading: MeterReading
    var width: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            ZStack(alignment: .bottom) {
                Rectangle().fill(Color(white: 0.067))
                Self.scale(.bottom, .top).opacity(0.14)
                Self.scale(.bottom, .top).mask(alignment: .bottom) { Rectangle().frame(height: h * Fmt.meterFraction(reading.rmsDb)) }
                Self.scale(.bottom, .top).mask(alignment: .bottom) {
                    Rectangle().frame(height: h * Fmt.meterFraction(reading.peakDb)).opacity(0.55)
                }
                Rectangle().fill(reading.holdDb > -3 ? Console.mute : Console.value)
                    .frame(height: 2)
                    .offset(y: -h * Fmt.meterFraction(reading.holdDb))
                    .opacity(reading.holdDb > -60 ? 1 : 0)
                StripeShape().fill(Color.black)
            }
            .clipShape(RoundedRectangle(cornerRadius: 1))
            .overlay(RoundedRectangle(cornerRadius: 1).strokeBorder(reading.clipped ? Console.mute : Console.edge, lineWidth: 1))
            .shadow(color: reading.clipped ? Console.mute : .clear, radius: 3)
        }
        .frame(width: width)
    }

    /// Positions of −12 and −3 dBFS on the −60…0 scale of `Fmt.meterFraction`.
    static let midStart: CGFloat = 0.8
    static let hotStart: CGFloat = 0.95

    /// Level scale with hard colour steps.
    static func scale(_ start: UnitPoint, _ end: UnitPoint) -> LinearGradient {
        LinearGradient(stops: [.init(color: Console.ok, location: 0), .init(color: Console.ok, location: midStart),
                               .init(color: Console.meterMid, location: midStart), .init(color: Console.meterMid, location: hotStart),
                               .init(color: Console.mute, location: hotStart), .init(color: Console.mute, location: 1)],
                       startPoint: start, endPoint: end)
    }
}

/// Small horizontal gain-reduction meter (0 … −maxDb, grows from the right like a console GR meter).
struct GRMeter: View {
    let db: Float
    var maxDb: Float = 20
    var color: Color = Console.preamp
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .trailing) {
                Rectangle().fill(Color(white: 0.067))
                Rectangle().fill(color).frame(width: geo.size.width * CGFloat(min(1, max(0, -db / maxDb))))
                StripeShape(horizontalRun: true).fill(Color.black)
            }
            .clipShape(RoundedRectangle(cornerRadius: 1))
            .overlay(RoundedRectangle(cornerRadius: 1).strokeBorder(Console.edge, lineWidth: 1))
        }
        .frame(height: height)
    }
}

// MARK: - Buttons

/// Moulded lit key (ON / MUTE / …): lit = solid colour with dark text.
struct LitButton: View {
    let title: String
    let lit: Bool
    var color: Color = Console.ok
    var width: CGFloat? = nil
    var height: CGFloat = 22
    let action: () -> Void

    var body: some View {
        let size: CGFloat = height >= 26 ? 13 : height >= 20 ? 12 : 11
        Button(action: action) {
            Text(title)
                .font(Console.labelFont(size, weight: .bold)).tracking(size * 0.07).textCase(.uppercase)
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(lit ? Console.keyText : Console.text2)
                .padding(.horizontal, 3)
                .frame(maxWidth: width == nil ? .infinity : width, minHeight: height)
                .frame(width: width)
                .background(KeyFace(lit: lit, color: color))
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
                KeyFace(lit: enabled, color: color, radius: 2, flat: true)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain).focusable(false)
            .disabled(locked)
            .help(locked ? "Luôn bật" : (enabled ? "Đang bật — bấm để bypass" : "Đang bypass — bấm để bật"))
            Button(action: select) {
                HStack {
                    Text(name).font(Console.labelFont(11, weight: .bold)).tracking(0.8).textCase(.uppercase)
                        .foregroundStyle(enabled ? Console.value : Console.label)
                    Spacer(minLength: 2)
                    Live {
                        let (text, c) = readout()
                        Text(text).font(Console.monoFont(10)).foregroundStyle(enabled ? c : Console.label).lineLimit(1)
                    }
                }
                .padding(.horizontal, 5)
                .frame(height: 20)
                .background(RoundedRectangle(cornerRadius: 2).fill(selected ? Console.s3 : Console.well))
                .overlay(alignment: .bottom) { Rectangle().fill(selected ? color : Color.clear).frame(height: 2).padding(1) }
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false)
        }
    }
}

/// Faceplate panel used for strips: graphite, 1 px black edge, top highlight.
struct StripPanel<Content: View>: View {
    var width: CGFloat
    var spacing: CGFloat = 6
    var padding: CGFloat = 8
    /// Selected strip (any non-nil colour): lighter panel + a 1 px outline in the primary text colour.
    var highlight: Color?
    @ViewBuilder var content: () -> Content

    var body: some View {
        let selected = highlight != nil
        let shape = RoundedRectangle(cornerRadius: 3)
        VStack(spacing: spacing, content: content)
            .padding(padding)
            .frame(width: width)
            .frame(maxHeight: .infinity)
            .background(shape.fill(LinearGradient(
                colors: selected ? [Color(red: 0.169, green: 0.169, blue: 0.176), Color(red: 0.137, green: 0.137, blue: 0.145)]
                                 : [Color(red: 0.122, green: 0.122, blue: 0.125), Color(red: 0.098, green: 0.098, blue: 0.102)],
                startPoint: .top, endPoint: .bottom)))
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1).padding(.horizontal, 2).padding(.top, 1) }
            .overlay(shape.strokeBorder(selected ? Console.value : Console.edge, lineWidth: 1))
    }
}

/// Scribble strip: solid colour block with the bus name in dark text, and an optional status tag
/// (e.g. `MUTED`) at the right.
struct Scribble: View {
    let title: String
    let subtitle: String
    let color: Color
    var tag: String?
    var tagColor: Color = Console.mute

    var body: some View {
        HStack(alignment: .top, spacing: 3) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Console.labelFont(16, weight: .bold)).tracking(1).foregroundStyle(Console.keyText).lineLimit(1)
                Text(subtitle).font(Console.labelFont(10)).tracking(0.3).foregroundStyle(Console.keyText.opacity(0.75))
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
            .textCase(.uppercase)
            Spacer(minLength: 0)
            if let tag { ConsoleTag(text: tag, color: tagColor).padding(.top, 3) }
        }
        .padding(.horizontal, 5)
        .frame(maxWidth: .infinity, minHeight: 34)
        .background(ScribbleFace(color: color))
        .contentShape(Rectangle())
    }
}

/// Background of a scribble strip: the solid colour, a top highlight and the 1 px black edge.
struct ScribbleFace: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 2).fill(color)
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.35)).frame(height: 1).padding(1) }
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
    }
}

/// Small status tag (`PFL`, `CLIP`, `MUTED`, `LỖI`): dark text on the solid status colour.
struct ConsoleTag: View {
    let text: String
    var color: Color = Console.mute

    var body: some View {
        Text(text).font(Console.labelFont(10, weight: .bold)).tracking(0.8).textCase(.uppercase)
            .foregroundStyle(Console.keyText).lineLimit(1).fixedSize()
            .padding(.horizontal, 4).frame(height: 14)
            .background(RoundedRectangle(cornerRadius: 2).fill(color))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
    }
}

/// Keyboard key-cap printed on a key (`Space`, `Esc`).
struct KeyCap: View {
    let text: String
    /// On a lit key: dark ink on the key's colour.
    var lit = false

    var body: some View {
        Text(text).font(Console.labelFont(10, weight: .bold)).tracking(0.8).textCase(.uppercase)
            .foregroundStyle(lit ? Console.keyText : Console.label).lineLimit(1).fixedSize()
            .padding(.horizontal, 4).frame(height: 15)
            .background(RoundedRectangle(cornerRadius: 2).fill(lit ? Color.black.opacity(0.18) : Console.well))
            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(lit ? Color.black.opacity(0.45) : Console.edge, lineWidth: 1))
    }
}

struct SectionCaption: View {
    let text: String
    var body: some View {
        HStack(spacing: 4) {
            Rectangle().fill(Console.s4).frame(height: 1)
            Text(text).font(Console.labelFont(10)).tracking(0.9).textCase(.uppercase).foregroundStyle(Console.label).fixedSize()
            Rectangle().fill(Console.s4).frame(height: 1)
        }
    }
}

// MARK: - Readouts, lights, switches (Console theme)

/// Level readout: amber mono text in a recessed dark window; red on dark red when the strip is muted.
struct LCDReadout: View {
    let text: String
    var muted = false
    var size: CGFloat = 11
    /// Take the whole width offered (master strips) instead of hugging the text.
    var fill = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        Text(text)
            .font(Console.monoFont(size)).lineLimit(1).minimumScaleFactor(0.7)
            .foregroundStyle(muted ? Console.mute : Console.lcd)
            .frame(maxWidth: fill ? .infinity : nil)
            .padding(.horizontal, size >= 16 ? 6 : 5).padding(.vertical, size >= 16 ? 4 : 2)
            .background(shape.fill(muted ? Console.lcdMutedBackground : Console.lcdBackground))
            .overlay(alignment: .top) {
                // Inset shadow under the top edge.
                LinearGradient(colors: [Color.black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 3).clipShape(shape).allowsHitTesting(false)
            }
            .overlay(shape.strokeBorder(Console.edge, lineWidth: 1))
    }
}

/// Rectangular state light: LED dot + text on black (`solid`: dark text on the colour, for errors).
struct StateLight: View {
    let text: String
    let color: Color
    var solid = false
    /// Tighter text and padding, for the narrow top bar.
    var compact = false

    var body: some View {
        let ink = solid ? Console.keyText : color
        HStack(spacing: compact ? 5 : 7) {
            Circle().fill(ink).frame(width: 7, height: 7).shadow(color: solid ? .clear : color, radius: 3)
            Text(text).font(Console.labelFont(compact ? 12 : 13, weight: .bold)).tracking(compact ? 0.6 : 1.5).textCase(.uppercase)
                .foregroundStyle(ink).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, compact ? 7 : 10)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 2).fill(solid ? color : Console.well))
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1))
    }
}

/// Slide switch, 30 × 16: the thumb lights in the section colour when on.
struct SlideSwitch: View {
    @Binding var isOn: Bool
    var color: Color = Console.lcd

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                RoundedRectangle(cornerRadius: 2).fill(Console.well)
                RoundedRectangle(cornerRadius: 2).strokeBorder(Console.edge, lineWidth: 1)
                RoundedRectangle(cornerRadius: 1)
                    .fill(isOn ? AnyShapeStyle(color)
                               : AnyShapeStyle(LinearGradient(colors: [Color(white: 0.42), Color(white: 0.27)], startPoint: .top, endPoint: .bottom)))
                    .frame(width: 13, height: 12)
                    .shadow(color: isOn ? color.opacity(0.8) : .clear, radius: 3)
                    .padding(2)
            }
            .frame(width: 30, height: 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// Segmented selector: keys in a recessed well, the selected one lit in the section colour.
struct SegmentedKeys<Value: Hashable>: View {
    let items: [(title: String, value: Value)]
    @Binding var selection: Value
    var color: Color = Console.lcd
    /// 18 pt keys instead of 22 pt.
    var small = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let on = item.value == selection
                Button { selection = item.value } label: {
                    Text(item.title)
                        .font(Console.labelFont(small ? 10 : 12, weight: small ? .bold : .semibold)).tracking(small ? 0.7 : 0.85)
                        .textCase(.uppercase).lineLimit(1)
                        .foregroundStyle(on ? Console.keyText : Console.text2)
                        .padding(.horizontal, small ? 6 : 10)
                        .frame(height: small ? 18 : 22)
                        .background(RoundedRectangle(cornerRadius: 2).fill(on ? color : Console.stripSelected))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 3).fill(Console.well))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Console.edge, lineWidth: 1))
    }
}

/// A `Menu` whose label is drawn by SwiftUI (plain button style, no system chrome or indicator).
/// While a snapshot renders, only the label is laid out: ImageRenderer cannot draw the AppKit menu.
struct ConsoleMenu<Items: View, Label: View>: View {
    @ViewBuilder var items: () -> Items
    @ViewBuilder var label: () -> Label

    var body: some View {
        if Snapshot.isRendering {
            label()
        } else {
            Menu(content: items, label: label)
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .focusable(false)
        }
    }
}

/// Label of a `ConsoleMenu`: recessed black window, mono text, chevron.
struct ConsoleMenuLabel: View {
    let text: String
    /// 28 pt / 12 pt text instead of 22 pt / 10 pt.
    var large = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 2)
        HStack(spacing: 4) {
            Text(text).font(Console.monoFont(large ? 12 : 10)).foregroundStyle(Console.value).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            ChevronDown().fill(Console.text2).frame(width: 6, height: 3)
        }
        .padding(.horizontal, large ? 10 : 6)
        .frame(height: large ? 28 : 22)
        .background(shape.fill(Console.well))
        .overlay(alignment: .top) {
            LinearGradient(colors: [Color.black.opacity(0.9), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 3).clipShape(shape).allowsHitTesting(false)
        }
        .overlay(shape.strokeBorder(Console.edge, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Small filled triangle pointing down.
struct ChevronDown: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// MARK: - Editor pages (cards, keys, sliders)

/// Silk-screen caption of the editor pages: condensed, upper case, `t3`.
struct Silk: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Console.labelFont(10)).tracking(0.9).textCase(.uppercase)
            .foregroundStyle(Console.label).lineLimit(1).fixedSize()
    }
}

/// Help text under the controls of a page.
struct Hint: View {
    let text: String
    var color: Color = Console.label
    init(_ text: String, color: Color = Console.label) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Section title of a page or a card (15 pt condensed).
struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Console.labelFont(15, weight: .bold)).tracking(1.5).textCase(.uppercase)
            .foregroundStyle(Console.value).lineLimit(1).fixedSize()
    }
}

/// Flat panel of the editor pages: `s2`, radius 3, 1 px black edge. Optional title row with the
/// block's on/off slide switch (or any accessory) at the right; `dim` greys a bypassed block.
struct Card<Content: View>: View {
    var title: String?
    var color: Color = Console.lcd
    var enabled: Binding<Bool>?
    var accessory: AnyView?
    var dim = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        VStack(alignment: .leading, spacing: 10) {
            if title != nil || enabled != nil || accessory != nil {
                HStack(spacing: 8) {
                    if let title { SectionTitle(title) }
                    Spacer(minLength: 0)
                    if let accessory { accessory }
                    if let enabled { SlideSwitch(isOn: enabled, color: color) }
                }
            }
            VStack(alignment: .leading, spacing: 10, content: content)
                .opacity(dim ? 0.55 : 1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(shape.fill(Console.stripSelected))
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.04)).frame(height: 1).padding(1) }
        .overlay(shape.strokeBorder(Console.edge, lineWidth: 1))
    }
}

/// Recessed black well for graphs and logs.
struct Well: ViewModifier {
    var radius: CGFloat = 2

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .background(shape.fill(Console.well))
            .clipShape(shape)
            .overlay(shape.strokeBorder(Console.edge, lineWidth: 1))
    }
}

extension View {
    func well(radius: CGFloat = 2) -> some View { modifier(Well(radius: radius)) }
}

/// Moulded key that hugs its title (page actions: Flat, Reset, Lưu…). Lit = solid colour, dark text.
struct ConsoleKey: View {
    let title: String
    var lit = false
    var color: Color = Console.lcd
    var height: CGFloat = 24
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: String, lit: Bool = false, color: Color = Console.lcd, height: CGFloat = 24, action: @escaping () -> Void) {
        self.title = title
        self.lit = lit
        self.color = color
        self.height = height
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(Console.labelFont(height >= 24 ? 12 : 11, weight: .bold)).tracking(0.9).textCase(.uppercase)
                .lineLimit(1).fixedSize()
                .foregroundStyle(!isEnabled ? Console.disabled : lit ? Console.keyText : Console.value)
                .padding(.horizontal, 10)
                .frame(height: height)
                .background(KeyFace(lit: lit && isEnabled, color: color))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
}

/// Horizontal slider: recessed 4 pt slot, light fill, moulded thumb. Click or drag sets the value.
struct ConsoleSlider: View {
    /// Position 0…1.
    @Binding var position: Float
    var color: Color = Console.value

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let thumb: CGFloat = 8
            let p = CGFloat(min(1, max(0, position)))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1).fill(Console.well).frame(height: 4)
                    .overlay(RoundedRectangle(cornerRadius: 1).strokeBorder(Console.edge, lineWidth: 1))
                RoundedRectangle(cornerRadius: 1).fill(color.opacity(0.85))
                    .frame(width: max(0, p * (w - thumb) + thumb / 2), height: 2).padding(.leading, 1)
                RoundedRectangle(cornerRadius: 1)
                    .fill(LinearGradient(colors: [Color(white: 0.92), Color(white: 0.62)], startPoint: .top, endPoint: .bottom))
                    .overlay(RoundedRectangle(cornerRadius: 1).strokeBorder(Console.edge, lineWidth: 1))
                    .frame(width: thumb, height: 14)
                    .offset(x: p * (w - thumb))
            }
            .frame(height: 16)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                guard w > thumb else { return }
                position = Float(min(1, max(0, (g.location.x - thumb / 2) / (w - thumb))))
            })
        }
        .frame(height: 16)
    }
}

/// Single-line text field in a recessed window. While a snapshot renders, the text (or placeholder)
/// is drawn as plain text: ImageRenderer cannot draw the AppKit field.
struct ConsoleTextField: View {
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}

    var body: some View {
        Group {
            if Snapshot.isRendering {
                Text(text.isEmpty ? placeholder : text)
                    .foregroundStyle(text.isEmpty ? Console.disabled : Console.value)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField(placeholder, text: $text).textFieldStyle(.plain).foregroundStyle(Console.value).onSubmit(onSubmit)
            }
        }
        .font(Console.monoFont(11))
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .well()
    }
}

/// Width of the editor's page area, for pages that re-flow their cards.
private struct EditorWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1400
}

extension EnvironmentValues {
    var editorWidth: CGFloat {
        get { self[EditorWidthKey.self] }
        set { self[EditorWidthKey.self] = newValue }
    }
}
