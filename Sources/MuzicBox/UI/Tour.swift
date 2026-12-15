import MuzicBoxCore
import Observation
import SwiftUI

enum TourTarget: String, CaseIterable {
    case start, appStrip, mic, muteAll, record, mainStrip, modeSwitch, minimize
}

struct TourStep: Equatable {
    let target: TourTarget?
    let title: String
    let message: String
}

/// The first-launch guided tour: one control at a time, highlighted over a dimmed window.
@MainActor
@Observable
final class TourGuide {
    static let seenKey = "tour.v1.seen"

    static let steps: [TourStep] = [
        TourStep(target: nil, title: "Chào mừng đến MuzicBox",
                 message: "MuzicBox trộn mic và nhạc từ các app trên Mac (YouTube, Spotify…) rồi phát ra loa, kèm EQ, reverb, echo và chống hú. Hướng dẫn này giới thiệu các nút chính trong khoảng một phút."),
        TourStep(target: .start, title: "START / STOP",
                 message: "Bật hoặc tắt đường âm thanh. Ở chế độ cơ bản MuzicBox tự chạy khi mở app; ở chế độ Nâng cao bấm START khi đã sẵn sàng."),
        TourStep(target: .appStrip, title: "Kênh APP — nhạc từ Mac",
                 message: "Chọn app đang phát nhạc (hoặc Tất cả app) và kiểu EQ theo thể loại nhạc. App được chọn chỉ phát qua MuzicBox, nên không bị nghe hai lần."),
        TourStep(target: .mic, title: "MIC",
                 message: "Bật MIC để hát hoặc nói. Kênh MIC bắt đầu ở trạng thái MUTE: kéo fader xuống thấp, bỏ MUTE rồi tăng dần. Lần đầu macOS hỏi quyền micro — bấm Allow."),
        TourStep(target: .muteAll, title: "MUTE ALL — tắt tiếng ngay",
                 message: "Tắt toàn bộ loa chỉ với một nút. Phím tắt: Space. Ở chế độ Nâng cao còn có PANIC (Esc) để tắt ngay lập tức."),
        TourStep(target: .record, title: "GHI ÂM",
                 message: "Ghi bản mix thành file WAV hoặc M4A trong thư mục Music/MuzicBox — vẫn ghi được khi đang MUTE ALL. Phím tắt: ⌘R. Bấm START trước khi ghi."),
        TourStep(target: .mainStrip, title: "MAIN — âm lượng tổng",
                 message: "Fader MAIN chỉnh âm lượng ra loa chính. Cột đo xanh là bình thường, vàng cam là đã lớn, đỏ là quá mức — hãy giảm xuống."),
        TourStep(target: .modeSwitch, title: "Nâng cao",
                 message: "Bật để thấy đủ bàn mixer 8 kênh: hiệu ứng, chống hú, autotune, sub, monitor, scene và điều khiển từ điện thoại. Đổi chế độ không làm thay đổi âm thanh đang phát."),
        TourStep(target: .minimize, title: "Thu nhỏ vào thanh menu",
                 message: "Ẩn cửa sổ mà âm thanh vẫn chạy. Bấm icon MuzicBox trên thanh menu để chỉnh nhanh hoặc mở lại mixer. Xem lại hướng dẫn này: menu Help → Hướng dẫn nhanh."),
    ]

    private(set) var index: Int?
    var cardHeight: CGFloat = 160
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var step: TourStep? { index.map { Self.steps[$0] } }
    var isFirst: Bool { index == 0 }
    var isLast: Bool { index == Self.steps.count - 1 }
    var showsAtLaunch: Bool { !defaults.bool(forKey: Self.seenKey) }

    func start() {
        show(0)
        defaults.set(true, forKey: Self.seenKey)
    }

    func show(_ i: Int) {
        guard Self.steps.indices.contains(i) else { return }
        index = i
    }

    func next() {
        guard let index else { return }
        if index + 1 < Self.steps.count { self.index = index + 1 } else { finish() }
    }

    func back() {
        guard let index, index > 0 else { return }
        self.index = index - 1
    }

    func finish() { index = nil }
}

enum TourPlacement {
    static let margin: CGFloat = 16
    static let gap: CGFloat = 14

