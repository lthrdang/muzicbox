# LiveMic

App macOS đưa giọng từ mic ra loa theo thời gian thực, có hiệu ứng và chống hú. Đặc tả đầy đủ ở [SPEC.md](SPEC.md).

**Trạng thái:** Phase 0: dựng project, xin quyền mic, liệt kê thiết bị.

## Yêu cầu

- macOS 14 trở lên, Apple Silicon.
- Swift 5.9 trở lên. Chỉ cần **Command Line Tools** (`xcode-select --install`), không bắt buộc có Xcode.

## Build và chạy

```bash
scripts/build-app.sh            # build release → build/LiveMic.app
scripts/build-app.sh release --run   # build rồi mở app
open build/LiveMic.app
```

Lần đầu mở, macOS hỏi quyền micro. Bấm **Allow**. Nếu lỡ bấm từ chối: System Settings → Privacy & Security → Microphone → bật LiveMic (trong app có nút mở thẳng trang này).

> App được ký ad-hoc (không cần tài khoản Apple Developer). Sau mỗi lần build lại, macOS có thể hỏi lại quyền mic. Đây là bình thường.
> Nếu quyền bị kẹt: `tccutil reset Microphone local.livemic.LiveMic`.

### Liệt kê thiết bị từ dòng lệnh (không mở UI)

```bash
swift build && .build/debug/LiveMic --list-devices
```

### Unit test

```bash
scripts/test.sh
```

Script này tự nạp plugin macro của swift-testing. Khi chỉ có Command Line Tools, `swift test` không tự nạp plugin này.

## Cấu trúc

```
Package.swift
Sources/
  LiveMicCore/            # phần lõi, không có UI
    DeviceManager/        # liệt kê thiết bị Core Audio, theo dõi cắm/rút
    Permissions/          # quyền micro (TCC)
    (Phase 1+) AudioEngineManager/, DSP/, FeedbackSuppressor/, Presets/
  LiveMic/                # app SwiftUI
    LiveMicMain.swift     # entry point (+ cờ --list-devices)
    UI/
Support/
  Info.plist              # có NSMicrophoneUsageDescription
  LiveMic.entitlements    # com.apple.security.device.audio-input
scripts/
  build-app.sh            # đóng gói .app và ký ad-hoc
  test.sh
Tests/LiveMicCoreTests/
```

## Ghi chú kỹ thuật

- App **không bật sandbox**. Các phase sau cần tạo aggregate device riêng và nạp plugin AU bên thứ ba, sandbox sẽ cản trở việc đó.
- Máy build chỉ có Command Line Tools. Trong SDK này, `@State` của SwiftUI là macro, mà plugin của macro đó chỉ có trong Xcode. Vì vậy UI **không dùng `@State`**. State nằm trong các class `@Observable` (`AppModel`, `DeviceManager`).
