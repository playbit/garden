-- Review two revisions of a project and settle what only a person can.
--
-- A set holds a revision's selected files as DERIVE and REVIEW take them
-- (cell/source.h): sorted source_file frames. A file other than G and
-- bindings stands for its bytes by their identity, so a set stays small.
-- Source compares three sets and keeps nothing. This namespace asks it,
-- compares other files whole and says which questions are still open.
-- The candidate is an ordinary branch and the decisions an ordinary file.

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
-- Source could read. Unavailable: a dependency is not here yet.
type Outcome = enum#byte Unasked#0 | Planned#1 | Compared#2 | Unchecked#3 | Files#4 | Unavailable#5 | Failed#6

-- A cell has one review open. The revisions are three sets and, when one
-- is judged, the candidate. An absent candidate is planned into planned.
global revisions buffer byte

global sets arr 4 Span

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
  sets = arr 4 Span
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

-- Let go of one set's bytes, so a long review keeps only what it compares.
fn drop side int = {
  if !sets[side].present then return
  sets[side] = Span { }
  var moving = buffer byte
  put (ref moving) revisions
  trim revisions
  for i in 0..4 {
    let s = sets[i]
    if s.present then sets[i] = piece (ref revisions) moving[s.start..s.end]
  }
}

fn give side int, set str = {
  release side
  sets[side] = piece (ref revisions) set
}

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

-- Source reads G by definition and bindings by name.
fn text path str -> bool = same path "bindings" || path.len > 2 && same path[path.len - 2..path.len] ".g"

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

