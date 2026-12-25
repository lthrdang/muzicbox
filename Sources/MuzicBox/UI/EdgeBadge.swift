import AppKit
import MuzicBoxCore
import Observation
import SwiftUI

struct EdgeBadgePlacement: Codable, Equatable {
    enum Side: String, Codable { case left, right }

    var side = Side.right
    /// Height of the badge's centre on the screen: 0 = bottom, 1 = top.
    var height = 0.6
    var displayUUID: String?

    static func docked(center: CGPoint, in area: CGRect, displayUUID: String?) -> EdgeBadgePlacement {
        let height = area.height > 0 ? (center.y - area.minY) / area.height : 0.5
        return EdgeBadgePlacement(side: center.x < area.midX ? .left : .right,
                                  height: min(1, max(0, height)), displayUUID: displayUUID)
    }

    func frame(size: CGSize, in area: CGRect) -> CGRect {
        let x = side == .left ? area.minX : area.maxX - size.width
        let wanted = area.minY + area.height * min(1, max(0, height)) - size.height / 2
        let y = max(area.minY, min(area.maxY - size.height, wanted))
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// A full-screen Space hides the Dock, but `visibleFrame` still leaves room for it.
    static func area(screen: CGRect, visible: CGRect, dockShown: Bool) -> CGRect {
        dockShown ? visible : CGRect(x: screen.minX, y: visible.minY, width: screen.width, height: visible.height)
    }

    private static let key = "edgeBadge.placement"

    static func load(from defaults: UserDefaults = .standard) -> EdgeBadgePlacement {
        guard let data = defaults.data(forKey: key),
              let saved = try? JSONDecoder().decode(EdgeBadgePlacement.self, from: data) else { return EdgeBadgePlacement() }
        return saved
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

final class EdgeBadgePanel: NSPanel {
    var showsMeters = false
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
@Observable
final class EdgeBadgeControl {
    private static let enabledKey = "edgeBadge.enabled"

    private(set) var isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
    private(set) var isExpanded = false
    private(set) var placement = EdgeBadgePlacement.load()

    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private(set) var panel: EdgeBadgePanel?
    @ObservationIgnored private var screenObserver: NSObjectProtocol?
    @ObservationIgnored var isDragging = false
    @ObservationIgnored private var spaceObserver: NSObjectProtocol?
    private static let dockHideDelays: [TimeInterval] = [0.4, 1.2]

    func attach(_ model: AppModel) {
        self.model = model
        if isEnabled { show() }
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Self.enabledKey)
        if on { show() } else { hide() }
    }

    func setExpanded(_ on: Bool) {
        guard on != isExpanded else { return }
        panel?.showsMeters = on
        isExpanded = on
        model?.updateMeterDemand()
    }

    func openMixer() {
        setExpanded(false)
        model?.showMainWindow()
    }

    func contentSizeChanged(_ size: CGSize) {
        guard let panel, size.width > 0, size.height > 0, size != panel.frame.size else { return }
        dock(panel, size: size, animated: true)
    }

    func endDrag() {
        isDragging = false
        guard let panel, let screen = panel.screen ?? NSScreen.screens.first else { return }
        let center = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        placement = .docked(center: center, in: screen.badgeArea, displayUUID: screen.displayUUID)
        placement.save()
        dock(panel, size: panel.frame.size, animated: true)
    }

    static func makePanel() -> EdgeBadgePanel {
        let p = EdgeBadgePanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.canHide = false
        p.isReleasedWhenClosed = false
        p.allowsToolTipsWhenApplicationIsInactive = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        return p
    }

    private func show() {
        guard panel == nil, let model else { return }
        let p = Self.makePanel()
        let host = FirstClickHostingView(rootView: EdgeBadgeView()
            .environment(model).environment(model.engine))
        host.sizingOptions = []
        p.contentView = host
        panel = p
        dock(p, size: host.fittingSize, animated: false)
        p.orderFrontRegardless()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.redock(animated: false) }
        }
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            for delay in Self.dockHideDelays {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    MainActor.assumeIsolated { self?.redock(animated: true) }
                }
            }
        }
    }

    private func redock(animated: Bool) {
        guard let panel, !isDragging else { return }
        dock(panel, size: panel.frame.size, animated: animated)
    }

    private func hide() {
        isDragging = false
        setExpanded(false)
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        panel?.close()
        panel = nil
    }

    private func dock(_ panel: EdgeBadgePanel, size: CGSize, animated: Bool) {
        let screens = NSScreen.screens
        guard let screen = screens.first(where: { $0.displayUUID == placement.displayUUID }) ?? screens.first else { return }
        let frame = placement.frame(size: size, in: screen.badgeArea)
        guard frame != panel.frame else { return }
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }, completionHandler: {
            MainActor.assumeIsolated { panel.invalidateShadow() }
        })
    }
}

extension NSScreen {
    var badgeArea: CGRect {
        let dockTakesASide = visibleFrame.minX != frame.minX || visibleFrame.maxX != frame.maxX
        return EdgeBadgePlacement.area(screen: frame, visible: visibleFrame, dockShown: !dockTakesASide || Self.isDockShown)
    }

    private static var isDockShown: Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return true }
        let level = Int(CGWindowLevelForKey(.dockWindow))
        return windows.contains {
            $0[kCGWindowOwnerPID as String] as? pid_t == dock.processIdentifier && $0[kCGWindowLayer as String] as? Int == level
        }
    }

    var displayUUID: String? {
        guard let id = (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
              let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

struct EdgeBadgeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let badge = model.edgeBadge
        let left = badge.placement.side == .left
        let shape = UnevenRoundedRectangle(topLeadingRadius: left ? 0 : 8, bottomLeadingRadius: left ? 0 : 8,
                                           bottomTrailingRadius: left ? 8 : 0, topTrailingRadius: left ? 8 : 0)
        Group {
            if badge.isExpanded { EdgeBadgeExpanded() } else { EdgeBadgeTab() }
        }
        .background(shape.fill(Console.background))
        .overlay(shape.strokeBorder(Console.s4, lineWidth: 1).allowsHitTesting(false))
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            DispatchQueue.main.async { badge.contentSizeChanged(size) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: left ? .leading : .trailing)
        .environment(\.colorScheme, .dark)
    }
}

