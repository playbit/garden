-- The llm cell's records, GLM1 (cell/llm.h, docs/llm_plan.md), for its
-- clients and for the cell. A client asks with ask, the conversation's
-- messages with text, then complete; the answer comes as Piece records, its
-- text as the model writes it, and one Done. A record is one message on
-- the client's Channel, at most RECORD_MAX bytes, and names its ask by an
-- id the client chose.

const MAGIC u32 = 0x314d4c47
const RECORD_MAX int = 4000

-- A text record's bytes at most: a record less its header and role.
const TEXT_MAX int = 3976

-- An answer's tokens at most.
const TOKENS_MAX u32 = 8192

-- A text record's flag: the first piece of a message.
const FIRST u32 = 1

type Kind = enum#u32 Ask#1 | Text#2 | Go#3 | Piece#4 | Done#5 | Cancel#6 | Ready#7
type Role = enum#u32 System#1 | User#2 | Assistant#3

-- How an answer ended: the model ended it, it reached its tokens, it was
-- refused or the engine failed (the Done's text says why), or the client
-- has too many asks out.
type Status = enum#u32 Stop#0 | Length#1 | Failed#2 | Busy#3

type Header = rec
  magic u32,
  kind u32,
  id u32,
  size u32

-- struct llm_ask and its header.
type AskRecord = rec
  magic u32,
  kind Kind,
  id u32,
  size u32,
  maxtokens u32,
  reserved u32

type TextRecord = rec
  magic u32,
  kind Kind,
  id u32,
  size u32,
  role Role,
  flags u32,
  bytes arr TEXT_MAX byte

-- struct llm_done: then, with Failed, why. On context exhaustion
-- prompttokens saturates at 1,048,576 and is a lower bound.
type Outcome = rec
  status Status,
  prompttokens u32,
  tokens u32,
  reserved u32,
  promptus u64,
  answerus u64

-- A client's end of its Channel to the llm cell.
type Client = rec out wchan scene.Msg

fn ask c ref Client, id u32, maxtokens u32 -> bool = send c.out (encode AskRecord { magic = MAGIC, kind = Ask, id = id, size = 8, maxtokens = maxtokens })

-- One message of the conversation, in records of TEXT_MAX bytes at most.
fn text c ref Client, id u32, role Role, t str -> bool = {
  var off = 0
  var flags = FIRST
  loop {
    let n = if t.len - off < TEXT_MAX then t.len - off else TEXT_MAX
    var r = TextRecord { magic = MAGIC, kind = Text, id = id, size = u32 (8 + n), role = role, flags = flags }
    for i in 0..n { r.bytes[i] = t[off + i] }
    let b = encode r
    if !send c.out (copy b[0..24 + n]) then return false
    off = off + n
    flags = 0
    if off >= t.len then return true
  }
}

-- The conversation is whole: the Go record.
fn complete c ref Client, id u32 -> bool = send c.out (encode Header { magic = MAGIC, kind = u32 Go, id = id })

-- Stop an ask. Pieces already on the channel still carry its old id.
fn cancel c ref Client, id u32 -> bool = send c.out (encode Header { magic = MAGIC, kind = u32 Cancel, id = id })

-- A record's header, when the bytes are one record whole.
fn header m str -> opt Header = {
  if m.len < 16 then return None
  if let h = decode Header m[0..16] then if h.magic == MAGIC && int h.size == m.len - 16 then return Some h
  None
}

fn payload m str -> str = if m.len < 16 then m[0..0] else m[16..m.len]

-- A Done record's fields, and its text after them.
fn done m str -> opt Outcome = if m.len < 48 then None else decode Outcome m[16..48]

fn why m str -> str = if m.len < 48 then m[0..0] else m[48..m.len]
