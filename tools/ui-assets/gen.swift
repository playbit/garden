// gen.swift: writes the kit's icons as source in the app language,
// src/std/ui/icons.g (docs/home.md 5). Run by hand on a Mac, from the
// repository's root:
//
//   swift tools/ui-assets/gen.swift [icons=<png>] [list=<txt>] [out=<dir>]
//
// icons= the design's icons, tools/ui-assets/icons.png
// list=  their names and places, tools/ui-assets/icons.txt
// out=   the parent of ui/, src/std
//
// An icon's pixel is how far it is from the picture's background toward
// black, in 16 levels. Nothing in the build runs this; what make reads is
// what it wrote.

import AppKit
import Foundation
import ImageIO

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(("gen: " + s + "\n").data(using: .utf8)!)
    exit(1)
}

var iconsPath = "tools/ui-assets/icons.png"
var listPath = "tools/ui-assets/icons.txt"
var outDir = "src/std"
for a in CommandLine.arguments.dropFirst() {
    guard let eq = a.firstIndex(of: "=") else { fail("an argument is name=value: \(a)") }
    let k = String(a[..<eq])
    let v = NSString(string: String(a[a.index(after: eq)...])).expandingTildeInPath
    switch k {
    case "icons": iconsPath = v
    case "list": listPath = v
    case "out": outDir = v
    default: fail("no argument \(k)")
    }
}

// ---- The icons --------------------------------------------------------------

let ICON = 16 // an icon's side in units
let SCALE = 4 // the picture's pixels to a unit: the design exported at 4x
let PX = ICON * SCALE // an icon's side in the picture and in the atlas
let COLS = 16 // icons to a row of the atlas
let BACKGROUND = 245.0 // the picture's background, RGB 245, 245, 245

guard let list = try? String(contentsOfFile: listPath, encoding: .utf8) else { fail("no list at \(listPath)") }
var icons = [(name: String, x: Int, y: Int)]()
for line in list.split(separator: "\n") where !line.hasPrefix("#") && !line.trimmingCharacters(in: .whitespaces).isEmpty {
    let w = line.split(separator: " ")
    guard w.count == 3, let x = Int(w[1]), let y = Int(w[2]) else { fail("a line of the list is not a name and two numbers: \(line)") }
    icons.append((String(w[0]), x, y))
}

guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: iconsPath) as CFURL, nil),
    let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
else { fail("no picture at \(iconsPath)") }
let pw = img.width
let ph = img.height
var rgba = [UInt8](repeating: 0, count: pw * ph * 4)
rgba.withUnsafeMutableBytes { buf in
    // Drawn in the picture's own colour space, so that its values are not
    // converted.
    guard let ctx = CGContext(data: buf.baseAddress, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
        space: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { fail("no bitmap context for the picture") }
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: pw, height: ph))
}

// How far a pixel is from the background toward black, 0 to 15.
func level(_ x: Int, _ y: Int) -> Int {
    let o = (y * pw + x) * 4
    let l = 0.2126 * Double(rgba[o]) + 0.7152 * Double(rgba[o + 1]) + 0.0722 * Double(rgba[o + 2])
    let a = min(max((BACKGROUND - l) / BACKGROUND, 0), 1)
    return Int((a * 15).rounded())
}

