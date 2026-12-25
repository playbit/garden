-- Two desktops share one filesystem. Each draws itself with its own
-- Appearance document, and both can open the same themes. A theme only
-- reaches a desktop that uses it, and later edits to it stay out.
-- run: home_appearance: ok
type Desk = rec steps wchan Step

type Kind = enum#u32 Look#0 | Paint#1 | Save#2 | Use#3 | Copy#4 | Open#5 | Pick#6 | Discard#7 | Renew#8 | Hears#9

type Step = rec
  what Kind,
  at_color int,
  value u32,
  name buffer 40 byte,
  reply wchan Shown

-- What the desktop is drawn in, what its page shows and how that stands.
type Shown = rec
  worn u64,
  page sys.home.look.Palette,
  subject sys.home.appearance.Subject,
  problem sys.home.appearance.Problem,
  line int,
  changed bool,
  failure std.fs.Status,
  status std.fs.Status,
  file int,
  themes int

fn hear = {
  use sys.home.appearance
  select {
    recv appearance.sheets[0].link.answers state => appearance.answered appearance.OURS state
    recv appearance.sheets[1].link.answers state => appearance.answered appearance.THEME state
  }
}

fn busy -> bool = sys.home.appearance.sheets[0].link.busy || sys.home.appearance.sheets[1].link.busy

fn theme_file wanted str -> int = {
  let now = ref sys.home.appearance.sheets[1].link.now
  for i in 0..now.shelf.len {
    if std.ap.equal now.shelf[i].name wanted then return now.shelf[i].file
  }
  0
}

-- The page's state and the production document cells, without a window.
fn desktop tx wchan std.fs.Attach, steps rchan Step = {
  use sys.home.appearance sys.home sys.home.document std.fs
  let first = document.begin (ref appearance.sheets[0].link) fs.Root { clone tx } ""
  let second = document.begin (ref appearance.sheets[1].link) fs.Root { tx } appearance.FOLDER
  let _ = try spawn cell document.main "appearance" first
  let _ = try spawn cell document.main "theme" second
  while busy () { hear () }
  for step in steps {
    match step.what {
      Look => document.reread (ref appearance.sheets[1].link)
      Paint => appearance.change step.at_color step.value
      Save => appearance.save ()
      Use => appearance.use_shown ()
      Copy => {
        appearance.name = step.name
        appearance.duplicate ()
      }
      Open => appearance.open (theme_file step.name)
      Pick => appearance.subject = if step.value == 0 then appearance.Desktop else appearance.Builtin
      Discard => appearance.discard ()
      Renew => appearance.renew document.Save
      Hears => while appearance.color (appearance.viewed ()) step.at_color != step.value && (appearance.sheet ()).problem == appearance.Fine && (appearance.sheet ()).link.now.status == fs.Ok {
        hear ()
      }
    }
    while busy () { hear () }
    let s = appearance.sheet ()
    try send step.reply Shown { home.look.colors.window, appearance.viewed (), appearance.subject, s.problem, s.line, s.changed != 0, s.link.failure, s.link.now.status, s.link.now.file.file, appearance.sheets[1].link.now.shelf.len }
  }
}

fn tell desk ref Desk, what Kind, at_color int, value u32, name str -> Shown = {
  let reply, shown = channel Shown 1
  var step = Step { what = what, at_color = at_color, value = value, reply = reply }
  for c in name { push step.name c }
  assert send desk.steps step
  try recv shown
}

fn worn shown Shown, window u32 -> bool = shown.worn == sys.home.look.opaque window

fn refuses text str, problem sys.home.appearance.Problem, line int = {
  let p = sys.home.appearance.parse text
  assert p.problem == problem && p.line == line
}

