# MuzicBox

App macOS đưa giọng từ mic ra loa theo thời gian thực, có hiệu ứng và chống hú. Đặc tả đầy đủ ở [SPEC.md](SPEC.md).

**Trạng thái:** mixer 8 kênh (Phase 1–4 đã làm xong): MIC ON/OFF, 8 channel strip, bus FX / MONITOR / SUB, giao diện Mac và web điều khiển theo từng kênh. Thiết kế chi tiết ở [docs/design/mixer-8ch.md](docs/design/mixer-8ch.md).

## Yêu cầu

- macOS 14 trở lên, Apple Silicon.
- Swift 5.9 trở lên. Chỉ cần **Command Line Tools** (`xcode-select --install`), không bắt buộc có Xcode.

## Build và chạy

```bash
scripts/build-app.sh            # build release → build/MuzicBox.app
scripts/build-app.sh release --run   # build rồi mở app
open build/MuzicBox.app
```

### Bộ cài đặt (.pkg)

```bash
scripts/make-installer.sh              # build release → build/MuzicBox-<version>.pkg
scripts/make-installer.sh --no-build   # chỉ đóng gói build/MuzicBox.app có sẵn
```

Mở file `.pkg` rồi bấm qua các bước (cần mật khẩu admin), hoặc chạy `sudo installer -pkg build/MuzicBox-0.0.1.pkg -target /`. App được cài vào `/Applications/MuzicBox.app`. Nếu MuzicBox đang chạy, bộ cài tắt nó trước khi thay. Gói chưa ký bằng chứng chỉ Developer ID nên chỉ hợp để cài trên máy build. Trên máy khác, Gatekeeper sẽ chặn: chuột phải → Mở, hoặc vào System Settings → Privacy & Security → Open Anyway.

