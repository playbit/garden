-- sys.llm.tok: the model's tokenizer in the llm cell (docs/llm_plan.md,
-- step 10), byte-level BPE as llama.cpp runs it for tokenizer.ggml.pre
-- "qwen4", with the vocabulary and the merges read from the GGUF in
-- sys.llm.MODEL. It gives tools/qwen4/tok.c's tokens, id for id. Asked to,
-- encode first cuts out the control tokens written as text, each in turn,
-- longest first. Each run of other text is split into words by the
-- pre-tokenizer, tokenizer.json's regex written out as tok.c has it:
--
--   (?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+|\p{N}|
--    ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*|\s*[\r\n]+|\s+(?!\S)|\s+
--
-- A word whose bytes are a token is that token. Otherwise its bytes start
-- as their byte tokens, and the adjacent pair of the lowest merge rank
-- merges, the leftmost of a rank, until no pair has one.
--
-- The tables hold each token's bytes, not its GPT-2 byte-level text: a
-- word is looked up as it is, and a piece is a slice of the table. Only a
-- token whose text is the byte-level text of its bytes can be a word's or
-- a merge's, as in tok.c. A control token keeps its text too, which is
-- what encode finds in text and special names. A cell has one tokenizer:
-- the tables are globals that load fills, sized to the vocabulary's
-- limits, and encode's grow with the text.

-- Token ids at most (18 bits, as ranks packs them), merges, and the
-- tokens' bytes at most; the model has 248,320 tokens, 247,587 merges and
-- 1,846,157 bytes.
const VOCAB_MAX int = 262144

const STARTS int = 262145
const MERGES_MAX int = 262144
const BYTES_MAX int = 2097152

-- The slots of each open-addressing table, a power of two at least twice
-- what it holds, and the mask that makes a hash one of them.
const SLOTS int = 524288

const MASK u64 = 524287

-- Control tokens at most, and the bytes of one's text; the model has 33
-- of at most 21.
const CONTROLS_MAX int = 256

const CONTROL_LEN int = 64

-- A merge's bytes at most, the space between its two texts aside (tok.c's
-- buffer).
const MERGE_LEN int = 1024

-- tokenizer.ggml.token_type: a normal token, a control token and a
-- user-defined one, which this refuses as tok.c does.
const NORMAL byte = 1

const CONTROL byte = 3
const USER i32 = 4

-- A code point's flag beside those of sys.llm.unicode: inside Unicode,
-- below 0x110000.
const INSIDE byte = 16

-- A control token: its id and its text.
type Control = rec id i32, text buffer CONTROL_LEN byte

-- A code point and the offset of its successor in the normalized text.
type Cp = rec c u32, next int, f byte

-- BPE keeps a 24-byte symbol and up to two 40-byte heap pairs per byte of
-- one word. At 256 KiB their backing is at most 26 MiB, plus stack mappings.
const WORD_BYTES int = 262144

-- A symbol of the word being merged: its token and its neighbors' places,
-- -1 and the word's length past its ends. A symbol merged into the one
-- before it has the token -1.
type Sym = rec id int, prev int, next int

-- Two adjacent symbols that a merge joins: the merge's rank, the symbols'
-- places, and their tokens when the pair was seen.
type Pair = rec
  rank int,
  left int,
  right int,
  a int,
  b int

-- The vocabulary's tokens and merges.
global count int

global nmerges int

-- Each token's bytes, in id order: token i's are pieces[starts[i]] up to
-- pieces[starts[i + 1]].
global pieces arr BYTES_MAX byte

global starts arr STARTS u32
global types arr VOCAB_MAX byte

-- The tokens by their bytes: in each slot 0, or a token's id plus one.
global ids arr SLOTS u32

-- The merges by their pair of tokens: in each slot 0, or (left << 18 |
-- right) << 20 | rank + 1.
global ranks arr SLOTS u64

-- The token each merge makes, by rank.
global merged arr MERGES_MAX i32

-- The token of each byte.
global bytetokens arr 256 int

