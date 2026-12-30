import AppKit
import MuzicBoxCore
import SwiftUI

/// `MuzicBox --snapshot DIR` renders the mixer window (engine stopped) to PNGs in DIR, to check the
/// layout without screen-recording permission:
/// - `mixer.png`: the console with CH 1 = interface In 1 (mic), CH 2 = all apps, CH 3–8 off (EQ page, CH 1);
/// - `mixer-WxH.png`: the same at each of `sizes` (responsive layout), `mixer-900x600-collapsed.png`
///   with the screen hidden;
/// - `mixer-live*.png`: six sources with a soloed and a muted channel, and the same with MIC OFF;
/// - `window.png` (only with `MUZICBOX_WINDOW_SHOT=1`; briefly opens a real window): the mixer in an
///   NSWindow with its title bar, drawn by AppKit, so menus, meters and the traffic lights show;
/// - `page-<name>.png`: every editor page for CH 1 (`page-<name>-900x600.png`: at the minimum window size);
/// - `eq-ch2.png`: the EQ page of CH 2;
/// - `feedback-limit.png`: the FEEDBACK page of CH 2 while CH 1 and CH 3 use the suppressor (2-channel limit);
/// - `tour-<n>.png` / `tour-<n>-900x600.png`: each step of the first-launch tour;
/// - `menubar.png`, `meters.png`, `badge-tab.png`, `badge-expanded.png`.
/// Nothing is persisted: the routing/monitor callbacks are detached before the demo state is set.
/// ImageRenderer draws AppKit-backed controls (pickers, menus, text fields) as placeholders and not
/// the Core Animation meters (`meters.png` renders those separately); scroll views are left out.
@MainActor
enum Snapshot {
    /// True while rendering: views that ImageRenderer cannot draw (scroll views) lay out plainly.
    static var isRendering = false

