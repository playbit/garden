-- A window in the compositor's own cell, as a Home that owns the display
-- is (sys.home, local). It takes nothing while the compositor has more for
-- it than its channels hold, and sends to the compositor meanwhile: the
-- compositor must not wait for it (std.scene.host.offer, sys.desktop.offerpick).
-- A compositor that does leaves every coroutine asleep.
-- ./run.sh incognito=1 compositor=0 gpu=1 input=tests/own_window.input _build/tests/own_window.g.bin _build/apps/gpu.g.bin
-- run: own_window: replies ok
-- run: own_window: picks ok

-- Requests sent before a reply is taken: more than the four that two
-- channels of two hold.
const ASKS int = 64

-- The script's presses of Control-Escape (tests/own_window.input): more
-- than the picks' channel holds.
const PRESSES int = 24

-- Control-Escape is a pick while a window of Home's is fullscreen.
-- Long enough for the script to have pressed every key.
fn main display cap Mailbox = {
  let ready, init = std.mailbox.split std.scene.host.Boot display
  let out, commands = channel std.scene.Msg 2
  let replies, inbox = channel std.scene.Msg 2
  let _, images = channel std.ui.Asset 1
  let selected, _ = channel bool 1
  let picked, picks = channel sys.desktop.Pick 16
  sys.home.rail.fullscreen = true
  let _ = spawn coro sys.desktop.drive init ready (Some sys.desktop.Local { replies, images, selected, picked, None }) (Some commands)
  ask (clone out) (clone inbox)
  print "own_window: replies ok\n"
  select { until (monotime () + 4000000000) => { } }
  ask (clone out) (clone inbox)
  for _ in 0..PRESSES {
    let pick = try recv picks
    if pick.kind != sys.desktop.RestoreActive then panic "own_window: FAILED: a pick of another kind\n"
  }
  print "own_window: picks ok\n"
}

fn ask out wchan std.scene.Msg, inbox rchan std.scene.Msg = {
  for _ in 0..ASKS { try send out (encode std.scene.Up { kind = std.scene.MsgInfo }) }
  for _ in 0..ASKS {
    let info = try decode std.scene.Info (try recv inbox)
    if info.kind != std.scene.MsgInfo then panic "own_window: FAILED: a reply that is not the window's size\n"
  }
}