-- The control tokens, the longest text first, then by id.
global controls arr CONTROLS_MAX Control

global ncontrols int

-- The tokens that end generation.
global eogs arr 8 int

global neogs int

-- GPT-2's byte-level code point of each byte, and the byte of each such
-- code point, -1 for none.
global bytecps arr 256 u32

global cpbytes arr 512 int

-- The flags of each code point below 0x10000, and sys.llm.unicode's
-- ranges as numbers for those above.
global bmp arr 65536 byte

global ranges arr unicode.COUNT u32

-- A merge's two texts as bytes, while load reads it.
global halves arr MERGE_LEN byte

-- encode's work: the run's normalized UTF-8 bytes as words are
-- cut from it; the control token found at each byte of the text, -1 for
-- none and -2 inside one; and the symbols and pairs of the word being
-- merged, the pairs a heap of npairs, by rank and then place.
global run buffer byte

global marks buffer int
global syms buffer Sym
global pairs buffer Pair
global npairs int

-- Builds the tables from the GGUF's tokenizer keys, which
-- sys.llm.gguf.parse read: tokenizer.ggml.pre, which must be qwen4,
-- tokens, token_type, merges and eos_token_id. A vocabulary that tok.c
-- refuses, or one past this one's limits, ends the cell with why.
fn load = {
  if let pre = gguf.string "tokenizer.ggml.pre" then {
    if !same MODEL[pre.offset..pre.offset + pre.count] "qwen4" then fail "tokenizer.ggml.pre is not qwen4" ""
  } else {
    fail "no tokenizer.ggml.pre" ""
  }
  let tokens, n = array "tokenizer.ggml.tokens" gguf.STRING
  let typed, ntypes = array "tokenizer.ggml.token_type" gguf.INT32
  let merges, nm = array "tokenizer.ggml.merges" gguf.STRING
  let eos = if let e = gguf.u32value "tokenizer.ggml.eos_token_id" then int e else -1
  if n == 0 || n > VOCAB_MAX || ntypes != n then fail "no tokens, more than VOCAB_MAX, or not a type each" ""
  if nm > MERGES_MAX then fail "more merges than MERGES_MAX" ""
  if eos < 0 || eos >= n then fail "no tokenizer.ggml.eos_token_id of a token" ""
  count = n
  nmerges = nm
  ncontrols = 0
  classes ()
  var k = 0
  for b in 0..256 {
    let keep = b >= 33 && b <= 126 || b >= 161 && b <= 172 || b >= 174
    bytecps[b] = if keep then u32 b else u32 (256 + k)
    if !keep then k = k + 1
  }
  for c in 0..512 { cpbytes[c] = -1 }
  for b in 0..256 { cpbytes[int bytecps[b]] = b }
  for i in 0..SLOTS {
    ids[i] = 0
    ranks[i] = 0
  }
  for i in 0..n {
    let t = gguf.i32at (typed + 4 * i)
    if t == USER then fail "user-defined tokens are not supported" ""
    if t < 0 || t > 255 then fail "a token type past 255" ""
    types[i] = byte t
  }
  readtokens tokens
  for b in 0..256 {
    var one = arr 1 byte
    one[0] = byte b
    bytetokens[b] = find one
    if bytetokens[b] < 0 then fail "a byte has no token" ""
  }
  readmerges merges
  neogs = 1
  eogs[0] = eos
  addeog "<|im_end|>"
  addeog "<|endoftext|>"
  addeog "<|fim_pad|>"
  addeog "<|repo_name|>"
  addeog "<|file_sep|>"
}

-- Appends the tokens of text to out. With special, control tokens written
-- as text are those tokens; without, a control token's text is text like
-- any other.
fn encode text str, special bool, out ref buffer i32 -> bool = {
  if !special || !cut text then return split text out
  var p = 0
  while p < text.len {
    if out.len >= ops.MAX_CTX then return false
    let k = marks[p]
    if k >= 0 then {
      push out controls[k].id
      p = p + controls[k].text.len
    } else {
      var q = p + 1
      while q < text.len && marks[q] == -1 { q = q + 1 }
      if !split text[p..q] out then return false
      p = q
    }
  }
  true
}

