// An ASCII strip for the physical review screen, rendered at image build time.
import AppKit

let w = 16, h = 32
let ctx = CGContext(data: nil, width: w * 96, height: h, bitsPerComponent: 8,
    bytesPerRow: w * 96, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
ctx.setFillColor(gray: 0, alpha: 1)
ctx.fill(CGRect(x: 0, y: 0, width: w * 96, height: h))
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
for i in 0..<95 {
    let glyph = String(UnicodeScalar(i + 32)!) as NSString
    glyph.draw(at: NSPoint(x: i * w, y: 3), withAttributes: [
        .font: NSFont.monospacedSystemFont(ofSize: 23, weight: .medium),
        .foregroundColor: NSColor.white
    ])
}
try Data(bytes: ctx.data!, count: w * 96 * h).write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
