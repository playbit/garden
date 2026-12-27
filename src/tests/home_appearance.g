-- Two desktops share one filesystem. Each draws itself with its own
-- Appearance document, and both can open the same themes. A theme only
-- reaches a desktop that uses it, and later edits to it stay out.
type Desk = rec steps wchan Step

type Kind = enum#u32 Look#0 | Paint#1 | Save#2 | Use#3 | Copy#4 | Open#5 | Pick#6 | Discard#7 | Renew#8 | Hears#9 | Remake#10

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
  use sys.home
  select {
    recv home.document.volume.answers answer => {
      let a = try answer
      home.appearance.answered (if a.which == home.document.THEME then home.appearance.THEME else home.appearance.OURS) a
    }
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

-- This test has no source to build the program that reads an earlier
-- store. Every desktop here starts without one.
fn fresh = {
  for which in 0..sys.home.document.COUNT { sys.home.document.choices[which].read = true }
}

-- The page's state and the production documents, without a window.
fn desktop tx wchan std.fs.Attach, steps rchan Step = {
  use sys.home.appearance sys.home sys.home.document std.fs
  appearance.reset ()
  fresh ()
  document.start fs.Root { tx }
  document.begin (ref appearance.sheets[0].link) document.COLORS
  document.begin (ref appearance.sheets[1].link) document.THEME
  while busy () { hear () }
  for step in steps {
    match step.what {
      Look => document.reread (ref appearance.sheets[1].link)
      Paint => appearance.change step.at_color step.value
      Save => appearance.save ()
      Use => appearance.use_shown ()
      Copy => {
        trim appearance.name
        for c in step.name { push appearance.name c }
        appearance.duplicate ()
      }
      Open => appearance.open (theme_file step.name) step.name
      Pick => appearance.subject = if step.value == 0 then appearance.Desktop else appearance.Builtin
      Discard => appearance.discard ()
      Renew => appearance.renew document.Save
      Remake => appearance.renew document.Create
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

fn takes text str -> bool = {
  let problem, _ = sys.home.appearance.take text
  problem == sys.home.appearance.Fine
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
  assert takes whole && appearance.sheets[0].changed == 0
  appearance.sheets[0].link.open = true
  assert !takes "#8A9CA9" && !takes "8A9CA9" && !takes "# only a note\n" && !takes "window = #1E1E1E\nsky = blue\n"
  assert appearance.sheets[0].changed == 0 && takes whole && appearance.same (appearance.viewed ()) q
  assert takes "# Evening\nwindow = #1E1E1E\n" && (appearance.viewed ()).sky == (look.builtin ()).sky
  assert appearance.same (appearance.parse (appearance.whole ())).palette (appearance.viewed ())
  appearance.discard ()
  for i in 0..appearance.COLORS { appearance.change i (u32 i + 1) }
  assert appearance.sheets[0].changed == appearance.EVERY
  for i in 0..appearance.COLORS {
    appearance.change i (appearance.color appearance.sheets[0].palette i)
  }
  assert appearance.sheets[0].changed == 0
  readable 0xFFFFFF 0x000000
  readable 0x000000 0xFFFFFF
  readable 0x000000 0x4789BC
  readable 0xFFFFFF 0x7A7A7A
  appearance.wear (look.builtin ())
  late ()
  kept ()
}

-- News of the theme shown before can come after another one was asked for,
-- and so can an answer to a page that has closed since.
-- When that one is malformed, neither the page nor Replace may take the
-- old one's colors for its own.
fn late = {
  use sys.home.appearance sys.home.document sys.home.look std.fs
  let t = ref appearance.sheets[appearance.THEME]
  t.link = document.Link { which = document.THEME, open = true }
  t.link.now.file.file = 5
  t.palette.window = 0x00BB00
  appearance.open 6 "Broken"
  var before = document.State { edition = 1, file = fs.FileRef { file = 5 } }
  for c in "window = #00BB00\n" { push before.text c }
  appearance.answered appearance.THEME ({ which = document.THEME, turn = document.wants[document.THEME].turn - 1, news = true, state = Some before })
  assert appearance.same (appearance.viewed ()) (look.builtin ())
  var old = document.State { edition = 9 }
  appearance.answered appearance.THEME ({ which = document.THEME, turn = document.wants[document.THEME].turn - 1, state = Some old })
  assert t.link.busy && t.link.now.edition == 1
  var after = document.State { edition = 2, file = fs.FileRef { file = 6 } }
  for c in "window = blue\n" { push after.text c }
  appearance.answered appearance.THEME ({ which = document.THEME, turn = document.wants[document.THEME].turn, state = Some after })
  assert t.problem == appearance.Number && !t.link.busy
  assert appearance.same (appearance.viewed ()) (look.builtin ())
  document.finish (ref t.link)
  t.link = document.Link { }
  t.problem = appearance.Fine
  appearance.subject = appearance.Desktop
}

-- What the page asked its document to save.
fn written -> buffer 256 byte = {
  var text = buffer 256 byte
  let asked = try sys.home.document.wants[sys.home.document.COLORS].ask
  for c in asked.text { push text c }
  text
}

-- A document that could not be made leaves its text. A color changed back
-- or discarded since then does not return from it with the next save.
fn kept = {
  use sys.home.appearance sys.home sys.home.document
  appearance.reset ()
  let s = ref appearance.sheets[appearance.OURS]
  s.link = document.Link { which = document.COLORS, open = true, busy = true, saving = true }
  var failed = document.State { edition = 1, failure = std.fs.Full }
  for c in "# Evening\nwindow = #202428\ntext = #F0F0F0\n" { push failed.text c }
  s.draft.window = 0x202428
  s.draft.text = 0xF0F0F0
  s.changed = 3
  appearance.answered appearance.OURS ({ which = document.COLORS, turn = document.wants[document.COLORS].turn, state = Some failed })
  appearance.change 0 0xFFFFFF
  appearance.save ()
  let first = appearance.parse (written ())
  assert first.palette.window == 0xFFFFFF && first.palette.text == 0xF0F0F0
  document.finish (ref s.link)
  s.link.busy = false
  appearance.discard ()
  appearance.change 6 0x123456
  appearance.save ()
  let again = written ()
  let second = appearance.parse again
  assert second.palette.window == 0xFFFFFF && second.palette.text == 0 && second.palette.highlight == 0x123456
  assert std.ap.equal again[0..10] "# Evening\n"
  document.finish (ref s.link)
  s.link = document.Link { }
  s.changed = 0
}

-- Selected words can be read in any colors a desktop may use.
fn readable window u32, text u32 = {
  use sys.home.look
  var p = look.builtin ()
  p.window = window
  p.text = text
  assert sys.home.appearance.legible p
  sys.home.appearance.wear p
  assert look.contrast look.colors.text std.ui.latin.selected >= 2.5
}

fn says s ref std.fs.Session, id int, text str = {
  var bytes = arr 256 byte
  let file = std.fs.lookup s id
  let _, size = std.fs.read s file.file 0 bytes
  assert std.ap.equal bytes[0..size] text
  fs_namespace.release s file.file
}

-- A desktop whose new document cannot be made keeps its colors. No file
-- holds them, so the next save names all of them, not only what changed.
fn unmade s ref std.fs.Session, tx wchan std.fs.Attach = {
  use std.fs
  let steps, a = channel Step
  let _ = try spawn cell desktop "fourth" tx a
  var desk = Desk { steps }
  let _ = tell (ref desk) Paint 0 0xEEEEFF ""
  let _ = tell (ref desk) Paint 5 0x7F8FA0 ""
  let made = tell (ref desk) Save 0 0 ""
  assert made.failure == fs.Ok
  let file = fs.lookup s made.file
  assert (fs.delete s file.file (std.session.request ())).status == fs.Ok
  fs_namespace.release s file.file
  assert (tell (ref desk) Hears 6 0x00FF01 "").status == fs.Missing
  var taken = 0
  for n in 1..10 {
    var path = buffer 72 byte
    for c in sys.home.appearance.OWN { push path c }
    if n > 1 then for c in sys.home.look.num " " n { push path c }
    let spare = fs.open s path (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
    if spare.status == fs.Ok then taken = (fs.close s spare.file fs.SYNC (std.session.request ())).info.file
  }
  let failed = tell (ref desk) Remake 0 0 ""
  assert failed.failure != fs.Ok && failed.file == 0 && failed.changed && worn failed 0xEEEEFF
  let left = tell (ref desk) Discard 0 0 ""
  assert !left.changed && left.file == 0 && worn left 0xEEEEFF
  let room = fs.lookup s taken
  assert (fs.delete s room.file (std.session.request ())).status == fs.Ok
  fs_namespace.release s room.file
  let _ = tell (ref desk) Paint 6 0x123456 ""
  let saved = tell (ref desk) Save 0 0 ""
  assert saved.failure == fs.Ok && saved.file > 0 && worn saved 0xEEEEFF
  let all = "window = #EEEEFF\ntext = #000000\naccent = #3C3C3C\ndesktop = #DADFE2\ntitle = #3E4549\nsky = #7F8FA0\nhighlight = #123456\n"
  says s saved.file all
  print "home_appearance: a desktop without a file saved all of its colors\n"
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
    drafts (ref s) (ref one) (ref two)
    restarts (ref s) (clone tx)
    unmade (ref s) tx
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
  home_clock.put s taken.file "window = #EEEEFF\n"
  let raced = tell two Use 0 0 ""
  assert raced.failure == fs.Conflict && raced.changed && raced.subject == sys.home.appearance.Desktop
  assert (tell two Paint 3 0x000000 "").failure == fs.Conflict
  let _ = tell two Paint 3 0xDADFE2 ""
  assert (tell two Save 0 0 "").failure == fs.Ok
  says s taken.file "window = #202428\ntext = #F0F0F0\naccent = #FFD400\ndesktop = #DADFE2\ntitle = #3E4549\nsky = #26323C\nhighlight = #00FF00\n"
  print "home_appearance: a theme used after a conflict named the built-in colors too\n"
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
  let replaced = tell two Renew 0 0 ""
  assert replaced.problem == appearance.Fine && replaced.failure == fs.Ok && replaced.file == own_file && replaced.page.text == 0xF0F0F0
  print "home_appearance: unusable colors changed no desktop and were replaced on request\n"
  home_clock.put s own_file "# Anna's text and Ben's window\nwindow = #777777\ntext = #777777\n"
  let merged = tell two Hears 0 0x777777 ""
  assert merged.problem == appearance.Fine && merged.page.window == 0x777777 && merged.page.text == 0x777777 && worn merged 0x202428
  assert worn (tell two Paint 1 0xF0F0F0 "") 0x202428
  let mended = tell two Save 0 0 ""
  assert mended.failure == fs.Ok && !mended.changed && worn mended 0x777777
  home_clock.holds s own_file "# Anna's text and Ben's window\nwindow = #777777\ntext = #F0F0F0\n"
  let _ = tell two Paint 0 0x202428 ""
  assert worn (tell two Save 0 0 "") 0x202428
  print "home_appearance: colors that cannot be read were shown, not worn, and mended\n"
  let file = fs.lookup s (tell two Open 0 0 "Evening").file
  assert (fs.delete s file.file (std.session.request ())).status == fs.Ok
  fs_namespace.release s file.file
  let gone = tell two Hears 0 0 ""
  assert gone.status == fs.Missing && gone.page.highlight == 0x00FF00 && worn gone 0x202428
  let again = tell two Copy 0 0 "Evening"
  assert again.status == fs.Ok && again.failure == fs.Ok && again.page.highlight == 0x00FF00 && again.themes == 1
  print "home_appearance: a removed theme could be made again from its last colors\n"
}

-- Unsaved colors can always be found again, and are only dropped by hand.
-- With no file a color left out is a built-in one, so a color is only
-- unchanged when it is that.
fn drafts s ref std.fs.Session, one ref Desk, two ref Desk = {
  use sys.home.appearance std.fs
  let unmade = tell one Copy 0 0 ".."
  assert unmade.subject == appearance.Theme && unmade.changed && unmade.failure != fs.Ok && unmade.file == 0
  assert !(tell one Pick 0 0 "").changed
  let _ = tell one Look 0 0 ""
  let still = tell one Open 0 0 "Evening"
  assert still.subject == appearance.Theme && still.changed && still.file == 0
  assert (tell one Paint 0 0xFFFFFF "").page.window == 0xFFFFFF && (tell one Paint 0 0x202428 "").changed
  assert (tell one Discard 0 0 "").subject == appearance.Desktop
  let evening = tell one Open 0 0 "Evening"
  assert evening.file > 0 && !evening.changed && evening.page.window == 0x202428
  print "home_appearance: a theme that could not be made stayed open until discarded\n"
  let broken = fs_client.save s "Appearances/Broken" "window = blue\n" 700
  let _ = tell one Look 0 0 ""
  let bad = tell one Open 0 0 "Broken"
  assert bad.file == broken.file && bad.problem == appearance.Number && appearance.same bad.page (sys.home.look.builtin ())
  print "home_appearance: an unusable theme did not show another one's colors\n"
  let _ = tell one Pick 0 0 ""
  let mine = tell one Paint 6 0x123456 ""
  assert mine.changed
  let _ = tell one Open 0 0 "Evening"
  assert worn (tell one Use 0 0 "") 0xEEEEFF
  let kept = tell one Pick 0 0 ""
  assert kept.changed && kept.page.highlight == 0x123456
  home_clock.put s kept.file "window = #EEEEFF\n# later\n"
  let refused = tell one Save 0 0 ""
  assert refused.failure == fs.Conflict && refused.changed
  assert (tell one Copy 0 0 "Mine").failure == fs.Ok
  let settled = tell one Pick 0 0 ""
  assert !settled.changed && settled.failure == fs.Ok
  print "home_appearance: using a theme or copying a draft lost none of the desktop's\n"
  assert (tell one Copy 0 0 "..").failure != fs.Ok
  let noted = tell one Copy 0 0 "Noted"
  assert noted.failure == fs.Ok
  says s noted.file "window = #EEEEFF\n# later\ntext = #000000\naccent = #3C3C3C\ndesktop = #DADFE2\ntitle = #3E4549\nsky = #8A9CA9\nhighlight = #00C8FF\n"
  print "home_appearance: a copy that failed once kept its notes\n"
}

-- Without a document that can be read a new desktop has the built-in
-- colors, on screen and to start again from.
fn restarts s ref std.fs.Session, tx wchan std.fs.Attach = {
  use sys.home.appearance std.fs
  let plain = sys.home.look.builtin ()
  let steps, a = channel Step
  let task = try spawn cell desktop "third" (clone tx) a
  var three = Desk { steps }
  let _ = tell (ref three) Paint 0 0x303030 ""
  let _ = tell (ref three) Paint 1 0xFFFFFF ""
  let made = tell (ref three) Save 0 0 ""
  assert made.failure == fs.Ok && worn made 0x303030
  drop three
  assert try await task == 0
  home_clock.put s made.file "window = blue\n"
  let again, b = channel Step
  let task2 = try spawn cell desktop "third" (clone tx) b
  var four = Desk { again }
  let bad = tell (ref four) Look 0 0 ""
  assert bad.problem == appearance.Number && worn bad 0xFFFFFF && appearance.same bad.page plain
  drop four
  assert try await task2 == 0
  let file = fs.lookup s made.file
  assert (fs.delete s file.file (std.session.request ())).status == fs.Ok
  fs_namespace.release s file.file
  let last, c = channel Step
  let _ = try spawn cell desktop "third" tx c
  var five = Desk { last }
  let gone = tell (ref five) Look 0 0 ""
  assert gone.status == fs.Missing && worn gone 0xFFFFFF && appearance.same gone.page plain
  print "home_appearance: a restart without a usable document had the built-in colors\n"
}