-- A token's bytes, a slice of the table that holds until the next load;
-- none for a token that is not a normal one, as a control token.
fn piece id i32 -> str = {
  if id < 0 || int id >= count || types[int id] != NORMAL then return pieces[0..0]
  bytes (int id)
}

-- Whether a token ends generation.
fn eog id i32 -> bool = {
  for k in 0..neogs { if eogs[k] == int id then return true }
  false
}

-- The control token whose text is name, as the chat template names them
-- (<|im_start|>); -1 when there is none.
fn special name str -> i32 = {
  for k in 0..ncontrols { if same controls[k].text name then return controls[k].id }
  -1
}

-- Reads the tokens' texts from the blob at p on: each token's bytes into
-- pieces, and into ids when its text is their byte-level text, a later
-- token of the same bytes in place of an earlier one, as llama.cpp's
-- token_to_id has it; and a control token's text into controls.
fn readtokens p0 int = {
  var p = p0
  var used = 0
  starts[0] = 0
  for i in 0..count {
    let text = gguf.stringat p
    let len = text.len
    if used > BYTES_MAX - len then fail "the tokens' bytes pass BYTES_MAX" ""
    let n, plain = decode text pieces[used..used + len]
    used = used + n
    starts[i + 1] = u32 used
    if plain then insert i
    if types[i] == CONTROL then addcontrol i text
    p = p + 8 + len
  }
}

-- The bytes of a byte-level text into dst, and whether the text is their
-- byte-level text: each code point a byte's, as UTF-8 writes it. A code
-- point that is no byte's keeps its UTF-8 bytes, as tok.c's tok_piece
-- keeps it.
fn decode text str, dst view byte -> int, bool = {
  var n = 0
  var plain = true
  var i = 0
  while i < text.len {
    let c, next = utf8 text i
    if c < 512 && cpbytes[int c] >= 0 then {
      dst[n] = byte cpbytes[int c]
      n = n + 1
      if next - i != (if c < 128 then 1 else 2) then plain = false
    } else {
      for j in i..next {
        dst[n] = text[j]
        n = n + 1
      }
      plain = false
    }
    i = next
  }
  n, plain
}

-- Reads the merges from the blob at p on, each "left right" by rank, split
-- at the first space after the first byte: the pair of tokens into ranks,
-- where the first rank of a pair stands, and the token the two texts make
-- into merged.
fn readmerges p0 int = {
  var p = p0
  for r in 0..nmerges {
    let text = gguf.stringat p
    let len = text.len
    var space = 1
    while space < len && text[space] != 32 { space = space + 1 }
    if space >= len || len - 1 > MERGE_LEN then fail "a merge is not two texts" ""
    let nl, plainl = decode text[0..space] halves[0..MERGE_LEN]
    let nr, plainr = decode text[space + 1..len] halves[nl..MERGE_LEN]
    if !plainl || !plainr then fail "a merge's text is not byte-level text" ""
    let a = find halves[0..nl]
    let b = find halves[nl..nl + nr]
    let m = find halves[0..nl + nr]
    if a < 0 || b < 0 || m < 0 then fail "a merge names a text that is not a token" ""
    addmerge a b r
    merged[r] = i32 m
    p = p + 8 + len
  }
}

-- Puts control token i of text t into controls after those with texts as
-- long or longer: the longest first, and those of a length by id, as
-- tok.c sorts them.
fn addcontrol i int, t str = {
  if t.len == 0 || t.len > CONTROL_LEN then fail "a control token's text is empty or past CONTROL_LEN" ""
  if ncontrols == CONTROLS_MAX then fail "more control tokens than CONTROLS_MAX" ""
  var place = ncontrols
  while place > 0 && controls[place - 1].text.len < t.len {
    controls[place] = controls[place - 1]
    place = place - 1
  }
  var c = Control { id = i32 i }
  for b in t { push c.text b }
  controls[place] = c
  ncontrols = ncontrols + 1
}

