-- tests.llmtok: sys.llm.tok and sys.llm.chat on the model's vocabulary,
-- read from its blob in Garden's filesystem (docs/llm_plan.md, step 10),
-- against tools/qwen4/q4's tokenizer on the Mac. Init's payload grant,
-- fsclient= with fspayload=<Blob ID>, gives the session. This loads the
-- tokenizer and prints the vocabulary's numbers, its control tokens and
-- some pieces; then each text of CORPUS made tokens with control tokens
-- off and on (the count, a hash and the first ids), and the pieces of the
-- first put back together against the text; then each conversation of
-- the corpus rendered by sys.llm.chat. tools/qwen4/tokcheck.py prints the
-- same lines from q4 tok; the two are the same but for the lines that
-- start with "time:".
--
-- CORPUS is records, each a line "@@@@ <label>" and the text after it, up
-- to the newline before the next record or the end. A label "chatN
-- <role>" makes its text a message of conversation N too.
-- _build/garden boot -n llmstore incognito=1 offscreen=1 service=0 fs=0 gateway=1 fsclient=2 fspayload=<Blob ID> _build/apps/fs.g.bin _build/apps/gateway.bin _build/tests/llmtok.g.bin
-- python3 tools/qwen4/tokcheck.py <model>.gguf src/tests/llmtok/corpus.txt
-- run: vocab: <n> tokens, <n> merges, <n> control tokens, eog <ids>
-- run: control <id> <text>
-- run: special <text> <id>
-- run: piece <id> <bytes, escaped> eog <true|false>
-- run: encode <label> plain|special: <bytes> bytes, <n> tokens, hash <hex>, first <ids>
-- run: back <label>: same | <bytes> bytes, first difference at <offset>
-- run: chat <N>: <n> tokens, hash <hex>, first <ids>, last <ids>
-- run: time: load <ms> ms; encode <bytes> bytes into <n> tokens in <us> us, <n> tokens a second
-- run: time: chat <N>, <bytes> bytes into <n> tokens in <us> us
const CORPUS str = blob "58HJdcy1ZnpGYGxKp9Beky16uPD6AwqF8aVmHXbsYZfn"

fn main = {
  use sys.llm std.fs
  let _, boot = endpoint fs.Session
  let s = try recv boot
  if llm.blob.open s != fs.Ok then {
    print "llmtok: the blob's first range was refused\n"
    exit 1
  }
  llm.gguf.parse ()
  let before = monotime ()
  llm.tok.load ()
  let loaded = monotime ()
  vocabulary ()
  var ids = buffer i32
  var bytes = 0
  var tokens = 0
  var spent = 0ns
  var p = 0
  while p < CORPUS.len {
    let l0, l1, a, b = record p
    for special in 0..2 {
      trim ids
      let t0 = monotime ()
      llm.tok.encode CORPUS[a..b] (special == 1) (ref ids)
      spent = spent + (monotime () - t0)
      bytes = bytes + b - a
      tokens = tokens + ids.len
      print "encode " CORPUS[l0..l1] (if special == 1 then " special: " else " plain: ") (b - a) " bytes, " ids.len " tokens, hash " (hex (idhash ids)) ", first"
      for i in 0..(if ids.len < 10 then ids.len else 10) { print " " ids[i] }
      print "\n"
      if special == 0 then back CORPUS[l0..l1] CORPUS[a..b] ids
    }
    p = b + 1
  }
  chats ()
  print "time: load " ((loaded - before) / 1ms) " ms; encode " bytes " bytes into " tokens " tokens in " (spent / 1us) " us, " (tokens * 1000000 / (spent / 1us + 1)) " tokens a second\n"
}

-- The vocabulary's numbers, its control tokens in the order encode tries
-- them, the ids of some control tokens by name and some tokens' pieces.
fn vocabulary = {
  use sys.llm.tok
  print "vocab: " tok.count " tokens, " tok.nmerges " merges, " tok.ncontrols " control tokens, eog"
  for k in 0..tok.neogs { print " " tok.eogs[k] }
  print "\n"
  for k in 0..tok.ncontrols { print "control " tok.controls[k].id " " tok.controls[k].text "\n" }
  named "<|im_start|>"
  named "<|im_end|>"
  named "<think>"
  named "</think>"
  named "<|endoftext|>"
  named "<tts_text_bos>"
  named "<|im_end"
  named "hello"
  named ""
  showpiece 0
  showpiece 1
  showpiece 2
  showpiece 32
  showpiece 127
  showpiece 198
  showpiece 220
  showpiece 256
  showpiece 271
  showpiece 1000
  showpiece 50000
  showpiece 100000
  showpiece 200000
  showpiece 248043
  showpiece 248044
  showpiece 248045
  showpiece 248046
  showpiece 248063
  showpiece 248077
  showpiece 248319
  showpiece 248320
  showpiece (-1)
}

