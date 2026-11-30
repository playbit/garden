-- tests/home-latin.py compares these face choices and UTF-8 clusters to HarfBuzz.
fn main = {
  var font = std.text.noto.open sys.home.NOTO_EMOJI
  let line = std.text.mixed "A©︎ ©️ 👍🏽 👩‍💻 1️⃣ 🇸🇪 🇪🇨Z" 0 (ref font)
  for g in line.glyphs {
    print "mixed glyph " (if g.emoji then 1 else 0) " " g.id " " g.cluster " " g.pen " " g.advance "\n"
  }
}