-- Adds the token of a text to those that end generation, as llama.cpp
-- decides them for this vocabulary beside the EOS token: when there is
-- one and it is not the EOS token.
fn addeog text str = {
  let id = find text
  if id >= 0 && id != eogs[0] then {
    eogs[neogs] = id
    neogs = neogs + 1
  }
}

-- Fills bmp and ranges from sys.llm.unicode's table.
fn classes = {
  for r in 0..unicode.COUNT {
    var v = u32 0
    for j in 0..7 { v = v << 4 | hexdigit unicode.RANGES[7 * r + j] }
    ranges[r] = v
  }
  for r in 0..unicode.COUNT {
    let first = int (ranges[r] >> 4)
    let end = if r + 1 < unicode.COUNT then int (ranges[r + 1] >> 4) else 0x110000
    let f = byte (ranges[r] & 15) | INSIDE
    for c in first..(if end < 65536 then end else 65536) { bmp[c] = f }
  }
}

fn hexdigit c byte -> u32 = if c >= 97 then u32 c - 87 else u32 c - 48

-- A code point's flags: sys.llm.unicode's, and INSIDE.
fn flags c u32 -> byte = {
  if c < 65536 then return bmp[int c]
  if c >= 0x110000 then return 0
  var lo = 0
  var hi = unicode.COUNT
  while hi - lo > 1 {
    let mid = (lo + hi) / 2
    if ranges[mid] >> 4 <= c then lo = mid else hi = mid
  }
  byte (ranges[lo] & 15) | INSIDE
}

-- Finds the control tokens in text as llama.cpp's tokenizer_st_partition
-- cuts them out: each in turn, the longest first, at each place, left to
-- right, where its text is whole in text no other was cut from. Says
-- whether there was one; then marks holds them.
fn cut text str -> bool = {
  var found = false
  for k in 0..ncontrols {
    let c = ref controls[k]
    let len = c.text.len
    var p = 0
    while p <= text.len - len {
      if text[p] == c.text[0] && (!found || clear p len) && same text[p..p + len] c.text then {
        if !found then {
          trim marks
          for _ in 0..text.len { push marks (-1) }
          found = true
        }
        marks[p] = k
        for j in p + 1..p + len { marks[j] = -2 }
        p = p + len
      } else {
        p = p + 1
      }
    }
  }
  found
}

-- Whether no control token was cut from marks[p] up to marks[p + len].
fn clear p int, len int -> bool = {
  for j in p..p + len { if marks[j] != -1 then return false }
  true
}

-- Appends the tokens of a run of text that has no control token cut from
-- it: its code points, each byte that starts no UTF-8 sequence U+FFFD, are
-- cut into words as tok.c's run_tokens cuts them, and each word is made
-- tokens.
fn split text str, out ref buffer i32 -> bool = {
  trim run
  var i = 0
  while i < text.len {
    let c, next = utf8 text i
    put c
    i = next
  }
  let bytes = run[0..run.len]
  var pos = 0
  while pos < bytes.len {
    let end = wordend bytes pos
    if out.len >= ops.MAX_CTX || end - pos > WORD_BYTES then return false
    word bytes[pos..end] out
    pos = end
  }
  true
}

-- At end of input the sentinel belongs to no Unicode class.
fn point text str, i int -> Cp = {
  if i == text.len then return Cp { c = 0xffffffff, next = i }
  let c, next = utf8 text i
  Cp { c, next, flags c }
}

