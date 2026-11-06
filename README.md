# LiveMic

App macOS đưa giọng từ mic ra loa theo thời gian thực, có hiệu ứng và chống hú. Đặc tả đầy đủ ở [SPEC.md](SPEC.md).

**Trạng thái:** Phase 1: đưa mic ra loa trực tiếp (chưa có hiệu ứng), chọn thiết bị, buffer, meter, mute, độ trễ, debug overlay.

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

> App được ký ad-hoc (không cần tài khoản Apple Developer), kèm designated requirement theo bundle id. Nhờ vậy macOS giữ quyền mic qua các lần build lại.
> Nếu quyền bị kẹt: `tccutil reset Microphone local.livemic.LiveMic`.

### Phím tắt

| Phím | Tác dụng |
|---|---|
| Space | Bật/tắt mute |
| Esc | Mute ngay (fade 5 ms) |

App luôn khởi động ở trạng thái **MUTED**, master −30 dB.

### Self-test (không phát ra tiếng)

Lệnh này chạy engine thật nhưng **luôn mute**. Mỗi giây in ra meter, CPU, dropout và overload:

```bash
open -n -W --stdout /tmp/selftest.txt build/LiveMic.app --args --selftest 60 --in DGM20 --out "External Headphones" --buffer 128
cat /tmp/selftest.txt
```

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
    AudioEngineManager/   # AudioEngineManager, AggregateDevice, HardwareIO (AUHAL)
    DSP/                  # AUv3 in-process bọc các kernel C (input stage, output stage)
    (Phase 2+) FeedbackSuppressor/, Presets/
  CLiveMicDSP/            # code chạy trên audio thread: C/ObjC, không cấp phát, không khoá
    stages.c              # input gain/meter, master/mute/clamp/meter
    io.m                  # AUHAL render callback → AVAudioEngine manual rendering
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

### Đường âm thanh (Phase 1)

```
DGM20 ─┐                                         ┌─> External Headphones (MR4)
       ├─ Aggregate riêng tư (clock = loa, drift ─┤
loa ───┘   compensation cho mic)                 │
               │                                 │
          AUHAL (in + out, 1 chu kỳ IO)  ────────┘
               │ render callback (C/ObjC)
               ▼
   AVAudioEngine (manual rendering, realtime)
   inputNode → InputStage (chọn kênh, gain, meter)
             → OutputStage (master, mute, clamp, meter) → mainMixer
```

- **Vì sao không dùng thẳng input/output node của AVAudioEngine:** trên macOS, khi tạo `engine.inputNode`, engine tự dựng một aggregate từ thiết bị *mặc định của hệ thống* (`CADefaultDeviceAggregate`). Nếu đổi thiết bị sau đó, input node bị kẹt ở format 0 kênh (đã kiểm tra trên máy này). Vì vậy app tự điều khiển một AUHAL trên aggregate của mình, và chạy AVAudioEngine ở chế độ manual rendering bên trong callback. Mic → xử lý → loa nằm trong cùng một chu kỳ IO, không thêm độ trễ.
- **Lệch đồng hồ:** mic và loa có hai đồng hồ riêng. Aggregate lấy loa làm clock chính và bật drift compensation cho mic (Core Audio resample nhẹ). App xoá aggregate khi STOP hoặc thoát. Nếu app crash, macOS tự xoá aggregate riêng tư.
- **Độ trễ ước tính** = 2 × buffer + latency phần cứng của mic + của loa (gồm device latency, safety offset, stream latency). Con số này chưa tính độ trễ nhỏ của bộ resampler drift compensation.
- **Mất thiết bị khi đang chạy:** app dừng và MUTE, không tự chuyển sang thiết bị khác, để tránh hú qua loa khác. Nếu thiết bị đổi sample rate hoặc cấu hình kênh, app tự khởi động lại. Nếu đổi quá 5 lần trong 10 s thì app dừng.
- **Debug overlay:**
  - *Dropout*: timeline của HAL bị nhảy, tức âm thanh bị mất hoặc lặp.
  - *HAL overload*: Core Audio báo trễ deadline.
  - *Quá hạn render*: chuỗi xử lý mất nhiều thời gian hơn 1 buffer.
  - *CPU chain*: phần trăm thời gian của 1 buffer mà callback dùng.

- App **không bật sandbox**. Các phase sau cần tạo aggregate device riêng và nạp plugin AU bên thứ ba, sandbox sẽ cản trở việc đó.
- Máy build chỉ có Command Line Tools. Trong SDK này, `@State` của SwiftUI là macro, mà plugin của macro đó chỉ có trong Xcode. Vì vậy UI **không dùng `@State`**. State nằm trong các class `@Observable` (`AppModel`, `DeviceManager`).