Lần đầu mở, macOS hỏi quyền micro. Bấm **Allow**. Nếu lỡ bấm từ chối: System Settings → Privacy & Security → Microphone → bật MuzicBox (trong app có nút mở thẳng trang này).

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
open -n -W --stdout /tmp/selftest.txt build/MuzicBox.app --args --selftest 60 --in DGM20 --out "External Headphones" --buffer 128
cat /tmp/selftest.txt
```

Thêm `--preset "Karaoke"` để chạy self-test với một preset cụ thể.

### Preset

- Có 3 preset sẵn: **Nói**, **Karaoke**, **Ballad nhiều reverb**. Các preset này chỉ đọc. Khi mở app, preset "Nói" được nạp.
- Preset của bạn được lưu thành file JSON trong `~/Library/Application Support/MuzicBox/Presets/` (trong app có nút "Mở thư mục"). Có thể sửa tay file JSON hoặc dùng nút "Nhập…" để nạp một file JSON từ chỗ khác.
- Preset là một **scene** của mixer. Scene lưu phần xử lý của cả 8 kênh (gain, Ø, HPF, gate, preamp comp, chống hú + notch cố định, TUNE, EQ 4 band, comp, balance/pan, mức send MAIN/MON/SUB/FX và cờ PRE), bus FX (delay, reverb, mức return) và limiter.
- Scene **không** lưu: nguồn của từng kênh (routing), fader và mute của kênh, solo, master volume và mute, master MONITOR, thiết lập SUB, MAIN EQ, MIC ON/OFF, thiết bị vào/ra. Nên nạp preset không bao giờ làm loa to lên và không đổi nguồn đang chạy. Các thiết lập này được nhớ riêng giữa các lần mở app.
- **Preset cũ (1 kênh) tự chuyển khi nạp**, không cần làm gì: chuỗi mic cũ → CH 1; delay/reverb cũ → bus FX, còn mix % cũ → mức FX send của CH 1 (giữ nguyên tỉ lệ dry/wet); `appChannel` cũ (trim + EQ 3 band) → CH 2 (EQ 4 band); compressor Apple cũ → compressor tự viết bằng C. Lần đầu mở bản mới, nguồn app đã chọn trước đây trở thành nguồn của CH 2.
- Chống hú và TUNE chỉ bật được trên **tối đa 2 kênh** mỗi loại; preset có nhiều hơn thì các kênh dư bị tắt khi nạp.
- File preset đọc kiểu "dễ dãi": key nào thiếu thì lấy giá trị mặc định, key lạ thì bỏ qua. Vì vậy preset cũ vẫn dùng được khi các phase sau thêm tham số mới, ví dụ notch cố định học được từ Ring out ở Phase 3.

### Liệt kê thiết bị từ dòng lệnh (không mở UI)

```bash
swift build && .build/debug/LiveMic --list-devices
```

### Unit test

```bash
scripts/test.sh
```

Script này tự nạp plugin macro của swift-testing. Khi chỉ có Command Line Tools, `swift test` không tự nạp plugin này. Hiện có **116 test** trong 24 suite.

## MIC ON / OFF (nhả mic)

Nút **MIC ON/OFF** ở thanh trên cùng của cửa sổ mixer và trong panel thanh menu. Chỉ bấm tay, không có tự động nhả.

- **MIC OFF**: MuzicBox **không mở thiết bị mic** (đèn mic cam của macOS tắt, không cần quyền micro để START). Âm thanh từ app (tap), sub và loa chính vẫn chạy. Các kênh lấy nguồn từ interface hiện `MIC OFF` và không xử lý gì.
- Đổi khi đang chạy sẽ khởi động lại engine (~1 s mất tiếng), giống đổi nguồn app.
- Kiểm tra: khi MIC OFF, `DeviceIsRunningSomewhere` của thiết bị mic phải bằng 0 (trừ khi app khác đang dùng mic). Dòng này được ghi vào log / self-test.
- **Cảnh báo**: nếu thiết bị ra (hoặc sub, monitor) tự nó có ngõ vào, ví dụ interface USB dùng làm ngõ ra, thì khi có tap app macOS có thể vẫn mở ngõ vào đó nên đèn mic có thể sáng. Core Audio không có cách loại riêng ngõ vào của một thiết bị trong aggregate, nên app chỉ hiện một dòng cảnh báo ở giao diện và log, không giấu đi.

## Giao diện mixer 8 kênh

Cửa sổ được bố trí như một bàn mixer số: 8 channel strip, rồi FX return, MONITOR, SUB và MAIN. Bấm vào một strip để chọn; màn hình giữa (các trang HPF/GATE, PRE COMP, CHỐNG HÚ, TUNE, EQ, COMP…) chỉnh kênh đang chọn.

- **Thanh trên cùng**: START/STOP, MIC ON/OFF, trạng thái (MUTED / ON AIR), thiết bị vào/ra/MONITOR/SUB, độ trễ, CPU, số lần dropout, chọn preset (scene).
- **Nguồn của mỗi kênh** (một interface tại một thời điểm): Tắt / kênh của interface đang chọn (**mono** hoặc **cặp stereo**) / **một app** (hoặc Tất cả app). Đổi nguồn khi đang chạy sẽ khởi động lại engine (~1,5 s). "Tất cả app" tự loại MuzicBox và các app đã được kênh khác lấy riêng, nên không nghe 2 lần. Mặc định: CH 1 = input 1 (mic), CH 2 = nguồn app đã chọn trước đây.
- **Mỗi strip, theo thứ tự tín hiệu**: GAIN và Ø (đảo pha) → HPF → GATE → PRE COMP (compressor preamp một núm) → CHỐNG HÚ (nếu được gán) → TUNE (nếu được gán) → EQ 4 band → COMP → pan (nguồn mono) hoặc balance (nguồn stereo) → MUTE / SOLO → fader → các send **MAIN / MON / SUB / FX**. Ô đèn mỗi khối dùng để bật hoặc bypass.
- **Send**: MAIN là gán on/off sau fader. MON, SUB, FX là núm mức, mỗi send có nút **PRE** (trước fader). Mặc định MON = pre, SUB và FX = post.
- **SOLO = PFL**: khi có kênh được solo, bus MON chỉ nghe các kênh solo (trước fader, sau comp) thay cho các send MON. Không ảnh hưởng đến MAIN.
- **Luật pan**: nguồn **mono** dùng luật constant-power, tâm giảm **−3 dB** mỗi bên MAIN (so với bản 1 kênh cũ phát dual-mono 0 dB nên mic có thể nhỏ hơn khoảng 3 dB ở cùng fader). Nguồn stereo dùng balance: 0 dB ở tâm, bên đối diện bị giảm khi lệch.
- **Chống hú và TUNE**: mỗi tính năng chỉ bật được trên **tối đa 2 kênh**; kênh thứ ba bị từ chối kèm giải thích. Mỗi kênh chống hú có bộ dò riêng.
- **Bus FX**: một bus dùng chung cho cả 8 kênh, gồm **delay → reverb** (nối tiếp) và mức return. Kênh đẩy vào bus bằng FX send. Khi cả delay và reverb tắt thì return im lặng.
- **MONITOR**: thiết bị ra riêng (tai nghe / loa kiểm âm) với master riêng, mute, limiter an toàn và meter. Chọn ở thanh trên cùng; không chọn thì bus MON không dùng.
- **SUB**: lấy từ **crossover của MAIN** (như mô tả ở mục SUB bên dưới) hoặc là bus **aux** nuôi bởi SUB send của từng kênh.
- **MAIN**: limiter (luôn bật), MUTE (Space), PANIC (Esc), fader master và meter ra.

Thao tác với knob và fader: kéo lên/xuống, giữ ⌥ để chỉnh tinh, nhấp đúp để về giá trị mặc định. Fader MAIN không có giá trị mặc định nên nhấp đúp không làm loa to lên. Fader và mute (kênh, master) không được lưu trong preset.

`LiveMic --snapshot DIR` render giao diện của mọi trang ra file PNG mà không cần mở cửa sổ.

## Nguồn là app Mac (process tap)

Trộn nhạc nền / video (Spotify, YouTube trên Chrome/Safari, Apple Music…) vào loa cùng micro, không cần driver ảo. Bất kỳ kênh nào cũng có thể lấy nguồn là app (mặc định CH 2).

- Chọn nguồn **Tắt / Tất cả app / một app** trên strip (Mac và web). Strip app là stereo nên dùng balance thay vì pan.
- Dùng Core Audio *process tap* (macOS 14.2+; chọn theo bundle ID trên macOS 26+, nên app tắt/mở lại vẫn được bắt). Mỗi tap nằm trong aggregate device riêng của MuzicBox: cùng một chu kỳ I/O và cùng clock với mic.
- Khi MuzicBox đang lấy tiếng của app, tiếng gốc của app bị tắt (để không nghe 2 lần). Tắt kênh đó hoặc thoát MuzicBox → app phát bình thường lại.
- Lần đầu macOS hỏi quyền **ghi âm thanh hệ thống** → Cho phép (System Settings → Privacy & Security → Screen & System Audio Recording).
- Kênh app đi qua cùng strip như mọi kênh (EQ, comp, send…).
- Trình duyệt phát tiếng qua tiến trình phụ: Chrome = "Google Chrome" (helper), Safari = "Safari / WebKit".

## EQ kiểu Yamaha (PEQ 4 band) — kênh mic và bus MAIN

- **Mọi kênh (CH 1…8)** và **MAIN** đều dùng PEQ 4 band bố trí như EQ trên console số Yamaha (CL/QL/Rivage, TF): **LOW / LOW-MID / HIGH-MID / HIGH**, mặc định **125 Hz / 1 kHz / 4 kHz / 10 kHz**.
- Tần số 20 Hz–20 kHz theo **bước 1/12 octave** (dãy số ưu tiên ISO R40: …, 100, 106, 112, 118, 125, 132, 140, …), gain **±18 dB** bước 0,1 dB, **Q 0.10–16**.
- LOW: **SHELF / PEAK / HPF**; HIGH: **SHELF / PEAK / LPF**; LOW-MID và HIGH-MID: PEAK.
- Kéo điểm trên đồ thị (ngang = tần số, dọc = gain) hoặc vặn núm FREQ/GAIN/Q. Có trên cả Mac và web.
- **MAIN EQ** nằm trên tổng mix của các kênh, trước limiter — cấp cho cả loa chính và sub (giống sub lấy từ matrix sau EQ stereo bus). Là thiết lập hệ thống: không nằm trong preset, được nhớ giữa các lần mở app.
- Preset cũ (EQ 3 band) tự chuyển sang 4 band khi nạp: low shelf → LOW, mid → LOW-MID (< 1,5 kHz) hoặc HIGH-MID, high shelf → HIGH; đáp tuyến giữ gần như nguyên.

## Mute đầu ra

- **Khi mở app, tất cả đều MUTE**: MUTE ALL, cả 8 kênh, MAIN OUT và SUB OUT. Bỏ mute từng cái sau khi đã đặt mức.

- **MUTE ALL** (Space): tắt tất cả (loa chính + sub). **PANIC** (Esc): như MUTE ALL, ngay lập tức.
- **MAIN OUT**: chỉ tắt loa chính (sub vẫn chạy). **SUB OUT**: chỉ tắt sub (loa chính vẫn chạy). Đều có ramp 5–10 ms, không lách tách.

## SUB — ngõ ra loa sub riêng

- Chế độ sub: crossover từ MAIN (mô tả dưới) hoặc **aux** từ SUB send của các kênh. Strip **SUB** (Mac và web): chọn **thiết bị ra cho sub** (bất kỳ thiết bị ra nào khác ngõ ra chính, ví dụ "USB Audio Device"), ON, Ø (đảo pha), MUTE, fader level + meter. Trang **SUB** có đồ thị đáp tuyến và đủ tham số.
- Tín hiệu sub = mix chính **sau MASTER** (MUTE/PANIC tắt cả sub), cộng mono → **HPF subsonic** (15–60 Hz, 24 dB/oct) → **crossover LPF** (40–200 Hz, Linkwitz-Riley 24 dB/oct) → **EQ 2 band** (F/G/Q) → **pha** (0°/180°) → **delay** 0–20 ms (căn thời gian với loa chính) → level.
- **HPF loa chính**: cắt bass loa chính ở cùng tần số crossover (LR 24 dB/oct — hai nửa cộng lại phẳng, cùng pha). Bật/tắt có crossfade, không lách tách.
- Thiết bị sub được ghép vào aggregate riêng của MuzicBox (bù lệch clock), sau ngõ ra chính: ví dụ loa chính = kênh ra 1–2, sub = 3–4. Đổi thiết bị sub khi đang chạy sẽ khởi động lại engine (~1,5 s).
- Thiết lập sub thuộc về hệ thống/địa điểm, **không nằm trong preset**; được nhớ giữa các lần mở app.

## Thanh menu macOS — mixer nhanh, thu nhỏ

- Icon MuzicBox trên thanh menu (góc phải trên): 🔇 khi MUTE ALL, thanh trượt khi đang chạy. Bấm vào → panel **mixer nhanh**: START/STOP, CPU, fader + meter + mute của **các kênh, SUB, MAIN (OUT)**, **MUTE ALL**, **PANIC**, chọn scene, **Mở mixer**, **Thoát**.
- **Thu nhỏ**: nút ⬆︎ ở cuối thanh trên cùng của cửa sổ mixer (hoặc nút đóng đỏ) → cửa sổ và icon Dock ẩn đi, âm thanh **vẫn chạy**; điều khiển từ icon thanh menu (và từ web). Khi cửa sổ ẩn, giao diện không vẽ nên tốn ít CPU hơn.
- Công tắc **Điều khiển web** trong panel: bật/tắt điều khiển từ điện thoại; khi bật hiện địa chỉ, PIN và số máy đang kết nối.
- Tiết kiệm CPU: khi không có gì hiển thị meter (cửa sổ ẩn/bị che, panel đóng, không có điện thoại kết nối), meter chỉ đọc 2 lần/giây; mở panel/cửa sổ hoặc có điện thoại vào là về 30 lần/giây ngay. Âm thanh, chống hú, limiter không bị ảnh hưởng.
- Mở lại: icon thanh menu → **Mở mixer**. Thoát hẳn: **Thoát** trong panel (hoặc ⌘Q khi cửa sổ mixer đang mở).

## Phím âm lượng của Mac → MAIN

Công tắc **Phím âm lượng → MAIN** trong panel thanh menu (mặc định tắt mỗi lần mở app). Khi bật và engine đang chạy:
- Tăng / giảm âm lượng (F12 / F11): MASTER ±2 dB; giữ ⌥⇧ để chỉnh ±0,5 dB. Không bao giờ vượt quá 0 dB, thấp nhất −60 dB.
- Mute (F10): bật/tắt MAIN OUT.
- Một khung nhỏ hiện mức MAIN ở giữa phía dưới màn hình. Âm lượng hệ thống macOS không đổi.

Khi công tắc tắt hoặc engine dừng, phím trả về cho macOS như bình thường.
Cần quyền **Trợ năng** (Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Trợ năng). App ký ad-hoc nên sau mỗi lần build lại có thể phải xoá MuzicBox khỏi danh sách đó rồi bật lại.

## Điều khiển từ xa qua trình duyệt (LAN)

Điều khiển mixer từ điện thoại hoặc iPad bằng trình duyệt, không cần cài app.

1. Trên máy Mac: vào trang **SETUP**, mục **Điều khiển từ xa** → **Bật**. Ô này hiện địa chỉ (ví dụ `http://192.168.1.6:8080`), mã QR và **PIN** 4 số.
2. Điện thoại vào **cùng mạng Wi-Fi** với máy Mac, quét QR (hoặc gõ địa chỉ), nhập PIN.
3. Trên điện thoại có: START/STOP, MUTE, PANIC, MASTER, meter vào/ra, MIC ON/OFF, 8 kênh (nguồn, GAIN, fader, MUTE, SOLO, các send, pan/balance), bus FX, MONITOR, bật/tắt và chỉnh từng khối (HPF, GATE, PRE COMP, CHỐNG HÚ + Ring out, TUNE, EQ, COMP, DELAY, REVERB), nạp preset.

