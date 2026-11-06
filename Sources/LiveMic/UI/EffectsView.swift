import AppKit
import LiveMicCore
import SwiftUI
import UniformTypeIdentifiers

/// Preset bar + one card per block, in signal order.
struct EffectsView: View {
    @Environment(AudioEngineManager.self) private var engine
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var engine = engine
        VStack(alignment: .leading, spacing: 10) {
            PresetBar()
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12, alignment: .top),
                                    GridItem(.flexible(), spacing: 12, alignment: .top),
                                    GridItem(.flexible(), spacing: 12, alignment: .top)],
                          alignment: .leading, spacing: 12) {
                    Block(title: "1. High-pass", enabled: $engine.settings.highPass.enabled) {
                        ParamSlider("Tần số cắt", value: $engine.settings.highPass.frequency, range: 60...200, step: 1, unit: "Hz")
                        Text("24 dB/oct — cắt tiếng ù, rung bàn, gió").font(.caption).foregroundStyle(.secondary)
                    }
                    Block(title: "2. Noise gate", enabled: $engine.settings.gate.enabled,
                          badge: engine.settings.gate.enabled ? (engine.dynamics.gateOpen ? ("MỞ", .green) : ("ĐÓNG", .orange)) : nil) {
                        ParamSlider("Ngưỡng mở", value: $engine.settings.gate.thresholdDb, range: -80...(-20), step: 0.5, unit: "dB")
                        ParamSlider("Mức giảm khi đóng", value: $engine.settings.gate.rangeDb, range: -60...(-6), step: 1, unit: "dB")
                        ParamSlider("Release", value: $engine.settings.gate.releaseMs, range: 50...1000, step: 10, unit: "ms")
                    }
                    Block(title: "3. Chống hú", enabled: $engine.settings.feedback.enabled,
                          badge: engine.isLearning ? ("ĐANG HỌC", .red) : nil) {
                        let notches = engine.feedback.notches
                        let fixed = notches.filter(\.isFixed).count
                        Text("\(fixed) notch cố định • \(notches.count - fixed) notch động")
                            .font(.callout.monospacedDigit())
                        Text("Preset hiện có \(engine.settings.notches.count) notch cố định đã lưu")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("Mở phổ & Ring out →") { model.selectedTab = "feedback" }
                            .controlSize(.small).focusable(false)
                    }
                    Block(title: "4. Autotune", enabled: $engine.settings.autotune.enabled,
                          badge: engine.settings.autotune.enabled ? tunerBadge : nil) {
                        HStack {
                            Picker("Giọng", selection: $engine.settings.autotune.key) {
                                ForEach(0..<12, id: \.self) { Text(TuneScale.noteNames[$0]).tag($0) }
                            }
                            .frame(width: 110)
                            Picker("Thang", selection: $engine.settings.autotune.scale) {
                                ForEach(TuneScale.allCases) { Text($0.label).tag($0) }
                            }
                        }
                        Toggle("Hard tune (rap)", isOn: $engine.settings.autotune.hardTune)
                            .help("Bắt cả giọng nói/khàn/nhỏ, giữ hiệu ứng qua phụ âm, tốc độ chỉnh = 0. Có thể chỉnh cả hơi thở/tiếng ồn.")
                        ParamSlider("Tốc độ chỉnh", value: $engine.settings.autotune.retuneMs, range: 0...400, step: 5, unit: "ms")
                            .help("0 ms = hiệu ứng \"robot\" (T-Pain). 20–80 ms = sửa rõ nhưng tự nhiên. 150+ ms = rất nhẹ.")
                            .disabled(engine.settings.autotune.hardTune)
                        if engine.settings.autotune.hardTune && engine.settings.autotune.scale == .chromatic {
                            Text("Mẹo: chọn Ngũ cung thứ theo giọng của beat để giọng bị bẻ rõ hơn.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        ParamSlider("Độ mạnh", value: $engine.settings.autotune.amountPercent, range: 0...100, step: 1, unit: "%")
                        Text(tunerLine).font(.callout.monospacedDigit())
                        Text("Thêm ~2–5 ms độ trễ khi bật. Hát một nốt rõ (không hợp âm).").font(.caption).foregroundStyle(.secondary)
                    }
                    Block(title: "5. EQ 3 band", enabled: $engine.settings.eq.enabled) {
                        ParamSlider("Low shelf", value: $engine.settings.eq.lowGainDb, range: -12...12, step: 0.5, unit: "dB", signed: true)
                        ParamSlider("  tần số", value: $engine.settings.eq.lowFrequency, range: 60...500, step: 1, unit: "Hz", log: true)
                        ParamSlider("Mid peak", value: $engine.settings.eq.midGainDb, range: -12...12, step: 0.5, unit: "dB", signed: true)
                        ParamSlider("  tần số", value: $engine.settings.eq.midFrequency, range: 250...8000, step: 10, unit: "Hz", log: true)
                        ParamSlider("  độ rộng", value: $engine.settings.eq.midBandwidth, range: 0.2...3, step: 0.05, unit: "oct")
                        ParamSlider("High shelf", value: $engine.settings.eq.highGainDb, range: -12...12, step: 0.5, unit: "dB", signed: true)
                        ParamSlider("  tần số", value: $engine.settings.eq.highFrequency, range: 3000...16000, step: 50, unit: "Hz", log: true)
                    }
                    Block(title: "6. Compressor", enabled: $engine.settings.compressor.enabled,
                          badge: engine.settings.compressor.enabled
                              ? (String(format: "GR %.1f dB", engine.dynamics.compressorReductionDb), .blue) : nil) {
                        Picker("Loại", selection: $engine.settings.compressor.type) {
                            ForEach(ChainSettings.CompressorType.allCases) { Text($0.label).tag($0) }
                        }
                        .help("LiveMic: không thêm độ trễ. Apple DynamicsProcessor: thêm ~5 ms look-ahead.")
                        ParamSlider("Ngưỡng", value: $engine.settings.compressor.thresholdDb, range: -40...0, step: 0.5, unit: "dB")
                        if engine.settings.compressor.type == .liveMic {
                            ParamSlider("Ratio", value: $engine.settings.compressor.ratio, range: 1...20, step: 0.1, unit: ": 1", log: true)
                            ParamSlider("Knee", value: $engine.settings.compressor.kneeDb, range: 0...18, step: 0.5, unit: "dB")
                        } else {
                            ParamSlider("Headroom", value: $engine.settings.compressor.headroomDb, range: 1...30, step: 0.5, unit: "dB")
                                .help("Nhỏ hơn = nén mạnh hơn (tương đương ratio cao hơn)")
                        }
                        ParamSlider("Attack", value: $engine.settings.compressor.attackMs, range: 1...100, step: 1, unit: "ms")
                        ParamSlider("Release", value: $engine.settings.compressor.releaseMs, range: 20...1000, step: 10, unit: "ms")
                        ParamSlider("Makeup gain", value: $engine.settings.compressor.makeupGainDb, range: 0...20, step: 0.5, unit: "dB")
                    }
                    Block(title: "7. Plugin AU", enabled: .constant(false), placeholder: "Có ở Phase 4") {}
                    Block(title: "8. Delay / Echo", enabled: $engine.settings.delay.enabled) {
                        ParamSlider("Thời gian", value: $engine.settings.delay.timeMs, range: 20...1000, step: 5, unit: "ms")
                        ParamSlider("Feedback", value: $engine.settings.delay.feedbackPercent, range: 0...90, step: 1, unit: "%")
                        ParamSlider("Low-pass", value: $engine.settings.delay.lowPassCutoff, range: 1000...15000, step: 100, unit: "Hz", log: true)
                        ParamSlider("Mix", value: $engine.settings.delay.mixPercent, range: 0...60, step: 1, unit: "%")
                    }
                    Block(title: "9. Reverb", enabled: $engine.settings.reverb.enabled) {
                        Picker("Kiểu", selection: $engine.settings.reverb.preset) {
                            ForEach(ReverbPreset.allCases) { Text($0.label).tag($0) }
                        }
                        ParamSlider("Mix", value: $engine.settings.reverb.mixPercent, range: 0...80, step: 1, unit: "%")
                    }
                    Block(title: "10. Limiter", enabled: .constant(true), locked: true) {
                        Text("Luôn bật — chặn đỉnh ở 0 dBFS để bảo vệ loa").font(.caption).foregroundStyle(.secondary)
                        ParamSlider("Attack", value: $engine.settings.limiter.attackMs, range: 1...30, step: 0.5, unit: "ms")
                            .help("Attack cũng là độ trễ look-ahead của limiter")
                        ParamSlider("Release", value: $engine.settings.limiter.releaseMs, range: 1...60, step: 1, unit: "ms")
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(8)
    }
}

extension EffectsView {
    private var tunerBadge: (String, Color) {
        let d = engine.dynamics
        guard d.tuneHz > 0 else { return ("—", .secondary) }
        return (TuneScale.name(ofMidi: d.tuneTargetMidi), abs(d.tuneCents) < 10 ? .green : .orange)
    }

    /// "Nghe A3 −38¢ → A3 (sửa +38¢)"
    private var tunerLine: String {
        let d = engine.dynamics
        guard d.tuneHz > 0 else { return "Nghe: — (không có cao độ rõ)" }
        let midi = 69 + 12 * log2f(d.tuneHz / 440)
        let off = (midi - midi.rounded()) * 100
        return String(format: "Nghe %@ %+.0f¢ (%.1f Hz) → %@, đang sửa %+.0f¢",
                      TuneScale.name(ofMidi: midi), off, d.tuneHz, TuneScale.name(ofMidi: d.tuneTargetMidi), d.tuneCents)
    }
}

// MARK: - Preset bar

private struct PresetBar: View {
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

// MARK: - Building blocks

/// A card for one processing block with its bypass switch.
private struct Block<Content: View>: View {
    let title: String
    @Binding var enabled: Bool
    var badge: (String, Color)? = nil
    var placeholder: String? = nil
    var locked = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                if let placeholder {
                    Text(placeholder).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    content()
                        .disabled(!enabled)
                        .opacity(enabled ? 1 : 0.45)
                }
            }
            .padding(4)
        } label: {
            HStack {
                Text(title).font(.headline)
                if let badge {
                    Text(badge.0).font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(badge.1.opacity(0.15), in: Capsule())
                        .foregroundStyle(badge.1)
                }
                Spacer()
                if placeholder == nil {
                    if locked {
                        Text("LUÔN BẬT").font(.caption2.weight(.bold)).foregroundStyle(.green)
                    } else {
                        Toggle("", isOn: $enabled).toggleStyle(.switch).controlSize(.mini).labelsHidden()
                            .help(enabled ? "Đang bật — tắt để bypass" : "Đang bypass")
                    }
                }
            }
        }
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
