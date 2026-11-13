// Draws the 1024×1024 macOS app-icon master in the Console theme: a dark console body with four
// channel faders (recessed tracks, amber level below each cap, light fader caps).
// Usage: swift scripts/make-icon.swift <out-1024.png>
// Then build the .icns with scripts/make-icon.sh, which calls this script.
// The body follows Apple's icon grid (824 px body, 100 px margin on a 1024 canvas).
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count == 2 else {
    FileHandle.standardError.write("usage: make-icon.swift <out.png>\n".data(using: .utf8)!)
    exit(1)
}

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let space = CGColorSpaceCreateDeviceRGB()
func gradient(_ colors: [CGColor]) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

let S = 1024
let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

// Body: drop shadow, then a top-lit dark gradient (Console.strip → Console.background).
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let bodyPath = rounded(body, 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
ctx.addPath(bodyPath)
ctx.setFillColor(rgb(0x0F0F10))
ctx.fillPath()
ctx.restoreGState()

ctx.saveGState()
ctx.addPath(bodyPath)
ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0x2A2A2C), rgb(0x161617), rgb(0x0B0B0C)]),
                       start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
ctx.restoreGState()

// Body edge: a 1 px-feel light rim at the top fading out, like a machined bezel.
ctx.saveGState()
ctx.addPath(rounded(body.insetBy(dx: 3, dy: 3), 182))
ctx.setLineWidth(6)
ctx.replacePathWithStrokedPath()
ctx.clip()
ctx.drawLinearGradient(gradient([rgb(0xFFFFFF, 0.22), rgb(0xFFFFFF, 0.03), rgb(0x000000, 0.35)]),
                       start: CGPoint(x: 0, y: body.maxY), end: CGPoint(x: 0, y: body.minY), options: [])
ctx.restoreGState()

// Four faders. `level` is the cap centre as a fraction of the track (0 = bottom, 1 = top).
let levels: [CGFloat] = [0.80, 0.52, 0.34, 0.72]
let trackWidth: CGFloat = 46
let trackBottom: CGFloat = 270, trackTop: CGFloat = 754
let capSize = CGSize(width: 128, height: 150)
let spacing: CGFloat = 162
let firstX = CGFloat(S) / 2 - spacing * 1.5

for (i, level) in levels.enumerated() {
    let cx = firstX + spacing * CGFloat(i)
    let track = CGRect(x: cx - trackWidth / 2, y: trackBottom, width: trackWidth, height: trackTop - trackBottom)
    let capY = trackBottom + capSize.height / 2 + (track.height - capSize.height) * level

    // Recessed track (Console.well) with a faint lower lip.
    ctx.addPath(rounded(track.offsetBy(dx: 0, dy: -3), trackWidth / 2))
    ctx.setFillColor(rgb(0xFFFFFF, 0.08))
    ctx.fillPath()
    ctx.addPath(rounded(track, trackWidth / 2))
    ctx.setFillColor(rgb(0x050505))
    ctx.fillPath()

    // Amber level below the cap (Console.lcd), brighter towards the cap.
    let lit = CGRect(x: track.minX + 9, y: track.minY + 9, width: trackWidth - 18, height: capY - track.minY - 9)
    ctx.saveGState()
    ctx.addPath(rounded(lit, lit.width / 2))
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFFC04A), rgb(0xF5A623), rgb(0xB36E0C)]),
                           start: CGPoint(x: 0, y: lit.maxY), end: CGPoint(x: 0, y: lit.minY), options: [])
    ctx.restoreGState()

    // Fader cap (Console.main): shadow, light gradient, grip line.
    let cap = CGRect(x: cx - capSize.width / 2, y: capY - capSize.height / 2, width: capSize.width, height: capSize.height)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: CGColor(gray: 0, alpha: 0.6))
    ctx.addPath(rounded(cap, 26))
    ctx.setFillColor(rgb(0xE6E3DC))
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(rounded(cap, 26))
    ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(0xFBF9F4), rgb(0xE6E3DC), rgb(0xB9B5AC)]),
                           start: CGPoint(x: 0, y: cap.maxY), end: CGPoint(x: 0, y: cap.minY), options: [])
    ctx.restoreGState()
    ctx.addPath(rounded(CGRect(x: cap.minX + 18, y: cap.midY - 6, width: cap.width - 36, height: 12), 6))
    ctx.setFillColor(rgb(0x151515))
    ctx.fillPath()
}

let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
print("wrote \(args[1])")
