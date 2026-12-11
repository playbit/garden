-- tests/home-latin.py compares these face choices and UTF-8 clusters to HarfBuzz.
fn main = {
  use std.text
  var fonts = text.Fonts { }
  let accents = text.fallback "ÀÀ" 0 (ref fonts)
  assert accents.glyphs.len == 2
  for g in accents.glyphs { assert g.font == text.Inter && g.id == 4 }
  assert accents.glyphs[0].advance == 1443 && accents.glyphs[1].advance == 1413
  let line = text.fallback "A©︎ ©️ 👍🏽 👩‍💻 1️⃣ 🇸🇪 🇪🇨Z" 0 (ref fonts)
  for g in line.glyphs {
    print "mixed glyph " (if g.font == text.ColorEmoji then 1 else 0) " " g.id " " g.cluster " " g.pen " " g.advance "\n"
  }
  if text.cjk.ready () then {
    var japanese = text.Fonts { }
    push japanese.order text.Cjk
    let ascii = text.fallback "A" 0 (ref japanese)
    assert ascii.glyphs.len == 1 && ascii.glyphs[0].font == text.Cjk
    let mixed = text.fallback "A日" 0 (ref japanese)
    assert mixed.glyphs.len == 2 && mixed.glyphs[0].font == text.Cjk && mixed.glyphs[1].font == text.Cjk
    let pair = text.fallback "ГД" 0 (ref japanese)
    assert pair.glyphs.len == 2 && pair.glyphs[0].advance == 892 && pair.glyphs[1].advance == 1458
  }
  let sample = text.fallback sys.ui_gallery.FONT_SAMPLE (std.ui.latin.medium ()) (ref fonts)
  for g in sample.glyphs {
    print "fallback " (if g.font == text.ColorEmoji then 1 else if g.font == text.Cjk then 2 else 0) " " g.id " " g.cluster " " g.advance " " g.dx " " g.dy "\n"
  }
}
