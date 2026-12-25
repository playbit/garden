-- A fault before a program reports readiness ends its spawner. Start it
-- here so Home can keep serving other windows. A closed reply without a
-- Cell means startup failed. On success Home owns the only child handle.
type Request = rec
  program opt cap prog std.start.Grants,
  grant std.fs.Session,
  watch std.fs.Session,
  target std.fs.FileRef,
  name buffer 255 byte,
  reply wchan Started

type Started = rec
  child opt cell,
  down opt wchan std.scene.Msg,
  up opt rchan std.scene.host.Up,
  request opt wchan bool,
  status std.fs.Status

fn main supplied Request = {
  var request = supplied
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel std.scene.host.Up 16
  let output = if let tx = drawings.output out then tx else return
  if let program = request.program then {
    let grants = std.start.Grants { sceneout = Some output, scenein = Some inbox }
    if let child = spawn prog program grants then {
      let _ = send request.reply Started { child = Some child, down = Some down, up = Some up }
    }
  } else {
    let grant = std.fs.Session { request.grant.tx, request.grant.rx, false }
    let watch = std.fs.Session { request.watch.tx, request.watch.rx, false }
    let close, closing = channel bool 1
    let file = text_editor.Open { grant, watch, request.target, request.name, output, inbox, closing }
    if let child = spawn prog text_editor.main file then {
      let _ = send request.reply Started { child = Some child, down = Some down, up = Some up, request = Some close }
    }
  }
}
