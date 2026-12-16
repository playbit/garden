-- Both views belong to the drawing session. Their Cell results retire
-- individual scenes. Neither view owns the service or the other view.
type View = rec
  second bool,
  state viewer.State,
  intent viewer.Action,
  id u32,
  child opt cell,
  requests opt rchan viewer.Request,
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
        change (ref a) (ref b) cmd.action (ref book) (clone control)
        let _ = send cmd.reply (a.intent != viewer.Stay)
        a.dirty = true
      } else a.requests = None
      recv b.requests request => if let cmd = request then {
        change (ref b) (ref a) cmd.action (ref book) (clone control)
        let _ = send cmd.reply (b.intent != viewer.Stay)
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

-- Both clients can still see two tiles when they ask to leave. Only
-- authorize an exit while the other view is live and staying. It is
-- the only way to reopen a missing view on this local desk.
fn change caller ref View, v ref View, cmd viewer.Action, book ref sketch.drawing.Book, control wchan std.scene.host.Boot = {
  if caller.intent != viewer.Stay then return
  match cmd {
    viewer.Join => if v.state == viewer.Closed || v.state == viewer.Failed then launch v book control (prog viewer.main)
    viewer.Close => if v.state == viewer.Away then v.state = viewer.Canceled
    viewer.Back => {
      if v.state == viewer.Canceled then v.state = viewer.Closed else if v.state == viewer.Away then launch v book control (prog viewer.main)
    }
    _ => if v.state == viewer.Live && v.intent == viewer.Stay then caller.intent = cmd
  }
}

fn ended v ref View, code int, book ref sketch.drawing.Book, control wchan std.scene.host.Boot, replacement prog viewer.Resources = {
  v.child = None
  v.requests = None
  v.notify = None
  try send control std.scene.host.Boot { kind = u32 sys.BootGone, cell = v.id }
  let intent = v.intent
  v.intent = viewer.Stay
  if code != 0 then {
    v.state = viewer.Failed
    return
  }
  match intent {
    viewer.Replace => launch v book control replacement
    viewer.Pause => v.state = viewer.Away
    _ => v.state = viewer.Closed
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
  let ask, requests = channel viewer.Request 1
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
