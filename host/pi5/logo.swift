// Rasterize on the build host. Bedrock only copies rows to the panel.
import AppKit

let side = 160
let image = NSImage(contentsOfFile: CommandLine.arguments[1])!
let bitmap = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
    space: CGColorSpaceCreateDeviceRGB(),
    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)!
let bounds = CGRect(x: 0, y: 0, width: side, height: side)
bitmap.setFillColor(gray: 0, alpha: 1)
bitmap.fill(bounds)
// The Touch Display 2 scans portrait. Match the desktop's clockwise rotation.
bitmap.translateBy(x: 0, y: CGFloat(side))
bitmap.rotate(by: -.pi / 2)
NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
image.draw(in: bounds)
let pixels = Data(bytes: bitmap.data!, count: side * side * 4)
try pixels.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
