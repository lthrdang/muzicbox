# Prompt cho Claude Code — App "MuzicBox" (macOS)

Cách dùng: tạo thư mục dự án trống, lưu file này thành `SPEC.md` trong đó, mở Claude Code tại thư mục đó và gõ: "Đọc SPEC.md và làm theo, bắt đầu từ Phase 0. Dừng sau mỗi phase để tôi test."

## Bối cảnh

Tôi cần một app macOS native để đưa giọng từ mic ra loa theo thời gian thực (độ trễ thấp), có hiệu ứng giọng (reverb, echo, EQ…) và chống hú (feedback suppression), dùng để hát karaoke nhẹ hoặc nói trong phòng làm việc.

Phần cứng:

* Mac mini M4 (Apple Silicon, macOS mới nhất).
* Mic Maono DGM20: mic condenser USB-C, cardioid, 48 kHz/24-bit, có nút chống ồn ENC trên thân mic (tôi sẽ tắt ENC khi hát).
* Loa kiểm âm Edifier MR4 (+ sub Edifier T5), nối với Mac qua cổng ra analog/thiết bị output tôi chọn trong app.

Vì mic và loa là hai thiết bị âm thanh khác nhau, mỗi cái có đồng hồ riêng, app phải xử lý được việc lệch đồng hồ (clock drift) để không bị lách tách hay tăng độ trễ khi chạy lâu.

## Yêu cầu kỹ thuật

* Ngôn ngữ: Swift 5.9+, UI bằng SwiftUI, audio bằng AVAudioEngine + Core Audio (AudioToolbox) khi cần.
* Target: macOS 14+. Build được bằng dòng lệnh (`xcodebuild` hoặc Swift Package + app bundle). Sau mỗi thay đổi phải tự build cho tới khi hết lỗi compile.
* Có quyền dùng mic: `NSMicrophoneUsageDescription` trong Info.plist; nếu bật sandbox thì thêm entitlement `com.apple.security.device.audio-input`.
* Không dùng thư viện bên thứ ba trừ khi thật cần thiết và hỏi tôi trước.
* Code chia module rõ ràng: `AudioEngineManager`, `DeviceManager`, `DSP/` (từng hiệu ứng), `FeedbackSuppressor/`, `UI/`, `Presets/`.
* Không cấp phát bộ nhớ, không khoá (lock), không gọi Swift runtime nặng trong audio render thread. Tham số từ UI truyền sang audio thread bằng atomic hoặc AUParameter.

## Chuỗi xử lý tín hiệu (thứ tự)

```
Mic input
 → Input gain + meter
 → High-pass filter (mặc định 100 Hz, chỉnh 60–200 Hz)
 → Noise gate (tắt/bật, ngưỡng chỉnh được)
 → Feedback Suppressor (tự viết, xem bên dưới)
 → EQ 3 band (Low shelf / Mid peak có chỉnh tần số / High shelf)
 → Compressor (AU DynamicsProcessor của Apple)
 → [Slot plugin AU bên thứ ba — tuỳ chọn, ví dụ Waves X-FDBK]
 → Delay/Echo (AVAudioUnitDelay: time, feedback, mix)
 → Reverb (AVAudioUnitReverb: preset + wet/dry)
 → Limiter cuối (AU PeakLimiter) — luôn bật, để bảo vệ loa
 → Master volume + meter
 → Output device
```

Mỗi khối có nút bypass.

## Chống hú — yêu cầu thuật toán

Viết dưới dạng một node DSP riêng (ví dụ một subclass của `AUAudioUnit` đăng ký in-process, hoặc cách tương đương có độ trễ thấp), gồm 2 phần:

1. Bộ phát hiện (chạy ngoài render thread hoặc nhẹ trong thread):
   * FFT trên tín hiệu sau high-pass (ví dụ cửa sổ 4096 mẫu, hop 512 ở 48 kHz, cửa sổ Hann). Dùng `Accelerate/vDSP`.
   * Một đỉnh phổ bị coi là "nghi hú" khi thoả tất cả các điều kiện sau:
      * Nổi cao hơn mức trung bình xung quanh ≥ ngưỡng PAPR (mặc định ~ 15 dB, chỉnh được);
      * Tồn tại liên tục ≥ N khung (mặc định ~ 300 ms);
      * Tần số ổn định (lệch ≤ vài Hz giữa các khung; giọng người có vibrato nên sẽ dao động nhiều hơn);
      * Không có chuỗi hài (harmonics) rõ rệt kiểu giọng hát (hú thường là một tần số đơn lẻ);
      * Biên độ đang tăng hoặc giữ ở mức cao.