-- A control token's id by its name, -1 for none.
fn named name str = print "special " name " " (sys.llm.tok.special name) "\n"

-- A token's piece, escaped, and whether it ends generation.
fn showpiece id i32 = {
  var text = buffer 512 byte
  escape (ref text) (sys.llm.tok.piece id)
  print "piece " id " " text " eog " (sys.llm.tok.eog id) "\n"
}

-- The record of the corpus at p: where its label starts and ends, and
-- where its text starts and ends, at the newline before the next record or
-- the corpus's end.
fn record p int -> int, int, int, int = {
  assert same CORPUS[p..p + 5] "@@@@ "
  var e = p + 5
  while CORPUS[e] != 10 { e = e + 1 }
  var q = e + 1
  while q < CORPUS.len && !(CORPUS[q] == 10 && q + 6 <= CORPUS.len && same CORPUS[q + 1..q + 6] "@@@@ ") {
    q = q + 1
  }
  p + 5, e, e + 1, q
}

-- A text's tokens' pieces put back together, against the text: the same
-- for valid UTF-8, where U+FFFD's bytes stand for a byte that starts no
-- sequence.
fn back label str, text str, ids slice i32 = {
  var n = 0
  var differs = -1
  for id in ids {
    for b in sys.llm.tok.piece id {
      if differs < 0 && (n >= text.len || text[n] != b) then differs = n
      n = n + 1
    }
  }
  if differs < 0 && n != text.len then differs = n
  if differs < 0 then print "back " label ": same\n" else print "back " label ": " n " bytes, first difference at " differs "\n"
}

-- The conversations of the corpus, each rendered by sys.llm.chat from its
-- records in order, then the turn the model answers in.
fn chats = {
  var ids = buffer i32
  var name = buffer 64 byte
  var bytes = 0
  var t0 = monotime ()
  var p = 0
  while p < CORPUS.len {
    let l0, l1, a, b = record p
    let label = CORPUS[l0..l1]
    var conv = buffer 64 byte
    var role = buffer 16 byte
    if label.len > 5 && same label[0..4] "chat" then {
      var i = 0
      while label[i] != 32 { i = i + 1 }
      for c in label[0..i] { push conv c }
      for c in label[i + 1..label.len] { push role c }
    }
    if name.len > 0 && !same name conv then {
      finish name (ref ids) bytes t0
      trim name
    }
    if conv.len > 0 then {
      use sys.llm.chat std.llm
      if name.len == 0 then {
        for c in conv { push name c }
        trim ids
        bytes = 0
        t0 = monotime ()
        chat.start (ref ids)
      }
      bytes = bytes + b - a
      if same role "system" then chat.message llm.System CORPUS[a..b] (ref ids)
      if same role "user" then chat.message llm.User CORPUS[a..b] (ref ids)
      if same role "assistant" then chat.message llm.Assistant CORPUS[a..b] (ref ids)
    }
    p = b + 1
  }
  if name.len > 0 then finish name (ref ids) bytes t0
}

-- A conversation's last turn, its tokens' line and its time.
fn finish name str, ids ref buffer i32, bytes int, t0 MonoTime = {
  sys.llm.chat.prompt ids
  let spent = monotime () - t0
  print "chat " name ": " ids.len " tokens, hash " (hex (idhash ids)) ", first"
  for i in 0..(if ids.len < 16 then ids.len else 16) { print " " ids[i] }
  print ", last"
  for i in (if ids.len < 8 then 0 else ids.len - 8)..ids.len { print " " ids[i] }
  print "\n"
  print "time: chat " name ", " bytes " bytes into " ids.len " tokens in " (spent / 1us) " us\n"
}

-- FNV-1a of the ids' bytes, little-endian.
fn idhash ids slice i32 -> u64 = {
  var h = u64 2166136261
  for id in ids {
    let v = u64 (u32 id)
    for k in 0..4 { h = (h ^ v >> u64 (8 * k) & 255) * 16777619 & 0xffffffff }
  }
  h
}

-- Eight hexadecimal digits of a number below 2^32.
fn hex h u64 -> buffer 8 byte = {
  var out = buffer 8 byte
  for k in 0..8 { push out "0123456789abcdef"[int (h >> u64 (28 - 4 * k) & 15)] }
  out
}

-- Bytes on one line: printable ASCII as it is but the backslash, every
-- other byte as \xhh.
fn escape dst ref buffer 512 byte, s str = {
  for b in s {
    if b >= 32 && b < 127 && b != 92 then push dst b else {
      push dst 92
      push dst 120
      push dst "0123456789abcdef"[int (b >> 4)]
      push dst "0123456789abcdef"[int (b & 15)]
    }
  }
}

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}