    /// Top-left corner of the card: under the highlighted control when it fits, else above it, else
    /// beside it, else centred; always inside the window.
    static func cardOrigin(hole: CGRect?, card: CGSize, in area: CGSize) -> CGPoint {
        let centred = CGPoint(x: (area.width - card.width) / 2, y: (area.height - card.height) / 2)
        guard let hole else { return clamp(centred, card: card, in: area) }
        let x = hole.midX - card.width / 2
        if hole.maxY + gap + card.height <= area.height - margin {
            return clamp(CGPoint(x: x, y: hole.maxY + gap), card: card, in: area)
        }
        if hole.minY - gap - card.height >= margin {
            return clamp(CGPoint(x: x, y: hole.minY - gap - card.height), card: card, in: area)
        }
        let y = hole.midY - card.height / 2
        if hole.maxX + gap + card.width <= area.width - margin {
            return clamp(CGPoint(x: hole.maxX + gap, y: y), card: card, in: area)
        }
        if hole.minX - gap - card.width >= margin {
            return clamp(CGPoint(x: hole.minX - gap - card.width, y: y), card: card, in: area)
        }
        return clamp(centred, card: card, in: area)
    }

    private static func clamp(_ p: CGPoint, card: CGSize, in area: CGSize) -> CGPoint {
        CGPoint(x: min(max(p.x, margin), max(margin, area.width - card.width - margin)),
                y: min(max(p.y, margin), max(margin, area.height - card.height - margin)))
    }
}

struct TourAnchorKey: PreferenceKey {
    static let defaultValue: [TourTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TourTarget: Anchor<CGRect>], nextValue: () -> [TourTarget: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    func tourAnchor(_ target: TourTarget?) -> some View {
        anchorPreference(key: TourAnchorKey.self, value: .bounds) { anchor in
            target.map { [$0: anchor] } ?? [:]
        }
    }
}

struct TourOverlay: View {
    let guide: TourGuide
    let anchors: [TourTarget: Anchor<CGRect>]

    static let cardWidth: CGFloat = 380

    var body: some View {
        GeometryReader { geo in
            if let step = guide.step, let index = guide.index {
                let hole = step.target.flatMap { anchors[$0] }.map { geo[$0].insetBy(dx: -6, dy: -6) }
                let card = CGSize(width: Self.cardWidth, height: guide.cardHeight)
                let origin = TourPlacement.cardOrigin(hole: hole, card: card, in: geo.size)
                ZStack(alignment: .topLeading) {
                    dimming(hole: hole, size: geo.size)
                    if let hole {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(Console.lcd, lineWidth: 2)
                            .frame(width: hole.width, height: hole.height)
                            .offset(x: hole.minX, y: hole.minY)
                            .allowsHitTesting(false)
                    }
                    TourCard(guide: guide, step: step, index: index)
                        .frame(width: Self.cardWidth)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                            if abs(h - guide.cardHeight) > 0.5 { guide.cardHeight = h }
                        }
                        .offset(x: origin.x, y: origin.y)
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
    }

    private func dimming(hole: CGRect?, size: CGSize) -> some View {
        let path = Path { p in
            p.addRect(CGRect(origin: .zero, size: size))
            if let hole { p.addRoundedRect(in: hole, cornerSize: CGSize(width: 6, height: 6)) }
        }
        return path
            .fill(Color.black.opacity(0.62), style: FillStyle(eoFill: true))
            .contentShape(path, eoFill: true)
            .onTapGesture {}
    }
}

private struct TourCard: View {
    let guide: TourGuide
    let step: TourStep
    let index: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(step.title).font(Console.labelFont(15, weight: .bold)).tracking(0.6).foregroundStyle(Console.value)
                Spacer(minLength: 8)
                Text("\(index + 1)/\(TourGuide.steps.count)").font(Console.monoFont(11)).foregroundStyle(Console.label)
            }
            Text(step.message).font(.system(size: 13)).foregroundStyle(Console.text2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if !guide.isLast {
                    key("Bỏ qua", primary: false) { guide.finish() }
                }
                Spacer(minLength: 0)
                if !guide.isFirst {
                    key("Quay lại", primary: false) { guide.back() }
                }
                key(guide.isLast ? "Xong" : "Tiếp", primary: true) { guide.next() }
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 8).fill(Console.stripSelected))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Console.lcd.opacity(0.7), lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 16, y: 6)
        .environment(\.colorScheme, .dark)
    }

    private func key(_ title: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(Console.labelFont(12, weight: .bold)).tracking(0.8).textCase(.uppercase)
                .foregroundStyle(primary ? Console.keyText : Console.value)
                .padding(.horizontal, 14).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 3).fill(primary ? Console.lcd : Console.s4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
    }
}
