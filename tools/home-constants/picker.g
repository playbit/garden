-- Drive the page's actions. Inspect the bytes it would hand to the
-- document cell. The observation run covers actual filesystem writes.
const BEFORE str = "-- mine\nconst HIGHLIGHT u32 = ACCENT\nconst ACCENT u32 = 42  -- keep\n"

const EDIT str = "-- mine\nconst HIGHLIGHT u32 = ACCENT\nconst ACCENT u32 = 0xFFD400  -- keep\n"
const REPLACE str = "-- mine\nconst HIGHLIGHT u32 = 0xABCDEF\nconst ACCENT u32 = 0xFFD400  -- keep\n"

fn state revision int, text str -> sys.home.document.State = {
  var result = sys.home.document.State { edition = revision, file = std.fs.FileRef { file = 9 } }
  for c in text { push result.text c }
  result
}

fn main = {
  use sys.home.appearance sys.home sys.home.look std.ap
  appearance.reset ()
  let theme, requests = channel home.document.Ask 1
  let own, applying = channel home.document.Ask 1
  appearance.sheets[appearance.OURS].link.asks = Some own
  appearance.subject = appearance.Theme
  let s = appearance.sheet ()
  s.link.asks = Some theme
  appearance.answered appearance.THEME (Some (state 1 BEFORE))
  assert s.source.expressions == 64 && s.source.targets[6] == 2
  assert s.palette.accent == 42 && s.palette.highlight == 42
  appearance.change 6 0xABCDEF
  assert s.changed == 0
  appearance.change s.source.targets[6] 0xFFD400
  let p = appearance.viewed ()
  assert p.highlight == 0xFFD400 && p.accent == p.highlight
  assert s.changed == 4 && look.colors.accent != look.opaque p.accent
  appearance.save ()
  assert s.link.busy
  let first = try recv requests
  assert first.base == 1 && ap.equal first.text EDIT
  appearance.answered appearance.THEME (Some (state 2 EDIT))
  assert s.changed == 0 && s.palette.highlight == p.highlight
  print "picker: followed HIGHLIGHT to ACCENT, both changed, only the literal was written\n"
  appearance.use_shown ()
  assert appearance.sheets[appearance.OURS].link.busy
  let transferred = try recv applying
  let all = appearance.parse transferred.text
  assert all.problem == appearance.Fine && all.expressions == 0 && appearance.same all.palette p
  for pos in all.places { assert pos > 0 }
  appearance.answered appearance.OURS (Some (state 1 transferred.text))
  assert look.colors.accent == look.opaque p.accent && look.colors.highlight == look.opaque p.highlight
  print "picker: applied all seven literals, including five defaults\n"
  appearance.replace 6
  appearance.change 6 0xABCDEF
  assert (appearance.viewed ()).highlight == 0xABCDEF && (appearance.viewed ()).accent == p.accent
  appearance.save ()
  assert s.link.busy
  let last = try recv requests
  assert last.base == 2 && ap.equal last.text REPLACE
  appearance.answered appearance.THEME (Some (state 3 REPLACE))
  assert look.colors.highlight == look.opaque p.highlight
  appearance.change 2 0x2F6FD0
  assert (appearance.viewed ()).highlight == 0xABCDEF
  appearance.discard ()
  print "picker: explicitly replaced the reference, independent theme and desktop\n"
  appearance.change 6 0x001122
  var news = state 4 EDIT
  news.news = true
  appearance.answered appearance.THEME (Some news)
  appearance.save ()
  assert s.blocked && s.changed == 64 && !s.link.busy && s.link.failure == std.fs.Conflict
  appearance.discard ()
  assert (appearance.viewed ()).highlight == 0xFFD400
  print "picker: new reference under a literal draft protected\n"
  print "picker: ok\n"
}
