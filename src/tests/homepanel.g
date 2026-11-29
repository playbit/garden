-- Multiline history must leave room for the chip, weight controls and
-- the two actions in Home's signed-out dialog.
-- Fewer lines fit beside the installed-program rows of the sharing dialog.
fn main = {
  use sys.home.data sys.home sys.home.signin sys.home.sharing std.ui
  var name = arr 32 byte
  ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 1280, h = 800 } name name
  data.begin ()
  push data.threads data.Thread { state = data.Open }
  home.selected = home.PageCell
  data.ncells = 1
  signin.dialog = true
  signin.error = signin.Missing
  assert data.post 0 data.Agent 0 "Agent" "Earlier"
  var message = buffer byte
  for i in 0..2029 { push message 10 }
  assert data.post 0 data.Agent 0 "Agent" message
  assert data.post 0 data.Agent 0 "Agent" message[0..2026]
  ui.describe {
    home.panel.view 280
    signin.view ()
  }
  assert ui.lost == 0
  var cancel = false
  var submit = false
  for i in 0..ui.count {
    let e = ref ui.els[i]
    if e.kind != ui.TextElement then continue
    let label = ui.pool[e.off..e.off + e.len]
    if data.same label "Cancel" then cancel = true
    if data.same label "Sign in" then submit = true
  }
  assert cancel && submit
  print "homepanel: full history preserved both sign-in actions\n"
  signin.dialog = false
  sharing.phase = sharing.Entry
  data.retext 1 message[0..2010]
  for pin in 0..32 {
    for j in 0..64 { push sharing.pins 97 }
    for b in " App\n" { push sharing.pins b }
  }
  ui.describe {
    home.panel.view 280
    sharing.view ()
  }
  assert ui.lost == 0
  print "homepanel: full history preserved all 32 installed-program rows\n"
}