- Mất Wi-Fi chỉ mất quyền điều khiển, âm thanh vẫn chạy như cũ. Trang tự kết nối lại.
- PIN được nhớ giữa các lần mở app; bấm **Đổi PIN** để đá mọi máy đang kết nối ra. Nhập sai 10 lần trong 1 phút thì máy đó bị khoá 1 phút.
- Lần đầu bật, macOS có thể hỏi cho phép kết nối đến → chọn **Cho phép**.
- Ở sự kiện nên dùng router 5 GHz riêng cho hệ thống, không dùng chung Wi-Fi khách.
- Kỹ thuật: server HTTP nhỏ trên Network.framework (cổng 8080, nếu bận thì 8088/8090/8181). Lệnh: `POST /api/cmd`; trạng thái và meter: Server-Sent Events `GET /api/events` (~15 lần/giây). Mọi giá trị từ xa bị giới hạn theo dải của giao diện (MASTER tối đa 0 dB).

## Cấu trúc

```
Package.swift
Sources/
  LiveMicCore/            # phần lõi, không có UI
    DeviceManager/        # liệt kê thiết bị Core Audio, theo dõi cắm/rút
    Permissions/          # quyền micro (TCC)
    AudioEngineManager/   # AudioEngineManager, AggregateDevice, HardwareIO (AUHAL)
    DSP/                  # AUv3 in-process bọc kernel C + EffectsChain (các AU của Apple)
    Presets/              # MixerSettings (scene, Codable, đọc JSON dễ dãi), ChainSettings (định dạng preset cũ, chỉ để chuyển đổi), PresetStore
    FeedbackSuppressor/   # FeedbackDetector (FFT vDSP), NotchBank (logic notch), FeedbackSuppressor (thread)
  CLiveMicDSP/            # code chạy trên audio thread: C/ObjC, không cấp phát, không khoá
    mixer.c, peq.c        # mixer 8 strip + bus MAIN/MON/SUB/FX, PEQ 4 band
    stages.c              # input gain/meter, master/mute/clamp/meter
    clean.c               # high-pass 24 dB/oct + noise gate
    compressor.c          # compressor feed-forward, không có look-ahead
    feedback.c            # 12 notch biquad + ring buffer lấy mẫu cho bộ phát hiện
    autotune.c            # YIN + bộ dịch cao độ delay-line đồng bộ chu kỳ
    io.m                  # AUHAL render callback → AVAudioEngine manual rendering
  LiveMic/                # app SwiftUI
    LiveMicMain.swift     # entry point (+ cờ --list-devices)
    UI/
Support/
  Info.plist              # có NSMicrophoneUsageDescription
  LiveMic.entitlements    # com.apple.security.device.audio-input
scripts/
  build-app.sh            # đóng gói .app và ký ad-hoc
  make-installer.sh       # bộ cài .pkg → /Applications
  test.sh
Tests/LiveMicCoreTests/
```

