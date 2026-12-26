-- tests.home_look: Home's colors as they derive from a palette. The
-- built-in one gives these exact values before the program's first
-- statement. Others keep text, buttons and marks readable.
--   ./run.sh incognito=1 _build/tests/home_look.g.bin
-- run: home_look: ok
fn main = {
  use sys.home.look
  let c = look.colors
  is "window" c.window 0x3C003C003C003C00
  is "chrome" c.chrome 0x3C003AB63AB63AB6
  is "well" c.well 0x3C003B1A3B1A3B1A
  is "browser" c.browser 0x3C003B943B713B5F
  is "titlebar" c.titlebar 0x3C0038C738C738C7
  is "text" c.text 0x3C00000000000000
  is "soft" c.soft 0x3C002AC42AC42AC4
  is "quiet" c.quiet 0x3C00305730573057
  is "faint" c.faint 0x3C0033A133A133A1
  is "prose" c.prose 0x3A66000000000000
  is "button" c.button 0x3C00398D398D398D
  is "selected" c.selected 0x3C0038AC38AC38AC
  is "path" c.path 0x3C0039C939C939C9
  is "hover" c.hover 0x2E66000000000000
  is "pressed" c.pressed 0x34CD000000000000
  is "skypressed" c.skypressed 0x34CD000000000000
  is "grip" c.grip 0x3266000000000000
  is "rule" c.rule 0x3C0039C939C939C9
  is "chromerule" c.chromerule 0x3C0038AC38AC38AC
  is "outline" c.outline 0x34CD000000000000
  is "veil" c.veil 0x39403AB63AB63AB6
  is "accent" c.accent 0x3C0029C929C929C9
  is "strong" c.strong 0x3C00000000000000
  is "accenttext" c.accenttext 0x3C003C003C003C00
  is "desktop" c.desktop 0x3C003A1639E7399C
  is "title" c.title 0x3C002C442B9E2A2A
  is "dimtitle" c.dimtitle 0x3C00366F36053565
  is "sky" c.sky 0x3C00365935523411
  is "skytext" c.skytext 0x3C003C003C003C00
  is "skyfill" c.skyfill 0x32663C003C003C00
  is "skyrow" c.skyrow 0x31003C003C003C00
  is "clock" c.clock 0x35E63C003B2C39E7
  is "highlight" c.highlight 0x3C003C00389F0000
  is "removed" c.removed 0x3C003AA03AA03C00
  is "added" c.added 0x3C003AD03BA039F0
  assert !look.light c.text && look.light c.accenttext && !look.light c.title && look.light c.skytext
  var p = look.Palette { window = 0x1E1E1E, text = 0xF0F0F0, accent = 0x2F6FD0, desktop = 0x101418, title = 0xC8CDD2, sky = 0x26323C, highlight = 0x00C8FF }
  reads p
  p.accent = 0xFFD400
  reads p
  p.accent = 0x3C3C3C
  reads p
  p.window = 0xFFFFFF
  p.text = 0x000000
  reads p
  p.accent = 0xFFD400
  reads p
  p.accent = 0xE0E0E0
  reads p
  p.window = 0x1E1E1E
  p.text = 0xF0F0F0
  p.desktop = 0xDADFE2
  p.title = 0x3E4549
  reads p
  p.window = 0xFFFFFF
  p.text = 0x808080
  icons p
  p.window = 0x000000
  icons p
  p.accent = 0x202020
  icons p
  p = look.Palette { window = 0x1E1E1E, text = 0xF0F0F0, accent = 0x2F6FD0, desktop = 0x101418, title = 0xC8CDD2, highlight = 0x00C8FF }
  skies p
  p.window = 0xFFFFFF
  p.text = 0x8A8A8A
  skies p
  p.text = 0x000000
  skies p
  p.window = 0xF5F0E6
  p.text = 0x3C3C3C
  p.sky = 0x000000
  assert (look.derive p).clock >> 48 == 0x3C00
  look.colors = look.derive (look.builtin ())
  print "home_look: ok\n"
}

-- Skyview's clock can be read on any sky, and so can its other words as
-- far as the window's and the text's colors go. The last palette in main
-- had a contrast of 1.5 on screen while this was reckoned in linear light.
fn skies given sys.home.look.Palette = {
  var p = given
  for r in 0..6 {
    for g in 0..6 {
      for b in 0..6 {
        use sys.home.look
        p.sky = u32 (r * 51) << 16 | u32 (g * 51) << 8 | u32 (b * 51)
        let c = look.derive p
        let glass = look.mix p.window p.text 0xDFF3FF
        let under = if c.clock == look.opaque glass then glass else look.mix glass p.sky 0x5E5E5E
        assert look.contrast c.text (look.opaque under) >= 3
        assert look.contrast c.skytext c.sky >= 2 || look.contrast c.skytext c.sky >= look.contrast c.text c.sky && look.contrast c.skytext c.sky >= look.contrast c.window c.sky
      }
    }
  }
}

-- An icon beside text or on an accent stands out from what it is on.
fn icons p sys.home.look.Palette = {
  use sys.home.look
  look.colors = look.derive p
  let c = look.colors
  assert look.contrast c.text c.window >= 3
  assert look.contrast (drawn c.text) c.window >= 3
  assert look.contrast (drawn c.accenttext) c.accent >= 3
}

fn drawn ink u64 -> u64 = {
  use sys.home.look
  look.opaque (if look.white ink (look.ground ink) then 0xFFFFFF else 0)
}

fn is name str, got u64, want u64 = if got != want then {
  print "home_look: " name " is " got ", not " want "\n"
  panic "a built-in color changed"
}

-- Light text reads on the first of the accents given to each window and
-- dark text on the second, whichever of the two the palette has.
fn reads p sys.home.look.Palette = {
  use sys.home.look
  let c = look.derive p
  assert look.light c.text != look.light c.window && look.light c.title != look.light c.desktop
  assert look.light c.accenttext != look.light c.accent
  assert look.contrast c.accenttext c.accent >= 4 && look.contrast c.accenttext c.strong >= 4
  assert look.contrast c.strong c.window >= 1.6
  assert look.contrast c.text c.window >= 4.5 && look.contrast c.quiet c.window >= 4.5
  assert look.contrast c.text c.chrome >= 4.5 && look.contrast c.text c.selected >= 4.5
  assert look.contrast c.text c.removed >= 4.5 && look.contrast c.text c.added >= 4.5
  assert look.light c.grip != look.light c.desktop && look.light c.pressed != look.light c.desktop
  assert look.contrast c.skytext c.sky >= 2 && look.contrast c.removed c.window >= 1.05 && look.contrast c.added c.window >= 1.05
  assert look.light c.skypressed != look.light c.sky
}
