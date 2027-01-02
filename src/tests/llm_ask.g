-- tests.llm_ask: conversations with the llm cell itself (docs/llm_plan.md
-- 4, step 11, and 6, step 17), from a program in Home's place. With home=
-- on the line init gives this program Home's grants, the Channel to the
-- llm cell among them. Before the model is loaded it fills the cell with
-- conversations and drops them, six times. Then it has three at once,
-- which the cell answers in turn: a short one of Home's kind, a long one
-- past position 2,050 whose message is more than a Say holds, and the
-- short one again with 8 tokens at most. The first goes on with a second
-- message. The long one is asked again and goes on at once, so that the
-- engine reads only what is new, and a conversation that replays its
-- transcript, which the engine reads whole, must begin its answer alike.
-- After them come a conversation past 8,192 tokens, one past the
-- model's context, one whose word is too long, and conversations dropped
-- while they queue, while they are read and while they are answered.
-- Each answer's text is printed between braces, then its Done with the
-- times from its Go to the first Piece and from there to the Done, both
-- as the program sees them. tools/qwen4/serve.py gives the same text,
-- counts and finish for the same conversations, at the same max_tokens,
-- thinking off.
-- _build/garden boot -n llmstore incognito=1 offscreen=1 service=0 home=0 gateway=1 gpu=2 fs=3 llm=4 \
--   _build/tests/llm_ask.g.bin _build/apps/gateway.g.bin _build/apps/gpu.g.bin _build/apps/fs.g.bin _build/apps/llm.g.bin
-- run: llm_ask: ask <n>: {<the answer's text>}
-- run: llm_ask: ask <n>: done <status>, <n> tokens read, <n> written, <ms> ms to the first piece, <ms> ms after it<, why>
-- run: llm_ask: ok

const SYSTEM str = "You write G, the language of the Garden operating system. Reply with one code block holding only the complete definition asked for. Names may be written in full."
const SHORT str = "In namespace demo.math, add a function clamp that limits x to the range lo to hi, using the functions larger and smaller of the namespace."

-- The long ask's lines: LINES of them, numbered, then its question.
const LINES int = 110

const LINE str = ": the gpu cell relays each client's frames to vzrun, which runs them on Dawn.\n"
const QUESTION str = "Add a function lines that counts the lines of the notes above in a str."

fn main boot rchan std.gateway.Boot = {
  use std.llm sys.llm.ops sys.llm.tok
  var first = try recv boot
  var second = try recv boot
  let out, inbox = channel std.scene.Msg
  var h = std.gateway.Home { out = out, inbox = inbox }
  if !std.gateway.optionalgrants boot (ref h) then fail "a grant of Home's that is none"
  let models = if let m = h.llm then m else return fail "no Channel to the llm cell: llm= on the line"
  for _ in 0..6 {
    let a = asks (clone models) "x" 1
    let b = asks (clone models) "x" 1
    let c = asks (clone models) "x" 1
    let d = asks (clone models) "x" 1
    drop a
    drop b
    drop c
    drop d
  }
  var long = buffer byte
  for b in "Here are notes on the GPU:\n\n" { push long b }
  for k in 0..LINES {
    push long (digit (k / 100))
    push long (digit (k / 10 % 10))
    push long (digit (k % 10))
    for b in LINE { push long b }
  }
  push long 10
  for b in QUESTION { push long b }
  var one = asks (clone models) SHORT 64
  var two = asks (clone models) long[0..long.len] 64
  var three = asks (clone models) SHORT 8
  print "llm_ask: three asks sent; the long one's message is " long.len " bytes\n"
  let asked = answered 1 (ref one) llm.Stop
  let _ = answered 2 (ref two) llm.Stop
  let short = answered 3 (ref three) llm.Limit
  assert asked.prompttokens == short.prompttokens && short.tokens == 8
  drop two
  drop three
  try llm.say (ref one) llm.User "Add its opposite, wrap, in the same way."
  try llm.answer (ref one) 8
  let more = answered 4 (ref one) llm.Limit
  assert more.prompttokens > asked.prompttokens + asked.tokens && more.tokens == 8
  drop one
  resumes (clone models) long[0..long.len]
  var past = try llm.open (clone models)
  for _ in 0..4 { try llm.say (ref past) llm.User long[0..long.len] }
  try llm.answer (ref past) 1
  let read = answered 8 (ref past) llm.Limit
  assert read.prompttokens > 8192 && read.tokens == 1
  drop past
  var digits = buffer byte
  for _ in 0..ops.MAX_CTX { push digits 48 }
  var full = try llm.open (clone models)
  try llm.say (ref full) llm.User digits[0..digits.len]
  try llm.answer (ref full) 1
  let none = answered 9 (ref full) llm.Failed
  assert none.prompttokens == ops.MAX_CTX && none.tokens == 0
  assert tok.same none.why[0..none.why.len] "the prompt has at least 1,048,576 tokens and leaves no room to reply"
  var word = buffer byte
  for _ in 0..sys.llm.CONVERSATION_MAX { push word 97 }
  var oversized = try llm.open (clone models)
  try llm.say (ref oversized) llm.User word[0..word.len]
  try llm.answer (ref oversized) 1
  let refused = answered 10 (ref oversized) llm.Failed
  assert tok.same refused.why[0..refused.why.len] "one tokenizer word exceeds 256 KiB"
  drop full
  drop oversized
  drops (clone models) long[0..long.len]
  print "llm_ask: ok\n"
  drop first
  drop second
}

-- The long conversation goes on right after its answer, then again in a
-- conversation that says all of it. The two read the same tokens in other
-- chunks, so a close choice later in the answer can differ
-- (docs/llm_plan.md, A kept state). The start, past the fence and into the
-- code, must not.
fn resumes models wchan std.llm.Open, long str = {
  use std.llm
  let more = "Add its opposite, which counts the empty lines, in the same way."
  var kept = asks (clone models) long 64
  let before = answered 5 (ref kept) llm.Stop
  try llm.say (ref kept) llm.User more
  try llm.answer (ref kept) 256
  let after = answered 6 (ref kept) llm.Stop
  drop kept
  var whole = try llm.open models
  try llm.say (ref whole) llm.System SYSTEM
  try llm.say (ref whole) llm.User long
  try llm.say (ref whole) llm.Assistant before.text[0..before.text.len]
  try llm.say (ref whole) llm.User more
  try llm.answer (ref whole) 256
  let again = answered 7 (ref whole) llm.Stop
  assert again.prompttokens == after.prompttokens
  var same = 0
  while same < again.text.len && same < after.text.len && again.text[same] == after.text[same] {
    same = same + 1
  }
  print "llm_ask: the first " same " of " after.text.len " bytes are those of the whole read, of " again.text.len "\n"
  assert same >= 32
}

-- Four conversations fill the cell in each round. The first is dropped
-- while the engine reads it, or once its answer has begun, and another
-- while it queues. The two left are answered.
fn drops models wchan std.llm.Open, long str = {
  for writing in 0..2 {
    use std.llm
    var first = asks (clone models) (if writing == 1 then SHORT else long) 64
    let queued = asks (clone models) SHORT 64
    var third = asks (clone models) SHORT 1
    var fourth = asks (clone models) SHORT 1
    for event in first.events {
      match event {
        llm.Loading => { }
        llm.Waiting ahead => if ahead == 0 && writing == 0 then break
        llm.Piece _ => break
        llm.Done _ _ _ _ => fail "an answer whole before it was dropped"
      }
    }
    drop queued
    let t0 = monotime ()
    drop first
    let _ = answered (11 + writing * 3) (ref third) llm.Limit
    print "llm_ask: the next answer came " ((monotime () - t0) / 1ms) " ms after the " (if writing == 1 then "writing" else "reading") " was dropped\n"
    let _ = answered (12 + writing * 3) (ref fourth) llm.Limit
    drop third
    drop fourth
    var last = asks (clone models) SHORT 1
    let _ = answered (13 + writing * 3) (ref last) llm.Limit
  }
}

fn asks models wchan std.llm.Open, text str, maxtokens int -> std.llm.Chat = {
  use std.llm
  var chat = try llm.open models
  try llm.say (ref chat) llm.System SYSTEM
  try llm.say (ref chat) llm.User text
  try llm.answer (ref chat) maxtokens
  chat
}

type Answer = rec
  prompttokens int,
  tokens int,
  why buffer 128 byte,
  text buffer byte

-- The n-th answer printed, which must end so.
fn answered n int, c ref std.llm.Chat, want std.llm.Status -> Answer = {
  let t0 = monotime ()
  var t1 = t0
  var text = buffer byte
  for event in c.events {
    match event {
      std.llm.Loading => { }
      std.llm.Waiting _ => { }
      std.llm.Piece part => {
        if text.len == 0 then t1 = monotime ()
        for b in part { push text b }
      }
      std.llm.Done status why prompttokens tokens => {
        print "llm_ask: ask " n ": {" text[0..text.len] "}\n"
        print "llm_ask: ask " n ": done " (u32 status) ", " prompttokens " tokens read, " tokens " written, " ((t1 - t0) / 1ms) " ms to the first piece, " ((monotime () - t1) / 1ms) " ms after it"
        if why.len > 0 then print ", " why[0..why.len]
        print "\n"
        if status != want then fail "an answer of another status"
        return Answer { prompttokens, tokens, why, text }
      }
    }
  }
  fail "the llm cell ended the conversation"
  Answer { }
}

fn fail why str = {
  print "llm_ask: FAILED: " why "\n"
  exit 1
}