-- Read the regex alternatives in order, keeping only their lookahead.
-- Offsets are in the normalized UTF-8 text, so the word goes straight to BPE.
fn wordend text str, start int -> int = {
  let first = point text start
  let second = point text first.next
  let letters = unicode.LETTER | unicode.MARK
  let classed = unicode.SPACE | letters | unicode.NUMBER
  if first.c == 39 then {
    let c1 = lower second.c
    if c1 == 115 || c1 == 116 || c1 == 109 || c1 == 100 then return second.next
    let third = point text second.next
    let c2 = lower third.c
    if c1 == 114 && c2 == 101 || c1 == 118 && c2 == 101 || c1 == 108 && c2 == 108 then return third.next
  }
  var pos = first.next
  var current = second
  if first.c != 13 && first.c != 10 && first.f & unicode.NUMBER == 0 && (first.f | second.f) & letters != 0 then {
    while current.f & letters != 0 {
      pos = current.next
      current = point text pos
    }
    return pos
  }
  if first.f & unicode.NUMBER != 0 then return pos
  if first.c != 32 then {
    pos = start
    current = first
  }
  if current.f & classed == 0 && first.f & INSIDE != 0 then {
    while current.f & classed == 0 && current.f & INSIDE != 0 {
      pos = current.next
      current = point text pos
    }
    while current.c == 13 || current.c == 10 {
      pos = current.next
      current = point text pos
    }
    return pos
  }
  pos = start
  current = first
  var previous = start
  var newline = start
  while current.f & unicode.SPACE != 0 {
    previous = pos
    pos = current.next
    if current.c == 13 || current.c == 10 then newline = pos
    current = point text pos
  }
  if newline > start then return newline
  if previous > start && pos < text.len then return previous
  if pos > start then pos else first.next
}

fn lower c u32 -> u32 = if c >= 65 && c <= 90 then c + 32 else c

-- Appends the tokens of a word: its own token when its bytes are one;
-- else its bytes' tokens, merged a pair at a time, the pair of the lowest
-- rank first and the leftmost of a rank, as tok.c merges them.
fn word w str, out ref buffer i32 = {
  let whole = find w
  if whole >= 0 then {
    push out (i32 whole)
    return
  }
  trim syms
  for i in 0..w.len { push syms Sym { id = bytetokens[int w[i]], prev = i - 1, next = i + 1 } }
  npairs = 0
  for i in 1..w.len { candidate (i - 1) i }
  while npairs > 0 {
    let p = pop ()
    if syms[p.left].id == p.a && syms[p.left].next == p.right && syms[p.right].id == p.b then {
      let after = syms[p.right].next
      syms[p.left].id = int merged[p.rank]
      syms[p.left].next = after
      syms[p.right].id = -1
      if after < w.len then syms[after].prev = p.left
      if syms[p.left].prev >= 0 then candidate syms[p.left].prev p.left
      if after < w.len then candidate p.left after
    }
  }
  var i = 0
  while i < w.len {
    push out (i32 syms[i].id)
    i = syms[i].next
  }
}

-- Puts the pair of the symbols at left and right into the heap when a
-- merge joins their tokens.
fn candidate left int, right int = {
  let a = syms[left].id
  let b = syms[right].id
  let r = rank a b
  if r < 0 then return
  if npairs < pairs.len then {
    pairs[npairs] = Pair { r, left, right, a, b }
  } else {
    push pairs Pair { r, left, right, a, b }
  }
  var i = npairs
  npairs = npairs + 1
  while i > 0 && before pairs[i] pairs[(i - 1) / 2] {
    swap i ((i - 1) / 2)
    i = (i - 1) / 2
  }
}

-- Takes the first pair from the heap.
fn pop -> Pair = {
  let top = pairs[0]
  npairs = npairs - 1
  pairs[0] = pairs[npairs]
  var i = 0
  loop {
    var m = i
    if 2 * i + 1 < npairs && before pairs[2 * i + 1] pairs[m] then m = 2 * i + 1
    if 2 * i + 2 < npairs && before pairs[2 * i + 2] pairs[m] then m = 2 * i + 2
    if m == i then break
    swap i m
    i = m
  }
  top
}

-- Whether pair x merges before pair y: of a lower rank, or of the same and
-- to the left.
fn before x Pair, y Pair -> bool = x.rank < y.rank || x.rank == y.rank && x.left < y.left

fn swap i int, j int = {
  let t = pairs[i]
  pairs[i] = pairs[j]
  pairs[j] = t
}

