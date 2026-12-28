-- A conversation with a language model (docs/llm_plan.md, section 6). A
-- program is given a Channel to a model. It opens a conversation on it,
-- says its messages and asks for an answer with Go. The answer comes as
-- Pieces, its text as the model writes it, and one Done. The next message
-- continues the same conversation. The program does not learn what model
-- answers or where it runs.
--
-- A system message comes first, if at all, and the last message before a
-- Go is the user's. What is said cannot be changed, and nothing is said
-- between a Go and its Done. Failed ends the conversation, and so does a
-- reader that closes: the model's program has gone, or this one had not
-- taken its events, so that Failed had no room or an answer waited for 30 s
-- in sys.llm. Dropping the Chat ends it from the other side, whatever the
-- model was doing.

-- The bytes of a message that one Say carries at most: a Turn is one
-- message on a Channel, of 4,000 bytes.
const PART_MAX int = 3900

-- A Piece's bytes at most. Small, because the Channels of a cell share
-- 64 KiB for the messages they hold.
const PIECE_MAX int = 240

-- An answer's tokens at most.
const TOKENS_MAX int = 8192

type Role = enum#u32 System#1 | User#2 | Assistant#3

-- How an answer ended: the model ended it, it reached its tokens or the
-- model's context, or it failed and why says so.
type Status = enum#u32 Stop#0 | Limit#1 | Failed#2

-- What the program sends. A message is a Say with first and the Says after
-- it without. Go asks for an answer of at most maxtokens.
type Turn = enum Say role Role, first bool, text buffer PART_MAX byte | Go maxtokens int

-- What the model sends for a Go. Loading and Waiting only inform: the model
-- is being loaded, or so many answers come before this one, 0 once the
-- model reads the conversation. A Piece may end in the middle of a
-- character. Done counts the conversation's tokens and the answer's.
type Event = enum Loading | Waiting ahead int | Piece text buffer PIECE_MAX byte | Done status Status, why buffer 128 byte, prompttokens int, tokens int

-- The model's ends of a conversation, and the program's.
type Open = rec turns rchan Turn, events wchan Event

type Chat = rec turns wchan Turn, events rchan Event

-- A conversation opened, or None when the model's program has gone. A
-- program that opens another passes a clone.
fn open models wchan Open -> opt Chat = {
  let turns, incoming = channel Turn 1
  let outgoing, events = channel Event 4
  if send models Open { incoming, outgoing } then return Some Chat { turns, events }
  None
}

-- Say one message. False when the conversation has ended. Its events then
-- hold a Done with the reason, unless the model's program has gone or they
-- had no room for it.
fn say c ref Chat, role Role, t str -> bool = {
  var off = 0
  loop {
    let n = if t.len - off < PART_MAX then t.len - off else PART_MAX
    var text = buffer PART_MAX byte
    for b in t[off..off + n] { push text b }
    if !send c.turns Say { role, off == 0, text } then return false
    off = off + n
    if off >= t.len then return true
  }
}

-- Ask for an answer to the conversation so far.
fn answer c ref Chat, maxtokens int -> bool = send c.turns Go { maxtokens }
