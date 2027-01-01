-- Review two revisions of a project and settle what only a person can.
--
-- A set is all files of one revision. It has the bytes of G and bindings. Any
-- other file stands for its bytes by their identity, so a set stays small, and
-- sets that have the same file share it. Source compares three sets and keeps
-- nothing. This namespace asks it, compares other files whole and says which
-- questions are still open. The candidate is an ordinary branch and the
-- decisions an ordinary file.
--
-- A set is given as sorted source_file frames, which DERIVE and REVIEW take
-- too (cell/source.h), or read from a project by sys.review.project.

type Hash = arr 32 byte

const BASE int = 0
const TARGET int = 1
const SOURCE int = 2
const CANDIDATE int = 3

-- The first seven are Source's (lang/edit_review.h). A conflict, a
-- competing name, a rebound caller, a whole file and an unread candidate
-- ask. A move is only pointed out.
type Kind = enum#u32 Nothing#0 | FromTarget#1 | FromSource#2 | OnBoth#3 | Conflict#4 | Competing#5 | Rebound#6 | Move#7 | Whole#8 | Unread#9

-- Bytes in a text. An absent alternative differs from an empty one.
type Span = rec present bool, start int, end int

-- key names the question and its exact alternatives. holds names what the
-- candidate has there. Name and pieces are in texts.
type Item = rec
  kind Kind,
  header bool,
  name Span,
  pieces arr 4 Span,
  key Hash,
  holds Hash

-- A constant that the four revisions do not all write alike, or that does
-- not come to the same in all. It asks nothing. A value that is present and
-- empty is one that does not check.
type Constant = rec name Span, written arr 4 Span, value arr 4 Span

-- Unknown when the constant is missing on a side or does not check there.
type Effect = enum#byte Same#0 | Changed#1 | Unknown#2

-- What the person answered. Target and Source ask for that side, which a
-- candidate has once it holds the side's text. Accepted takes exactly
-- what the candidate held when it was asked, whatever its text.
type Choice = enum#byte Target#0 | Source#1 | Accepted#2

type Decision = rec key Hash, holds Hash, choice Choice

-- What takes the source's side, by key: first the conflicts Source plans,
-- as many as names says, then whole files.
type Picks = rec names int, keys buffer byte

-- Unasked: nothing was compared since the inputs last changed. Planned:
-- planned holds a candidate, which is a proposal until it is reviewed. A
-- file that both sides changed and that cannot be compared by definition is
-- in it as the target has it. Its Whole item holds what the source has.
-- Compared: by definition, and the candidate checks. Unchecked: the
-- candidate has errors, in said. Files: by file, since some text is no G
-- Source could read, or some side has no G and said is empty. Unavailable: a
-- dependency is not here yet.
type Outcome = enum#byte Unasked#0 | Planned#1 | Compared#2 | Unchecked#3 | Files#4 | Unavailable#5 | Failed#6

-- One file of a set. Its path and bytes are in revisions. The project calls
-- it file, at a revision that has just these bytes, and blob names them. The
-- three are zero for a file that no project gave.
type Entry = rec
  path Span,
  bytes Span,
  file int,
  revision std.fs.Token,
  blob std.fs.Digest

-- A cell has one review open. The revisions are three sets and, when one
-- is judged, the candidate. An absent candidate is planned into planned.
global revisions buffer byte

global entries buffer Entry

-- Each is a part of entries, in the order of the paths.
global sets arr 4 Span

-- The revision of a project that each set is, by the digest of its name, or
-- zero when the set came from elsewhere.
global origins arr 4 Hash

-- The folder that the G source is in, with a slash, or nothing. Source reads
-- what is there and knows it by the rest of its path. A review has one, which
-- view takes from the revision that both sides share.
global top buffer 8 byte

-- What the last comparison found. Names and pieces are in texts.
global outcome Outcome

-- Which comparison this is. The first is of the inputs as they are now, and
-- the others are of what a candidate took in before, newest first. One of
-- those only asks what no comparison before it speaks for: a change it took
-- in that the candidate lacks, two names it has for one, and a caller that
-- means something else since.
global comparison int

