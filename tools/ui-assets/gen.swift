// gen.swift: writes the kit's font and icons as source in the app
// language, src/std/ui/font.g and src/std/ui/icons.g (docs/home.md 5).
// Run by hand on a Mac, from the repository's root:
//
//   swift tools/ui-assets/gen.swift [font=<otf>] [icons=<png>] [list=<txt>] [out=<dir>]
//
// font=  Departure Mono's file, ~/Library/Fonts/DepartureMono-Regular.otf
// icons= the design's icons, tools/ui-assets/icons.png
// list=  their names and places, tools/ui-assets/icons.txt
// out=   the directory the two files go to, src/std/ui
//
// The font's outlines, as CoreText gives them at its design size, 11, are
// filled into cells of a pixel on or off: the tool checks first that every
// point of every outline is on the pixel grid and that the antialiased
// fill has no pixel between on and off, and refuses otherwise. An icon's pixel is how far it
// is from the picture's background toward black, in 16 levels. Nothing in
// the build runs this; what make reads is what it wrote.

import CoreGraphics
import CoreText
import Foundation
import ImageIO

func fail(_ s: String) -> Never {
    FileHandle.standardError.write(("gen: " + s + "\n").data(using: .utf8)!)
    exit(1)
}

var fontPath = NSString(string: "~/Library/Fonts/DepartureMono-Regular.otf").expandingTildeInPath
var iconsPath = "tools/ui-assets/icons.png"
var listPath = "tools/ui-assets/icons.txt"
var outDir = "src/std/ui"
for a in CommandLine.arguments.dropFirst() {
    guard let eq = a.firstIndex(of: "=") else { fail("an argument is name=value: \(a)") }
    let k = String(a[..<eq])
    let v = NSString(string: String(a[a.index(after: eq)...])).expandingTildeInPath
    switch k {
    case "font": fontPath = v
    case "icons": iconsPath = v
    case "list": listPath = v
    case "out": outDir = v
    default: fail("no argument \(k)")
    }
}

// ---- The font ---------------------------------------------------------------

let SIZE: CGFloat = 11 // Departure Mono's design size: an em of 11 pixels
let FIRST = 32
let COUNT = 95 // code points 32 to 126

guard let descs = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: fontPath) as CFURL) as? [CTFontDescriptor],
    let desc = descs.first
else { fail("no font in \(fontPath)") }
let font = CTFontCreateWithFontDescriptor(desc, SIZE, nil)
let fontName = CTFontCopyFullName(font) as String
let copyright = (CTFontCopyName(font, kCTFontCopyrightNameKey) as String?) ?? ""

var chars = (FIRST..<FIRST + COUNT).map { UniChar($0) }
var glyphs = [CGGlyph](repeating: 0, count: COUNT)
if !CTFontGetGlyphsForCharacters(font, &chars, &glyphs, COUNT) { fail("the font lacks a glyph of 32 to 126") }

// The cell: the advance, which is every glyph's, wide; the ascent and the
// descent high, or the ink's extent where a glyph reaches past them.
var advances = [CGSize](repeating: .zero, count: COUNT)
CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advances, COUNT)
let widths = Set(advances.map { $0.width })
guard widths.count == 1, let advance = widths.first, advance == advance.rounded() else {
    fail("the advances are not one whole number of pixels: \(widths)")
}
var bounds = [CGRect](repeating: .zero, count: COUNT)
let ink = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyphs, &bounds, COUNT)
if ink.minX < 0 || ink.maxX > advance { fail("a glyph's ink reaches out of its advance: \(ink)") }
let ascent = max(CTFontGetAscent(font), ink.maxY)
let descent = max(CTFontGetDescent(font), -ink.minY)
let above = Int(ascent.rounded())
let below = Int(descent.rounded())
if abs(CGFloat(above) - ascent) > 0.001 || abs(CGFloat(below) - descent) > 0.001 {
    fail("the ascent and descent are not whole pixels at \(SIZE): \(ascent), \(descent)")
}
let cellw = Int(advance)
let cellh = above + below

// Every point of every outline on the pixel grid at this size.
var offGrid = [String]()
for (i, g) in glyphs.enumerated() {
    guard let path = CTFontCreatePathForGlyph(font, g, nil) else { continue }
    var bad = false
    path.applyWithBlock { e in
        let n: Int
        switch e.pointee.type {
        case .moveToPoint, .addLineToPoint: n = 1
        case .addQuadCurveToPoint: n = 2
        case .addCurveToPoint: n = 3
        default: n = 0
        }
        for k in 0..<n {
            let p = e.pointee.points[k]
            if abs(p.x - p.x.rounded()) > 1e-4 || abs(p.y - p.y.rounded()) > 1e-4 { bad = true }
        }
    }
    if bad { offGrid.append(String(UnicodeScalar(UInt8(FIRST + i)))) }
}
if !offGrid.isEmpty { fail("at \(SIZE) these glyphs' outlines are off the pixel grid: \(offGrid.joined())") }

