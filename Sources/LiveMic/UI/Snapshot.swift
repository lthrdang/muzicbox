import AppKit
import LiveMicCore
import SwiftUI

/// `LiveMic --snapshot DIR` renders the mixer window (engine stopped) for every screen page into
/// DIR/page-<name>.png. Used to check the layout without screen-recording permission.
@MainActor
enum Snapshot {
    static func run(directory: String) {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let model = AppModel()
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for page in MixerPage.allCases {
            model.page = page
            let view = MixerView()
                .environment(model)
                .environment(model.devices)
                .environment(model.engine)
                .environment(model.presets)
                .environment(model.remote)
                .frame(width: 1500, height: 860)
            let r = ImageRenderer(content: view)
            r.scale = 1
            guard let img = r.nsImage, let tiff = img.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                print("render failed: \(page.rawValue)"); continue
            }
            let url = URL(fileURLWithPath: directory).appendingPathComponent("page-\(page.rawValue).png")
            try? png.write(to: url)
            print(url.path)
        }
        renderMeters(directory: directory)
        let quick = QuickMixerView()
            .environment(model).environment(model.devices).environment(model.engine).environment(model.presets)
            .environment(model.remote)
        let r = ImageRenderer(content: quick)
        r.scale = 2
        if let img = r.nsImage, let tiff = img.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: directory).appendingPathComponent("menubar.png"))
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
            var r = MeterReading.silent
            r.peakDb = s.0; r.rmsDb = s.1; r.holdDb = s.2; r.clipped = s.3
            v.read = { r }
            host.addSubview(v)
            v.layout(); v.refresh()
        }
        let gr = HBarLayerView(frame: NSRect(x: 140, y: 150, width: 70, height: 5))
        gr.fromRight = true; gr.fill = [NSColor.systemBlue.cgColor]; gr.read = { (0.4, nil) }
        let cpu = HBarLayerView(frame: NSRect(x: 140, y: 120, width: 64, height: 6))
        cpu.fill = [NSColor.green, .green, .yellow, .red].map(\.cgColor); cpu.read = { (0.35, 0.6) }
        for b in [gr, cpu] { host.addSubview(b); b.layout(); b.refresh() }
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
