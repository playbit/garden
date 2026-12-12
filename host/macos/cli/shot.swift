// host/macos/cli/shot.swift: the display's pixels (docs/m6.md 6), as a
// picture and as text.
//
// A shot is a rectangle of the frame the Display's holder presented last,
// read through the gateway: Bedrock copies the rows out of the Display's
// buffer in one INSTANCE_INSPECT, so every row is of one frame, and the gateway
// hands them over a record at a time (cell/agent.h, AGENT_SHOT and
// AGENT_ROWS). The compositor publishes a premultiplied, linear Display P3
// RGBA16Float snapshot at one pixel per scene unit. A memory Display
// without a compositor picture supplies XRGB8888. TIFF copies the native
// floating-point samples. PNG and the text legend show SDR sRGB values.
// As text it is one character a pixel with a legend of the colours, for
// the small rectangle whose exact values are the question: a line's
// colour, a box's size, the column a stripe starts in. A picture cannot
// be read that closely and a text of a whole screen cannot be read at
// all, so the text has limits, and its refusals name the picture.
import Compression
import Foundation
import CoreGraphics
import ImageIO

let AGENT_SHOT: UInt32 = 20, AGENT_ROWS: UInt32 = 21, AGENT_SHOT_TAKEN: UInt32 = 113, AGENT_PIXELS: UInt32 = 114
let shotPixelsMax = 0x400000 // AGENT_SHOT_PIXELS_MAX

enum ShotFormat: UInt32 {
    case xrgb8888 = 1
    case rgba16Float = 2
    var bytesPerPixel: Int { self == .rgba16Float ? 8 : 4 }
}

struct Shot {
    let displayW: Int, displayH: Int
    let frame: UInt64 // the frame it is of, from 1
    let latest: UInt64 // the frame the tree is of: later for a picture of the last rest, earlier while an effect's time alone made frames since
    let x: Int, y: Int, w: Int, h: Int
    let format: ShotFormat
    let pixels: [UInt8] // tightly packed rows, top to bottom
    let us: UInt64

    // A pixel's colour, 0xRRGGBB.
    func color(_ px: Int, _ py: Int) -> UInt32 {
        let i = (py * w + px) * format.bytesPerPixel
        if format == .xrgb8888 {
            return UInt32(pixels[i + 2]) << 16 | UInt32(pixels[i + 1]) << 8 | UInt32(pixels[i])
        }
        func component(_ offset: Int) -> Float {
            let j = i + offset
            return Float(Float16(bitPattern: UInt16(pixels[j]) | UInt16(pixels[j + 1]) << 8))
        }
        // Match the compositor's SDR output. Associated RGB is the scene over black.
        func encode(_ v: Float) -> UInt32 {
            guard v > 0 else { return 0 }
            if v >= 1 { return 255 }
            let s = v <= 0.0031308 ? 12.92 * v : 1.055 * powf(v, 1 / 2.4) - 0.055
            return UInt32((s * 255).rounded(.toNearestOrEven))
        }
        let r = component(0), g = component(2), b = component(4)
        return encode(1.22494018 * r - 0.22494018 * g) << 16
            | encode(-0.04205695 * r + 1.04205695 * g) << 8
            | encode(-0.01963755 * r - 0.07863605 * g + 1.09827360 * b)
    }
    // What a picture behind the desktop is: of the last rest. The desktop
    // was in motion while it was waited for, or its display sleeps, when
    // nothing is drawn and no picture taken. A picture later than the
    // tree is not behind: it is one of an effect's frames, which the
    // tree is not written for (cell/scene.h, "The picture").
    var behind: String {
        latest != 0 && latest <= frame ? "" : "; the desktop has drawn frame \(latest == 0 ? "?" : String(latest)) since, and no picture of it came in the half second waited: it is in motion, or its display sleeps"
    }
    var line: String {
        "garden: frame \(frame), \(w)x\(h) at \(x),\(y) of the display's \(displayW)x\(displayH), read in \(us) us" + behind
    }
    var json: [String: Any] {
        ["frame": Int(frame), "latest": Int(latest), "x": x, "y": y, "w": w, "h": h, "display_w": displayW, "display_h": displayH]
    }
}

