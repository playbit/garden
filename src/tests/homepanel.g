-- Multiline history must leave room for the chip, weight controls and
-- the two actions in Home's signed-out dialog.
-- Fewer lines fit beside the installed-program rows of the sharing dialog.
fn main = {
  var name = arr 32 byte
  std.ui.start std.scene.Info { kind = std.scene.MsgInfo, w = 1280, h = 800 } name name
  sys.home.data.begin ()
  push sys.home.data.threads sys.home.data.Thread { state = sys.home.data.Open }
  sys.home.selected = sys.home.PageCell
  sys.home.data.ncells = 1
  sys.home.signin.dialog = true
  sys.home.signin.error = sys.home.signin.Missing
  assert sys.home.data.post 0 sys.home.data.Agent 0 "Agent" "Earlier"
  var message = buffer byte
  for i in 0..2029 { push message 10 }
  assert sys.home.data.post 0 sys.home.data.Agent 0 "Agent" message
  assert sys.home.data.post 0 sys.home.data.Agent 0 "Agent" message[0..2026]
  std.ui.describe {
    sys.home.panel.view 280
    sys.home.signin.view ()
  }
  assert std.ui.lost == 0
  var cancel = false
  var submit = false
  for i in 0..std.ui.count {
    let e = ref std.ui.els[i]
    if e.kind != std.ui.TextElement then continue
    let label = std.ui.pool[e.off..e.off + e.len]
    if sys.home.data.same label "Cancel" then cancel = true
    if sys.home.data.same label "Sign in" then submit = true
  }
  assert cancel && submit
  print "homepanel: full history preserved both sign-in actions\n"
  sys.home.signin.dialog = false
  sys.home.sharing.phase = sys.home.sharing.Entry
  sys.home.data.retext 1 message[0..2010]
  for pin in 0..32 {
    for j in 0..64 { push sys.home.sharing.pins 97 }
    for b in " App\n" { push sys.home.sharing.pins b }
  }
  std.ui.describe {
    sys.home.panel.view 280
    sys.home.sharing.view ()
  }
  assert std.ui.lost == 0
  print "homepanel: full history preserved all 32 installed-program rows\n"
}
