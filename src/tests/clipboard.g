-- A real graphical clipboard client. For the isolated native round trip,
-- Paste enumerates and reads only item two's private format. Return fetches
-- the remaining fixture, then publishes from Garden-owned memory.
global names arr 4 buffer 255 byte

-- Four Bedrock output rings plus a partial final packet. The native
-- source and reader generate and compare the same byte at every offset.
const LARGE int = 262147

global values arr 4 buffer LARGE byte
global lease u64
global selected bool

fn expected i int -> str = if i == 0 || i == 3 then std.clipboard.textformat () else if i == 1 then "app.garden.test.one" else "app.garden.test.two"

fn enumerate p ref std.clipboard.Link, ticket u32 = {
  use std.clipboard
  assert clipboard.paste p 1 ticket
  var n = 0
  lease = 0
  loop {
    let packet = try recv p.inbox
    let h = clipboard.header packet
    let body = packet[clipboard.HEADER..packet.len]
    assert h.request == 1
    if h.op == clipboard.DONE then {
      assert body.len == 1 && body[0] == clipboard.DENIED
      print "clipboard-test: denied\n"
      return
    }
    if h.op == clipboard.BEGIN then {
      assert body.len == 2 && load u16 body 0 == 2 && h.offer != 0
      lease = h.offer
    } else if h.op == clipboard.FORMAT then {
      assert h.offer == lease && n < 4 && h.item == u16 (n / 2) && h.format == u16 (n % 2)
      assert body.len > 1 && std.ap.equal body[1..body.len] (expected n)
      trim names[n]
      for b in body[1..body.len] { push names[n] b }
      n = n + 1
    } else {
      assert h.op == clipboard.PUBLISH && h.offer == lease && n == 4
      return
    }
  }
}

fn read p ref std.clipboard.Link, offer u64, i int -> bool = {
  use std.clipboard
  let q = clipboard.Head { op = clipboard.READ, request = u32 (10 + i), offer = offer, item = u16 (i / 2), format = u16 (i % 2) }
  assert clipboard.emit p q ""
  trim values[i]
  loop {
    let packet = try recv p.inbox
    let h = clipboard.header packet
    if h.offer != offer || h.request != q.request || h.item != q.item || h.format != q.format then {
      print "clipboard-test: read " q.request " got op " h.op " request " h.request " offer " h.offer " item " h.item " format " h.format "\n"
      panic "incorrect clipboard reply"
    }
    let body = packet[clipboard.HEADER..packet.len]
    if h.op == clipboard.DONE then {
      assert body.len == 1
      if body[0] != clipboard.STALE then {
        print "clipboard-test: read " q.request " status " body[0] " after " values[i].len " bytes\n"
        panic "unexpected clipboard status"
      }
      print "clipboard-test: stale\n"
      return false
    }
    if h.op == clipboard.END_DATA then break
    if h.op != clipboard.DATA || body.len <= 0 || body.len > clipboard.CHUNK || body.len > LARGE - values[i].len then {
      print "clipboard-test: read " q.request " op " h.op " added " body.len " to " values[i].len " bytes\n"
      panic "invalid clipboard chunk"
    }
    for b in body { push values[i] b }
  }
  if i == 2 then {
    if values[i].len != LARGE then print "clipboard-test: short representation byte count=" values[i].len "\n"
    assert values[i].len == LARGE
    for j in 0..LARGE { assert values[i][j] == byte (j % 251) }
  } else if i == 1 then {
    assert values[i].len == 3 && values[i][0] == 1 && values[i][1] == 0 && values[i][2] == 255
  } else assert std.ap.equal values[i] (if i == 0 then "first" else "second")
  true
}

fn publish p ref std.clipboard.Link = {
  use std.clipboard
  for i in 0..4 { if i != 2 && !read p lease i then return }
  let q = clipboard.Head { op = clipboard.PUBLISH, request = 20, offer = 30 }
  assert clipboard.begin p q.request q.offer 2
  for i in 0..4 {
    var f = q
    f.item = u16 (i / 2)
    f.format = u16 (i % 2)
    let promised = i == 1 || i == 2
    assert clipboard.format p f names[i] promised
    if !promised then assert clipboard.payload p f values[i]
  }
  assert clipboard.emit p q ""
}

fn provider p ref std.clipboard.Link, packet str = {
  use std.clipboard
  let h = clipboard.header packet
  if h.op == clipboard.DONE && h.request == 51 then {
    assert packet[clipboard.HEADER] == clipboard.OK
    print "clipboard-test: local published\n"
  } else if h.op == clipboard.DONE then {
    assert h.request == 20 && packet.len == clipboard.HEADER + 1 && packet[clipboard.HEADER] == clipboard.OK
    print "clipboard-test: published\n"
  } else if h.op == clipboard.READ then {
    assert h.offer == 30
    let i = int h.item * 2 + int h.format
    assert i == 1 || i == 2
    assert clipboard.payload p h values[i]
    print (if i == 1 then "clipboard-test: provided 0 1\n" else "clipboard-test: provided 1 0\n")
  }
}

