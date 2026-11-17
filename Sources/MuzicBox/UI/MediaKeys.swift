import AppKit
import ApplicationServices
import CoreGraphics
import MuzicBoxCore
import Observation
import SwiftUI

/// Takes over the Mac's volume keys (volume up/down/mute) for MuzicBox's MAIN while enabled and the
/// engine runs: up/down = master ±2 dB (⌥⇧ = ±0.5 dB, never above 0 dB), mute = MAIN OUT mute.
/// Otherwise the keys go to macOS as usual. Uses a session event tap, which needs Accessibility.
@MainActor
@Observable
final class MediaKeyControl {
    enum Status: Equatable { case off, waitingForPermission, active, failed }

    private(set) var isEnabled = false
    private(set) var status: Status = .off

    @ObservationIgnored weak var engine: AudioEngineManager?
    @ObservationIgnored private var tap: CFMachPort?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var permissionTimer: Timer?
    @ObservationIgnored private let hud = VolumeHUD()

    func setEnabled(_ on: Bool) {
        isEnabled = on
        if on { start() } else { stop() }
    }

    private func start() {
        if !AXIsProcessTrusted() {
            // Opens the system prompt pointing to Privacy & Security → Accessibility, then waits.
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
            status = .waitingForPermission
            permissionTimer?.invalidate()
            let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isEnabled else { return }
                    if AXIsProcessTrusted() { self.permissionTimer?.invalidate(); self.permissionTimer = nil; self.installTap() }
                }
            }
            RunLoop.main.add(t, forMode: .common)
            permissionTimer = t
            return
        }
        installTap()
    }

    private func installTap() {
        guard tap == nil else { status = .active; return }
        let mask = CGEventMask(1) << CGEventMask(14)   // NX_SYSDEFINED
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: mediaKeyTapCallback, userInfo: me) else {
            status = .failed
            return
        }
        let src = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = src
        status = .active
    }

    private func stop() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        if let port = tap { CGEvent.tapEnable(tap: port, enable: false) }
        if let src = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        tap = nil
        source = nil
        status = .off
    }

    /// macOS disables a tap that is slow or after secure input; turn it back on.
    fileprivate func reenable() {
        if let port = tap { CGEvent.tapEnable(tap: port, enable: true) }
    }

    /// Returns true when the event is ours (swallowed).
    fileprivate func handle(_ event: CGEvent) -> Bool {
        guard isEnabled, let engine, engine.isRunning,
              let ns = NSEvent(cgEvent: event), ns.type == .systemDefined, ns.subtype.rawValue == 8,
              let k = MediaKey.decode(data1: ns.data1) else { return false }
        // Swallow key-up too, so macOS never sees half a key press.
        guard k.down else { return true }
        switch k.key {
        case .volumeUp, .volumeDown:
            let fine = ns.modifierFlags.contains(.option) && ns.modifierFlags.contains(.shift)
            engine.masterVolumeDb = MediaKey.nextMaster(engine.masterVolumeDb, up: k.key == .volumeUp, fine: fine)
        case .mute:
            if k.isRepeat { return true }
            engine.mainOutMuted.toggle()
        }
        hud.show(db: engine.masterVolumeDb, muted: engine.mainOutMuted)
        return true
    }
}

private func mediaKeyTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                                 userInfo: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let control = Unmanaged<MediaKeyControl>.fromOpaque(userInfo).takeUnretainedValue()
    // The tap's run-loop source is on the main run loop.
    return MainActor.assumeIsolated {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            control.reenable()
            return Unmanaged.passUnretained(event)
        }
        return control.handle(event) ? nil : Unmanaged.passUnretained(event)
    }
}

// MARK: - On-screen level (like the macOS volume HUD)

@MainActor
final class VolumeHUD {
    private var panel: NSPanel?
    private var host: NSHostingView<HUDView>?
    private var hideWork: DispatchWorkItem?

    static func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 96),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .screenSaver
        p.hidesOnDeactivate = false
        p.canHide = false
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        return p
    }

    func show(db: Float, muted: Bool) {
        let view = HUDView(db: db, muted: muted)
        if panel == nil {
            let p = Self.makePanel()
            let h = NSHostingView(rootView: view)
            h.frame = p.contentView!.bounds
            h.autoresizingMask = [.width, .height]
            p.contentView = h
            panel = p
            host = h
        } else {
            host?.rootView = view
        }
        guard let p = panel else { return }
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - 110, y: f.minY + f.height * 0.18))
        }
        p.alphaValue = 1
        p.orderFrontRegardless()
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let p = self?.panel else { return }
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = 0.35
                    p.animator().alphaValue = 0
                }, completionHandler: {
                    MainActor.assumeIsolated { if p.alphaValue == 0 { p.orderOut(nil) } }
                })
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3, execute: work)
    }
}

/// Console-style level HUD: black panel with a 1 px edge, condensed label, LCD level (or a MUTED tag)
/// and an LED-segment bar of the MAIN fader position.
private struct HUDView: View {
    let db: Float
    let muted: Bool
    private static let segments = 24

    var body: some View {
        let frac = FaderTaper.master.position(of: db)
        let lit = Int((frac * CGFloat(Self.segments)).rounded())
        let shape = RoundedRectangle(cornerRadius: 4)
        VStack(alignment: .leading, spacing: 10) {
            // The level readout always shows in full; the title is the part that yields width.
            HStack(spacing: 6) {
                Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(muted ? Console.mute : Console.value)
                Text("MUZICBOX MAIN").font(Console.labelFont(11, weight: .bold)).tracking(0.8).foregroundStyle(Console.value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if muted {
                    ConsoleTag(text: "MUTED", color: Console.mute).fixedSize().layoutPriority(1)
                } else {
                    LCDReadout(text: Fmt.db(db) + " dB", size: 13).fixedSize().layoutPriority(1)
                }
            }
            HStack(spacing: 2) {
                ForEach(0..<Self.segments, id: \.self) { k in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(k < lit ? (muted ? Console.mute.opacity(0.45) : Console.main) : Console.s3)
                }
            }
            .frame(height: 10)
            .padding(3)
            .well()
        }
        .padding(14)
        .frame(width: 220, height: 96)
        .background(shape.fill(Console.well))
        .overlay(shape.strokeBorder(Console.edge, lineWidth: 1))
        .overlay(shape.inset(by: 1).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}
