-- Each message carries one piece of one clipboard offer. Identifiers and
-- contents are bytes. Only a client choosing a representation decodes them.
const IMPORT byte = 1

const BEGIN byte = 2
const FORMAT byte = 3
const DATA byte = 4
const END_DATA byte = 5
const PUBLISH byte = 6
const READ byte = 7
const DONE byte = 8
const RELEASE byte = 9
const CANCEL byte = 10
const OK byte = 0
const STALE byte = 1
const GONE byte = 2
const LIMIT byte = 3
const DENIED byte = 4
const INVALID byte = 5
const HEADER int = 17
const MAX_PACKET int = 3990
const CHUNK int = MAX_PACKET - HEADER

fn textformat -> str = "public.utf8-plain-text"

type Link = rec out wchan arr byte, inbox rchan arr byte

type Head = rec
  op byte,
  request u32,
  offer u64,
  item u16,
  format u16

fn header p str -> Head = Head { op = p[0], request = load u32 p 1, offer = load u64 p 5, item = load u16 p 13, format = load u16 p 15 }

fn packet h Head, body str -> arr byte = {
  assert body.len <= CHUNK
  var bytes = arr MAX_PACKET byte
  bytes[0] = h.op
  store bytes 1 h.request
  store bytes 5 h.offer
  store bytes 13 h.item
  store bytes 15 h.format
  for i in 0..body.len { bytes[HEADER + i] = body[i] }
  copy bytes[0..HEADER + body.len]
}

fn emit port ref Link, h Head, body str -> bool = send port.out (packet h body)
fn begin port ref Link, request u32, offer u64, count u16 -> bool = emit port Head { op = BEGIN, request = request, offer = offer } (encode count)

fn format port ref Link, h Head, name str, promised bool -> bool = {
  if name.len < 1 || name.len > 255 then return false
  var bytes = arr 256 byte
  if promised then bytes[0] = 1
  for i in 0..name.len { bytes[1 + i] = name[i] }
  emit port Head { op = FORMAT, request = h.request, offer = h.offer, item = h.item, format = h.format } bytes[0..name.len + 1]
}

fn payload port ref Link, head Head, bytes str -> bool = {
  var h = head
  var off = 0
  h.op = DATA
  while off < bytes.len {
    let end = if bytes.len - off > CHUNK then off + CHUNK else bytes.len
    if !emit port h bytes[off..end] then return false
    off = end
  }
  h.op = END_DATA
  emit port h ""
}

fn publishtext port ref Link, id u32, text str -> bool = {
  let h = Head { request = id, offer = u64 id }
  begin port id h.offer 1 && format port h (textformat ()) false && payload port h text && emit port Head { op = PUBLISH, request = id, offer = h.offer } ""
}

fn paste port ref Link, id u32, gesture u32 -> bool = emit port Head { op = IMPORT, request = id } (encode (u64 gesture))

-- A cell started with the clipboard grant receives a direct service port.
-- Graphical clients can use sceneout and scenein with std.ui.windowon.
type Client = rec clipboard Link, sceneout opt wchan scene.Msg, scenein opt rchan scene.Msg

fn open -> opt Client = {
  let unused, boot = endpoint gateway.Boot
  var scenegrant = try recv boot
  var grant = try recv boot
  if scenegrant.kind != u32 sys.BootClient || grant.kind != u32 sys.BootClient || grant.flags != 0x80000000 then return None
  if let out = grant.gpusend then if let inbox = grant.gpurecv then {
    return Some Client { clipboard = Link { out = out, inbox = inbox }, sceneout = scenegrant.send, scenein = scenegrant.recv }
  }
  None
}