// The glyphs' outlines filled antialiased in a row of cells, one byte of
// coverage a pixel, rows top down: an outline on the grid covers a pixel
// all or not at all. The outlines are filled as paths, not drawn as text,
// so that no hinting or rounding of a glyph's place by the text renderer
// hides an outline off the grid.
let atlasw = cellw * COUNT
var cover = [UInt8](repeating: 0, count: atlasw * cellh)
cover.withUnsafeMutableBytes { buf in
    guard let ctx = CGContext(data: buf.baseAddress, width: atlasw, height: cellh, bitsPerComponent: 8,
        bytesPerRow: atlasw, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { fail("no bitmap context") }
    ctx.setShouldAntialias(true)
    ctx.setFillColor(gray: 1, alpha: 1)
    for (i, g) in glyphs.enumerated() {
        guard let path = CTFontCreatePathForGlyph(font, g, nil) else { continue }
        var at = CGAffineTransform(translationX: CGFloat(i * cellw), y: CGFloat(below))
        guard let placed = path.copy(using: &at) else { fail("no path for glyph \(i)") }
        ctx.addPath(placed)
        ctx.fillPath()
    }
}
var partial = Set<Int>()
for (k, v) in cover.enumerated() where v != 0 && v != 255 { partial.insert((k % atlasw) / cellw) }
if !partial.isEmpty {
    fail("at \(SIZE) these glyphs cover pixels in part: " + partial.sorted().map { String(UnicodeScalar(UInt8(FIRST + $0))) }.joined())
}

func glyphRows(_ i: Int) -> String {
    var rows = [String]()
    for r in 0..<cellh {
        var s = ""
        for c in 0..<cellw { s += cover[r * atlasw + i * cellw + c] >= 128 ? "#" : "." }
        rows.append(s)
    }
    return rows.joined(separator: "/")
}

let stride = cellw + 1
var font_g = """
-- std.ui.font: the kit's one font (docs/home.md 5, "Text"), \(fontName) by
-- Helena Zhang at its design size, 11 units: code points 32 to 126 in
-- cells of \(cellw) by \(cellh), the baseline under row \(above - 1) of a cell, every
-- character one cell wide. tools/ui-assets/gen.swift wrote this file from
-- the font's own file, which is not in the repository; run it again
-- rather than editing it. The font is under the SIL Open Font License
-- 1.1, \(copyright), and the licence is in
-- tools/ui-assets/DepartureMono-LICENSE.txt.

-- A glyph's cell, in units: a text's width is its length times CELLW.

const CELLW int = \(cellw)
const CELLH int = \(cellh)

-- The atlas: the cells in a row, RGBA8 white, its bytes and
-- the whole pages of the object that holds them.

const W int = \(COUNT) * CELLW
const BYTES int = W * CELLH * 4
const PAGES int = (BYTES + 4095) / 4096 * 4096

-- The font as a FONT resource, sent on ch: its hash is the name text
-- nodes use.
fn send ch wchan scene.Msg -> arr 32 byte = {
  let obj = try memcreate PAGES
  let px = try map obj
  atlas px
  let hash = sha256 px[0..BYTES]
  let r = scene.Resource { kind = scene.FontResource, format = scene.FORMAT_RGBA8, w = u32 W, h = u32 CELLH, cellw = u32 CELLW, cellh = u32 CELLH, first = \(FIRST), count = \(COUNT), size = u64 BYTES, hash = hash }
  try sendraw ch (encode scene.Up { kind = scene.MsgResource, resource = r, tag = 1 }) (Some obj)
  hash
}

-- The glyphs from the space on, \(cellh) rows of \(cellw) each, "#" a pixel
-- and "/" between rows.
fn atlas px view byte = {

"""
for i in 0..<COUNT { font_g += "  glyph px \(i) \"\(glyphRows(i))\"\n" }
font_g += """
}

fn glyph px view byte, g int, s str = {
  for r in 0..CELLH {
    for c in 0..CELLW {
      if s[r * \(stride) + c] == 35 then {
        let o = (r * W + g * CELLW + c) * 4
        px[o] = 255
        px[o + 1] = 255
        px[o + 2] = 255
        px[o + 3] = 255
      }
    }
  }
}

"""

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

// An icon's pixels as runs, row by row from the top: a run is two
// characters, the level as a hex digit and its length, 1 to 26, as a to z.
// Most of an icon is empty or full, so the runs are a fifth of the pixels.
var strays = [String]()
var cells = [String]()
for ic in icons {
    let x0 = ic.x * SCALE
    let y0 = ic.y * SCALE
    if x0 < 0 || y0 < 0 || x0 + PX > pw || y0 + PX > ph { fail("\(ic.name) is outside the picture") }
    var s = ""
    var run = 0
    var last = -1
    func flush() {
        if run > 0 { s += String(last, radix: 16) + String(UnicodeScalar(UInt8(96 + run))) }
        run = 0
    }
    for y in 0..<PX {
        for x in 0..<PX {
            let l = level(x0 + x, y0 + y)
            if l != last || run == 26 { flush() }
            last = l
            run += 1
        }
    }
    flush()
    cells.append(s)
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

let ROWS = (icons.count + COLS - 1) / COLS
var icons_g = """
-- std.ui.icons: the kit's icons (docs/home.md 5, "Icons"), the design's,
-- \(icons.count) of 16 by 16 units, drawn \(SCALE) pixels to a unit so that they are
-- whole at every scale of the display up to \(SCALE): one IMAGE atlas of cells
-- of \(PX) by \(PX) pixels, \(COLS) to a row, icon i at column i % \(COLS) and row
-- i / \(COLS), in black, and the same in white \(ROWS) rows down. An IMAGE node
-- draws one by its place, srcx and srcy, and its side in pixels, PX, into
-- SIZE units. tools/ui-assets/gen.swift wrote this file from
-- tools/ui-assets/icons.png and the names and places in
-- tools/ui-assets/icons.txt; run it again rather than editing it.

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
icons_g += "type Icon = enum u32 " + icons.enumerated().map { "\(variantName($0.element.name))#\($0.offset)" }.joined(separator: " | ") + "\n"
icons_g += """

-- The atlas, straight RGBA8: its width and height in pixels, its
-- bytes and the whole pages of the object that holds them.

const W int = COLS * PX
const H int = 2 * ROWS * PX
const BYTES int = W * H * 4
const PAGES int = (BYTES + 4095) / 4096 * 4096

-- The icons as an IMAGE resource, sent on ch: its hash is the name image
-- nodes use.
fn send ch wchan scene.Msg -> arr 32 byte = {
  let obj = try memcreate PAGES
  let px = try map obj
  atlas px
  let hash = sha256 px[0..BYTES]
  let r = scene.Resource { kind = scene.ImageResource, format = scene.FORMAT_RGBA8, w = u32 W, h = u32 H, size = u64 BYTES, hash = hash }
  try sendraw ch (encode scene.Up { kind = scene.MsgResource, resource = r, tag = 1 }) (Some obj)
  hash
}

-- The icons in the order of their indices, \(COLS) to a function so that no
-- definition is long: each icon its pixels as runs, row by row from the
-- top, a run two characters, the alpha's level of 16 as a hex digit and
-- the run's length, 1 to 26, as a to z.
fn atlas px view byte = {

"""
let groups = (icons.count + COLS - 1) / COLS
for g in 0..<groups { icons_g += "  atlas\(g) px\n" }
icons_g += "}\n\n"
for g in 0..<groups {
    icons_g += "fn atlas\(g) px view byte = {\n"
    for i in g * COLS..<min((g + 1) * COLS, icons.count) { icons_g += "  icon px \(i) \"\(cells[i])\"\n" }
    icons_g += "}\n\n"
}
icons_g += """
fn icon px view byte, i int, s str = {
  let x0 = srcx i
  let black = srcy i false
  let white = srcy i true
  var k = 0
  var c = 0
  while c + 1 < s.len {
    let d = int s[c]
    let a = if d >= 97 then d - 87 else d - 48
    let n = int s[c + 1] - 96
    if a != 0 then {
      let v = byte (a * 17)
      for j in k..k + n {
        let x = x0 + j % PX
        let b = ((black + j / PX) * W + x) * 4
        px[b + 3] = v
        let w = ((white + j / PX) * W + x) * 4
        px[w] = 255
        px[w + 1] = 255
        px[w + 2] = 255
        px[w + 3] = v
      }
    }
    k = k + n
    c = c + 2
  }
}

"""

do {
    try font_g.write(toFile: outDir + "/font.g", atomically: true, encoding: .utf8)
    try icons_g.write(toFile: outDir + "/icons.g", atomically: true, encoding: .utf8)
} catch { fail("writing into \(outDir): \(error)") }
print("gen: \(fontName) at \(Int(SIZE)): cells of \(cellw) x \(cellh), baseline under row \(above - 1), outlines on the grid")
print("gen: \(icons.count) icons of \(ICON) x \(ICON) units, \(PX) x \(PX) pixels, \(cells.reduce(0) { $0 + $1.count }) characters of runs")
print("gen: wrote \(outDir)/font.g and \(outDir)/icons.g")