// The rectangle, or with nil the whole display. A rectangle is checked by
// Bedrock against the display; here only that it can be said in the record.
// The gateway keeps one picture, the last SHOT's, whichever connection
// sent it, and vzrun answers the ROWS of a connection whose picture
// another's SHOT replaced with SYS_E_BUSY (host/macos/agentport.swift):
// the shot is then taken again, three times at most.
func shot(_ c: Connection, _ rect: (x: Int, y: Int, w: Int, h: Int)?) throws -> Shot {
    let start = DispatchTime.now().uptimeNanoseconds
    for _ in 0..<3 { // Bound: three shots, each replaced before its rows were read
        // each with its own half second for a picture being written or
        // behind, since a shot taken again comes long after the first was
        // asked; the time the shot says is the whole, from the first
        if let s = try shotOnce(c, rect, start, DispatchTime.now().uptimeNanoseconds) { return s }
    }
    throw Failure("another connection's shot replaced this one's before its rows were read, three times: take it again")
}

// A shot, or nil when another connection's SHOT replaced its picture.
func shotOnce(_ c: Connection, _ rect: (x: Int, y: Int, w: Int, h: Int)?, _ start: UInt64, _ asked: UInt64) throws -> Shot? {
    var payload: [UInt8] = []
    let r = rect ?? (0, 0, 0, 0)
    for v in [r.x, r.y, r.w, r.h] {
        if v < 0 || v > 0xffff || (rect != nil && (r.w == 0 || r.h == 0)) {
            throw Failure("a rectangle is x y w h in the display's pixels, w and h at least 1")
        }
        payload += [UInt8(v & 0xff), UInt8(v >> 8)]
    }
    // A picture is taken some 60 ms after the frame it is of, so one that
    // is behind the desktop, or that was being written (SYS_E_BUSY), is
    // asked for again, for half a second at most: a picture still behind
    // then is of the last rest of a desktop in motion, and says so.
    let deadline = asked + 500_000_000
    var (records, result) = try request(c, AGENT_SHOT, payload)
    while DispatchTime.now().uptimeNanoseconds < deadline { // Bound: half a second
        let t = records.first(where: { $0.type == AGENT_SHOT_TAKEN })?.payload
        let behind = result > 0 && (t.map { $0.count == 56 && (u64($0[40..<48]) == 0 || u64($0[40..<48]) > u64($0[8..<16])) } ?? false)
        if result != -7 && !behind { break }
        usleep(10_000)
        (records, result) = try request(c, AGENT_SHOT, payload)
    }
    if result == -1 { throw Failure("the rectangle \(r.w)x\(r.h) at \(r.x),\(r.y) is not within the display, or the picture is not cell/scene.h's") }
    if result == -5 { throw Failure("the rectangle is more than a shot holds, 4 Mi pixels: take a part of it") }
    if result == -7 { throw Failure("the picture was being written, or did not hold the rectangle and was behind the desktop, whenever it was asked for, for half a second") }
    if result < 0 { throw Failure("Bedrock refused: \(result)") }
    guard let t = records.first(where: { $0.type == AGENT_SHOT_TAKEN })?.payload, t.count == 56,
          let format = ShotFormat(rawValue: u32(t[48..<52])) else { throw Failure("no SHOT_TAKEN", lost: true) }
    let frame = u64(t[8..<16]), latest = u64(t[40..<48])
    if result == 0 || frame == 0 { throw Failure("nothing was presented on the display yet: no cell holds it, or its holder has not drawn") }
    let x = Int(t[32]) | Int(t[33]) << 8, y = Int(t[34]) | Int(t[35]) << 8
    let w = Int(t[36]) | Int(t[37]) << 8, h = Int(t[38]) | Int(t[39]) << 8
    let displayW = Int(u32(t[0..<4])), displayH = Int(u32(t[4..<8]))
    // What the gateway says it took is checked before it sizes anything:
    // the rows DONE counted, within the display, no more than a shot holds,
    // and the rectangle asked for when one was.
    if Int64(h) != result || w == 0 || x + w > displayW || y + h > displayH || w * h > shotPixelsMax
        || (rect != nil && (x != r.x || y != r.y || w != r.w || h != r.h)) {
        throw Failure("a SHOT_TAKEN of \(w)x\(h) at \(x),\(y) for \(result) rows of a display of \(displayW)x\(displayH)", lost: true)
    }
    var pixels: [UInt8] = []
    let rowBytes = w * format.bytesPerPixel
    pixels.reserveCapacity(rowBytes * h)
    let step = max(1, AGENT_RECORD_MAX / rowBytes)
    var first = 0
    while first < h { // Bound: the shot's rows
        let rows = min(step, h - first)
        let (got, n) = try request(c, AGENT_ROWS, le32(UInt32(first)) + le32(UInt32(rows)))
        if n == SYS_E_BUSY { return nil }
        guard n == Int64(rows), let p = got.first(where: { $0.type == AGENT_PIXELS })?.payload, p.count == rows * rowBytes else {
            throw Failure("rows \(first) to \(first + rows) of the shot did not come: \(n)", lost: true)
        }
        pixels += p
        first += rows
    }
    return Shot(displayW: displayW, displayH: displayH, frame: frame, latest: latest, x: x, y: y, w: w, h: h, format: format, pixels: pixels,
                us: (DispatchTime.now().uptimeNanoseconds - start) / 1000)
}

