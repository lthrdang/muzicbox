// Builds the 1024×1024 macOS app-icon master from the Canva logo export.
// Usage: swift scripts/make-icon.swift <logo.png> <out-1024.png>
// Crops the blue box mark (drops the wordmark) and centres it on a white rounded square
// that follows Apple's icon grid (824 px body, 100 px margin on a 1024 canvas).
import AppKit
import CoreGraphics

let args = CommandLine.arguments
guard args.count == 3, let src = NSImage(contentsOfFile: args[1]),
      let cg = src.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    FileHandle.standardError.write("usage: make-icon.swift <logo.png> <out.png>\n".data(using: .utf8)!)
    exit(1)
}

// Read pixels as RGBA8.
let w = cg.width, h = cg.height
var px = [UInt8](repeating: 0, count: w * h * 4)
let rgb = CGColorSpaceCreateDeviceRGB()
let readCtx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                        space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
readCtx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

// Bounding box of the blue mark (row 0 = top in this buffer).
var minX = w, minY = h, maxX = -1, maxY = -1
for y in 0..<h {
    for x in 0..<w {
        let i = (y * w + x) * 4
        let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
        if b > 150 && b - r > 80 && b - g > 30 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
guard maxX > minX, maxY > minY else { print("no blue mark found"); exit(1) }
let box = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
let mark = cg.cropping(to: box)!

// Compose the 1024 icon.
let S = 1024
let out = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0,
                    space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
out.saveGState()
out.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.25))
out.addPath(CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil))
// Fill with the export's own background colour so the cropped mark's backdrop blends in seamlessly.
out.setFillColor(CGColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1))
out.fillPath()
out.restoreGState()

let side: CGFloat = 560
let scale = side / max(box.width, box.height)
let mw = box.width * scale, mh = box.height * scale
out.interpolationQuality = .high
out.draw(mark, in: CGRect(x: (CGFloat(S) - mw) / 2, y: (CGFloat(S) - mh) / 2, width: mw, height: mh))

let rep = NSBitmapImageRep(cgImage: out.makeImage()!)
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
print("mark bbox \(box) → \(args[2])")