## Ghi chú kỹ thuật

### Autotune

Nằm trong strip sau chống hú và trước EQ (tối đa 2 kênh). Mặc định tắt và không có trong preset có sẵn. Bật nó bằng ô đèn TUNE trên channel strip (kênh đang chọn), chỉnh ở trang TUNE.

- **Dò cao độ:** YIN trên tín hiệu đã giảm mẫu 2× (24 kHz), cửa sổ 21 ms, đo lại mỗi khoảng 5 ms, dải 70–1000 Hz. Tín hiệu nhỏ hơn khoảng −50 dBFS hoặc không có chu kỳ rõ thì app coi là không có cao độ, và trả hệ số chỉnh về 0.
- **Chọn nốt đích:** nốt gần nhất trong **giọng (key) + thang âm**: chromatic, trưởng, thứ, ngũ cung trưởng, ngũ cung thứ. Có độ trễ chuyển nốt 0,15 cung (hysteresis) để nốt hát lơ lửng không bị nhảy qua lại. Mỗi lần chỉnh tối đa ±3 cung.
- **Tốc độ chỉnh:** 0 ms là hiệu ứng "robot". 20–80 ms sửa rõ nhưng vẫn tự nhiên. 150 ms trở lên thì rất nhẹ. **Độ mạnh** 0–100 % là tỷ lệ phần chỉnh được áp dụng.
- **Mix (dry/wet):** 100 % là chỉ nghe giọng đã chỉnh (mặc định). Vặn thấp hơn thì app trộn thêm giọng gốc. Giọng gốc được đọc từ cùng delay line và bám theo đầu đọc của bộ chỉnh, nên khi hát đúng nốt hai giọng trùng khít, không bị lọc răng lược (comb filter). Mức ở giữa nghe như giọng đôi (double). Mix 0 vẫn có độ trễ khoảng 3–5 ms của bộ chỉnh khi TUNE đang bật.
- **Dịch cao độ:** delay line với đầu đọc chạy nhanh hoặc chậm theo tỷ lệ cao độ. Khi đầu đọc trôi quá xa, nó nhảy đúng một số nguyên chu kỳ của giọng, có crossfade, nên không lệch pha và không có tiếng click. Độ trễ thêm trung bình **khoảng 3–5 ms**. Bộ dịch cao độ dùng phase vocoder (như AVAudioUnitTimePitch) trễ 40 ms trở lên, không dùng được để hát trực tiếp.
- Khi bật autotune, độ trễ cả vòng khoảng **15,5 ms** ở buffer 128. Muốn thấp hơn thì dùng buffer 64, khoảng 12,8 ms.
- Chỉ dùng cho **giọng đơn** (một nốt tại một thời điểm), không dùng cho hợp âm hoặc nhạc nền.
- **Hard tune (rap):** nhận cao độ dễ hơn (YIN dip 0,25, aperiodicity tới 0,45, mức tối thiểu −60 dBFS). App giữ nguyên phần chỉnh khoảng 80 ms qua phụ âm và hơi thở, ép tốc độ chỉnh = 0, và chống nhảy quãng tám (×2, ×½ so với cao độ vừa nghe trong vòng 100 ms). Nên dùng chung với **Ngũ cung thứ** theo giọng của beat. Chế độ này có thể chỉnh cả hơi thở hoặc tiếng ồn, nên mặc định tắt.
- Độ trễ của autotune tăng khi giọng trầm: app nhảy theo đúng một chu kỳ giọng, giọng 100 Hz có chu kỳ 10 ms. Giọng nam rap khoảng 100–150 Hz thêm khoảng 5–7 ms.
- Unit test (`AutotuneTests.swift`): YIN nhận đúng 150/220/440 Hz trong ±5 cent; nốt hát lệch ±35–40 cent được kéo về đúng nốt trong ±8 cent; thang C trưởng không cho ra C♯; độ mạnh 0 hoặc tắt thì không đổi cao độ và không thêm trễ; mix 100 % cho kết quả giống hệt từng mẫu; mix 0 giữ nguyên cao độ gốc và trễ khớp với đầu đọc của bộ chỉnh; mix 50 % khi đã hát đúng nốt không bị lọc răng lược (RMS ≥ 95 %); đổi mix liên tục không gây click; trễ < 6 ms; không có tiếng click.