// The Garden mark in Skyview is also the app icon. Remove the 56-unit
// safe area on each side so its ink fills the atlas cell.
let markPath = "host/macos/Garden.icon/Assets/garden.svg"
guard let mark = NSImage(contentsOfFile: markPath),
      let mask = CGContext(data: nil, width: PX, height: PX, bitsPerComponent: 8,
                          bytesPerRow: PX * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
else { fail("cannot load Garden mark") }
NSGraphicsContext.current = NSGraphicsContext(cgContext: mask, flipped: false)
mark.draw(in: CGRect(x: 0, y: 0, width: PX, height: PX),
          from: CGRect(x: 56, y: 56, width: 400, height: 400), operation: .sourceOver, fraction: 1)
let coverage = mask.data!.assumingMemoryBound(to: UInt8.self)

// One byte per run. Runs may cross a row, never a cell.
var strays = [String]()
var runs = Data()
for ic in icons {
    let x0 = ic.x * SCALE
    let y0 = ic.y * SCALE
    if x0 < 0 || y0 < 0 || x0 + PX > pw || y0 + PX > ph { fail("\(ic.name) is outside the picture") }
    let first = runs.count
    for y in 0..<PX {
        for x in 0..<PX {
            let value = ic.name == "garden" ? (Int(coverage[(y * PX + x) * 4 + 3]) + 8) / 17 : level(x0 + x, y0 + y)
            let alpha = UInt8(value) << 4
            if runs.count > first, let last = runs.last, last & 0xf0 == alpha, last & 15 < 15 {
                runs[runs.count - 1] += 1
            } else {
                runs.append(alpha)
            }
        }
    }
    if ic.name == "garden" { continue }
    // Ink in the 8 units around the cell is a part of the icon left out.
    var stray = false
    let m = 8 * SCALE
    for y in y0 - m..<y0 + PX + m {
        for x in x0 - m..<x0 + PX + m where x >= 0 && y >= 0 && x < pw && y < ph {
            if x >= x0 && x < x0 + PX && y >= y0 && y < y0 + PX { continue }
            if level(x, y) > 1 { stray = true }
        }
    }
    if stray { strays.append(ic.name) }
}
if !strays.isEmpty { fail("these icons have ink outside their 16 by 16 cell: \(strays.joined(separator: ", "))") }

func variantName(_ n: String) -> String {
    if n == "•••" { return "More" }
    return n.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
}

let file = outDir + "/ui/icons.bin"
try FileManager.default.createDirectory(atPath: outDir + "/ui", withIntermediateDirectories: true)
try runs.write(to: URL(fileURLWithPath: file), options: .atomic)
let id = Process()
let pipe = Pipe()
id.executableURL = URL(fileURLWithPath: "/usr/bin/env")
id.arguments = ["python3", "tools/blobid.py", file]
id.standardOutput = pipe
try id.run()
id.waitUntilExit()
guard id.terminationStatus == 0 else { fail("computing the Blob ID of \(file)") }
let blob = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    .trimmingCharacters(in: .newlines)

let ROWS = (icons.count + COLS - 1) / COLS
var icons_g = """
-- std.ui.icons: the kit's icons (docs/home.md 5, "Icons"), the design's,
-- \(icons.count) of 16 by 16 units, drawn \(SCALE) pixels to a unit so that they are
-- whole at every scale of the display up to \(SCALE): one IMAGE atlas of cells
-- of \(PX) by \(PX) pixels, \(COLS) to a row, icon i at column i % \(COLS) and row
-- i / \(COLS), in black, and the same in white \(ROWS) rows down. An IMAGE node
-- draws one by its place, srcx and srcy, and its side in pixels, PX, into
-- SIZE units. tools/ui-assets/gen.swift wrote this file from
-- tools/ui-assets/icons.png, tools/ui-assets/icons.txt and the Garden
-- app mark. Run it again rather than editing it.

const SIZE int = \(ICON)
const PX int = \(PX)
const COLS int = \(COLS)
const ROWS int = \(ROWS)
const COUNT int = \(icons.count)

-- Where icon i is in the atlas, in pixels: its column's x, and its row's
-- y in black or, with white, in white.
fn srcx i int -> int = i % COLS * PX

fn srcy i int, white bool -> int = (i / COLS + (if white then ROWS else 0)) * PX

-- An icon's index.


"""
icons_g += "type Icon = enum#u32 " + icons.enumerated().map { "\(variantName($0.element.name))#\($0.offset)" }.joined(separator: " | ") + "\n"
icons_g += """

-- The atlas, straight RGBA8: its width and height in pixels, its
-- bytes and the whole pages of the object that holds them.

const W int = COLS * PX
const H int = 2 * ROWS * PX
const BYTES int = W * H * 4
const PAGES int = (BYTES + 4095) / 4096 * 4096

-- The icons as an IMAGE resource, sent on ch: its hash is the name image
-- nodes use.
fn send ch wchan scene.Msg -> arr 32 byte = sendasset ch (asset ())

fn asset -> Asset = {
  let obj = try memcreate PAGES
  let px = try map obj
  atlas px
  let hash = sha256 px[0..BYTES]
  let r = scene.Resource { kind = scene.ImageResource, format = scene.FORMAT_RGBA8, w = u32 W, h = u32 H, size = u64 BYTES, hash = hash }
  Asset { r, obj }
}

-- High nibble is alpha, low nibble is length minus one.
const RUNS str = blob "\(blob)"

fn atlas px view byte = {
  var k = 0
  for run in RUNS {
    let i = k / (PX * PX)
    let a = int run / 16
    let n = int run % 16 + 1
    if a != 0 then {
      let x0 = srcx i
      let black = srcy i false
      let white = srcy i true
      let v = byte (a * 17)
      for j in k..k + n {
        let x = x0 + j % PX
        let b = ((black + j / PX % PX) * W + x) * 4
        px[b + 3] = v
        let w = ((white + j / PX % PX) * W + x) * 4
        px[w] = 255
        px[w + 1] = 255
        px[w + 2] = 255
        px[w + 3] = v
      }
    }
    k = k + n
  }
}

"""

try icons_g.write(toFile: outDir + "/ui/icons.g", atomically: true, encoding: .utf8)
print("gen: \(icons.count) icons of \(ICON) x \(ICON) units, \(PX) x \(PX) pixels, \(runs.count) bytes of runs")
