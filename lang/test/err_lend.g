-- expect: E027 loose:1 Moved lend belongs in the value of send
-- expect: E027 fresh:1 Moved await needs a lent binding
-- expect: E027 twice:3 Moved await needs a lent binding
-- expect: E022 mapped:2 Shrunk m under p
-- expect: E022 held:2 Shrunk m under p
-- expect: E027 read:2 Moved m is lent
-- expect: E027 still:2 Moved m is lent
-- expect: E027 moved:2 Moved m is lent
-- expect: E027 duplicate:1 Moved m is lent
-- expect: E027 during:1 Moved await needs a lent binding
-- expect: E027 offered:1 Moved m is lent
-- expect: E027 branch:3 Moved m is lent
-- expect: E027 skipped:3 Moved m is lent
-- expect: E027 repeat:1 Moved m changes loan state in a loop
-- expect: E027 leave:1 Moved m changes loan state in a loop
-- expect: E027 chosen:1 Moved lend belongs in the value of send
-- expect: E027 later:2 Moved m is lent
-- expect: E027 capture:2 Moved m is lent
-- expect: E022 duringview:1 Shrunk m under a reference into it held elsewhere
-- expect: E022 beforeowner:1 Shrunk m under a reference into it held elsewhere
-- expect: E022 replace:2 Shrunk m under a reference into it held elsewhere
-- expect: E021 wide:1 RootEscapes a view with several possible roots -> Mapped.bytes
-- expect: E027 rebind:2 Moved m assigned over, which drops the handle its form uses after this
-- expect: E022 rebind:2 Shrunk m under a reference into it held elsewhere
-- expect: E022 rebind:2 Shrunk m under a reference into it held elsewhere
-- expect: E027 indexed:3 Moved m assigned over, which drops the handle its form uses after this
-- expect: E022 indexed:3 Shrunk m under a reference into it held elsewhere
-- expect: E027 pushed:3 Moved m assigned over, which drops the handle its form uses after this
-- expect: E022 pushed:3 Shrunk m under a reference into it held elsewhere
-- expect: E027 tooearly:2 Moved m assigned over, which drops the handle its form uses after this
-- expect: E022 tooearly:2 Shrunk m under a reference into it held elsewhere
-- expect: E027 plain:3 Moved m assigned over, which drops the handle its form uses after this
-- expect: E022 plain:3 Shrunk m under a reference into it held elsewhere
-- expect: E027 wrapped:3 Moved m assigned over, which drops the handle its form uses after this
-- expect: E022 wrapped:3 Shrunk m under a reference into it held elsewhere
-- expect: E027 skipped_move:4 Moved m moved at skipped_move:2
-- expect: E027 skipped_move:5 Moved m moved at skipped_move:2
-- expect: E027 captured_arg:2 Moved m assigned over, which drops the handle its form uses after this
-- expect: E022 captured_arg:2 Shrunk m under a reference into it held elsewhere
-- expect: E027 captured_view:4 Moved slots[] assigned over, in a, whose handle its form uses after this
-- expect: E022 captured_view_call:4 Shrunk slots under a reference into it held elsewhere
-- expect: E027 captured_take:4 Moved slots[] out of a, whose handle its form uses after this
-- expect: E022 captured_take_call:4 Shrunk slots under a reference into it held elsewhere
-- expect: E027 captured_take_choice:8 Moved slots[] may take a handle out of a, which its form uses after this
-- expect: E022 captured_field_take:5 Shrunk holder.slots[] is read out of holder
-- expect: E022 captured_field_write:5 Shrunk holder.slots[] is read out of holder
-- expect: E027 skippedawait:3 Moved m is lent
-- expect: E022 pixels:2 Shrunk d under p
-- expect: E027 show:2 Moved d is lent
type Job = rec m cap Memory, n int
type Pair = rec x cap Memory, y cap Memory

fn loose m cap Memory = { let _ = lend m }
fn fresh m cap Memory = { await m }
fn twice tx wchan cap Memory, m cap Memory = {
  try send tx (lend m)
  await m
  await m
}
fn mapped tx wchan cap Memory, m cap Memory = {
  let p = try map u32 m
  try send tx (lend m)
  p[0] = 0
}
fn held tx wchan cap Memory, m cap Memory = {
  let p = map slice u32 m
  try send tx (lend m)
  print p[0]
}
fn read tx wchan cap Memory, m cap Memory = {
  try send tx (lend m)
  let _ = map m
}
fn still tx wchan cap Memory, m cap Memory = {
  try send tx (lend m)
  let _ = clone m
}
fn moved tx wchan cap Memory, m cap Memory = {
  try send tx (lend m)
  try send tx m
}
fn duplicate tx wchan Pair, m cap Memory = { try send tx Pair { lend m, lend m } }
fn during tx wchan Job, m cap Memory = { try send tx Job { lend m, { await m; 1 } } }
fn offered tx wchan Job, m cap Memory = { try send tx Job { lend m, { drop m; 1 } } }
fn branch tx wchan cap Memory, m cap Memory, c bool = {
  try send tx (lend m)
  if c then await m
  let _ = map m
}
fn skipped tx wchan cap Memory, m cap Memory, c bool = {
  try send tx (lend m)
  let _ = c && { await m; true }
  let _ = map m
}
fn repeat tx wchan cap Memory, m cap Memory = {
  for _ in 0..2 { try send tx (lend m) }
}
fn leave tx wchan cap Memory, m cap Memory = {
  loop {
    try send tx (lend m)
    break
    await m
  }
}
fn chosen tx wchan cap Memory, m cap Memory = {
  select { send tx (lend m) _ => 1; default => 0 }
}