### Chống hú (Phase 3)

```
audio thread:  HPF/Gate/Preamp comp → [FeedbackStage: 12 notch biquad] → EQ → …
                              │ ghi tín hiệu vào (sau HPF) vào ring buffer lock-free
detector thread (5 ms/lần):   ▼
               FFT 4096, hop 512, Hann (vDSP) → tìm đỉnh → theo dõi theo thời gian
               → NotchBank quyết định → ghi độ sâu notch (atomic) → audio thread ramp 3 dB/30 ms
```

Một đỉnh chỉ bị coi là hú khi thoả **tất cả** điều kiện sau. Mỗi ngưỡng đều chỉnh được ở trang CHỐNG HÚ.
1. Cao hơn trung bình phổ xung quanh (±4…40 bin) ≥ **PAPR** (mặc định 15 dB).
2. Tồn tại liên tục ≥ **300 ms**.
3. Tần số dao động ≤ **4 Hz** trong khoảng đó. Tần số được tính chính xác dưới 1 bin bằng nội suy parabol. Giọng có vibrato ±5 Hz dao động khoảng 10 Hz nên không bị cắt.
4. **Không nằm trong chuỗi hài.** App tìm đỉnh rõ ở 2×, 3×, ½, ⅓ tần số, sai lệch ≤ 1,5 % và không nhỏ hơn quá 20 dB. Giọng hát luôn có hài, tiếng hú thường chỉ có một tần số.
5. Biên độ đang **tăng hoặc giữ** (không đang tắt dần).