-- What each comparison speaks for, once Source answered it.
type Spoken = rec comparison int, name Hash

global spoken buffer Spoken
global answered int

-- The request that may still be answered, and none once an input changes.
global asked opt Hash

global taken buffer byte
global items buffer Item
global texts buffer byte
global planned buffer byte
global changes buffer Item
global said buffer byte

-- The candidate's programs that a window can run, a full name a line. They
-- count while the outcome is Compared.
global programs buffer byte

-- What the constants come to. Edits are in items. These say what an edit
-- did to a value, its own or that of a constant nobody edited.
global constants buffer Constant

-- What the person accepted. The record in the project keeps these.
global decisions buffer Decision

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn before a str, b str -> bool = {
  let n = if a.len < b.len then a.len else b.len
  for i in 0..n { if a[i] != b[i] then return a[i] < b[i] }
  a.len < b.len
}

fn put out ref buffer byte, bytes str = { for b in bytes { push out b } }

fn reset = {
  forget ()
  trim revisions
  trim entries
  trim top
  sets = arr 4 Span
  origins = arr 4 Hash
  comparison = 0
}

-- Start with the first comparison again.
fn afresh = {
  trim spoken
  answered = 0
}

fn forget = {
  outcome = Unasked
  asked = None
  trim items
  trim changes
  trim programs
  trim constants
  trim texts
}

-- Take one set away, as before planning again.
fn release side int = {
  forget ()
  drop side
}

-- Let go of one set. The bytes that only it had stay until the next reset.
fn drop side int = {
  let old = sets[side]
  if !old.present then return
  sets[side] = Span { }
  origins[side] = arr 32 byte
  var moving = buffer Entry
  for e in entries { push moving e }
  trim entries
  for i in 0..moving.len { if i < old.start || i >= old.end then push entries moving[i] }
  for i in 0..4 {
    if sets[i].start < old.end then continue
    sets[i].start = sets[i].start - (old.end - old.start)
    sets[i].end = sets[i].end - (old.end - old.start)
  }
}

-- Replace a set. What any set has already is not kept twice.
fn give side int, set str = {
  forget ()
  let start = entries.len
  var pos = 0
  while pos < set.len {
    let f = try file set pos
    let path = set[f.path.start..f.path.end]
    pos = f.next
    var e = Entry { }
    for i in 0..4 {
      let n = seek i path
      if n < 0 || !same revisions[entries[n].bytes.start..entries[n].bytes.end] set[f.bytes.start..f.bytes.end] then continue
      e = entries[n]
      break
    }
    if !e.path.present then e = Entry { path = piece (ref revisions) path, bytes = piece (ref revisions) set[f.bytes.start..f.bytes.end] }
    push entries e
  }
  let count = entries.len - start
  drop side
  sets[side] = Span { true, entries.len - count, entries.len }
}

-- The entry that a set has by a path, or -1.
fn seek side int, path str -> int = {
  var low = sets[side].start
  var high = sets[side].end
  while low < high {
    let middle = (low + high) / 2
    if before (named middle) path then low = middle + 1 else high = middle
  }
  if low < sets[side].end && same (named low) path then low else -1
}

fn named n int -> view byte = revisions[entries[n].path.start..entries[n].path.end]

fn word out ref buffer byte, n int = {
  var bytes = arr 4 byte
  store bytes 0 (u32 n)
  put out bytes
}

-- ---- sets of files --------------------------------------------------------

type File = rec path Span, bytes Span, next int

-- A set this namespace made or Source checked. An invalid frame ends it.
fn file set str, start int -> opt File = {
  if start < 0 || set.len - start < 8 then return None
  let path = start + 8
  let bytes = path + int (load u32 set start)
  let end = bytes + int (load u32 set (start + 4))
  if end > set.len then return None
  Some File { Span { true, path, bytes }, Span { true, bytes, end }, (end + 7) / 8 * 8 }
}

fn find set str, path str -> opt File = {
  var pos = 0
  while pos < set.len {
    let f = try file set pos
    if same set[f.path.start..f.path.end] path then return Some f
    pos = f.next
  }
  None
}

