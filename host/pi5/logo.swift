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

// The recovery screen must work before a desktop or GPU service starts.
// Landscape points here match the hit regions in bedrock/input.c.
if CommandLine.arguments.count == 4 {
    let menu = CGContext(
        data: nil, width: 720, height: 1280, bitsPerComponent: 8, bytesPerRow: 720 * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)!
    menu.translateBy(x: 0, y: 1280)
    menu.rotate(by: -.pi / 2)
    NSGraphicsContext.current = NSGraphicsContext(cgContext: menu, flipped: false)
    let ink = NSColor(srgbRed: 0.09, green: 0.14, blue: 0.13, alpha: 1)
    let secondary = NSColor(srgbRed: 0.28, green: 0.36, blue: 0.34, alpha: 1)
    let green = NSColor(srgbRed: 0.0, green: 0.39, blue: 0.28, alpha: 1)
    NSColor(srgbRed: 0.92, green: 0.95, blue: 0.93, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 1280, height: 720).fill()
    func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat,
               _ weight: NSFont.Weight, _ color: NSColor) {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        (text as NSString).draw(at: NSPoint(x: x, y: 720 - y - font.ascender),
                                 withAttributes: [.font: font, .foregroundColor: color])
    }
    label("G A R D E N", 210, 65, 17, .bold, green)
    label("Choose how to start", 208, 102, 44, .semibold, ink)
    let options = [
        ("Start Garden", "Open the selected desktop."),
        ("Return to the previous desktop", "Keep current data. Requires a compatible earlier build."),
        ("Start Raspberry Pi OS", "Use the recovery system for one boot.")
    ]
    for (i, option) in options.enumerated() {
        let top = CGFloat(204 + i * 128)
        let rect = NSRect(x: 208, y: 720 - top - 100, width: 864, height: 100)
        (i == 0 ? green : NSColor.white).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 19, yRadius: 19).fill()
        label(option.0, 240, top + 17, 27, .semibold, i == 0 ? .white : ink)
        label(option.1, 240, top + 56, 19, .regular, i == 0 ? .white : secondary)
        label("→", 995, top + 25, 34, .medium, i == 0 ? .white : green)
    }
    label("Lift both fingers, then tap once. Garden starts in 10 seconds.", 210, 604, 20, .medium, secondary)
    try Data(bytes: menu.data!, count: 720 * 1280 * 4).write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
}
