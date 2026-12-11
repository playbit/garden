-- tests/home-latin.py compares these face choices and UTF-8 clusters to HarfBuzz.
fn main = {
  use std.text
  var fonts = text.Fonts { }
  let line = text.fallback "A©︎ ©️ 👍🏽 👩‍💻 1️⃣ 🇸🇪 🇪🇨Z" 0 (ref fonts)
  for g in line.glyphs {
    print "mixed glyph " (if g.font == text.ColorEmoji then 1 else 0) " " g.id " " g.cluster " " g.pen " " g.advance "\n"
  }
  let sample = text.fallback sys.ui_gallery.FONT_SAMPLE (std.ui.latin.medium ()) (ref fonts)
  for g in sample.glyphs {
    print "fallback " (if g.font == text.ColorEmoji then 1 else if g.font == text.Cjk then 2 else 0) " " g.id " " g.cluster " " g.advance " " g.dx " " g.dy "\n"
  }
}