-- The token whose bytes are text, -1 for none.
fn find text str -> int = {
  var s = slot text
  loop {
    if ids[s] == 0 then return -1
    let t = int ids[s] - 1
    if same (bytes t) text then return t
    s = (s + 1) % SLOTS
  }
}

-- Puts token i into ids by its bytes, in place of an earlier token of the
-- same bytes.
fn insert i int = {
  let text = bytes i
  var s = slot text
  while ids[s] != 0 && !same (bytes (int ids[s] - 1)) text { s = (s + 1) % SLOTS }
  ids[s] = u32 (i + 1)
}

-- The slot where the search for a text starts: FNV-1a of its bytes.
fn slot text str -> int = {
  var h = u64 2166136261
  for b in text { h = (h ^ u64 b) * 16777619 & 0xffffffff }
  int ((h ^ h >> 15) & MASK)
}

-- The rank of the merge of tokens a and b, -1 for none.
fn rank a int, b int -> int = {
  let key = u64 a << 18 | u64 b
  var s = pairslot a b
  loop {
    let e = ranks[s]
    if e == 0 then return -1
    if e >> 20 == key then return int (e & 0xfffff) - 1
    s = (s + 1) % SLOTS
  }
}

-- Puts the merge of tokens a and b at rank r into ranks, unless an earlier
-- rank has it.
fn addmerge a int, b int, r int = {
  let key = u64 a << 18 | u64 b
  var s = pairslot a b
  while ranks[s] != 0 && ranks[s] >> 20 != key { s = (s + 1) % SLOTS }
  if ranks[s] == 0 then ranks[s] = key << 20 | u64 (r + 1)
}

fn pairslot a int, b int -> int = {
  let h = u64 a * 0x9e3779b1 + u64 b * 0x85ebca77
  int ((h ^ h >> 16) & MASK)
}

-- Token t's bytes.
fn bytes t int -> str = pieces[int starts[t]..int starts[t + 1]]

-- The code point at byte i of text and the byte after it, as llama.cpp's
-- unicode_cpt_from_utf8 reads it: a byte that starts no sequence, or a
-- sequence cut short, is U+FFFD of one byte.
fn utf8 text str, i int -> u32, int = {
  let b = text[i]
  let k = if b < 0x80 then 1 else if b & 0x40 == 0 then 0 else if b & 0x20 == 0 then 2 else if b & 0x10 == 0 then 3 else if b & 0x08 == 0 then 4 else 0
  if k == 0 || i + k > text.len then return 0xfffd, i + 1
  var c = match k {
    1 => u32 b
    2 => u32 (b & 0x1f)
    3 => u32 (b & 0x0f)
    _ => u32 (b & 0x07)
  }
  for j in 1..k {
    let t = text[i + j]
    if t & 0xc0 != 0x80 then return 0xfffd, i + 1
    c = c << 6 | u32 (t & 0x3f)
  }
  c, i + k
}

-- Appends a code point's UTF-8 to run, four bytes for any past 0xffff.
fn put c u32 = {
  if c < 0x80 then {
    push run (byte c)
  } else if c < 0x800 then {
    push run (byte (0xc0 | c >> 6))
    push run (byte (0x80 | c & 63))
  } else if c < 0x10000 then {
    push run (byte (0xe0 | c >> 12))
    push run (byte (0x80 | c >> 6 & 63))
    push run (byte (0x80 | c & 63))
  } else {
    push run (byte (0xf0 | c >> 18))
    push run (byte (0x80 | c >> 12 & 63))
    push run (byte (0x80 | c >> 6 & 63))
    push run (byte (0x80 | c & 63))
  }
}

-- An array key's offset in the blob and its elements, which must be of
-- kind; the cell ends when there is none.
fn array name str, kind u32 -> int, int = {
  if let k = gguf.array name then if k.elemkind == kind then return k.offset, k.count
  fail "no array of the type it must be: " name
  0, 0
}

-- Whether two strings are the same bytes.
fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- Ends the cell with why and what it is about.
fn fail why str, what str = {
  print "sys.llm.tok: " why what "\n"
  panic why
}