-- Source compares no other bytes. It needs the name of a file that a
-- constant uses, and has no room for all the others that a project has.
fn paths out ref buffer byte, set str = {
  let texts = quoted set
  var pos = 0
  while pos < set.len {
    let f = try file set pos
    let path = set[f.path.start..f.path.end]
    if text path then add out path set[f.bytes.start..f.bytes.end] else if mentioned set texts path then add out path ""
    pos = f.next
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
    let set = sets[i]
    paths (ref out) revisions[set.start..set.end]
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

-- struct source_review_item, whose alternatives follow its header.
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
    item.name = piece (ref texts) bytes[start..end]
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

-- The target with the plan's changed files in place. Both are in path
-- order. Source answers for G and bindings alone.
fn overlay = {
  let target = sets[TARGET]
  var pos = target.start
  var n = 0
  loop {
    let f = if pos < target.end then file revisions[0..target.end] pos else None
    if n < changes.len then {
      let c = changes[n]
      let new = c.pieces[CANDIDATE]
      let first = if let old = f then !before revisions[old.path.start..old.path.end] texts[c.name.start..c.name.end] else true
      if first then {
        if new.present then add (ref planned) texts[c.name.start..c.name.end] texts[new.start..new.end]
        n = n + 1
        if let old = f then if same revisions[old.path.start..old.path.end] texts[c.name.start..c.name.end] then pos = old.next
        continue
      }
    }
    if let old = f then {
      let path = revisions[old.path.start..old.path.end]
      if text path then add (ref planned) path revisions[old.bytes.start..old.bytes.end]
      pos = old.next
    } else return
  }
}

fn kinds n int -> Kind = if n == 1 then FromTarget else if n == 2 then FromSource else if n == 3 then OnBoth else if n == 4 then Conflict else if n == 5 then Competing else if n == 6 then Rebound else Move

-- ---- other files ----------------------------------------------------------

fn setof side int, path str -> Span = {
  let set = sets[side]
  if let f = find revisions[set.start..set.end] path then return Span { true, set.start + f.bytes.start, set.start + f.bytes.end }
  Span { }
}

fn equal a Span, b Span -> bool = a.present == b.present && (!a.present || same revisions[a.start..a.end] revisions[b.start..b.end])

-- The first path after another in any set, which are all sorted.
fn after path str, first bool -> opt Span = {
  var best = Span { }
  for side in 0..4 {
    let set = sets[side]
    var pos = 0
    while pos < set.end - set.start {
      let f = try file revisions[set.start..set.end] pos
      let found = Span { true, set.start + f.path.start, set.start + f.path.end }
      if first || before path revisions[found.start..found.end] then {
        if !best.present || before revisions[found.start..found.end] revisions[best.start..best.end] then best = found
        break
      }
      pos = f.next
    }
  }
  if best.present then Some best else None
}

fn hashspan out ref buffer byte, s Span = {
  push out (if s.present then 1 else 0)
  if s.present then put out (sha256 revisions[s.start..s.end])
}

fn picked key Hash -> bool = {
  for i in 0..taken.len / 32 { if same taken[32 * i..32 * i + 32] key then return true }
  false
}

-- Files Source does not read, or every file when it could read none. When
-- planning, the fourth set holds what Source planned, and the candidate
-- is written. Otherwise the fourth set is the candidate to judge.
fn others every bool, planning bool = {
  var last = Span { }
  loop {
    let path = if let p = after revisions[last.start..last.end] (!last.present) then p else {
      break
    }
    last = path
    var side = arr 4 Span
    for i in 0..4 { side[i] = setof i revisions[path.start..path.end] }
    var keep = side[CANDIDATE]
    if every || !text revisions[path.start..path.end] then {
      let ours = !equal side[BASE] side[TARGET]
      let theirs = !equal side[BASE] side[SOURCE]
      let both = equal side[TARGET] side[SOURCE]
      var item = Item { kind = (if both then OnBoth else if !theirs then FromTarget else if !ours then FromSource else Whole) }
      var key = buffer byte
      put (ref key) "file"
      hashspan (ref key) path
      for i in 0..3 { hashspan (ref key) side[i] }
      item.key = sha256 key
      if planning then keep = if item.kind == FromSource || item.kind == Whole && picked item.key then side[SOURCE] else side[TARGET]
      var held = buffer byte
      hashspan (ref held) keep
      item.holds = sha256 held
      if ours || theirs then {
        item.name = piece (ref texts) revisions[path.start..path.end]
        for i in 0..4 {
          let s = if i == CANDIDATE then keep else side[i]
          if s.present then item.pieces[i] = piece (ref texts) revisions[s.start..s.end]
        }
        push items item
      }
    }
    if planning && keep.present then add (ref planned) revisions[path.start..path.end] revisions[keep.start..keep.end]
  }
}

-- ---- one comparison -------------------------------------------------------

const UNLIKE int = 6

-- Whether a side was given without a file that Source reads. Source would
-- plan in the place of such a candidate, and refuses any other side like it.
fn bare -> bool = {
  for s in sets { if s.present && !read revisions[s.start..s.end] then return true }
  false
}

-- Whether any side has a file that Source reads. Without one there is
-- nothing that it could have checked.
fn coded -> bool = {
  for s in sets { if s.present && read revisions[s.start..s.end] then return true }
  false
}

fn read set str -> bool = {
  var pos = 0
  while pos < set.len {
    let f = try file set pos
    if text set[f.path.start..f.path.end] then return true
    pos = f.next
  }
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
  outcome = if bare () then Files else if status == 0 then Compared else if status == 1 then Unchecked else if status == UNLIKE then Files else if status == 2 then Unavailable else Failed
  if outcome == Unavailable || outcome == Failed then return
  if outcome != Files && !listed answer then {
    trim items
    outcome = Failed
    return
  }
  if planning then {
    overlay ()
    sets[CANDIDATE] = piece (ref revisions) planned
    trim planned
  }
  let files = items.len
  others (outcome == Files) planning
  if outcome != Compared && coded () then unread planning
  if !planning then narrow files
  if planning then {
    drop CANDIDATE
    outcome = Planned
  }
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
fn unread planning bool = {
  var item = Item { kind = Unread }
  var key = buffer byte
  put (ref key) "unread"
  for i in 0..3 { hashspan (ref key) sets[i] }
  item.key = sha256 key
  let set = sets[CANDIDATE]
  item.holds = if planning then sha256 planned else sha256 revisions[set.start..set.end]
  push items item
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