    static func run(directory: String) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        isRendering = true
        let model = AppModel(resumesSession: false)
        let engine = model.engine
        engine.onRoutingChange = nil
        engine.onMonitorChange = nil
        engine.onSubChange = nil
        engine.onSystemChange = nil
        var routing = ChannelRouting.defaults(appSource: .allApps)
        routing[0].faderDb = -4
        routing[1].faderDb = -10
        routing[1].muted = true
        engine.channelRouting = routing
        engine.mixer.channels[1].eq.enabled = true
        engine.mixer.channels[1].eq.low.gainDb = 3
        engine.mixer.channels[1].eq.highMid.gainDb = -4
        engine.mixer.channels[1].sends.monDb = -6
        model.selectedChannel = 0
        model.consoleFraction = MixerLayout.defaultConsoleFraction
        model.screenCollapsed = false
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)

        model.page = .eq
        render(model, directory, "mixer")
        // Responsive layout: the window at its minimum, default and large / fullscreen sizes.
        for (w, h) in sizes {
            render(model, directory, "mixer-\(Int(w))x\(Int(h))", size: CGSize(width: w, height: h))
        }
        renderStrips(model, directory)
        renderLive(model, directory)
        if ProcessInfo.processInfo.environment["MUZICBOX_WINDOW_SHOT"] != nil { renderWindow(model, directory) }
        engine.channelRouting = routing.map { ChannelRouting(source: .off, faderDb: $0.faderDb) }
        render(model, directory, "mixer-no-channels")
        engine.channelRouting = routing
        model.screenCollapsed = true
        render(model, directory, "mixer-900x600-collapsed", size: CGSize(width: 900, height: 600))
        model.screenCollapsed = false
        for page in MixerPage.allCases {
            model.page = page
            render(model, directory, "page-\(page.rawValue)")
            render(model, directory, "page-\(page.rawValue)-900x600", size: CGSize(width: 900, height: 600))
        }
        model.select(1, page: .eq)
        render(model, directory, "eq-ch2")
        engine.mixer.setFeedback(true, channel: 0)
        engine.mixer.setFeedback(true, channel: 2)
        model.select(1, page: .feedback)
        render(model, directory, "feedback-limit")

        model.select(0, page: .eq)
        for i in TourGuide.steps.indices {
            model.tour.show(i)
            render(model, directory, "tour-\(i + 1)")
            render(model, directory, "tour-\(i + 1)-900x600", size: CGSize(width: 900, height: 600))
        }
        model.tour.finish()
        renderMeters(directory: directory)
        renderMenuBar(model, directory)
        renderBadge(model, directory)
        isRendering = false
    }

    /// `menubar.png`: the menu-bar panel with the EFFECT row (CH 1 mic: TUNE + AUTO on, still listening),
    /// and `menubar-limit.png`: CH 1 and CH 2 both mics (channel menu), CH 2 and CH 3 already use autotune
    /// and the suppressor, so CH 1 shows the 2-channel limit hints. The demo state is restored afterwards.
    private static func renderMenuBar(_ model: AppModel, _ directory: String) {
        let engine = model.engine
        let routing = engine.channelRouting, mixer = engine.mixer
        defer { engine.channelRouting = routing; engine.mixer = mixer }
        engine.mixer = MixerSettings()
        _ = engine.mixer.setAutotune(true, channel: 0)
        engine.mixer.channels[0].autotune.autoKey = true
        engine.mixer.echo.enabled = true
        renderQuick(model, directory, "menubar")

        var r = routing
        r[1].source = .interface(firstChannel: 1, stereo: false)
        engine.channelRouting = r
        engine.mixer = MixerSettings()
        _ = engine.mixer.setAutotune(true, channel: 1)
        _ = engine.mixer.setAutotune(true, channel: 2)
        _ = engine.mixer.setFeedback(true, channel: 1)
        _ = engine.mixer.setFeedback(true, channel: 2)
        renderQuick(model, directory, "menubar-limit")
    }

    private static func renderQuick(_ model: AppModel, _ directory: String, _ name: String) {
        renderView(QuickMixerView(), model, directory, name)
    }

    private static func renderBadge(_ model: AppModel, _ directory: String) {
        renderView(EdgeBadgeView(), model, directory, "badge-tab")
        model.edgeBadge.setExpanded(true)
        renderView(EdgeBadgeView(), model, directory, "badge-expanded")
        model.edgeBadge.setExpanded(false)
    }

    private static func renderView(_ view: some View, _ model: AppModel, _ directory: String, _ name: String) {
        let content = view
            .environment(model).environment(model.devices).environment(model.engine).environment(model.presets)
            .environment(model.remote)
        let r = ImageRenderer(content: content)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("render failed: \(name)"); return
        }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        try? png.write(to: url)
        print(url.path)
    }

    /// `mixer-live.png`: a busier console — six sources, one soloed (PFL tag), one muted, one on an
    /// interface input with MIC OFF — then the two-source demo state is restored.
    private static func renderLive(_ model: AppModel, _ directory: String) {
        let engine = model.engine
        let routing = engine.channelRouting, mixer = engine.mixer, mic = engine.micEnabled
        var r = routing
        let sources: [ChannelSource] = [.interface(firstChannel: 0, stereo: false), .interface(firstChannel: 1, stereo: false), .app(.allApps),
                                        .interface(firstChannel: 2, stereo: true), .app(.allApps), .app(.allApps)]
        let names = ["Mic 1", "Mic 2", "Nhạc", "Guitar", "YouTube", "Nhạc 2"]
        for (i, src) in sources.enumerated() {
            r[i].source = src
            r[i].muted = i == 3
            r[i].solo = i == 1
            r[i].faderDb = [0, -2.5, -8, -3, 2, 0][i]
            engine.mixer.channels[i].name = names[i]
        }
        engine.channelRouting = r
        render(model, directory, "mixer-live")
        render(model, directory, "mixer-live-1100x760", size: CGSize(width: 1100, height: 760))
        engine.micEnabled = false
        render(model, directory, "mixer-live-micoff-900x600", size: CGSize(width: 900, height: 600))
        engine.micEnabled = mic
        engine.channelRouting = routing
        engine.mixer = mixer
    }

    /// The real window (hidden title bar, traffic lights in the top bar), cached from its frame view.
    private static func renderWindow(_ model: AppModel, _ directory: String) {
        isRendering = false
        defer { isRendering = true }
        let view = MixerView()
            .environment(model).environment(model.devices).environment(model.engine).environment(model.presets)
            .environment(model.remote)
            .frame(minWidth: 900, minHeight: 600)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 860),
                         styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.contentView = NSHostingView(rootView: view)
        w.setContentSize(NSSize(width: 1440, height: 860))
        w.orderFrontRegardless()
        // Let SwiftUI lay out and `TitleAreaView` configure the window.
        for _ in 0..<10 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
        w.layoutIfNeeded()
        w.displayIfNeeded()
        defer { w.close() }
        guard let frame = w.contentView?.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
            print("render failed: window"); return
        }
        frame.cacheDisplay(in: frame.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("window.png")
            try? png.write(to: url)
            print(url.path)
        }
    }

    /// Window sizes for the `mixer-WxH.png` snapshots (min, old min, default, 1080p, 1440p fullscreen).
    static let sizes: [(CGFloat, CGFloat)] = [(900, 600), (1100, 760), (1440, 860), (1920, 1080), (2560, 1440)]

    private static func render(_ model: AppModel, _ directory: String, _ name: String,
                               size: CGSize = CGSize(width: 1440, height: 860)) {
        let view = MixerView()
            .environment(model)
            .environment(model.devices)
            .environment(model.engine)
            .environment(model.presets)
            .environment(model.remote)
            .frame(width: size.width, height: size.height)
        let r = ImageRenderer(content: view)
        r.scale = 1
        guard let img = r.nsImage, let tiff = img.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            print("render failed: \(name)"); return
        }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("\(name).png")
        try? png.write(to: url)
        print(url.path)
    }

    /// `strip-WxH@2x.png`: CH 1 and CH 2 alone at 2× with the strip size of the 1440×860 window, and
    /// at the compact 900×600 size, for close inspection of the knob grid.
    private static func renderStrips(_ model: AppModel, _ directory: String) {
        for (w, h) in [(CGFloat(1440), CGFloat(860)), (900, 600)] {
            let layout = MixerLayout(size: CGSize(width: w - 20, height: h - 68), consoleFraction: model.consoleFraction, screenCollapsed: false)
            let view = HStack(spacing: MixerLayout.spacing) {
                ForEach(0..<2, id: \.self) {
                    ChannelStripView(index: $0, width: layout.channelWidth, knob: layout.channelKnob)
                }
            }
            .frame(height: layout.rowHeight)
            .padding(4)
            .background(Console.background)
            .environment(\.stripDensity, layout.density)
            .environment(model).environment(model.devices).environment(model.engine).environment(model.presets)
            .environment(model.remote)
            let r = ImageRenderer(content: view)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                let url = URL(fileURLWithPath: directory).appendingPathComponent("strip-\(Int(w))x\(Int(h))@2x.png")
                try? png.write(to: url)
                print(url.path, layout.channelWidth, layout.rowHeight, layout.channelKnob, layout.density)
            }
        }
    }

    /// The Core Animation meters aren't drawn by ImageRenderer: render a few with sample values.
    private static func renderMeters(directory: String) {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 220))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(white: 0.15, alpha: 1).cgColor
        let samples: [(Float, Float, Float, Bool)] = [(-6, -14, -3, false), (-20, -30, -12, false), (-1, -4, -0.5, true), (-90, -90, -90, false)]
        for (i, s) in samples.enumerated() {
            let v = VMeterLayerView(frame: NSRect(x: 20 + i * 30, y: 20, width: 9, height: 180))
            var held = MeterReading.silent
            held.peakDb = s.2; held.rmsDb = s.2
            var r = MeterReading.silent
            r.peakDb = s.0; r.rmsDb = s.1; r.holdDb = s.2; r.clipped = s.3
            host.addSubview(v)
            v.layout()
            v.read = { held }; v.refresh(dt: 0)
            v.read = { r }; v.refresh(dt: 1)
        }
        let gr = HBarLayerView(frame: NSRect(x: 140, y: 150, width: 70, height: 5))
        gr.fromRight = true; gr.fill = [NSColor.systemBlue.cgColor]; gr.read = { (0.4, nil) }
        let cpu = HBarLayerView(frame: NSRect(x: 140, y: 120, width: 64, height: 6))
        cpu.fill = [NSColor.green, .green, .yellow, .red].map(\.cgColor); cpu.read = { (0.35, 0.6) }
        for b in [gr, cpu] { host.addSubview(b); b.layout(); b.refresh(dt: 0) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 220, pixelsHigh: 220, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
        ctx.setFillColor(NSColor(white: 0.15, alpha: 1).cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: 220, height: 220))
        for sub in host.subviews {
            ctx.saveGState()
            ctx.translateBy(x: sub.frame.minX, y: sub.frame.minY)
            sub.layer?.render(in: ctx)
            ctx.restoreGState()
        }
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("meters.png"))
        }
    }
}
