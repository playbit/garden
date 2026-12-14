-- run: home_services: ok

-- Hold a frame in flight so the real desktop loop handles messages without
-- a display. A rendezvous after EOF needs the loop to park again.
fn main = {
  use sys.home sys.home.sign_in sys.home.llm sys.home.clip std.scene std.gateway std.ui
  ui.inflight = true
  let display, events = channel scene.Msg
  let sink, _ = channel scene.Msg 16
  let account, replies = channel scene.Msg
  let vault, kept = channel scene.Msg
  let model, answers = channel scene.Msg 1
  let _, input = channel scene.Msg
  let window = ui.Window { out = clone sink, inbox = clone events }
  var h = gateway.Home { out = clone sink, inbox = events }
  h.gateway = Some gateway.Gateway { out = clone sink, inbox = input }
  h.account = Some gateway.Gateway { out = clone sink, inbox = replies }
  h.vault = Some gateway.Gateway { out = clone sink, inbox = kept }
  h.llm = Some gateway.Gateway { out = sink, inbox = answers }
  let packets, clipboard = channel arr byte
  let requests, _ = channel arr byte
  h.clipboard = Some std.clipboard.Link { out = requests, inbox = clipboard }
  let _ = spawn coro home.desktop h window None
  sign_in.available = true
  try send account (copy "")
  try send vault (copy "")
  try send model (copy "")
  yield ()
  assert sign_in.available && sign_in.keeps && llm.on
  sign_in.pasting = true
  clip.offer = 1
  clip.chosen = true
  push clip.received 65
  drop packets
  yield ()
  assert !clip.available && !sign_in.pasting && !clip.chosen && clip.offer == 0 && clip.received.len == 0
  sign_in.pending = true
  sign_in.depositing = true
  drop vault
  yield ()
  assert !sign_in.keeps && !sign_in.pending && !sign_in.depositing
  sign_in.committing = true
  sign_in.pending = true
  drop account
  yield ()
  assert !sign_in.available && !sign_in.pending && sign_in.error == sign_in.Unconfirmed
  llm.slots[0].used = true
  llm.slots[0].asking = true
  llm.slots[0].id = 1
  try send model (sys.llm.done 1 { status = std.llm.Length } "")
  yield ()
  assert llm.slots[0].answered && llm.slots[0].status == u32 std.llm.Length
  let wake, woken = channel int 1
  llm.slots[0].id = 2
  llm.slots[0].answered = false
  llm.slots[0].wake = Some wake
  let ends = ref llm.ends
  if let poke = ends.poke then {
    ends.poke = Some (clone poke)
    drop model
    assert try recv woken == 1
    assert !llm.on && llm.slots[0].answered && llm.slots[0].status == u32 std.llm.Failed
    try send poke 1
    try send poke 2
  } else panic "missing poke"
  try send display (encode scene.Info { kind = scene.MsgInfo, w = 701 })
  yield ()
  assert ui.winw == 701
  print "home_services: ok\n"
}
