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
    }
}
