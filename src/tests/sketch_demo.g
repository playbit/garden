-- Both views belong to the drawing session. Their Cell results retire
-- individual scenes. Neither view owns the service or the other view.
type View = rec
  second bool,
  state viewer.State,
  id u32,
  child opt cell,
  requests opt rchan viewer.Action,
  notify opt wchan viewer.State,
  dirty bool

fn main display cap Mailbox = run display (prog viewer.main)

-- Depth 17 keeps the restricted display grant local. Stay alive
-- when the retiring view leaves the desktop temporarily empty.
fn run display cap Mailbox, replacement prog viewer.Resources = {
  let ready, init = std.mailbox.split std.scene.host.Boot display
  let control, boot = channel std.scene.host.Boot 17
  var first = try recv init
  first.flags = first.flags | sys.desktop.BOOT_DISPLAY_STAY
  try send control first
  let _ = spawn coro sys.desktop.drive boot ready None None
  var book, service = sketch.drawing.start ()
  var a = View { }
  var b = View { second = true }
  launch (ref a) (ref book) (clone control) (prog viewer.main)
  if a.state != viewer.Live then panic "sketch: cannot start first view"
  loop {
    let left = pending (ref a)
    let right = pending (ref b)
    select {
      recv init note => try send control (try note)
      await service _ => panic "sketch: drawing service stopped"
      await a.child code => {
        ended (ref a) (try code) (ref book) (clone control) replacement
        b.dirty = true
      }
      await b.child code => {
        ended (ref b) (try code) (ref book) (clone control) replacement
        a.dirty = true
      }
      recv a.requests request => if let cmd = request then {
        change (ref b) cmd (ref book) (clone control)
        a.dirty = true
      } else a.requests = None
      recv b.requests request => if let cmd = request then {
        change (ref a) cmd (ref book) (clone control)
        b.dirty = true
      } else b.requests = None
      send left b.state _ => a.dirty = false
      send right a.state _ => b.dirty = false
    }
  }
}

-- A slow view need only hear the latest state of its partner.
fn pending v ref View -> opt wchan viewer.State = {
  if v.dirty then if let out = v.notify then {
    v.notify = Some (clone out)
    return Some out
  }
  None
}

-- A returning scene can reopen a wanted view. A close while away
-- cancels that intent, even if the scene comes back later.
fn change v ref View, cmd viewer.Action, book ref sketch.drawing.Book, control wchan std.scene.host.Boot = {
  match cmd {
    viewer.Join => if v.state == viewer.Closed || v.state == viewer.Failed then launch v book control (prog viewer.main)
    viewer.Close => if v.state == viewer.Away then v.state = viewer.Canceled
    viewer.Back => {
      if v.state == viewer.Canceled then v.state = viewer.Closed else if v.state == viewer.Away then launch v book control (prog viewer.main)
    }
  }
}

fn ended v ref View, code int, book ref sketch.drawing.Book, control wchan std.scene.host.Boot, replacement prog viewer.Resources = {
  v.child = None
  v.requests = None
  v.notify = None
  try send control std.scene.host.Boot { kind = u32 sys.BootGone, cell = v.id }
  match code {
    viewer.REPLACE => launch v book control replacement
    viewer.PAUSE => v.state = viewer.Away
    0 => v.state = viewer.Closed
    _ => v.state = viewer.Failed
  }
}

-- Local scene identities above init's cell numbers. The previous
-- scene's last frame can outlive its program.
global next u32 = 0x80000000

-- Publish a tile only after spawn succeeds. A refusal drops the
-- unused ends. The next subscription starts at the beginning again.
fn launch v ref View, book ref sketch.drawing.Book, control wchan std.scene.host.Boot, target prog viewer.Resources = {
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel std.scene.host.Up 16
  let ask, requests = channel viewer.Action 1
  let notify, status = channel viewer.State 1
  let resources = viewer.Resources { viewer.Window { out, inbox }, sketch.drawing.open book v.second, v.second, ask, status }
  if let child = spawn prog target resources then {
    v.id = next
    next = next + 1
    v.child = Some child
    v.state = viewer.Live
    v.requests = Some requests
    v.notify = Some notify
    v.dirty = true
    try send control std.scene.host.Boot { kind = u32 sys.BootClient, cell = v.id, send = Some down, recv = Some up }
  } else {
    v.state = viewer.Failed
    print "sketch: unavailable view revision\n"
  }
}
