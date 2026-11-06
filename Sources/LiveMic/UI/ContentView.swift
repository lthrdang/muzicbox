import AppKit
import LiveMicCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(DeviceManager.self) private var devices

    private var permission: MicPermission { model.permission }

    var body: some View {
        @Bindable var devices = devices
        VStack(alignment: .leading, spacing: 16) {
            header
            permissionRow
            Divider()

            HStack(alignment: .top, spacing: 16) {
                DevicePickerCard(
                    title: "Input (mic)",
                    systemImage: "mic",
                    options: devices.inputDevices,
                    selection: $devices.selectedInputUID,
                    device: devices.selectedInput,
                    isInput: true
                )
                DevicePickerCard(
                    title: "Output (loa)",
                    systemImage: "hifispeaker",
                    options: devices.outputDevices,
                    selection: $devices.selectedOutputUID,
                    device: devices.selectedOutput,
                    isInput: false
                )
            }

            ClockStatusView(input: devices.selectedInput, output: devices.selectedOutput)

            Spacer(minLength: 0)

            HStack {
                Text("Thiết bị: \(devices.devices.count) • thay đổi phần cứng: \(devices.changeCount - 1)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Làm mới") { devices.refresh() }
                Button("Copy danh sách thiết bị") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(DeviceManager.describe(devices.devices), forType: .string)
                }
                Button("START") {}
                    .disabled(true)
                    .help("Có ở Phase 1")
            }
        }
        .padding(20)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("LiveMic").font(.largeTitle.bold())
            Text("Phase 0 — thiết bị & quyền mic").foregroundStyle(.secondary)
        }
    }

    private var permissionRow: some View {
        HStack(spacing: 10) {
            Image(systemName: permission == .granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(permission == .granted ? .green : .orange)
            Text("Quyền micro: \(permission.rawValue)")
            switch permission {
            case .notDetermined:
                Button("Xin quyền mic") { model.requestPermission() }
            case .denied, .restricted:
                Button("Mở System Settings") { NSWorkspace.shared.open(MicPermission.settingsURL) }
            case .granted:
                EmptyView()
            }
        }
    }
}

private struct DevicePickerCard: View {
    let title: String
    let systemImage: String
    let options: [AudioDevice]
    @Binding var selection: String?
    let device: AudioDevice?
    let isInput: Bool

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Thiết bị", selection: $selection) {
                    ForEach(options) { d in
                        Text(d.name).tag(Optional(d.uid))
                    }
                }
                .labelsHidden()

                if let d = device {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        row("Hãng", d.manufacturer.isEmpty ? "—" : d.manufacturer)
                        row("Kết nối", d.transport.rawValue)
                        row("Kênh", "\(isInput ? d.inputChannels : d.outputChannels)")
                        row("Sample rate", "\(AudioDevice.khzLabel(d.nominalSampleRate)) (hỗ trợ: \(d.sampleRateSummary))")
                        row("Buffer", "\(d.bufferFrameSize) frames" + (d.bufferFrameSizeRange.map { " (\($0.lowerBound)–\($0.upperBound))" } ?? ""))
                        row("Latency HW", "\(isInput ? d.inputLatencyFrames : d.outputLatencyFrames) + safety \(isInput ? d.inputSafetyOffset : d.outputSafetyOffset) frames")
                    }
                    .font(.callout)
                } else {
                    Text("Không có thiết bị").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Label(title, systemImage: systemImage).font(.headline)
        }
    }

    @ViewBuilder private func row(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}

/// Explains whether input/output share a clock and whether 48 kHz is available on both.
private struct ClockStatusView: View {
    let input: AudioDevice?
    let output: AudioDevice?

    var body: some View {
        if let i = input, let o = output {
            VStack(alignment: .leading, spacing: 4) {
                if i.id == o.id {
                    Label("Input và output cùng một thiết bị — chung đồng hồ, không lo drift.", systemImage: "checkmark.seal")
                } else {
                    Label("Input và output là 2 thiết bị khác nhau — 2 đồng hồ riêng (xử lý drift ở Phase 1).", systemImage: "clock.arrow.2.circlepath")
                }
                let both48 = i.supports(sampleRate: 48_000) && o.supports(sampleRate: 48_000)
                Label(
                    both48 ? "Cả hai hỗ trợ 48 kHz — sẽ thống nhất 48 kHz."
                        : "Không phải cả hai đều hỗ trợ 48 kHz — sẽ cần chuyển đổi sample rate.",
                    systemImage: both48 ? "checkmark.circle" : "exclamationmark.triangle"
                )
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}

extension AudioDevice {
    static func khzLabel(_ hz: Double) -> String {
        hz == (hz / 1000).rounded() * 1000 ? "\(Int(hz / 1000)) kHz" : String(format: "%.1f kHz", hz / 1000)
    }
}