// ---- The picture ------------------------------------------------------------

let crcTable: [UInt32] = (0..<256).map { n in
    var c = UInt32(n)
    for _ in 0..<8 { c = c & 1 != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1 }
    return c
}

func crc32(_ bytes: [UInt8]) -> UInt32 {
    var c: UInt32 = 0xffffffff
    for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xff)] ^ (c >> 8) }
    return c ^ 0xffffffff
}

func adler32(_ bytes: [UInt8]) -> UInt32 {
    var a: UInt32 = 1, b: UInt32 = 0
    var i = 0
    while i < bytes.count { // 5552 bytes at a time: the most before the sums need their modulo
        let end = min(i + 5552, bytes.count)
        while i < end { a += UInt32(bytes[i]); b += a; i += 1 }
        a %= 65521; b %= 65521
    }
    return b << 16 | a
}

func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)] }

// A zlib stream (RFC 1950) of the bytes: the framework's DEFLATE between
// the two-byte header and the Adler-32.
func zlibStream(_ bytes: [UInt8]) throws -> [UInt8] {
    var out = [UInt8](repeating: 0, count: bytes.count + bytes.count / 8 + 1024)
    let n = compression_encode_buffer(&out, out.count, bytes, bytes.count, nil, COMPRESSION_ZLIB)
    if n == 0 { throw Failure("the picture could not be compressed") }
    return [0x78, 0x9c] + out[0..<n] + be32(adler32(bytes))
}

// The shot as a PNG, each of its pixels scale by scale of the picture's:
// truecolour, 8 bits per channel in sRGB.
func png(_ s: Shot, scale: Int) throws -> [UInt8] {
    let w = s.w * scale, h = s.h * scale
    var raw: [UInt8] = []
    raw.reserveCapacity(h * (1 + w * 3))
    for y in 0..<s.h {
        var row: [UInt8] = [0] // the filter: none
        row.reserveCapacity(1 + w * 3)
        for x in 0..<s.w {
            let rgb = s.color(x, y)
            let r = UInt8(rgb >> 16), g = UInt8(truncatingIfNeeded: rgb >> 8), b = UInt8(truncatingIfNeeded: rgb)
            for _ in 0..<scale { row.append(r); row.append(g); row.append(b) }
        }
        for _ in 0..<scale { raw += row }
    }
    func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let tagged = Array(type.utf8) + body
        return be32(UInt32(body.count)) + tagged + be32(crc32(tagged))
    }
    return [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]
        + chunk("IHDR", be32(UInt32(w)) + be32(UInt32(h)) + [8, 2, 0, 0, 0])
        + chunk("sRGB", [0]) + chunk("IDAT", try zlibStream(raw)) + chunk("IEND", [])
}

// ImageIO accepts the framebuffer's associated RGBA half words directly.
func tiff(_ s: Shot) throws -> [UInt8] {
    guard s.format == .rgba16Float else {
        throw Failure("HDR capture is unavailable for a framebuffer-only source")
    }
    let flags: CGBitmapInfo = [.floatComponents, .byteOrder16Little,
                                CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)]
    let out = NSMutableData()
    guard let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3),
          let provider = CGDataProvider(data: Data(s.pixels) as CFData),
          let image = CGImage(width: s.w, height: s.h, bitsPerComponent: 16, bitsPerPixel: 64,
                              bytesPerRow: s.w * 8, space: space, bitmapInfo: flags, provider: provider,
                              decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let dest = CGImageDestinationCreateWithData(out, "public.tiff" as CFString, 1, nil)
    else { throw Failure("could not create an RGBA16Float TIFF") }
    let options: [CFString: Any] = [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]]
    CGImageDestinationAddImage(dest, image, options as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw Failure("could not encode the RGBA16Float TIFF") }
    return [UInt8](out as Data)
}

func isTIFF(_ path: String) -> Bool {
    let ext = (path as NSString).pathExtension.lowercased()
    return ext == "tif" || ext == "tiff"
}

// The pictures' directory: the repository's, a path relative to it, or by
// itself the profile's.
let shots = standalone ? home + "/shots" : "_build/shots"

