import AppKit
import LiveMicCore
import SwiftUI

/// Setup-page box: switch the browser remote on/off, show its address as text + QR code, and the PIN.
struct RemotePanel: View {
    @Environment(RemoteControl.self) private var remote

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("Bật", isOn: Binding(get: { remote.isEnabled }, set: { on in Task { await remote.setEnabled(on) } }))
                        .toggleStyle(.switch).controlSize(.small)
                    Spacer()
                    if remote.isEnabled {
                        Text(remote.clients == 0 ? "chưa có máy nào" : "\(remote.clients) máy đang kết nối")
                            .font(.caption).foregroundStyle(remote.clients > 0 ? .green : .secondary)
                    }
                }
                if remote.isEnabled {
                    HStack(alignment: .top, spacing: 10) {
                        if let img = remote.qrImage {
                            Image(nsImage: img).interpolation(.none).resizable()
                                .frame(width: 118, height: 118)
                                .padding(4).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("PIN").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            Text(remote.pin).font(.system(size: 30, weight: .heavy, design: .monospaced))
                            Button("Đổi PIN") { remote.newPIN() }.controlSize(.small)
                        }
                    }
                    if remote.urls.isEmpty {
                        Text("Không tìm thấy mạng LAN — hãy kết nối Wi-Fi hoặc dây mạng.").font(.caption).foregroundStyle(.orange)
                    } else {
                        ForEach(remote.urls, id: \.self) { u in
                            Text(u).font(.system(size: 13, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                        }
                    }
                    Text("Điện thoại/iPad vào cùng mạng Wi-Fi với máy Mac, quét QR hoặc gõ địa chỉ trên vào trình duyệt, nhập PIN. Mất Wi-Fi chỉ mất điều khiển — âm thanh vẫn chạy.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Điều khiển mixer từ điện thoại/iPad qua trình duyệt, trong cùng mạng Wi-Fi. Không cần cài app.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let err = remote.lastError {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }
            .padding(4)
        } label: {
            Text("Điều khiển từ xa (trình duyệt)")
        }
        .onAppear { remote.refreshAddresses() }
    }
}