private struct EdgeBadgeTab: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 5) {
                Circle().fill(stateColor).frame(width: 9, height: 9).shadow(color: stateColor, radius: 3)
                Image(systemName: "slider.vertical.3").font(.system(size: 14, weight: .semibold)).foregroundStyle(Console.text2)
                if model.isRecording {
                    Text("REC").font(Console.labelFont(10, weight: .bold)).foregroundStyle(Console.mute)
                }
            }
            .frame(width: 32).padding(.vertical, 5)
            .edgeBadgeGrip(model.edgeBadge, label: "Mở điều khiển nhanh")
            iconKey(engine.micEnabled ? "mic.fill" : "mic.slash.fill", lit: engine.micEnabled, color: Console.input,
                    label: engine.micEnabled ? "Tắt mic" : "Bật mic") { model.setMicEnabled(!engine.micEnabled) }
            iconKey(engine.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", lit: engine.isMuted, color: Console.mute,
                    label: engine.isMuted ? "Mở lại tiếng" : "Tắt tất cả tiếng") { engine.toggleMute() }
        }
        .padding(5)
    }

    private var stateColor: Color {
        switch engine.runState {
        case .stopped: Console.off
        case .starting: Console.warn
        case .running: engine.isMuted ? Console.mute : Console.ok
        case .failed: Console.mute
        }
    }

    private func iconKey(_ symbol: String, lit: Bool, color: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(lit ? Console.keyText : Console.text2)
                .frame(width: 32, height: 32)
                .background(KeyFace(lit: lit, color: color))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).focusable(false)
        .help(label).accessibilityLabel(label)
    }
}

private struct EdgeBadgeExpanded: View {
    @Environment(AppModel.self) private var model
    @Environment(AudioEngineManager.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    EngineStateLight()
                    Spacer(minLength: 0)
                    Image(systemName: model.edgeBadge.placement.side == .left ? "chevron.left" : "chevron.right")
                        .font(.system(size: 12, weight: .bold)).foregroundStyle(Console.text2)
                }
                .frame(height: 26)
                .edgeBadgeGrip(model.edgeBadge, label: "Thu gọn")
                StartKey()
            }
            HStack(spacing: 6) {
                MicSwitch(height: 28, width: 92)
                LitButton(title: engine.isMuted ? "MUTED ALL" : "MUTE ALL", lit: engine.isMuted, color: Console.mute, height: 28) {
                    engine.toggleMute()
                }
                LitButton(title: "PANIC", lit: false, color: Console.mute, height: 28) { engine.panicMute() }
                    .help("Mute ngay mọi đường ra")
            }
            MiniRow(title: "MAIN", color: Console.main, value: $engine.masterVolumeDb, taper: .master,
                    meter: { engine.live.output }, muted: engine.mainOutMuted, muteTitle: "OUT") { engine.mainOutMuted.toggle() }
            HStack(spacing: 6) {
                LitButton(title: "ECHO", lit: engine.mixer.echo.enabled, color: Console.delay, height: 28) {
                    engine.mixer.echo.enabled.toggle()
                }
                LitButton(title: "REVERB", lit: engine.mixer.reverb.enabled, color: Console.reverb, height: 28) {
                    engine.mixer.reverb.enabled.toggle()
                }
            }
            RecordRow()
            HStack(spacing: 8) {
                ConsoleKey("Mở mixer") { model.edgeBadge.openMixer() }
                Spacer(minLength: 0)
                ConsoleKey("Ẩn badge") { model.edgeBadge.setEnabled(false) }
                    .help("Bật lại trong bảng MuzicBox trên thanh menu")
            }
        }
        .padding(10)
        .frame(width: 310)
    }
}

private extension View {
    func edgeBadgeGrip(_ badge: EdgeBadgeControl, label: String) -> some View {
        contentShape(Rectangle())
            .overlay { if !Snapshot.isRendering { EdgeBadgeGrip(badge: badge, tip: label + " (kéo để di chuyển)") } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { badge.setExpanded(!badge.isExpanded) }
    }
}

private struct EdgeBadgeGrip: NSViewRepresentable {
    let badge: EdgeBadgeControl
    let tip: String

    func makeNSView(context: Context) -> EdgeBadgeGripView { EdgeBadgeGripView(badge: badge) }
    func updateNSView(_ v: EdgeBadgeGripView, context: Context) { v.toolTip = tip }
}

final class EdgeBadgeGripView: NSView {
    static let dragThreshold: CGFloat = 4
    private let badge: EdgeBadgeControl
    private var start: (mouse: CGPoint, origin: CGPoint)?

    init(badge: EdgeBadgeControl) {
        self.badge = badge
        super.init(frame: .zero)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        start = window.map { (NSEvent.mouseLocation, $0.frame.origin) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let window else { return }
        let mouse = NSEvent.mouseLocation
        let dx = mouse.x - start.mouse.x, dy = mouse.y - start.mouse.y
        if !badge.isDragging, hypot(dx, dy) < Self.dragThreshold { return }
        badge.isDragging = true
        window.setFrameOrigin(CGPoint(x: start.origin.x + dx, y: start.origin.y + dy))
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        start = nil
        if badge.isDragging { badge.endDrag() } else { badge.setExpanded(!badge.isExpanded) }
    }
}
