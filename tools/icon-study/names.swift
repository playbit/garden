// An independent name check for the three ambiguous filled drawings.
// Compare AppKit alpha with the stored 4x tiles. No output artwork.
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let runs = try Data(contentsOf: URL(fileURLWithPath: "src/std/ui/icons.bin"))
var tiles = [Int]()
for run in runs {
    tiles.append(contentsOf: repeatElement(Int(run >> 4) * 17, count: Int(run & 15) + 1))
}
let list = try String(contentsOfFile: "tools/ui-assets/icons.txt", encoding: .utf8)
let icons = list.split(separator: "\n").filter {
    !$0.hasPrefix("#") && !$0.trimmingCharacters(in: .whitespaces).isEmpty
}
precondition(tiles.count == icons.count * 4096)

for (name, tile) in [("open-book", 25), ("trash-bin", 5), ("trash-wipe", 5)] {
    let image = NSImage(contentsOf: folder.appendingPathComponent("concept=\(name).svg"))!
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 512, pixelsHigh: 512,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 2048, bitsPerPixel: 32)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)!
    image.draw(in: NSRect(x: 0, y: 0, width: 512, height: 512))
    NSGraphicsContext.restoreGraphicsState()
    let bytes = bitmap.bitmapData!
    var error = 0
    for i in 0..<4096 {
        var sum = 0
        for y in 0..<8 {
            let row = (i / 64 * 8 + y) * 2048
            for x in 0..<8 { sum += Int(bytes[row + (i % 64 * 8 + x) * 4 + 3]) }
        }
        error += abs((sum + 32) / 64 - tiles[tile * 4096 + i])
    }
    print(name, tile, Double(error) / 255)
}
