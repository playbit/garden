-- A window in the compositor's own cell, as a Home that owns the display
-- is (sys.home, local). It takes nothing while the compositor has more for
-- it than its channels hold, and sends to the compositor meanwhile: the
-- compositor must not wait for it (std.scene.host.offer,
-- sys.desktop.offerpick), and must lose none of its input (sys.desktop.hold).
-- A compositor that waits leaves every coroutine asleep.
-- ./run.sh incognito=1 compositor=0 gpu=1 input=tests/own_window.input _build/tests/own_window.g.bin _build/apps/gpu.g.bin
-- run: own_window: replies ok
-- run: own_window: input ok
-- run: own_window: picks ok

-- Requests sent before a reply is taken: more than the four that two
-- channels of two hold.
const ASKS int = 64

-- The script's presses of Alt (tests/own_window.input), each a message
-- and another as it is let go: nearly as many records as the runtime keeps
-- for a compositor that does not read them.
const ALTS int = 120

-- The script's presses of Control-Escape: more than the picks' channel
-- holds.
const PRESSES int = 24

type Alts = rec heard int

-- The script presses Alt while the window sleeps. The window then asks
-- again before it reads those, so replies and input wait for it together.
-- Last the script presses Control-Escape, a pick while a window of Home's
-- is fullscreen, while it sleeps again.
fn main display cap Mailbox = {
  let start = monotime ()
  let ready, init = std.mailbox.split std.scene.host.Boot display
  let out, commands = channel std.scene.Msg 2
  let replies, inbox = channel std.scene.Msg 2
  let _, images = channel std.ui.Asset 1
  let selected, _ = channel bool 1
  let picked, picks = channel sys.desktop.Pick 16
  sys.home.rail.fullscreen = true
  let _ = spawn coro sys.desktop.drive init ready (Some sys.desktop.Local { replies, images, selected, picked, None }) (Some commands)
  var alts = Alts { }
  ask (clone out) (clone inbox) (ref alts)
  print "own_window: replies ok\n"
  select { until (start + 4000000000) => { } }
  ask (clone out) (clone inbox) (ref alts)
  while alts.heard < 2 * ALTS { let _ = message (next (clone inbox)) (ref alts) }
  print "own_window: input ok\n"
  select { until (start + 11000000000) => { } }
  ask (clone out) (clone inbox) (ref alts)
  for _ in 0..PRESSES {
    let pick = try recv picks
    if pick.kind != sys.desktop.RestoreActive then panic "own_window: FAILED: a pick of another kind\n"
  }
  print "own_window: picks ok\n"
}

fn ask out wchan std.scene.Msg, inbox rchan std.scene.Msg, alts ref Alts = {
  for _ in 0..ASKS { try send out (encode std.scene.Up { kind = std.scene.MsgInfo }) }
  var replies = 0
  while replies < ASKS { if message (next (clone inbox)) alts then replies = replies + 1 }
}

-- The window's next message, which a compositor that lost it never sends.
fn next inbox rchan std.scene.Msg -> std.scene.Msg = select {
  recv inbox m => try m
  until (monotime () + 3000000000) => panic "own_window: FAILED: a message never came\n"
}

-- One message of the window's: whether it is a reply with the window's
-- size. The others are Alt's, down and up in turn, which alts counts.
fn message m std.scene.Msg, alts ref Alts -> bool = {
  use std.scene
  if try scene.kind m == scene.MsgInfo then return true
  let key = try decode scene.Key m
  if key.kind != scene.MsgKey || key.value != scene.KeyModifiers then panic "own_window: FAILED: an unexpected message\n"
  let held = if alts.heard % 2 == 0 then scene.MOD_ALT else u32 0
  if key.modifiers != held then panic "own_window: FAILED: a press of Alt or its end is missing\n"
  alts.heard = alts.heard + 1
  false
}
