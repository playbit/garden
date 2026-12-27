-- Two boots on one disposable store. Drive the page code in this cell
-- and a second desktop in a separate cell, without drawing windows.
const G bool = false

-- Start just after the external writer's SYNC reply. The document cell
-- may already be awake. Stop when the page adopts the value, before draw.
fn report name str, samples arr 12 int = {
  print name " adoption ns"
  for i in 1..samples.len { print " " samples[i] }
  print "\n"
}

-- Retain a reader across edits and republish its bytes by file identity.
fn restore s ref std.fs.Session, held std.fs.Result, expected str = {
  use std.fs
  assert held.status == fs.Ok && (load int held.info.descriptor 8) == expected.len
  var buf = arr fs.CHUNK byte
  let ok, n = fs.read s held.file 0 buf
  assert ok == fs.Ok && std.ap.equal buf[0..n] expected
  fs_namespace.release s held.file
  let id = held.info.file
  home_clock.put s id buf[0..n]
  let now = fs.lookup s id
  assert now.status == fs.Ok && !fs.same held.info.revision now.info.revision
  fs_namespace.release s now.file
}

fn clocks tx wchan std.fs.Attach, s ref std.fs.Session = {
  use sys.home.clock sys.home.document std.fs
  let steps, commands = channel home_clock.Step
  let _ = try spawn cell home_clock.desktop "other_clock" (clone tx) commands 0
  var second = home_clock.Desk { steps }
  clock.link.child = spawn cell document.main "clock" (document.begin (ref clock.link) fs.Root { tx } "")
  while clock.link.busy { home_clock.hear () }
  let broken = if G then "const OFFSET_MINUTES int = ?\n" else "offset_minutes = ?\n"
  if clock.link.now.file.file != 0 then {
    assert clock.problem != clock.Fine && clock.offset == 0
    home_clock.holds s clock.link.now.file.file broken
    assert (home_clock.tell (ref second) home_clock.Look 0).offset == 60
    let winter = if G then "const OFFSET_MINUTES int = -8 * 60\n" else "offset_minutes = -480\n"
    let summer = if G then "const OFFSET_MINUTES int = -7 * 60\n" else "offset_minutes = -420\n"
    home_clock.put s clock.link.now.file.file winter
    while clock.problem != clock.Fine { home_clock.hear () }
    assert clock.offset == -480
    print "Clock cold boot: UTC on error, other +60, live repair -480\n"
    var samples = arr 12 int
    for i in 0..samples.len {
      let warm = i % 2 == 0
      let target = if warm then -420 else -480
      home_clock.put s clock.link.now.file.file (if warm then summer else winter)
      let start = monotime ()
      while clock.offset != target { home_clock.hear () }
      samples[i] = (monotime () - start) / 1ns
    }
    report "Clock" samples
    return
  }
  clock.change (-480)
  while clock.link.busy { home_clock.hear () }
  let id = clock.link.now.file.file
  let other = home_clock.tell (ref second) home_clock.Change 60
  assert id > 0 && clock.offset == -480 && other.file != id && other.offset == 60
  let newer = if G then "-- mine\nconst OFFSET_MINUTES int = 120  \n" else "# mine\noffset_minutes = 120  \n"
  home_clock.put s id newer
  clock.change 15
  while clock.link.busy { home_clock.hear () }
  assert clock.link.failure == fs.Conflict && clock.offset == 120 && (try clock.draft) == -465
  home_clock.holds s id newer
  clock.save ()
  while clock.link.busy { home_clock.hear () }
  let saved = if G then "-- mine\nconst OFFSET_MINUTES int = -465  \n" else "# mine\noffset_minutes = -465  \n"
  home_clock.holds s id saved
  let held = fs.lookup s id
  home_clock.put s id broken
  while clock.problem == clock.Fine { home_clock.hear () }
  assert clock.offset == -465
  restore s held saved
  while clock.problem != clock.Fine { home_clock.hear () }
  assert clock.offset == -465
  home_clock.put s id broken
  while clock.problem == clock.Fine { home_clock.hear () }
  print "Clock: stale draft kept, retry preserved notes, malformed edit undone\n"
}

