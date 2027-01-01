-- tests.blend_modes: the mode numbers of the group compositing shader,
-- src/std/paint/blend.wgsl, which std.paint.BLEND names, against the
-- tags of std.scene.Blend, with no window or GPU. A line of the shader
-- that treats a mode by its number, a case of overlap's switch or a
-- test of mode == in blendOver, names that mode in a comment at its
-- end. Each name must be the variant whose tag is that number, and each
-- variant but Normal, the shader's default, must be named. So the
-- comments stay true, and a disagreement is told by its line and its
-- modes. That each mode blends as it should, tests.scene_scopes checks
-- in pixels, which takes a GPU. The tags are found by decoding each
-- number below TAGS. Exits 1 after saying every disagreement, 0 when
-- there is none.
-- run: blend_modes: 17 lines of blend.wgsl name the modes of std.scene.Blend beside their numbers, 18 tags, Normal the default
-- run: blend_modes: ok

-- The numbers looked at for a tag of std.scene.Blend.
const TAGS int = 1024

-- A mode the shader treats by its number: on which line, and the name
-- the comment there gives it.
type Named = rec number int, name str, line int

fn main = {
  let shader = std.paint.BLEND
  var named = buffer Named
  var wrong = 0
  var pos = 0
  var line = 0
  while pos < shader.len {
    var stop = pos
    while stop < shader.len && shader[stop] != 10 { stop = stop + 1 }
    line = line + 1
    let text = shader[pos..stop]
    let n = modenumber text
    if n >= 0 then {
      let start, finish = comment text
      if finish == start then {
        print "blend_modes: FAILED: line " line " of blend.wgsl treats mode " n " and names no mode beside it\n"
        wrong = wrong + 1
      } else push named Named { n, shader[pos + start..pos + finish], line }
    }
    pos = stop + 1
  }
  for k in 0..named.len {
    let m = named[k]
    var bytes = arr 4 byte
    store bytes 0 (u32 m.number)
    if let b = decode std.scene.Blend bytes then {
      if !same (name b) m.name then {
        print "blend_modes: FAILED: line " m.line " of blend.wgsl names " m.name " beside " m.number ", which is the tag of " (name b) "\n"
        wrong = wrong + 1
      }
    } else {
      print "blend_modes: FAILED: line " m.line " of blend.wgsl names " m.name " beside " m.number ", which is no tag of std.scene.Blend\n"
      wrong = wrong + 1
    }
  }
  var tags = 0
  for n in 0..TAGS {
    var bytes = arr 4 byte
    store bytes 0 (u32 n)
    if let b = decode std.scene.Blend bytes then {
      tags = tags + 1
      var found = 0
      for k in 0..named.len { if named[k].number == n then found = found + 1 }
      if found == 0 && b != std.scene.Normal then {
        print "blend_modes: FAILED: " (name b) ", tag " n " of std.scene.Blend, is named on no line of blend.wgsl\n"
        wrong = wrong + 1
      }
    }
  }
  if wrong != 0 then {
    print "blend_modes: FAILED: " wrong " disagreements between blend.wgsl and std.scene.Blend\n"
    exit 1
  }
  print "blend_modes: " named.len " lines of blend.wgsl name the modes of std.scene.Blend beside their numbers, " tags " tags, Normal the default\n"
  print "blend_modes: ok\n"
  exit 0
}

-- The mode number a line of the shader treats, after case or mode ==
-- and before u, or -1.
fn modenumber text str -> int = {
  let c = after text "case "
  if c >= 0 then return number text c
  let m = after text "mode == "
  if m >= 0 then return number text m
  -1
}

-- Where in text the first word ends, or -1.
fn after text str, word str -> int = {
  if word.len > text.len then return -1
  let last = text.len - word.len
  for i in 0..last + 1 { if same text[i..i + word.len] word then return i + word.len }
  -1
}

-- The decimal number at start in text, which a u ends, or -1.
fn number text str, start int -> int = {
  var n = 0
  var i = start
  while i < text.len && text[i] >= 48 && text[i] <= 57 {
    n = n * 10 + (int text[i] - 48)
    i = i + 1
  }
  if i == start || i >= text.len || text[i] != 117 then return -1
  n
}

-- Where the name in a line's comment, after its //, starts and ends:
-- the same place for none.
fn comment text str -> int, int = {
  let start = after text "// "
  if start < 0 then return 0, 0
  var finish = start
  while finish < text.len && letter text[finish] { finish = finish + 1 }
  start, finish
}

fn letter c byte -> bool = c >= 65 && c <= 90 || c >= 97 && c <= 122

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- The variant's name as it is written in std.scene.
fn name b std.scene.Blend -> str = match b {
  std.scene.Normal => "Normal"
  std.scene.Darken => "Darken"
  std.scene.Multiply => "Multiply"
  std.scene.PlusDarker => "PlusDarker"
  std.scene.ColorBurn => "ColorBurn"
  std.scene.Lighten => "Lighten"
  std.scene.Screen => "Screen"
  std.scene.PlusLighter => "PlusLighter"
  std.scene.ColorDodge => "ColorDodge"
  std.scene.Overlay => "Overlay"
  std.scene.SoftLight => "SoftLight"
  std.scene.HardLight => "HardLight"
  std.scene.Difference => "Difference"
  std.scene.Exclusion => "Exclusion"
  std.scene.Hue => "Hue"
  std.scene.Saturation => "Saturation"
  std.scene.Color => "Color"
  std.scene.Luminosity => "Luminosity"
}
