-- run: home_services: ok

-- Hold a frame in flight so the real desktop loop handles messages without
-- a display. A rendezvous after EOF needs the loop to park again.
fn main = {
  use sys.home.sign_in sys.home sys.home.clip std.scene std.gateway std.ui
  ui.inflight = true
  let display, events = channel scene.Msg
  let sink, _ = channel scene.Msg 16
  let account, replies = channel scene.Msg
  let vault, kept = channel scene.Msg
  let models, opens = channel std.llm.Open 1
  let _, input = channel scene.Msg
  let window = ui.Window { out = clone sink, inbox = clone events }
  var h = gateway.Home { out = clone sink, inbox = events }
  h.gateway = Some gateway.Gateway { out = clone sink, inbox = input }
  h.account = Some gateway.Gateway { out = clone sink, inbox = replies }
  h.vault = Some gateway.Gateway { out = clone sink, inbox = kept }
  h.llm = Some models
  let packets, clipboard = channel arr byte
  let requests, _ = channel arr byte
  h.clipboard = Some std.clipboard.Link { out = requests, inbox = clipboard }
  let _ = spawn coro home.desktop h window None
  sign_in.available = true
  try send account (copy "")
  try send vault (copy "")
  yield ()
  assert sign_in.available && sign_in.keeps && home.llm.on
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
  conversation opens
  try send display (encode scene.Info { kind = scene.MsgInfo, w = 701 })
  yield ()
  assert ui.winw == 701
  print "home_services: ok\n"
}

-- A conversation of Home's: its pieces kept and its Done taken while a
-- source operation is out, then one whose model goes before its Done.
fn conversation opens rchan std.llm.Open = {
  use sys.home.llm
  llm.slots[0].used = true
  let wake, woken = channel int 1
  let models, inbox = channel std.llm.Open 1
  let poke, _ = channel int 1
  var me = llm.Me { models = models, woken = woken, poke = poke }
  for round in 0..2 {
    var chat = try std.llm.open (clone me.models)
    var model = try recv inbox
    me.turns = Some (clone chat.turns)
    me.events = Some (clone chat.events)
    drop chat
    llm.slots[0].answered = false
    try send wake 1
    assert llm.hear 0 (ref me)
    var text = buffer 240 byte
    push text 65
    try send model.events std.llm.Piece { text }
    assert !llm.hear 0 (ref me) && llm.slots[0].answer.len == round + 1
    if round == 0 then {
      try send model.events std.llm.Done { status = std.llm.Limit }
      assert llm.hear 0 (ref me) && llm.slots[0].answered && llm.slots[0].status == u32 std.llm.Limit
      if let _ = recv model.turns then panic "the conversation outlived its Done"
      assert llm.on
    } else {
      drop model
      assert llm.hear 0 (ref me) && llm.slots[0].answered && llm.slots[0].status == u32 std.llm.Failed
      assert !llm.on && sys.home.data.agent.len == 0
    }
  }
  if let _ = recv opens then panic "Home opened a conversation with no thread waiting"
}
