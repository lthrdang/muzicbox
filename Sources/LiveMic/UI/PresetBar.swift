import AppKit
import LiveMicCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Preset bar

struct PresetBar: View {
    @Environment(AppModel.self) private var model
    @Environment(PresetStore.self) private var store

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 8) {
            Text("Preset").font(.headline)
            Picker("Preset", selection: Binding(get: { model.currentPresetName }, set: { model.loadPreset($0) })) {
                Section("Có sẵn") {
                    ForEach(PresetStore.builtIns) { Text($0.name).tag($0.name) }
                }
                if !store.userPresets.isEmpty {
                    Section("Của tôi") {
                        ForEach(store.userPresets) { Text($0.name).tag($0.name) }
                    }
                }
            }
            .labelsHidden()
            .frame(width: 190)
            if model.presetModified {
                Text("đã sửa").font(.caption).foregroundStyle(.orange)
                Button("Hoàn tác") { model.loadPreset(model.currentPresetName) }
            }
            if let p = model.currentPreset, !p.isBuiltIn {
                Button("Lưu") { model.savePreset(as: p.name) }.disabled(!model.presetModified)
                Button("Xoá", role: .destructive) { model.deleteCurrentPreset() }
            }
            Divider().frame(height: 18)
            TextField("Tên preset mới", text: $model.newPresetName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .onSubmit { model.savePreset(as: model.newPresetName) }
            Button("Lưu thành mới") { model.savePreset(as: model.newPresetName) }
                .disabled(model.newPresetName.trimmingCharacters(in: .whitespaces).isEmpty)
            Spacer()
            Button("Nhập…") { importPreset() }
            Button("Mở thư mục") { NSWorkspace.shared.open(store.directory) }
        }
        .controlSize(.small)
        .overlay(alignment: .bottomLeading) {
            if let msg = model.presetMessage ?? store.lastError {
                Text(msg).font(.caption).foregroundStyle(.secondary).offset(y: 16)
            }
        }
        .padding(.bottom, 6)
    }

    private func importPreset() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.importPreset(from: url) }
    }
}

/// Labelled slider for a Float parameter, optionally logarithmic (for frequencies).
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
        HStack(spacing: 6) {
            Text(label).font(.callout).foregroundStyle(.secondary).frame(width: 112, alignment: .leading)
            if log {
                Slider(value: logBinding, in: 0...1)
            } else {
                Slider(value: $value, in: range, step: step)
            }
            Text(formatted).font(.callout.monospacedDigit()).frame(width: 72, alignment: .trailing)
        }
    }

    /// 0…1 slider position ↔ value on a log scale.
    private var logBinding: Binding<Float> {
        let lo = log2(range.lowerBound), hi = log2(range.upperBound)
        return Binding(
            get: { (log2(max(range.lowerBound, value)) - lo) / (hi - lo) },
            set: { t in
                let v = exp2(lo + t * (hi - lo))
                value = min(range.upperBound, max(range.lowerBound, (v / step).rounded() * step))
            }
        )
    }

    private var formatted: String {
        let decimals = step < 0.1 ? 2 : (step < 1 ? 1 : 0)
        if unit == "Hz", value >= 1000 { return String(format: "%.1f kHz", value / 1000) }
        let number = String(format: "%\(signed ? "+" : "").\(decimals)f", value)
        return "\(number) \(unit)"
    }
}