fn putlocal p ref std.clipboard.Link = {
  use std.clipboard
  var h = clipboard.Head { request = 51, offer = 152 }
  assert clipboard.begin p h.request h.offer 1
  assert clipboard.format p h (clipboard.textformat ()) false
  assert clipboard.payload p h "local clipboard"
  h.format = 1
  assert clipboard.format p h "garden.local.promise" true
  h.format = 2
  assert clipboard.format p h "garden.local.empty" false
  assert clipboard.payload p h ""
  assert clipboard.emit p { op = clipboard.PUBLISH, request = h.request, offer = h.offer } ""
}

fn getlocal p ref std.clipboard.Link = {
  use std.clipboard
  assert clipboard.paste p 52 0
  var id = u64 0
  var count = 0
  loop {
    let packet = try recv p.inbox
    let h = clipboard.header packet
    if h.op == clipboard.BEGIN then {
      assert h.request == 52 && load u16 packet clipboard.HEADER == 1
      id = h.offer
    } else if h.op == clipboard.FORMAT then {
      assert h.item == 0 && h.format == u16 count && h.offer == id
      assert packet[clipboard.HEADER] == (if count == 1 then byte 1 else byte 0)
      count = count + 1
    } else {
      assert h.op == clipboard.PUBLISH && h.offer == id && count == 3
      break
    }
  }
  for i in 0..3 {
    let fmt = u16 (if i == 0 then 0 else if i == 1 then 2 else 1)
    let q = clipboard.Head { op = clipboard.READ, offer = id, request = u32 (54 + i), format = fmt }
    assert clipboard.emit p q ""
    var bytes = buffer 32 byte
    loop {
      let packet = try recv p.inbox
      let h = clipboard.header packet
      let body = packet[clipboard.HEADER..packet.len]
      if h.op == clipboard.READ then {
        assert h.offer == 152 && h.item == 0 && h.format == 1
        assert clipboard.payload p h "promised"
        continue
      }
      assert h.offer == id && h.item == 0 && h.format == fmt && h.request == q.request
      if h.op == clipboard.DONE then {
        assert i == 2 && body.len == 1 && body[0] == clipboard.GONE
        print "clipboard-test: local eager and provider lost\n"
        return
      }
      if h.op == clipboard.END_DATA then break
      assert h.op == clipboard.DATA && body.len <= 32 - bytes.len
      for b in body { push bytes b }
    }
    assert std.ap.equal bytes (if fmt == 0 then "local clipboard" else if fmt == 2 then "" else "promised")
  }
  print "clipboard-test: local eager and promise\n"
}

-- Two gestures can refer to the same generation. The older
-- snapshot still answers, and releasing it leaves the newer one.
fn main startup rchan std.gateway.Boot = {
  use std.ui
  var home = try std.gateway.open startup
  var win = ui.windowon (clone home.out) (clone home.inbox)
  let granted = home.clipboard
  var port = try granted
  print "clipboard-test: ready\n"
  loop {
    if ui.due () then ui.frame (ref win) {
      ui.text "Clipboard round trip" 0x3C003C003C003C00
      keys (ref port)
    } else select {
      recv win.inbox message => ui.handle (try message)
      recv port.inbox packet => provider (ref port) (try packet)
    }
  }
}

-- The keys that came, read in the description, where the kit has them in
-- the order they came among the clicks: Paste enumerates and selects the
-- second private format, L and R publish and read locally, and Return
-- publishes what Paste selected.
fn keys port ref std.clipboard.Link = {
  use std.ui
  for i in 0..ui.keyn {
    if ui.keyevents[i].logical == 118 && ui.keyevents[i].modifiers == std.scene.MOD_META then {
      let previous = if selected then lease else u64 0
      enumerate port ui.keyevents[i].gesture
      if previous != 0 && lease != 0 then {
        assert previous != lease && read port previous 3
        assert std.clipboard.emit port { op = std.clipboard.RELEASE, offer = previous } ""
      }
      selected = lease != 0 && read port lease 2
      if selected then {
        print "clipboard-test: selected second private\n"
        if previous != 0 then print "clipboard-test: independent native snapshots\n"
      }
    }
    if ui.keyevents[i].logical == 108 then putlocal port
    if ui.keyevents[i].logical == 114 then getlocal port
    if selected && ui.keyevents[i].logical == ui.KEY_ENTER then {
      selected = false
      publish port
    }
  }
  ui.used ui.keyn
}