-- What someone sent is tried, and what is no document changes nothing.
fn formats = {
  use sys.home.appearance sys.home sys.home.look std.ap
  assert appearance.same (appearance.parse "").palette (look.builtin ())
  assert appearance.same (appearance.parse "# only a note\n\n").palette (look.builtin ())
  let p = appearance.parse "# Evening\n\twindow=#1e1E1e \nhighlight = #FFFFFF"
  assert p.problem == appearance.Fine && p.palette.window == 0x1E1E1E && p.palette.highlight == 0xFFFFFF && p.palette.text == 0
  refuses "windows = #000000\n" appearance.Unknown 1
  refuses "window #000000\n" appearance.Unknown 1
  refuses "= #000000\n" appearance.Unknown 1
  refuses "{\"window\": \"#000000\"}\n" appearance.Unknown 1
  refuses "\nwindow = 000000\n" appearance.Number 2
  refuses "window = #00000\n" appearance.Number 1
  refuses "window = #0000000\n" appearance.Number 1
  refuses "window = #00000g\n" appearance.Number 1
  refuses "window =\n" appearance.Number 1
  refuses "sky = #000000\nsky = #000000\n" appearance.Repeated 2
  var q = p.palette
  q.window = 0xABCDEF
  q.sky = 0x010203
  assert ap.equal (appearance.compose "# mine\n  window = #000000 \n# end" q 33) "# mine\n  window = #ABCDEF \n# end\nsky = #010203\n"
  assert ap.equal (appearance.compose "window = black\n" q 1) "window = #ABCDEF\n"
  let whole = appearance.compose "" q appearance.EVERY
  assert appearance.same (appearance.parse whole).palette q
  var full = buffer home.document.LIMIT byte
  for c in "window = #000000\n#" { push full c }
  while full.len < home.document.LIMIT { push full 45 }
  assert (appearance.compose full q 1).len == home.document.LIMIT && (appearance.compose full q 32).len == 0
  assert !appearance.take "#8A9CA9" && !appearance.take "8A9CA9" && !appearance.take "window = #1E1E1E\nsky = blue\n"
  assert appearance.sheets[0].changed == 0 && appearance.take whole && appearance.same (appearance.viewed ()) q
  assert appearance.take "# Evening\nwindow = #1E1E1E\n" && (appearance.viewed ()).sky == (look.builtin ()).sky
  assert appearance.same (appearance.parse (appearance.whole ())).palette (appearance.viewed ())
  appearance.discard ()
}

fn main tx wchan std.fs.Attach = {
  formats ()
  print "home_appearance: format accepts notes, refuses the rest, keeps other bytes\n"
  var root = std.fs.Root { clone tx }
  var s = fs_client.connected (ref root)
  let first, a = channel Step
  let second, b = channel Step
  let _ = try spawn cell desktop "first" (clone tx) a
  let _ = try spawn cell desktop "second" (clone tx) b
  var one = Desk { first }
  var two = Desk { second }
  if (tell (ref one) Pick 0 0 "").file == 0 then {
    own (ref s) (ref one) (ref two)
    themes (ref s) (ref one) (ref two)
    failures (ref s) (ref one) (ref two)
  }
  assert worn (tell (ref one) Pick 0 0 "") 0xEEEEFF && worn (tell (ref two) Pick 0 0 "") 0x202428
  print "home_appearance: each desktop reopened its own colors\n"
  print "home_appearance: ok\n"
}

fn own s ref std.fs.Session, one ref Desk, two ref Desk = {
  let tried = tell one Paint 0 0xEEEEFF ""
  assert tried.changed && tried.page.window == 0xEEEEFF && worn tried 0xFFFFFF
  let made = tell one Save 0 0 ""
  assert !made.changed && made.failure == std.fs.Ok && made.file > 0 && worn made 0xEEEEFF
  home_clock.holds s made.file "window = #EEEEFF\n"
  assert worn (tell two Pick 0 0 "") 0xFFFFFF
  print "home_appearance: colors are tried, then saved for one desktop\n"
  let _ = tell one Paint 2 0x2F6FD0 ""
  home_clock.put s made.file "# Mine\nwindow = #EEEEFF\nsky = #7F8FA0\n"
  let refused = tell one Save 0 0 ""
  assert refused.failure == std.fs.Conflict && refused.changed && refused.page.sky == 0x7F8FA0 && refused.page.accent == 0x2F6FD0
  let merged = tell one Save 0 0 ""
  assert merged.failure == std.fs.Ok && !merged.changed
  home_clock.holds s made.file "# Mine\nwindow = #EEEEFF\nsky = #7F8FA0\naccent = #2F6FD0\n"
  print "home_appearance: a stale save was refused, then kept both changes\n"
}