-- Paths arrive in order.
fn add out ref buffer byte, path str, bytes str = {
  word out path.len
  word out bytes.len
  put out path
  put out bytes
  while out.len % 8 != 0 { push out 0 }
}

-- Source reads G by definition and bindings by name. The path begins where the
-- G source does.
fn text path str -> bool = same path "bindings" || path.len > 2 && same path[path.len - 2..path.len] ".g"

-- Whether Source reads this file of a project. Any other is compared whole.
fn compiles path str -> bool = path.len > top.len && same path[0..top.len] top && text path[top.len..path.len]

-- What stands in quotes after each word blob, with any space between. A
-- comment can add a file that no program uses.
fn quoted source str -> buffer Span = {
  var found = buffer Span
  for i in 1..source.len {
    if source[i - 1] != 34 then continue
    var word = i - 1
    while word > 0 && (source[word - 1] == 32 || source[word - 1] >= 9 && source[word - 1] <= 13) {
      word = word - 1
    }
    if word < 4 || !same source[word - 4..word] "blob" then continue
    var end = i
    while end < source.len && source[end] != 34 && source[end] != 10 { end = end + 1 }
    push found Span { true, i, end }
  }
  found
}

fn mentioned source str, texts view Span, path str -> bool = {
  for t in texts {
    if t.end - t.start == path.len + 2 && same source[t.start..t.start + 2] "./" && same source[t.start + 2..t.end] path then return true
  }
  false
}

-- One set as Source takes it. It compares no other bytes, but needs the name
-- of a file that a constant uses, and has no room for all the others that a
-- project has. A file that the base has too goes without its bytes.
fn frames out ref buffer byte, side int = {
  let set = sets[side]
  var texts = buffer Span
  for n in set.start..set.end {
    let b = entries[n].bytes
    if compiles (named n) then for t in quoted revisions[b.start..b.end] {
      push texts Span { true, b.start + t.start, b.start + t.end }
    }
  }
  for n in set.start..set.end {
    let e = entries[n]
    let path = named n
    if path.len <= top.len || !same path[0..top.len] top then continue
    let rest = path[top.len..path.len]
    if !text rest then {
      if mentioned revisions texts rest then add out rest ""
      continue
    }
    let base = if side == BASE then -1 else seek BASE path
    if base >= 0 && entries[base].bytes.start == e.bytes.start && entries[base].bytes.end == e.bytes.end then {
      word out rest.len
      word out (int ABSENT)
      put out rest
      pad out
    } else add out rest revisions[e.bytes.start..e.bytes.end]
  }
}

-- ---- asking Source --------------------------------------------------------

-- The text of a REVIEW, whose base is its SHA-256. An absent candidate
-- plans one, in which picks take the source's side.
fn request picks Picks -> buffer byte = {
  var out = buffer byte
  for _ in 0..24 { push out 0 }
  for i in 0..4 {
    let start = out.len
    frames (ref out) i
    store out (4 * i) (u32 (out.len - start))
  }
  put (ref out) picks.keys[0..32 * picks.names]
  store out 16 (u32 picks.names)
  trim taken
  put (ref taken) picks.keys[32 * picks.names..picks.keys.len]
  asked = Some (sha256 out)
  out
}

const OUT u32 = 115
const ERR u32 = 116

fn pad out ref buffer byte = { while out.len % 8 != 0 { push out 0 } }

-- Start a reply. Then take each of Source's records whole, by its kind.
global answer buffer byte

fn begin = {
  trim answer
  trim said
}

fn take kind u32, bytes str = {
  if kind == OUT then put (ref answer) bytes
  if kind == ERR then put (ref said) bytes
}

-- struct source_review_item, whose alternatives follow its header. Source
-- knows a file by its path from top. A header item has a file's name too.
const ITEM int = 96

const ABSENT u32 = 4294967295

fn piece out ref buffer byte, bytes str -> Span = {
  let start = out.len
  put out bytes
  Span { true, start, out.len }
}

