-- A fault before a program reports readiness ends its spawner. Start it
-- here so Home can keep serving other windows. A closed reply without a
-- Cell means startup failed. On success Home owns the only child handle.
type Request = rec program cap prog std.start.Grants, reply wchan Started

type Started = rec child opt cell, down opt wchan std.scene.Msg, up opt rchan std.scene.host.Up

fn main request Request = {
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel std.scene.host.Up 16
  let output = if let tx = drawings.output out then tx else return
  let grants = std.start.Grants { sceneout = Some output, scenein = Some inbox }
  if let child = spawn prog request.program grants then {
    let _ = send request.reply Started { Some child, Some down, Some up }
  }
}
