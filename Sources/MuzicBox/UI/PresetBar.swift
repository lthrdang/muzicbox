import AppKit
import MuzicBoxCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Preset bar

/// The current scene with its actions (undo, save, delete, save as new, import), on the SCENE page.
struct PresetBar: View {
    @Environment(AppModel.self) private var model
    @Environment(PresetStore.self) private var store

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(model.currentPresetName).font(Console.labelFont(15, weight: .bold)).tracking(1.5).textCase(.uppercase)
                    .foregroundStyle(Console.value).lineLimit(1).layoutPriority(1)
                if model.presetModified {
                    Text("đã sửa").font(Console.labelFont(10, weight: .bold)).tracking(0.8).textCase(.uppercase)
                        .foregroundStyle(Console.warn).fixedSize()
                        .padding(.horizontal, 4).frame(height: 15)
                        .background(RoundedRectangle(cornerRadius: 2).fill(Console.warn.opacity(0.14)))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Console.warn.opacity(0.5), lineWidth: 1))
                    ConsoleKey("Hoàn tác") { model.loadPreset(model.currentPresetName) }
                }
                if let p = model.currentPreset, !p.isBuiltIn {
                    ConsoleKey("Lưu") { model.savePreset(as: p.name) }.disabled(!model.presetModified)
                    ConsoleKey("Xoá") { model.deleteCurrentPreset() }
                }
                Rectangle().fill(Console.edge).frame(width: 1, height: 20)
                ConsoleTextField(placeholder: "Tên preset mới", text: $model.newPresetName) { model.savePreset(as: model.newPresetName) }
                    .frame(minWidth: 110, idealWidth: 200, maxWidth: 200)
                ConsoleKey("Lưu thành mới") { model.savePreset(as: model.newPresetName) }
                    .disabled(model.newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
                Spacer(minLength: 0)
                ConsoleKey("Nhập…") { importPreset() }
                ConsoleKey("Mở thư mục") { NSWorkspace.shared.open(store.directory) }
            }
            if let msg = model.presetMessage ?? store.lastError {
                Hint(msg)
            }
        }
    }

    private func importPreset() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.importPreset(from: url) }
    }
}

/// Labelled console slider for a Float parameter, optionally logarithmic (for frequencies).
struct ParamSlider: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let step: Float
    let unit: String
    var signed = false
    var log = false

    init(_ label: String, value: Binding<Float>, range: ClosedRange<Float>, step: Float, unit: String,
         signed: Bool = false, log: Bool = false) {
        self.label = label
        _value = value
        self.range = range
        self.step = step
        self.unit = unit
        self.signed = signed
        self.log = log
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(Console.label).lineLimit(1)
                .frame(width: 124, alignment: .leading)
            ConsoleSlider(position: position)
            Text(formatted).font(Console.monoFont(10)).foregroundStyle(Console.value).lineLimit(1)
                .frame(width: 60, alignment: .trailing)
        }
        .frame(height: 18)
    }

    /// 0…1 slider position ↔ value (linear or log scale), quantized to `step`.
    private var position: Binding<Float> {
        let lo = log ? log2(range.lowerBound) : range.lowerBound
        let hi = log ? log2(range.upperBound) : range.upperBound
        return Binding(
            get: {
                let v = min(range.upperBound, max(range.lowerBound, value))
                return ((log ? log2(v) : v) - lo) / (hi - lo)
            },
            set: { t in
                let raw = lo + t * (hi - lo)
                let v = log ? exp2(raw) : raw
                let stepped = step > 0 ? (v / step).rounded() * step : v
                value = min(range.upperBound, max(range.lowerBound, stepped))
            }
        )
    }

    private var formatted: String {
        let decimals = step < 0.1 ? 2 : (step < 1 ? 1 : 0)
        if unit == "Hz", value >= 1000 { return String(format: "%.1f kHz", value / 1000) }
        let number = String(format: "%\(signed ? "+" : "").\(decimals)f", value)
        return unit.isEmpty ? number : "\(number) \(unit)"
    }
}