fn listed bytes str -> bool = {
  var pos = 0
  while pos < bytes.len {
    if bytes.len - pos < ITEM then return false
    let size = int (load u32 bytes pos)
    let kind = load u32 bytes (pos + 4)
    if size < ITEM || size > bytes.len - pos || kind > 10 then return false
    var item = Item { kind = kinds (int kind), header = load u32 bytes (pos + 8) != 0 }
    var start = pos + ITEM
    var end = start + int (load u32 bytes (pos + 12))
    if end > pos + size then return false
    let head = texts.len
    if kind == 0 || item.header then put (ref texts) top
    put (ref texts) bytes[start..end]
    item.name = Span { true, head, texts.len }
    for i in 0..4 {
      let n = load u32 bytes (pos + 16 + 4 * i)
      if n == ABSENT then continue
      start = end
      end = start + int n
      if end > pos + size then return false
      item.pieces[i] = piece (ref texts) bytes[start..end]
    }
    std.blit item.key bytes[pos + 32..pos + 64]
    std.blit item.holds bytes[pos + 64..pos + 96]
    if kind == 0 then push changes item
    if kind == 8 then {
      put (ref programs) texts[item.name.start..item.name.end]
      push programs 10
    }
    if kind == 9 then push constants Constant { name = item.name, written = item.pieces }
    if kind == 10 then {
      if constants.len == 0 then return false
      constants[constants.len - 1].value = item.pieces
      for i in 0..CANDIDATE {
        if item.pieces[i].present && !constants[constants.len - 1].written[i].present then constants[constants.len - 1].written[i] = constants[constants.len - 1].written[CANDIDATE]
      }
    }
    if kind != 0 && kind < 8 then push items item
    pos = pos + size
  }
  true
}

fn kinds n int -> Kind = if n == 1 then FromTarget else if n == 2 then FromSource else if n == 3 then OnBoth else if n == 4 then Conflict else if n == 5 then Competing else if n == 6 then Rebound else Move

-- ---- other files ----------------------------------------------------------

fn equal a Span, b Span -> bool = a.present == b.present && (!a.present || a.start == b.start && a.end == b.end || same revisions[a.start..a.end] revisions[b.start..b.end])

fn hashspan out ref buffer byte, s Span = {
  push out (if s.present then 1 else 0)
  if s.present then put out (sha256 revisions[s.start..s.end])
}

fn picked key Hash -> bool = {
  for i in 0..taken.len / 32 { if same taken[32 * i..32 * i + 32] key then return true }
  false
}

-- Files Source does not read, or every file when it could read none. When
-- planning, the candidate is written: what Source read is the target's, but
-- for the files that it changed. Otherwise the fourth set is the candidate to
-- judge.
fn others every bool, planning bool = {
  var next = arr 4 int
  for i in 0..4 { next[i] = sets[i].start }
  var change = 0
  loop {
    var path = buffer byte
    for i in 0..4 {
      if next[i] == sets[i].end || path.len > 0 && !before (named next[i]) path then continue
      trim path
      put (ref path) (named next[i])
    }
    var new = Item { }
    if planning && change < changes.len then {
      let c = changes[change]
      let name = texts[c.name.start..c.name.end]
      if path.len == 0 || !before path name then {
        trim path
        put (ref path) name
        new = c
        change = change + 1
      }
    }
    if path.len == 0 then break
    var side = arr 4 Span
    for i in 0..4 {
      if next[i] == sets[i].end || !same (named next[i]) path then continue
      side[i] = entries[next[i]].bytes
      next[i] = next[i] + 1
    }
    var keep = side[if planning then TARGET else CANDIDATE]
    if every || !compiles path then {
      let ours = !equal side[BASE] side[TARGET]
      let theirs = !equal side[BASE] side[SOURCE]
      let both = equal side[TARGET] side[SOURCE]
      var item = Item { kind = (if both then OnBoth else if !theirs then FromTarget else if !ours then FromSource else Whole) }
      if !ours && !theirs && !planning && equal side[TARGET] keep then continue
      var key = buffer byte
      put (ref key) "file"
      push key 1
      put (ref key) (sha256 path)
      for i in 0..3 { hashspan (ref key) side[i] }
      item.key = sha256 key
      if planning && (item.kind == FromSource || item.kind == Whole && picked item.key) then keep = side[SOURCE]
      var held = buffer byte
      hashspan (ref held) keep
      item.holds = sha256 held
      if ours || theirs then {
        item.name = piece (ref texts) path
        for i in 0..4 {
          let s = if i == CANDIDATE then keep else side[i]
          if s.present then item.pieces[i] = piece (ref texts) revisions[s.start..s.end]
        }
        push items item
      }
    }
    if !planning then continue
    let changed = new.pieces[CANDIDATE]
    if changed.present then add (ref planned) path texts[changed.start..changed.end] else if new.name.present then continue else if keep.present then add (ref planned) path revisions[keep.start..keep.end]
  }
}