2. Bộ lọc:
   * Tối đa 12 bộ lọc notch (biquad, Q cao ~ 20–40), độ cắt tăng theo bậc (−3 dB mỗi lần, tối đa −18 dB).
   * Có chế độ notch cố định (fixed) — giữ lại sau khi "ring out" — và notch động (live), tự nhả dần sau một thời gian nếu không còn hú.
   * Nút "Ring out / Learn": tôi tăng âm lượng dần, app tự đặt notch cố định cho các tần số gây hú rồi lưu lại vào preset.
   * Nút Reset notch.
3. UI hiển thị đồ thị phổ và vị trí, độ sâu của các notch đang hoạt động.
4. Unit test bằng tín hiệu tổng hợp:
   * Sóng sine ổn định, tăng dần → PHẢI phát hiện và cắt.
   * Tín hiệu giả giọng (có hài + vibrato ±5 Hz) ngân 2 giây → KHÔNG được cắt.
   * Tiếng ồn trắng → không đặt notch.

## Giao diện

* Chọn input device và output device (liệt kê qua Core Audio, cập nhật khi cắm/rút thiết bị).
* Hiển thị: sample rate, buffer size, độ trễ ước tính (ms) cả vòng.
* Chọn buffer size: 64 / 128 / 256 / 512 (mặc định 128).
* Thanh trượt cho từng tham số; meter vào/ra; spectrum analyzer.
* Nút START/STOP lớn và nút MUTE khẩn cấp (phím tắt: Space hoặc Esc) — mute ngay lập tức khi hú.
* Khi khởi động, app luôn ở trạng thái mute, master volume ở mức thấp.
* Preset: lưu/tải dạng JSON (ví dụ "Nói", "Karaoke", "Ballad nhiều reverb"), kèm notch cố định đã học.

## Xử lý thiết bị và lệch đồng hồ

* Mic và loa là hai thiết bị khác nhau. Hãy kiểm tra xem AVAudioEngine có chạy ổn định khi input và output là hai device riêng hay không. Nếu không ổn định (drift, lách tách, lỗi format), tạo Aggregate Device riêng tư bằng code (`AudioHardwareCreateAggregateDevice`) với output làm clock chính và bật drift compensation cho mic; xoá aggregate device khi thoát app.
* Thống nhất sample rate 48 kHz nếu cả hai thiết bị hỗ trợ.
* Xử lý thông báo `AVAudioEngineConfigurationChange` (cắm/rút thiết bị) mà app không bị crash.

## Lộ trình — DỪNG sau mỗi phase để tôi test bằng tai

* Phase 0: Dựng project, xin quyền mic, liệt kê thiết bị, build chạy được. Viết README ngắn hướng dẫn build và chạy.
* Phase 1: Đưa mic ra loa thẳng (không hiệu ứng) + chọn thiết bị + buffer size + meter + mute + hiển thị độ trễ. Tiêu chí: nghe được giọng, không lách tách sau 10 phút chạy, độ trễ hiển thị < 15 ms ở buffer 128.
* Phase 2: High-pass, gate, EQ, compressor, delay, reverb, limiter + bypass + preset.
* Phase 3: Spectrum analyzer + Feedback Suppressor + unit test + chế độ Ring out.
* Phase 4: Slot plugin AU bên thứ ba (dùng `AVAudioUnitComponentManager` để liệt kê effect AU đã cài, nạp vào chuỗi và mở giao diện riêng của plugin).
* Phase 5: Hoàn thiện: phím tắt, lưu cấu hình lần cuối, xử lý lỗi, tối ưu CPU.

## Cách làm việc với tôi

* Bạn không nghe được âm thanh. Sau mỗi phase, hãy liệt kê chính xác các bước để tôi test và những gì tôi cần báo lại (ví dụ: chụp màn hình spectrum, độ trễ hiển thị, có lách tách không, hú ở khoảng tần số nào).
* Thêm log/debug overlay (CPU của audio thread, số lần buffer underrun hoặc overrun) để tôi gửi lại khi có lỗi.
* Khi có lựa chọn kiến trúc quan trọng, nói ngắn gọn các phương án rồi chọn phương án đơn giản, ổn định nhất.
* Mỗi phase xong thì commit git với message rõ ràng.
