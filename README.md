# LiveMic

App macOS đưa giọng từ mic ra loa theo thời gian thực, có hiệu ứng và chống hú. Đặc tả đầy đủ ở [SPEC.md](SPEC.md).

**Trạng thái:** Phase 2: High-pass, noise gate, EQ 3 band, compressor, delay, reverb, limiter (mỗi khối có bypass) và preset JSON.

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

Thêm `--preset "Karaoke"` để chạy self-test với một preset cụ thể.

### Preset

- Có 3 preset sẵn: **Nói**, **Karaoke**, **Ballad nhiều reverb**. Các preset này chỉ đọc. Khi mở app, preset "Nói" được nạp.
- Preset của bạn được lưu thành file JSON trong `~/Library/Application Support/LiveMic/Presets/` (trong app có nút "Mở thư mục"). Có thể sửa tay file JSON hoặc dùng nút "Nhập…" để nạp một file JSON từ chỗ khác.
- Preset **không** lưu master volume và mute, nên nạp preset không bao giờ làm loa to lên.
- File preset đọc kiểu "dễ dãi": key nào thiếu thì lấy giá trị mặc định, key lạ thì bỏ qua. Vì vậy preset cũ vẫn dùng được khi các phase sau thêm tham số mới, ví dụ notch cố định học được từ Ring out ở Phase 3.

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
    DSP/                  # AUv3 in-process bọc kernel C + EffectsChain (các AU của Apple)
    Presets/              # ChainSettings (Codable, đọc JSON dễ dãi), PresetStore
    (Phase 3+) FeedbackSuppressor/
  CLiveMicDSP/            # code chạy trên audio thread: C/ObjC, không cấp phát, không khoá
    stages.c              # input gain/meter, master/mute/clamp/meter
    clean.c               # high-pass 24 dB/oct + noise gate
    compressor.c          # compressor feed-forward, không có look-ahead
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

### Chuỗi hiệu ứng (Phase 2)

```
InputStage → HPF+Gate (C) → [Chống hú: Phase 3] → EQ (AVAudioUnitEQ) → Compressor
→ [Plugin AU: Phase 4] → Delay (AVAudioUnitDelay) → Reverb (AVAudioUnitReverb)
→ Limiter (AU PeakLimiter, luôn bật) → OutputStage (master, mute)
```

- **Compressor:** mặc định dùng compressor tự viết bằng C. Nó không có look-ahead nên không thêm độ trễ, có soft knee, và có ratio dễ hiểu. Đổi sang **Apple DynamicsProcessor** (đúng theo SPEC) bằng ô "Loại". Lưu ý DynamicsProcessor tự báo **5,33 ms look-ahead**: với nó, độ trễ cả vòng lên khoảng 17 ms, vượt mục tiêu 15 ms.
- **Limiter:** PeakLimiter chặn ở 0 dBFS. Thời gian attack chính là look-ahead của nó, mặc định 1 ms. Master volume nằm *sau* limiter, nên chỉ làm tín hiệu nhỏ đi, không làm to lên.
- **Độ trễ DSP** (look-ahead của các khối đang bật) được cộng vào con số "Độ trễ ước tính". Với preset có sẵn ở buffer 128: khoảng 12,1 ms.
- **Bypass:** khối Apple dùng `bypass` của AU. Khối C dùng cờ atomic (compressor crossfade 10 ms, gate fade 5 ms). Thông số được đẩy sang audio thread qua API tham số của AU hoặc qua atomic, không có lock.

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