-- ---- one comparison -------------------------------------------------------

const UNLIKE int = 6

-- Whether a side was given without a file that Source reads. Source would
-- plan in the place of such a candidate, and refuses any other side like it.
fn bare -> bool = {
  for s in sets { if s.present && !read s then return true }
  false
}

-- Whether any side has a file that Source reads. Without one there is
-- nothing that it could have checked.
fn coded -> bool = {
  for s in sets { if s.present && read s then return true }
  false
}

fn read set Span -> bool = {
  for n in set.start..set.end { if compiles (named n) then return true }
  false
}

-- What Source answered to the request with this digest, with the files it
-- does not read. An answer about earlier inputs is dropped. Without a
-- candidate, planned receives one. The plan is no candidate until it is a
-- revision of its own. A side without G is compared file by file.
fn compared digest Hash, status int = {
  let current = if let a = asked then same a digest else false
  if !current then return
  let planning = !sets[CANDIDATE].present
  forget ()
  trim planned
  let empty = bare ()
  outcome = if empty then Files else if status == 0 then Compared else if status == 1 then Unchecked else if status == UNLIKE then Files else if status == 2 then Unavailable else Failed
  if empty then trim said
  if outcome == Unavailable || outcome == Failed then return
  if outcome != Files && !listed answer then {
    trim items
    outcome = Failed
    return
  }
  let files = items.len
  others (outcome == Files) planning
  if outcome != Compared && coded () then unread ()
  if !planning then narrow files
  if planning then outcome = Planned
}

-- A definition, another file, a file's leading comment or one of its other
-- comments, or names that compete. Source names a comment by its file, and
-- each side that has a comment inside the file has the same text.
fn subject item Item, file bool -> Hash = {
  var out = buffer byte
  push out (if item.kind == Competing then 3 else if item.header then 2 else if file then 1 else 0)
  if item.header then {
    var first = -1
    var alone = true
    for i in 0..4 {
      if !item.pieces[i].present then continue
      if first < 0 then first = i else if !alike item first i then alone = false
    }
    if alone && first >= 0 then {
      let s = item.pieces[first]
      put (ref out) (sha256 texts[s.start..s.end])
    }
  }
  put (ref out) texts[item.name.start..item.name.end]
  sha256 out
}

-- Whether the candidate has a name that this side added. Names are lines.
fn added item Item, side int -> bool = {
  let theirs = item.pieces[side]
  let mine = item.pieces[CANDIDATE]
  if !theirs.present || !mine.present then return false
  var a = theirs.start
  for i in theirs.start..theirs.end {
    if texts[i] != 10 then continue
    var b = mine.start
    for j in mine.start..mine.end {
      if texts[j] != 10 then continue
      if same texts[a..i] texts[b..j] then return true
      b = j + 1
    }
    a = i + 1
  }
  false
}

-- Note what this comparison speaks for, and leave a later one only what
-- it has to ask. files is where the items of whole files start. A join made
-- while a file could not be read by definition asks about all of the file.
fn narrow files int = {
  let new = answered == comparison
  if comparison == 0 && !new then return
  var kept = buffer Item
  var n = 0
  for item in items {
    let file = n >= files
    n = n + 1
    let kind = item.kind
    if kind == Rebound then push kept item
    if kind == Rebound || kind == Move || kind == Unread || comparison > 0 && kind == FromTarget then continue
    let name = subject item file
    var before = false
    for s in spoken { if s.comparison < comparison && same s.name name then before = true }
    if new then push spoken Spoken { comparison, name }
    if before then continue
    if kind == Competing then {
      if added item TARGET && added item SOURCE then push kept item
    } else if !alike item SOURCE CANDIDATE then push kept item
  }
  if new then answered = answered + 1
  if comparison == 0 then return
  trim items
  for item in kept { push items item }
}