fn themes s ref std.fs.Session, one ref Desk, two ref Desk = {
  use std.fs
  let mine = (tell one Pick 0 0 "").file
  let _ = tell one Paint 0 0x202428 ""
  let _ = tell one Paint 1 0xF0F0F0 ""
  let evening = tell one Copy 0 0 "Evening"
  assert evening.subject == sys.home.appearance.Theme && evening.failure == fs.Ok && !evening.changed && evening.themes == 1
  assert evening.page.window == 0x202428 && evening.page.sky == 0x7F8FA0 && worn evening 0xEEEEFF
  let kept = tell one Pick 0 0 ""
  assert !kept.changed && kept.file == mine && kept.page.window == 0xEEEEFF
  let _ = tell two Look 0 0 ""
  let opened = tell two Open 0 0 "Evening"
  assert opened.file == evening.file && opened.page.window == 0x202428 && worn opened 0xFFFFFF
  assert worn (tell two Use 0 0 "") 0x202428
  let taken = tell two Pick 0 0 ""
  assert taken.file != mine && taken.file != evening.file && taken.page.text == 0xF0F0F0 && !taken.changed
  print "home_appearance: a copy was named, opened by another desktop and used\n"
  let _ = tell one Open 0 0 "Evening"
  let _ = tell two Open 0 0 "Evening"
  let _ = tell one Paint 2 0xFFD400 ""
  assert (tell one Save 0 0 "").failure == fs.Ok
  assert (tell two Hears 2 0xFFD400 "").page.accent == 0xFFD400
  assert (tell two Pick 0 0 "").page.accent == 0x2F6FD0
  print "home_appearance: later edits to a theme were shown and changed no desktop\n"
  let _ = tell two Open 0 0 "Evening"
  let _ = tell two Paint 6 0x00FF00 ""
  let _ = tell one Paint 5 0x26323C ""
  assert (tell one Save 0 0 "").failure == fs.Ok
  let late = tell two Save 0 0 ""
  assert late.failure == fs.Conflict && late.changed && late.page.sky == 0x26323C
  let both = tell two Save 0 0 ""
  assert both.failure == fs.Ok && both.page.sky == 0x26323C && both.page.highlight == 0x00FF00
  print "home_appearance: two people changed one theme and both colors stayed\n"
}

fn failures s ref std.fs.Session, one ref Desk, two ref Desk = {
  use std.fs sys.home.appearance
  let _ = tell one Hears 6 0x00FF00 ""
  let _ = tell one Paint 1 0x202428 ""
  assert (tell one Save 0 0 "").failure == fs.Ok
  let unread = tell one Use 0 0 ""
  assert worn unread 0xEEEEFF && unread.subject == appearance.Theme
  let own_file = (tell two Pick 0 0 "").file
  home_clock.put s own_file "window = blue\n"
  let bad = tell two Hears 0 0 ""
  assert bad.problem == appearance.Number && bad.line == 1 && worn bad 0x202428 && bad.page.window == 0x202428
  assert (tell two Paint 3 0x101418 "").changed
  assert (tell two Save 0 0 "").failure == fs.Conflict
  home_clock.holds s own_file "window = blue\n"
  let _ = tell two Discard 0 0 ""
  home_clock.put s own_file "window = #000000\n"
  while (tell two Look 0 0 "").problem != appearance.Faint { yield () }
  assert worn (tell two Look 0 0 "") 0x202428
  let replaced = tell two Renew 0 0 ""
  assert replaced.problem == appearance.Fine && replaced.failure == fs.Ok && replaced.file == own_file && replaced.page.text == 0xF0F0F0
  print "home_appearance: unusable colors changed no desktop and were replaced on request\n"
  let file = fs.lookup s (tell two Open 0 0 "Evening").file
  assert (fs.delete s file.file (std.session.request ())).status == fs.Ok
  fs_namespace.release s file.file
  let gone = tell two Hears 0 0 ""
  assert gone.status == fs.Missing && gone.page.highlight == 0x00FF00 && worn gone 0x202428
  let again = tell two Copy 0 0 "Evening"
  assert again.status == fs.Ok && again.failure == fs.Ok && again.page.highlight == 0x00FF00 && again.themes == 1
  print "home_appearance: a removed theme could be made again from its last colors\n"
}