Notch:
- Tối đa 12 notch, Q 30. Mỗi lần phát hiện cắt sâu thêm **−3 dB**, tối đa **−18 dB**. Hai lần cắt cùng một tần số cách nhau ít nhất khoảng 85 ms.
- **Notch động** (màu cam) tự nhả +3 dB mỗi 2 s, sau 15 s không còn hú.
- **Notch cố định** (màu tím) do Ring out tạo ra. Notch này không tự nhả và được lưu trong preset (`notches`).
- **Ring out / Learn:** bấm nút, tăng Master từ từ. Mỗi lần hú, app đặt một notch cố định. Bấm DỪNG HỌC, rồi lưu preset.
- Ring out chỉ được tạo tối đa **8 notch cố định** (chỉnh được 0–10). Các slot còn lại luôn để dành cho notch động khi đang dùng. Nếu preset cũ có nhiều hơn số này, app giữ lại các notch sâu nhất.
- **Cảnh báo notch dồn cụm:** từ 3 notch trở lên trong 1 octave, với độ sâu trung bình ≤ −9 dB, nghĩa là cả dải đó đang có loop gain > 1. Lúc này notch hẹp chỉ đuổi theo tiếng hú từ tần số này sang tần số bên cạnh. Nút "Cắt EQ tại …" dùng band Mid của EQ để cắt rộng −3 dB; bấm lại để cắt thêm. Sau đó bấm Reset tất cả và Ring out lại.