-- One question stands for a candidate nobody could check. Accepting it
-- accepts those exact files and no later edit.
fn unread = {
  var item = Item { kind = Unread }
  var key = buffer byte
  put (ref key) "unread"
  for i in 0..3 { put (ref key) (contents i) }
  item.key = sha256 key
  item.holds = contents CANDIDATE
  push items item
}

-- Names exactly the files of a set.
fn contents side int -> Hash = {
  var all = buffer byte
  for n in sets[side].start..sets[side].end {
    hashspan (ref all) entries[n].path
    hashspan (ref all) entries[n].bytes
  }
  sha256 all
}

-- ---- decisions ------------------------------------------------------------

fn asks item Item -> bool = {
  let kind = item.kind
  if kind == FromTarget || kind == OnBoth then return !alike item TARGET CANDIDATE
  if kind == FromSource then return !alike item SOURCE CANDIDATE
  kind == Conflict || kind == Competing || kind == Rebound || kind == Whole || kind == Unread
}

-- Only the same question with the same answer in place is settled. An
-- edit, a new revision or another meaning opens it again. Asking for a side
-- settles nothing until the candidate has it, and never where both sides
-- have the same text with two meanings.
fn settled item Item -> bool = {
  for d in decisions {
    if !same d.key item.key then continue
    if d.choice == Accepted then return same d.holds item.holds
    if item.kind != Conflict && item.kind != Whole then return false
    let side = if d.choice == Target then TARGET else SOURCE
    return alike item side CANDIDATE && !alike item TARGET SOURCE
  }
  false
}

fn alike item Item, a int, b int -> bool = matches item.pieces[a] item.pieces[b]
fn matches x Span, y Span -> bool = x.present == y.present && (!x.present || same texts[x.start..x.end] texts[y.start..y.end])

-- ---- what follows from an edit --------------------------------------------

-- What becomes of a side's value in the candidate. For FONT_SIZE that went
-- from 14 to 7 * 2 it is Same.
fn effect c Constant, side int -> Effect = {
  let a = c.value[side]
  let b = c.value[CANDIDATE]
  if a.end == a.start || b.end == b.start then return Unknown
  if matches a b then Same else Changed
}

-- Whether the candidate writes the constant as the side does and yet it
-- comes to something else, or checks on one of them alone. An edit
-- elsewhere did that.
fn consequence c Constant, side int -> bool = c.written[side].present && matches c.written[side] c.written[CANDIDATE] && !matches c.value[side] c.value[CANDIDATE]

fn open -> int = {
  var n = 0
  for item in items { if asks item && !settled item then n = n + 1 }
  n
}

-- A candidate may be published once it was compared and nobody has a
-- question left. Unread is a question, so errors need a person's word.
fn ready -> bool = (outcome == Compared || outcome == Unchecked || outcome == Files) && open () == 0

-- What a person gave to the source in the last comparison, for planning
-- again. Read it before the inputs change. Picking a whole G file counts
-- only while a plan goes by file. One by definition asks about what still
-- conflicts there.
fn picks -> Picks = keysof false

-- Every conflict of the last comparison, for taking its source throughout.
fn conflicts -> Picks = keysof true

fn keysof all bool -> Picks = {
  var out = Picks { }
  given (ref out.keys) Conflict all
  out.names = out.keys.len / 32
  given (ref out.keys) Whole all
  out
}

fn given out ref buffer byte, kind Kind, all bool = {
  for item in items {
    if item.kind != kind then continue
    if all then put out item.key else for d in decisions {
      if d.choice == Source && same d.key item.key then put out d.key
    }
  }
}

-- Answer one item. It replaces an earlier answer to the same question.
fn decide item Item, choice Choice = {
  let d = Decision { item.key, item.holds, choice }
  for i in 0..decisions.len {
    if same decisions[i].key item.key then {
      decisions[i] = d
      return
    }
  }
  push decisions d
}
