import AppKit
import MuzicBoxCore
import SwiftUI

/// Setup-page card: switch the browser remote on/off, show its address as text + QR code, and the PIN.
struct RemotePanel: View {
    @Environment(RemoteControl.self) private var remote

    var body: some View {
        Card {
            HStack(spacing: 8) {
                Silk("Điều khiển từ xa (trình duyệt)")
                Spacer(minLength: 0)
                if remote.isEnabled {
                    Text(remote.clients == 0 ? "chưa có máy nào" : "\(remote.clients) máy đang kết nối")
                        .font(.system(size: 11)).foregroundStyle(remote.clients > 0 ? Console.ok : Console.label).lineLimit(1)
                }
                Text("Bật").font(.system(size: 11)).foregroundStyle(Console.label)
                SlideSwitch(isOn: Binding(get: { remote.isEnabled }, set: { on in Task { await remote.setEnabled(on) } }))
            }
            if remote.isEnabled {
                HStack(alignment: .top, spacing: 12) {
                    if let img = remote.qrImage {
                        Image(nsImage: img).interpolation(.none).resizable()
                            .frame(width: 104, height: 104)
                            .padding(4).background(Console.value).clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if remote.urls.isEmpty {
                            Hint("Không tìm thấy mạng LAN — hãy kết nối Wi-Fi hoặc dây mạng.", color: Console.warn)
                        } else {
                            ForEach(remote.urls, id: \.self) { u in
                                Text(u).font(Console.monoFont(12)).foregroundStyle(Console.value).textSelection(.enabled)
                            }
                        }
                        HStack(spacing: 8) {
                            Silk("PIN")
                            Text(remote.pin).font(Console.monoFont(17)).foregroundStyle(Console.value)
                            ConsoleKey("Đổi PIN", height: 22) { remote.newPIN() }
                        }
                    }
                }
                Hint("Điện thoại/iPad vào cùng mạng Wi-Fi với máy Mac, quét QR hoặc gõ địa chỉ trên vào trình duyệt, nhập PIN. Mất Wi-Fi chỉ mất điều khiển — âm thanh vẫn chạy.")
            } else {
                Hint("Điều khiển mixer từ điện thoại/iPad qua trình duyệt, trong cùng mạng Wi-Fi. Không cần cài app.")
            }
            if let err = remote.lastError {
                Hint(err, color: Console.mute)
            }
        }
        .onAppear { remote.refreshAddresses() }
    }
}
