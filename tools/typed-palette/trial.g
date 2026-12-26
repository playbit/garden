-- The same headless display in every build.
const OFFSET_MINUTES int = -8 * 60

fn reviewed -> sys.home.look.Palette = sys.home.look.Palette { window = 0x1E1E1E, text = 0xF0F0F0, accent = 0x2F6FD0, desktop = 0x101418, title = 0xC8CDD2, sky = 0x26323C, highlight = 0x00C8FF }

fn accept p sys.home.look.Palette -> bool = {
  for i in 0..7 {
    if sys.home.appearance.color p i > 0xffffff then return false
  }
  sys.home.appearance.legible p
}

fn show p sys.home.look.Palette = {
  print "display " OFFSET_MINUTES " " p.window " " p.text " " p.accent " " p.desktop " " p.title " " p.sky " " p.highlight "\n"
}

fn baseline = {
  let p = reviewed ()
  assert accept p
  print "ready_ticks " (cpuTicks ()) "\n"
  show p
}