type Report = rec size int, note arr byte
fn later tx wchan cap Memory, m cap Memory = {
  try send tx (lend m)
  let _ = Report { note = { await m; copy "ready" }, size = memsize m }
}

type Mapped = rec m cap Memory, bytes view byte in m, n int
fn capture tx wchan cap Memory, m cap Memory = {
  try send tx (lend m)
  let _ = Mapped { m, { await m; try map m }, 1 }
}
fn duringview tx wchan cap Memory, m cap Memory = {
  let _ = Mapped { m, { try send tx (lend m); await m; try map m }, 1 }
}
fn beforeowner tx wchan cap Memory, m cap Memory = {
  let _ = Mapped { bytes = try map m, n = { try send tx (lend m); await m; 1 }, m = m }
}
fn setm p ref cap Memory = { p = try memcreate 4096 }
fn replace = {
  var m = try memcreate 4096
  let _ = Mapped { m, { setm m; try map m }, 1 }
}
fn wide tx wchan cap Memory, m cap Memory, other cap Memory, c bool = {
  let _ = Mapped {
    bytes = (if c then try map m else try map other),
    n = { try send tx (lend other); await other; 1 },
    m = m,
  }
}

type Mixed = rec old cap Memory, n int, pixels cap Memory
fn rebind tx wchan Mixed = {
  var m = try memcreate 4096
  try send tx Mixed { m, { m = try memcreate 8192; 1 }, lend m }
  await m
}

type Row = rec old cap Memory
fn indexed = {
  var m = try memcreate 4096
  var rows = arr 1 opt Row
  rows[{ m = try memcreate 8192; 0 }] = Row { m }
}
fn pushed = {
  var m = try memcreate 4096
  var rows = arr 1 buffer 1 Row
  push rows[{ m = try memcreate 8192; 0 }] Row { m }
}
type Label = rec old cap Memory, note arr byte
fn tooearly = {
  var m = try memcreate 4096
  let _ = Label { note = { m = try memcreate 8192; copy "ok" }, old = m }
}
fn plain = {
  var m = try memcreate 4096
  var rows = arr 1 opt cap Memory
  rows[{ m = try memcreate 8192; 0 }] = m
}
fn wrapped = {
  var m = try memcreate 4096
  var rows = arr 1 buffer 1 opt cap Memory
  push rows[{ m = try memcreate 8192; 0 }] (Some m)
}
fn skipped_move tx wchan cap Memory = {
  var m = try memcreate 4096
  let _ = m
  let _ = false && { m = try memcreate 8192; true }
  try send tx (lend m)
  await m
}
fn use_arg m cap Memory, n int = { assert memsize m == n }
fn captured_arg = {
  var m = try memcreate 4096
  let _ = spawn coro use_arg m (1 + { m = try memcreate 8192; 4095 })
}

fn send_slots values arr 1 opt wchan int, n int = {
  var owned = values
  if let w = owned[0] then try send w n
}

fn replace_slot slots view opt wchan int, w wchan int -> int = {
  slots[0] = w
  7
}

fn captured_view tx wchan int, other wchan int = {
  let a = arr 1 opt wchan int
  let slots = a[0..1]
  slots[0] = tx
  let _ = spawn coro send_slots a (1 + { slots[0] = other; 6 })
}

fn captured_view_call tx wchan int, other wchan int = {
  let a = arr 1 opt wchan int
  let slots = a[0..1]
  slots[0] = tx
  let _ = spawn coro send_slots a (replace_slot slots other)
}

fn discard_direct value opt wchan int -> int = {
  if let w = value then drop w
  7
}

fn discard_indirect slots view opt wchan int -> int = {
  if let w = slots[0] then drop w
  7
}

fn captured_take tx wchan int = {
  let a = arr 1 opt wchan int
  let slots = a[0..1]
  slots[0] = tx
  let _ = spawn coro send_slots a (discard_direct slots[0])
}

fn captured_take_call tx wchan int = {
  let a = arr 1 opt wchan int
  let slots = a[0..1]
  slots[0] = tx
  let _ = spawn coro send_slots a (discard_indirect slots)
}

fn captured_take_choice tx wchan int, other wchan int, first bool = {
  let a = arr 1 opt wchan int
  let b = arr 1 opt wchan int
  let sa = a[0..1]
  let sb = b[0..1]
  sa[0] = tx
  sb[0] = other
  let slots = if first then sa else sb
  let _ = spawn coro send_slots a (discard_direct slots[0])
}

type HeldSlots = rec slots view opt wchan int

fn captured_field_take tx wchan int = {
  let a = arr 1 opt wchan int
  let slots = a[0..1]
  slots[0] = tx
  var holder = HeldSlots { slots }
  let _ = spawn coro send_slots a (discard_direct holder.slots[0])
}

fn captured_field_write tx wchan int, other wchan int = {
  let a = arr 1 opt wchan int
  let slots = a[0..1]
  slots[0] = tx
  var holder = HeldSlots { slots }
  let _ = spawn coro send_slots a (1 + { holder.slots[0] = other; 6 })
}

fn skippedawait tx wchan cap Memory, m cap Memory, optional opt wchan bool = {
  try send tx (lend m)
  select { send optional { await m; true } _ => {}; default => {} }
  let _ = map m
}
fn pixels tx wchan cap Display, d cap Display = {
  let p = try std.display.map d 0
  try send tx (lend d)
  p[0] = 0
}
fn show tx wchan cap Display, d cap Display = {
  try send tx (lend d)
  let _ = std.display.present d 0
}