fn listen = {
  use sys.home.appearance
  select { recv appearance.sheets[0].link.answers message => appearance.answered 0 message }
}

fn colors tx wchan std.fs.Attach, s ref std.fs.Session = {
  use sys.home.appearance sys.home.document sys.home.look std.fs
  let steps, commands = channel home_appearance.Step
  let _ = try spawn cell home_appearance.desktop "other_palette" (clone tx) commands
  var second = home_appearance.Desk { steps }
  appearance.reset ()
  let own = appearance.sheet ()
  own.link.child = spawn cell document.main "appearance" (document.begin (ref own.link) fs.Root { tx } "")
  while own.link.busy { listen () }
  let p = look.Palette { 0x1E1E1E, 0xF0F0F0, 0x2F6FD0, 0x101418, 0xC8CDD2, 0x26323C, 0x00C8FF }
  let base = appearance.compose "" p appearance.EVERY
  if own.link.now.file.file != 0 then {
    assert own.problem == appearance.Faint && appearance.same own.palette (look.builtin ())
    let other = home_appearance.tell (ref second) home_appearance.Pick 0 0 ""
    assert home_appearance.worn other 0xEEEEFF && other.file != own.link.now.file.file
    home_clock.put s own.link.now.file.file base
    while own.problem != appearance.Fine { listen () }
    assert appearance.same own.palette p && look.colors.window == look.opaque p.window
    print "Appearance cold boot: defaults on error, other desktop kept, live repair\n"
    var alt = p
    alt.text = 0x777777
    let gray = appearance.compose "" alt appearance.EVERY
    var samples = arr 12 int
    for i in 0..samples.len {
      let target = if i % 2 == 0 then alt.text else p.text
      home_clock.put s own.link.now.file.file (if target == p.text then base else gray)
      let start = monotime ()
      while own.palette.text != target { listen () }
      samples[i] = (monotime () - start) / 1ns
    }
    report "Appearance" samples
    return
  }
  let _ = home_appearance.tell (ref second) home_appearance.Paint 0 0xEEEEFF ""
  let other = home_appearance.tell (ref second) home_appearance.Save 0 0 ""
  assert home_appearance.worn other 0xEEEEFF
  let problem, _ = appearance.take base
  assert problem == appearance.Fine && appearance.same (appearance.viewed ()) p
  assert look.colors.window == look.opaque 0xFFFFFF
  appearance.renew document.Save
  while own.link.busy { listen () }
  let id = own.link.now.file.file
  assert id > 0 && id != other.file && appearance.same own.palette p
  let held = fs.lookup s id
  var anna = p
  anna.text = 0x777777
  var ben = p
  ben.window = 0x777777
  home_clock.put s id (appearance.compose "" anna appearance.EVERY)
  while own.palette.text != anna.text { listen () }
  assert appearance.same own.palette anna
  restore s held base
  while own.palette.text != p.text { listen () }
  appearance.change 1 anna.text
  assert appearance.legible (appearance.viewed ())
  let newer = appearance.compose "" ben appearance.EVERY
  home_clock.put s id newer
  appearance.save ()
  while own.link.busy { listen () }
  assert own.link.failure == fs.Conflict && own.changed != 0 && appearance.same own.palette ben
  assert !appearance.legible (appearance.viewed ())
  home_appearance.says s id newer
  appearance.discard ()
  -- Publish the combination explicitly as a separate external edit.
  var both = ben
  both.text = anna.text
  let combined = appearance.compose "" both appearance.EVERY
  home_clock.put s id combined
  while own.problem == appearance.Fine { listen () }
  assert own.problem == appearance.Faint && appearance.same own.palette ben && look.colors.window == look.opaque ben.window
  home_appearance.says s id combined
  print "Appearance: restored after Anna, Ben won stale save, combined gray refused\n"
}

fn main tx wchan std.fs.Attach = {
  var root = std.fs.Root { clone tx }
  var s = fs_client.connected (ref root)
  clocks (clone tx) (ref s)
  colors tx (ref s)
  print "observe: ok\n"
}