// Where garden shot keeps a picture it was given no file for:
// <shots>/<instance>-<the Mac's time>-<frame>[-x-y-wxh].png. The time
// is in it since a frame's number starts over with every boot, and the
// rectangle since two of one frame may be taken within a second.
func shotPath(_ instance: String, _ s: Shot) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyyMMdd-HHmmss"
    let whole = s.x == 0 && s.y == 0 && s.w == s.displayW && s.h == s.displayH
    return "\(shots)/\(instance)-\(f.string(from: Date()))-\(s.frame)" + (whole ? "" : "-\(s.x)-\(s.y)-\(s.w)x\(s.h)") + ".png"
}

// The file of a picture an agent asked to be kept under a name of its
// own. A TIFF extension requests native samples. PNG is the default.
func savedShotPath(_ name: String) throws -> String {
    let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    if name.isEmpty || name.count > 64 || name.hasPrefix(".") || !name.allSatisfy({ allowed.contains($0) }) {
        throw Failure("save requires 1 to 64 letters, digits, periods, underscores or hyphens. The first character must be a letter, digit, underscore or hyphen.")
    }
    return "\(shots)/" + (isTIFF(name) || name.lowercased().hasSuffix(".png") ? name : name + ".png")
}

func writeShot(_ path: String, _ shot: Shot) throws {
    let bytes = try isTIFF(path) ? tiff(shot) : png(shot, scale: 1)
    let url = URL(fileURLWithPath: path)
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(bytes).write(to: url, options: .atomic)
    } catch {
        throw Failure("cannot write \(path): \(error.localizedDescription)")
    }
}

// ---- The text ---------------------------------------------------------------

// A text shot at most: what can be read as text, and what a legend of one
// character a colour can name.
let textShotPixels = 6400, textShotW = 200, textShotH = 100
let textShotMarks = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

// Why a rectangle of w by h is not one for a text shot, or nil. picture is
// what the refusal sends its reader to: garden shot from a shell,
// garden_screenshot for an agent. The sides are checked before they are
// multiplied: they are whatever was typed.
func textShotRefusal(_ w: Int, _ h: Int, picture: String) -> String? {
    if w >= 1 && h >= 1 && w <= textShotW && h <= textShotH && w * h <= textShotPixels { return nil }
    return "a text shot shows 8-bit sRGB preview values for a rectangle 1 to \(textShotW) wide, 1 to \(textShotH) high and "
        + "at most \(textShotPixels) pixels, and this is \(w) by \(h). Look at the picture first (\(picture), which takes a rectangle), "
        + "then take the part in doubt"
}

// One character a pixel: "_" white, "#" black, and a letter or digit for
// each other colour in the order they are met, with the legend after. Each
// row begins with its y on the display. Above the rows a ruler: a "|" over
// every column whose x is a multiple of ten, and that x over it where
// there is room, so that a column's x and a run's length are read off and
// not counted from the left.
func textShot(_ s: Shot, picture: String) throws -> [String] {
    if let no = textShotRefusal(s.w, s.h, picture: picture) { throw Failure(no) }
    var marks: [UInt32: Character] = [0xffffff: "_", 0x000000: "#"]
    var order: [UInt32] = []
    var numbers = [Character](repeating: " ", count: s.w), ticks = [Character](repeating: " ", count: s.w)
    var free = 0 // the first column a number may begin in
    for col in 0..<s.w where (s.x + col) % 10 == 0 {
        ticks[col] = "|"
        let digits = Array(String(s.x + col))
        if col >= free && col + digits.count <= s.w {
            numbers.replaceSubrange(col..<col + digits.count, with: digits)
            free = col + digits.count + 1
        }
    }
    var lines = ["frame \(s.frame)\(s.behind); \(s.w) by \(s.h) at x \(s.x), y \(s.y); a \"|\" is over each x that is a multiple of ten",
                 "    x " + String(numbers), "      " + String(ticks)]
    for y in 0..<s.h {
        var row = ""
        for x in 0..<s.w {
            let c = s.color(x, y)
            if marks[c] == nil {
                if order.count == textShotMarks.count {
                    throw Failure("the rectangle has more than \(textShotMarks.count) colours besides white and black, too many for a legend: "
                        + "it is a picture, a gradient or smoothed text. Look at it with \(picture), or take a smaller rectangle")
                }
                marks[c] = textShotMarks[order.count]
                order.append(c)
            }
            row.append(marks[c]!)
        }
        lines.append(String(format: "%5d ", s.y + y) + row)
    }
    let legend = order.map { "\(marks[$0]!)=" + String(format: "%06X", $0) }
    lines.append((["_=FFFFFF", "#=000000"] + legend).joined(separator: " "))
    return lines
}