Unit test dùng tín hiệu tổng hợp (`Tests/LiveMicCoreTests/FeedbackTests.swift`):
- sine tăng dần ở 315 Hz / 1,23 kHz / 4,2 kHz → phải có notch trong phạm vi ±3 Hz;
- giọng giả (8 hài, vibrato ±5 Hz) ở 110/220/330 Hz trong 2 s → không có notch;
- nốt hát đứng yên, không vibrato → không có notch (nhờ kiểm tra chuỗi hài);
- tiếng ồn trắng 3 s → không có notch;
- **vòng lặp kín**: mô phỏng một phòng hú ở 2 kHz (trễ 5 ms, loop gain > 1). App phải đặt notch gần 2 kHz và dập được tiếng hú.

### Chuỗi hiệu ứng (một strip)

```
Mỗi strip (C): nguồn → trim/Ø → HPF+Gate+Preamp comp → Chống hú (nếu gán) → Autotune (nếu gán) → EQ 4 band → Compressor → pan/balance → fader/mute → send
Bus MAIN: tổng các strip + return FX → MAIN EQ → Limiter (AU PeakLimiter, luôn bật) → OutputStage (master, mute)
Bus FX:   FX send → Delay (AVAudioUnitDelay) → Reverb (AVAudioUnitReverb) → return
```

- **Compressor:** compressor tự viết bằng C, không có look-ahead nên không thêm độ trễ, có soft knee và ratio dễ hiểu. Tuỳ chọn Apple DynamicsProcessor đã bỏ (5,33 ms look-ahead); preset cũ dùng nó tự chuyển sang compressor C.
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
