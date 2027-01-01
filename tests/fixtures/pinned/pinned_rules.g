-- What one pinned revision answers, over two cold starts of one disk.
--   python3 -B tests/pinned-reads.py
-- The first boot writes a small project and asks the same fixed questions of
-- several revisions, while other saves land. The second boot asks again.
-- The questions stand in for a G resolver: some are for names that are not
-- there, in the order in which an outward search would ask.
global root std.fs.Root

type Case = rec want pinned_reads.Want, path str, status std.fs.Status, file bool

-- What the source folder holds in the first revision. games/pong has no file
-- of its own, so games is only a folder.
const SHADE str = "@fragment fn main() {}"
const SHADE2 str = "@fragment fn main() { discard; }"
const MAIN_G str = "use games.pong\n\nconst SHADE str = blob \"./art/shade.wgsl\"\n\nfn main = { print (speed ()) }\n"

fn files s ref std.fs.Session = {
  use std.fs
  fs_client.save s "docs/plan.md" "private plan" 10
  fs_client.save s "src/bindings" "G1\n" 11
  fs_client.save s "src/app.g" MAIN_G 12
  fs_client.save s "src/physics.g" "fn speed -> int = 1\n" 13
  fs_client.save s "src/art/shade.wgsl" SHADE 14
  fs_client.save s "src/games/pong/ball.g" "fn size -> int = 2\n" 15
  var p = std.fs.pack.Pack { }
  fs.pack.begin (ref p)
  let _ = fs.pack.folder (ref p) (-1) ""
  let top = fs.lookup s 1
  assert (fs.pack.send s (ref p) top "src/empty" (fs_client.id 16)).status == fs.Ok
  assert (fs.close s top.file 0 { }).status == fs.Ok
}

-- The channels of one preparation. The reader runs in a cell of its own and
-- holds the session. The asker has nothing else.
type Link = rec ask opt wchan pinned_reads.Ask, answers opt rchan pinned_reads.Answer, done rchan pinned_reads.Counts, worker cell

fn link s std.fs.Session -> Link = {
  let ask, asks = channel pinned_reads.Ask 1
  let answer, answers = channel pinned_reads.Answer 1
  let report, done = channel pinned_reads.Counts 1
  let worker = try spawn cell pinned_reads.serve s asks answer report
  Link { Some ask, Some answers, done, worker }
}

fn granted revision std.fs.Digest, folder str -> std.fs.Session = {
  let status, s = pinned_reads.grant (ref root) revision folder
  assert status == std.fs.Ok
  try s
}

fn ask l ref Link, want pinned_reads.Want, path str, offset int -> pinned_reads.Answer = {
  if let tx = l.ask then if let rx = l.answers then {
    if send tx (pinned_reads.question want offset path) then if let a = recv rx then {
      l.ask = Some tx
      l.answers = Some rx
      return a
    }
  }
  -- Offline is for the filesystem to say, and a reader that ended says nothing.
  panic "pinned: the reader is gone"
}

-- One number for everything that was answered, bytes included.
type Seen = rec chain std.fs.Digest, count int

fn note seen ref Seen, a ref pinned_reads.Answer = {
  var row = arr 104 byte
  store row 0 seen.chain
  store row 32 (u32 a.status)
  store row 36 (if a.file then u32 1 else u32 0)
  store row 40 a.size
  store row 48 a.digest
  store row 80 a.count
  seen.chain = sha256 row
  if let m = a.memory then if let bytes = map m then {
    assert std.ap.equal (sha256 bytes[0..a.count]) a.digest || a.count != a.size
  }
  seen.count = seen.count + 1
}

fn expect l ref Link, seen ref Seen, want pinned_reads.Want, path str, status std.fs.Status, file bool = {
  var a = ask l want path 0
  if a.status != status || status == std.fs.Ok && want != pinned_reads.List && a.file != file then {
    print "pinned: " path " gave " (int (u32 a.status)) "\n"
    panic "pinned: another answer"
  }
  note seen (ref a)
}

fn digested l ref Link, path str, text str = {
  let a = ask l pinned_reads.Look path 0
  assert a.status == std.fs.Ok && a.file && a.size == text.len && std.ap.equal a.digest (sha256 text)
}

-- The fixed questions, as an outward search from app.g and from
-- games/pong/ball.g would put them, then the assets.
fn questions l ref Link -> std.fs.Digest = {
  use std.fs pinned_reads
  var seen = Seen { }
  expect l (ref seen) pinned_reads.Look "bindings" fs.Ok true
  expect l (ref seen) pinned_reads.Look "prelude.g" fs.Missing false
  expect l (ref seen) pinned_reads.Read "app.g" fs.Ok true
  expect l (ref seen) pinned_reads.Look "app/games.g" fs.Missing false
  expect l (ref seen) pinned_reads.Look "app/games" fs.Missing false
  expect l (ref seen) pinned_reads.Look "games.g" fs.Missing false
  expect l (ref seen) pinned_reads.Look "games" fs.Ok false
  expect l (ref seen) pinned_reads.Look "games/pong.g" fs.Missing false
  expect l (ref seen) pinned_reads.Look "games/pong" fs.Ok false
  expect l (ref seen) pinned_reads.Read "games/pong/ball.g" fs.Ok true
  expect l (ref seen) pinned_reads.Look "games/pong/ball/physics.g" fs.Missing false
  expect l (ref seen) pinned_reads.Look "games/pong/physics.g" fs.Missing false
  expect l (ref seen) pinned_reads.Look "games/physics.g" fs.Missing false
  expect l (ref seen) pinned_reads.Read "physics.g" fs.Ok true
  expect l (ref seen) pinned_reads.Look "empty" fs.Ok false
  expect l (ref seen) pinned_reads.Look "art/shade.wgsl" fs.Ok true
  expect l (ref seen) pinned_reads.Look "art/none.wgsl" fs.Missing false
  expect l (ref seen) pinned_reads.Read "games" fs.Missing false
  seen.chain
}

fn ended s ref std.fs.Session, rows std.fs.Token -> bool = {
  let row = std.fs.next s rows
  row.status == std.fs.End
}

fn held s opt std.fs.Session -> bool = if let _ = s then true else false

fn same a std.fs.Digest, b std.fs.Digest -> bool = std.ap.equal a b

fn hex d std.fs.Digest -> buffer 16 byte = {
  var out = buffer 16 byte
  for i in 0..8 {
    push out "0123456789abcdef"[int d[i] / 16]
    push out "0123456789abcdef"[int d[i] % 16]
  }
  out
}

fn finish l Link -> pinned_reads.Counts = {
  var gone = l
  gone.ask = None
  try recv gone.done
}

fn told what str, revision std.fs.Digest, chain std.fs.Digest = { print "pinned: " what " " (hex revision) " answered " (hex chain) "\n" }

fn digest info ref std.fs.FileInfo -> std.fs.Digest = try decode std.fs.Digest info.descriptor[32..64]

-- The revision that a branch shows, kept by an entry of its own.
fn keep s ref std.fs.Session, name str, view ref std.fs.Session, n u64 -> std.fs.Digest = {
  let bytes = fs_project_branches.selected view
  var info = fs_project_branches.fork s name bytes n
  digest info
}

fn kept s ref std.fs.Session, name str -> std.fs.Digest = {
  var info = fs_project_branches.entry s name
  digest info
}

fn asked what str, revision std.fs.Digest -> std.fs.Digest = {
  var l = link (granted revision "src")
  let chain = questions (ref l)
  let c = finish l
  told what revision chain
  print "pinned: " c.looks " looks, " c.absent " absent, " c.reads " reads, " c.bytes " bytes, " c.trips " trips\n"
  chain
}

-- A nearer physics and another shader are saved while a preparation has asked
-- only some of its questions.
fn during s ref std.fs.Session, trunk ref std.fs.Session -> std.fs.Digest = {
  use std.fs pinned_reads
  let one = keep s "One" trunk 40
  let before = asked "first" one
  var l = link (granted one "src")
  var seen = Seen { }
  expect (ref l) (ref seen) pinned_reads.Read "games/pong/ball.g" fs.Ok true
  expect (ref l) (ref seen) pinned_reads.Look "games/pong/physics.g" fs.Missing false
  fs_client.save trunk "src/games/pong/physics.g" "fn speed -> int = 9\n" 41
  fs_client.save trunk "src/games/physics.g" "fn speed -> int = 8\n" 42
  fs_client.save trunk "src/art/shade.wgsl" SHADE2 43
  expect (ref l) (ref seen) pinned_reads.Look "games/pong/physics.g" fs.Missing false
  expect (ref l) (ref seen) pinned_reads.Look "games/physics.g" fs.Missing false
  digested (ref l) "art/shade.wgsl" SHADE
  assert same (questions (ref l)) before
  let _ = finish l
  let two = keep s "Two" trunk 44
  assert same (asked "again" one) before
  var next = link (granted two "src")
  expect (ref next) (ref seen) pinned_reads.Look "games/pong/physics.g" fs.Ok true
  digested (ref next) "art/shade.wgsl" SHADE2
  digested (ref next) "physics.g" "fn speed -> int = 1\n"
  let _ = finish next
  print "pinned: a shadow and a shader saved during a run show in the next one only\n"
  before
}

-- Two branches, each at its own revision, asked in turn.
fn together s ref std.fs.Session, trunk ref std.fs.Session = {
  use std.fs
  let start = fs_project_branches.selected trunk
  let anna = fs_project_branches.fork s "Anna" start 50
  let ben = fs_project_branches.fork s "Ben" start 51
  var hers = fs_project_branches.view anna.file
  var his = fs_project_branches.view ben.file
  fs_client.save hers "src/physics.g" "fn speed -> int = 3\n" 52
  fs_client.save his "src/physics.g" "fn speed -> int = 4\n" 53
  fs_client.save hers "src/both.g" "fn a = { }\n" 54
  fs_client.save his "src/both.g" "fn b = { }\n" 55
  fs_client.save hers "src/alike.g" "fn c = { }\n" 56
  fs_client.save his "src/games/pong/ball.g" "fn size -> int = 2\n\n" 57
  fs_client.save hers "src/games/pong/ball.g" "fn size -> int = 2\n\n" 58
  let a = keep s "Anna kept" hers 59
  let b = keep s "Ben kept" his 60
  var left = link (granted a "src")
  var right = link (granted b "src")
  for _ in 0..8 {
    digested (ref left) "physics.g" "fn speed -> int = 3\n"
    digested (ref right) "physics.g" "fn speed -> int = 4\n"
    digested (ref left) "both.g" "fn a = { }\n"
    digested (ref right) "both.g" "fn b = { }\n"
  }
  let _ = finish left
  let _ = finish right
  let joined = fs_branch_merge.joined (fs_project_branches.selected hers) (fs_project_branches.selected his)
  fs_branch_merge.fork2 s "Joined" joined 61
  print "pinned: two branches answered in turn, each from its own revision\n"
}

-- Nobody merged the two. An edit that both made alike is no conflict.
fn conflicts s ref std.fs.Session = {
  use std.fs pinned_reads
  var l = link (granted (kept s "Joined") "src")
  var seen = Seen { }
  expect (ref l) (ref seen) pinned_reads.Look "physics.g" fs.Conflict true
  expect (ref l) (ref seen) pinned_reads.Read "physics.g" fs.Conflict true
  digested (ref l) "games/pong/ball.g" "fn size -> int = 2\n\n"
  digested (ref l) "alike.g" "fn c = { }\n"
  -- Each made a file of this name. The one that keeps the name is found
  -- here without a word about the other. See names.
  let won = ask (ref l) pinned_reads.Look "both.g" 0
  let all = ask (ref l) pinned_reads.List "" 0
  var rivals = 0
  var pos = 0
  while pos < all.names.len {
    let n = int all.names[pos + 1]
    let name = all.names[pos + 2..pos + 2 + n]
    if n > 6 && std.ap.equal name[0..6] "both [" then rivals = rivals + 1
    pos = pos + 2 + n
  }
  let known = ask (ref l) pinned_reads.Look "both.g" 0
  assert known.status == fs.Conflict
  print "pinned: a contested name gave " (int (u32 won.status)) " to a look, and its folder lists " rivals " rival\n"
  assert won.status == fs.Ok && rivals == 1
  let _ = finish l
  print "pinned: a competing body is a conflict, and two equal ones are not\n"
}

-- The asker holds a channel. The reader holds the source folder of one
-- revision, and nothing leads from there to what is beside it.
fn narrow s ref std.fs.Session, trunk ref std.fs.Session = {
  use std.fs pinned_reads
  let plan = fs.open trunk "docs/plan.md" fs.READ (fs.any ())
  let top = fs.lookup trunk 1
  assert plan.status == fs.Ok && top.status == fs.Ok
  fs_aliases.metadata trunk "src/leak" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target plan.info) 70
  let docs = fs.open trunk "docs" fs.READ (fs.any ())
  fs_aliases.metadata trunk "src/papers" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target docs.info) 71
  let inner = fs.open trunk "src/games" fs.READ (fs.any ())
  fs_aliases.metadata trunk "src/played" (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target inner.info) 72
  let revision = keep s "Linked" trunk 73
  var g = granted revision "src"
  assert (fs.lookup (ref g) plan.info.file).status == fs.Missing
  assert (fs.lookup (ref g) docs.info.file).status == fs.Missing
  assert (fs.lookup (ref g) 1).status == fs.Missing
  assert (fs.open (ref g) "../docs/plan.md" fs.READ (fs.any ())).status == fs.Invalid
  assert (fs.open (ref g) "docs/plan.md" fs.READ (fs.any ())).status == fs.Missing
  assert (fs.open (ref g) "leak" fs.READ (fs.any ())).status == fs.Denied
  assert (fs.open (ref g) "papers/plan.md" fs.READ (fs.any ())).status == fs.Denied
  assert (fs.open (ref g) "app.g" fs.WRITE (fs.any ())).status == fs.Denied
  let found = fs.refs (ref g) plan.info.blob
  assert found.status == fs.Ok && ended (ref g) found.file
  var l = link g
  var seen = Seen { }
  expect (ref l) (ref seen) pinned_reads.Look "leak" fs.Denied false
  expect (ref l) (ref seen) pinned_reads.Look "papers/plan.md" fs.Denied false
  -- A folder under another name would give its files a second namespace.
  expect (ref l) (ref seen) pinned_reads.Look "played/pong/ball.g" fs.Invalid false
  expect (ref l) (ref seen) pinned_reads.Look "../docs/plan.md" fs.Invalid false
  expect (ref l) (ref seen) pinned_reads.Look "docs/plan.md" fs.Missing false
  let _ = finish l
  let none, nothing = pinned_reads.grant (ref root) (sha256 "no revision") "src"
  assert none == fs.Missing && !held nothing
  let nowhere, neither = pinned_reads.grant (ref root) revision "lib"
  assert nowhere == fs.Missing && !held neither
  assert (fs.close trunk plan.file 0 (fs_client.noid ())).status == fs.Ok
  assert (fs.close trunk top.file 0 (fs_client.noid ())).status == fs.Ok
  assert (fs.close trunk docs.file 0 (fs_client.noid ())).status == fs.Ok
  assert (fs.close trunk inner.file 0 (fs_client.noid ())).status == fs.Ok
  print "pinned: the source folder's grant reached nothing beside it\n"
}

-- More preparations than the filesystem has sessions or handles, each left
-- in the middle of an answer, then one that is not.
fn canceled s ref std.fs.Session = {
  use std.fs pinned_reads
  let one = kept s "One"
  for i in 0..40 {
    var l = link (granted one "src")
    if let tx = l.ask then assert send tx (pinned_reads.question (if i % 2 == 0 then pinned_reads.Read else pinned_reads.List) 0 (if i % 2 == 0 then "app.g" else ""))
    l.answers = None
    drop l
  }
  var left = 0
  loop {
    let status, g = pinned_reads.grant (ref root) one "src"
    if held g then break
    assert status == fs.Full
    left = left + 1
    std.time.sleep 1ms
  }
  print "pinned: 40 canceled preparations gave their sessions back\n"
}

-- The literal ID of the first shader, as a constant in G writes it.
fn identity text str -> std.fs.Digest = sha256 (std.fs.blobinfo text.len 0 0 (sha256 text))

-- A Blob ID names bytes. No path can stand for one, and the filesystem's own
-- reverse lookup goes by descriptors with times, so it finds nothing.
fn literal s ref std.fs.Session = {
  use std.fs pinned_reads
  let id = identity SHADE
  let name = std.base58.encode id
  var g = granted (kept s "One") "src"
  let found = fs.refs (ref g) id
  assert found.status == fs.Ok && ended (ref g) found.file
  var l = link g
  let a = ask (ref l) pinned_reads.Look name 0
  assert a.status == fs.Missing
  -- What a Look gave is enough to make the ID of a file that a path names.
  let shade = ask (ref l) pinned_reads.Look "art/shade.wgsl" 0
  assert same (sha256 (fs.blobinfo shade.size 0 0 shade.digest)) id
  let _ = finish l
  print "pinned: a literal Blob ID is no path, and a path gives its ID without the bytes\n"
}

-- ---- with the preparer ----

-- Home's own preparer on a second folder (pinned_prepare). Its program is
-- games.pong.main, which names physics, a shader by path and another by ID.
fn program id std.fs.Digest -> buffer 512 byte = {
  var out = buffer 512 byte
  for b in "const SHADE str = blob \"./art/shade.wgsl\"\n\nconst FIXED str = blob \"" { push out b }
  for b in std.base58.encode id { push out b }
  for b in "\"\n\nfn main = { print (physics.speed ()) SHADE.len FIXED.len \"\\n\" }\n" { push out b }
  out
}

fn prepared revision std.fs.Digest, root str -> pinned_prepare.Outcome = pinned_prepare.pinned (granted revision "lab") root

fn alike a pinned_prepare.Outcome, b pinned_prepare.Outcome, records bool, inputs bool = {
  assert a.ok && b.ok
  assert same a.root b.root == records && same a.inputs b.inputs == inputs
}

fn refused revision std.fs.Digest, root str, status std.fs.Status, path str = {
  let o = prepared revision root
  if o.ok || o.status != status || !std.ap.equal o.why path then {
    print "pinned: " root " gave " (int (u32 o.status)) " at " o.why "\n"
    panic "pinned: another refusal"
  }
}

fn prepares s ref std.fs.Session, trunk ref std.fs.Session = {
  use std.fs
  let text = program (identity SHADE)
  fs_client.save trunk "lab/bindings" "G1\n" 100
  fs_client.save trunk "lab/games/pong.g" text 101
  fs_client.save trunk "lab/physics.g" "fn speed -> int = 1\n" 102
  fs_client.save trunk "lab/art/shade.wgsl" SHADE 103
  fs_client.save trunk "lab/broken.g" "fn (((\n" 104
  fs_client.save trunk "lab/plain.g" "fn main = { print 1 \"\\n\" }\n" 206
  fs_client.save trunk "lab/uses.g" "fn main = { print (broken.x ()) \"\\n\" }\n" 105
  let base = keep s "Lab" trunk 106
  let was = prepared base "games.pong.main"
  if !was.ok then print "pinned: " was.why "\n"
  assert was.ok && was.assets == 1
  print "pinned: prepared from " was.files " files and " was.listed " listings, " was.bytes " bytes\n"
  -- A definition and a namespace with one name. The file alone cannot tell.
  fs_client.save trunk "lab/clash.g" "fn main = { print 1 \"\\n\" }\n" 140
  fs_client.save trunk "lab/clash/main.g" "fn x -> int = 1\n" 141
  let clash = prepared (keep s "Lab clash" trunk 142) "clash.main"
  print "pinned: a definition beside a namespace of its name gave " clash.why "\n"
  assert !clash.ok && clash.status == fs.Ok && clash.why.len > 4 && std.ap.equal clash.why[0..4] "E028"
  -- A folder is a namespace only with a G file somewhere beneath it. These
  -- two take no name from the definition beside one and the file further out.
  fs_client.save trunk "lab/shop.g" "fn art = {}\nfn main = { art (); print 1 \"\\n\" }\n" 143
  fs_client.save trunk "lab/shop/art/cart.wgsl" SHADE 144
  assert (prepared (keep s "Lab shop" trunk 145) "shop.main").ok
  fs_client.save trunk "lab/games/pong/physics/deep/readme.txt" "words" 146
  alike was (prepared (keep s "Lab words" trunk 147) "games.pong.main") true true
  fs_client.save trunk "lab/games/pong/physics/deep/er.g" "fn mass -> int = 1\n" 148
  alike was (prepared (keep s "Lab deep" trunk 149) "games.pong.main") false false
  let er = fs.open trunk "lab/games/pong/physics/deep/er.g" fs.READ (fs.any ())
  assert er.status == fs.Ok && (fs.delete trunk er.file (fs_client.id 150)).status == fs.Ok
  -- No G name has a capital or a hyphen, so none can reach these.
  fs_client.save trunk "lab/games/physics/Notes.g" "fn speed -> int = 5\n" 200
  fs_client.save trunk "lab/games/physics/old-copy/x.g" "fn speed -> int = 5\n" 201
  alike was (prepared (keep s "Lab unspelled" trunk 202) "games.pong.main") true true
  gone trunk "lab/games/physics" 203
  print "pinned: a folder is a namespace with a G file beneath it, and none without\n"
  -- What stopped the file is said, not an asset that it also lacks.
  fs_client.save trunk "lab/worse.g" "fn main = (((\n\nconst NONE str = blob \"./none.wgsl\"\n" 204
  let syntax = prepared (keep s "Lab worse" trunk 205) "worse.main"
  assert !syntax.ok && syntax.status == fs.Ok && std.ap.equal syntax.why[0..4] "E001"
  -- A file that the program does not consult cannot stop it.
  let worse = prepared base "uses.main"
  assert !worse.ok && worse.why.len > 0
  fs_client.save trunk "lab/art/shade.wgsl" SHADE2 107
  alike was (prepared (keep s "Lab shader" trunk 108) "games.pong.main") false false
  fs_client.save trunk "lab/art/shade.wgsl" SHADE 109
  alike was (prepared (keep s "Lab back" trunk 110) "games.pong.main") true true
  let near = bound (sha256 "near")
  fs_client.save trunk "lab/bindings" near 111
  let linked = keep s "Lab bindings" trunk 112
  alike was (prepared linked "games.pong.main") true false
  let far = bound (sha256 "far")
  fs_client.save trunk "lab/bindings" far 116
  let moved = keep s "Lab moved" trunk 117
  assert std.ap.equal (bindings linked) (sys.fs.shared.hex (sha256 "near")) && std.ap.equal (bindings moved) (sys.fs.shared.hex (sha256 "far"))
  fs_client.save trunk "lab/bindings" "G1\n" 113
  fs_client.save trunk "lab/games/physics.g" "fn speed -> int = 9\n" 114
  alike was (prepared (keep s "Lab nearer" trunk 115) "games.pong.main") false false
  alike was (prepared base "games.pong.main") true true
  print "pinned: a shader, bindings and a nearer name each changed the next preparation alone\n"
}

fn gone view ref std.fs.Session, path str, n u64 = {
  use std.fs
  let held = fs.open view path fs.READ (fs.any ())
  assert held.status == fs.Ok && (fs.delete view held.file (fs_client.id n)).status == fs.Ok
  let _ = fs.close view held.file 0 (fs_client.noid ())
}

fn bound hash std.fs.Digest -> buffer 128 byte = {
  var out = buffer 128 byte
  for b in "G1\nsys.far " { push out b }
  for b in sys.fs.shared.hex hash { push out b }
  push out 10
  out
}

fn bindings revision std.fs.Digest -> buffer 64 byte = {
  var r = pinned_reads.reader (granted revision "lab")
  let none, _ = pinned_prepare.external (ref r) "sys.fa"
  let status, hash = pinned_prepare.external (ref r) "sys.far"
  assert none == std.fs.Missing && status == std.fs.Ok
  hash
}

-- The only entry that names a revision is deleted while a preparation reads.
fn deleted s ref std.fs.Session, trunk ref std.fs.Session = {
  use std.fs
  fs_client.save trunk "src/late.g" "fn x -> int = 1\n" 130
  let revision = keep s "Short" trunk 131
  var l = link (granted revision "src")
  digested (ref l) "app.g" MAIN_G
  fs_client.save trunk "src/late.g" "fn x -> int = 2\n" 132
  let entry = fs_project_branches.entry s "Short"
  let held = fs.lookup s entry.file
  assert held.status == fs.Ok && (fs.delete s held.file (fs_client.id 133)).status == fs.Ok
  digested (ref l) "physics.g" "fn speed -> int = 1\n"
  digested (ref l) "late.g" "fn x -> int = 1\n"
  let _ = finish l
  let after, _ = pinned_reads.grant (ref root) revision "src"
  print "pinned: a revision whose entry was deleted served its reader to the end, and then gave " (int (u32 after)) "\n"
  -- It had been an entry's body once, which is enough to open it again. So
  -- this says nothing of what a collection would keep.
  assert after == fs.Ok
}

-- Two branches each make a folder of one name. The one whose folder is older
-- keeps it. What that one has in it decides nothing: a consulted folder that
-- is contested stops the program, and so does an asset inside one.
fn folders s ref std.fs.Session = {
  use std.fs
  var lab = fs_project_branches.view (fs_project_branches.entry s "Lab").file
  var base = fs_project_branches.view (fs_project_branches.fork s "Folders" (fs_project_branches.selected (ref lab)) 280).file
  fs_client.save (ref base) "lab/pics/readme.txt" "words" 281
  let start = fs_project_branches.selected (ref base)
  for i in 0..2 {
    let n = u64 (250 + i * 10)
    let hers = fs_project_branches.fork s (if i == 0 then "Hers 0" else "Hers 1") start n
    let his = fs_project_branches.fork s (if i == 0 then "His 0" else "His 1") start (n + 1)
    var a = fs_project_branches.view hers.file
    var b = fs_project_branches.view his.file
    if i == 0 then fs_client.save (ref a) "lab/games/physics/readme.txt" "words" (n + 2)
    fs_client.save (ref b) "lab/games/physics/deep.g" "fn speed -> int = 6\n" (n + 3)
    if i == 1 then fs_client.save (ref a) "lab/games/physics/readme.txt" "words" (n + 2)
    fs_client.save (ref a) "lab/pics/set/a.wgsl" SHADE (n + 4)
    fs_client.save (ref b) "lab/pics/set/a.wgsl" SHADE2 (n + 5)
    fs_client.save (ref a) "lab/draws.g" "const A str = blob \"./pics/set/a.wgsl\"\n\nfn main = { print A.len \"\\n\" }\n" (n + 6)
    let both = fs_branch_merge.joined (fs_project_branches.selected (ref a)) (fs_project_branches.selected (ref b))
    var made = fs_branch_merge.fork2 s (if i == 0 then "Lab folders 0" else "Lab folders 1") both (n + 7)
    refused (digest (ref made)) "games.pong.main" fs.Conflict "games/physics"
    refused (digest (ref made)) "draws.main" fs.Conflict "pics/set/a.wgsl"
  }
  -- Pictures of two branches make no namespace, and neither does a ninth word.
  let was = prepared (kept s "Lab") "games.pong.main"
  fs_client.save (ref base) "lab/games/physics/readme.txt" "words" 293
  let later = fs_project_branches.selected (ref base)
  var a = fs_project_branches.view (fs_project_branches.fork s "Hers 2" later 282).file
  var b = fs_project_branches.view (fs_project_branches.fork s "His 2" later 283).file
  fs_client.save (ref a) "top/physics.g" "fn speed -> int = 7\n" 284
  fs_client.save (ref b) "top/games/physics.g" "fn speed -> int = 8\n" 285
  fs_client.save (ref a) "lab/games/physics/a/b/c/d/e/f/x.g" "fn speed -> int = 6\n" 286
  let nine = fs_project_branches.selected (ref a)
  fs_client.save (ref a) "lab/games/physics/set/a.wgsl" SHADE 287
  fs_client.save (ref b) "lab/games/physics/set/a.wgsl" SHADE2 288
  let both = fs_branch_merge.joined (fs_project_branches.selected (ref a)) (fs_project_branches.selected (ref b))
  var made = fs_branch_merge.fork2 s "Lab folders 2" both 289
  alike was (prepared (digest (ref made)) "games.pong.main") true true
  let top, _ = pinned_reads.grant (ref root) (digest (ref made)) "top"
  assert top == fs.Conflict
  var c = fs_project_branches.view (fs_project_branches.fork s "Eight" nine 290).file
  fs_client.save (ref c) "lab/games/physics/a/b/c/d/e/x.g" "fn speed -> int = 6\n" 291
  alike was (prepared (keep s "Lab eight" (ref c) 292) "games.pong.main") false false
  print "pinned: a contested folder stops who consults it, whichever branch was first\n"
}

-- The filesystem has few handles, and others can hold them. With any number
-- of them left a preparation is refused or gives what it gives alone.
fn short s ref std.fs.Session = {
  use std.fs
  let base = kept s "Lab"
  let was = prepared base "games.pong.main"
  var full = 0
  for left in 0..8 {
    let g = granted base "lab"
    var held = buffer 32 fs.Token
    loop {
      let h = fs.lookup s 1
      if h.status != fs.Ok then {
        assert h.status == fs.Full
        break
      }
      push held h.file
    }
    for i in 0..left { assert (fs.close s held[i] 0 (fs_client.noid ())).status == fs.Ok }
    let o = pinned_prepare.pinned g "games.pong.main"
    for i in left..held.len { assert (fs.close s held[i] 0 (fs_client.noid ())).status == fs.Ok }
    if o.ok then alike was o true true else {
      if o.status != fs.Full then print "pinned: with " left " handles " (int (u32 o.status)) " " o.why "\n"
      assert o.status == fs.Full
      full = full + 1
    }
  }
  assert full > 2 && full < 8
  print "pinned: with too few handles left, " full " preparations of 8 were refused and none was wrong\n"
}

-- An alias named like a G file is there and cannot be read. No outer file may
-- take its name, whether the grant reaches what it points to or not.
fn aliased s ref std.fs.Session = {
  use std.fs
  var lab = fs_project_branches.view (fs_project_branches.entry s "Lab").file
  let start = fs_project_branches.selected (ref lab)
  refused (alias s start "Lab file" "lab/physics.g" "lab/games/physics.g" 220) "games.pong.main" fs.Invalid "games/physics.g"
  refused (alias s start "Lab file out" "docs/plan.md" "lab/games/physics.g" 225) "games.pong.main" fs.Denied "games/physics.g"
  refused (alias s start "Lab folder" "lab/art" "lab/games/physics" 230) "games.pong.main" fs.Invalid "games/physics"
  refused (alias s start "Lab folder out" "docs" "lab/games/physics" 235) "games.pong.main" fs.Denied "games/physics"
  -- It is enough to make a namespace of the folder that it is in.
  let inner = prepared (alias s start "Lab inner" "lab/physics.g" "lab/games/physics/deep.g" 240) "games.pong.main"
  alike (prepared (kept s "Lab") "games.pong.main") inner false false
  print "pinned: an alias in a nearer name's place stops who consults it\n"
}

-- A branch with an alias to one of its files or folders.
fn alias s ref std.fs.Session, start std.fs.Revision, name str, to str, path str, n u64 -> std.fs.Digest = {
  use std.fs
  let made = fs_project_branches.fork s name start n
  var view = fs_project_branches.view made.file
  let held = fs.open (ref view) to fs.READ (fs.any ())
  assert held.status == fs.Ok
  fs_aliases.metadata (ref view) path (fs.WRITE + fs.EXCLUSIVE) (fs_aliases.target held.info) (n + 1)
  assert (fs.close (ref view) held.file 0 (fs_client.noid ())).status == fs.Ok
  var info = fs_project_branches.entry s name
  digest info
}

-- The program is what it was, though a guess of it failed with this.
fn despite was pinned_prepare.Outcome, revision std.fs.Digest, named str, status std.fs.Status, path str = {
  let o = prepared revision "apart.main"
  if !o.ok then print "pinned: a guess stopped it at " o.why "\n"
  alike was o true true
  assert o.passed > 0
  refused revision named status path
  refused revision "later.main" status path
}

-- Until far is listed, deep could be deep.g, which the preparer then wants on
-- a guess. Nothing that is wrong with it is this program's business, and all
-- of it is that of one who names it.
const APART str = "fn main = { use far.deep; print (deep.value ()) \"\\n\" }\n"

-- The same guess, and then a definition that does mean deep.g.
const LATER str = "fn main = { use far.deep; print (deep.value ()) (near ()) \"\\n\" }\nfn near -> int = deep.value ()\n"

fn guesses s ref std.fs.Session = {
  use std.fs
  var lab = fs_project_branches.view (fs_project_branches.entry s "Lab").file
  var base = fs_project_branches.view (fs_project_branches.fork s "Apart" (fs_project_branches.selected (ref lab)) 300).file
  fs_client.save (ref base) "lab/far/deep.g" "fn value -> int = 1\n" 301
  fs_client.save (ref base) "lab/apart.g" APART 302
  fs_client.save (ref base) "lab/later.g" LATER 303
  let start = fs_project_branches.selected (ref base)
  let was = prepared (kept s "Apart") "apart.main"
  assert was.ok && was.passed == 0
  despite was (alias s start "Apart file" "lab/physics.g" "lab/deep.g" 305) "deep.value" fs.Invalid "deep.g"
  despite was (alias s start "Apart file out" "docs/plan.md" "lab/deep.g" 310) "deep.value" fs.Denied "deep.g"
  despite was (alias s start "Apart folder out" "docs" "lab/deep" 315) "deep.value.x" fs.Denied "deep"
  var a = fs_project_branches.view (fs_project_branches.fork s "Apart hers" start 320).file
  var b = fs_project_branches.view (fs_project_branches.fork s "Apart his" start 321).file
  fs_client.save (ref a) "lab/deep.g" "fn value -> int = 3\n" 322
  alike was (prepared (kept s "Apart hers") "apart.main") true true
  fs_client.save (ref b) "lab/deep.g" "fn value -> int = 4\n" 323
  let both = fs_branch_merge.joined (fs_project_branches.selected (ref a)) (fs_project_branches.selected (ref b))
  var made = fs_branch_merge.fork2 s "Apart both" both 324
  despite was (digest (ref made)) "deep.value" fs.Conflict "deep.g"
  fs_client.save (ref a) "lab/deep.g" "const NONE str = blob \"./none.wgsl\"\n\nfn value -> int = 3\n" 325
  despite was (kept s "Apart hers") "deep.value" fs.Missing "none.wgsl"
  -- It fills the unit, and what is certain then has no room beside it.
  var large = buffer byte
  for c in "fn value -> int = 1" { push large c }
  for _ in 0..1600000 {
    push large 43
    push large 49
  }
  push large 10
  let file = fs.open (ref a) "lab/deep.g" fs.WRITE (fs.any ())
  assert file.status == fs.Ok
  var pos = 0
  while pos < large.len {
    let end = if large.len - pos < fs.CHUNK then large.len else pos + fs.CHUNK
    fs_client.put (ref a) file.file pos large[pos..end]
    pos = end
  }
  assert (fs.close (ref a) file.file fs.SYNC (fs_client.id 326)).status == fs.Ok
  let full = kept s "Apart hers"
  alike was (prepared full "apart.main") true true
  assert !(prepared full "deep.value").ok
  print "pinned: a file or folder that is wanted on a guess stops nobody, and does stop who names it\n"
}

-- Saves land between the steps of one preparation. It gives what it would
-- have given alone, and the next one gives something else.
fn saved s ref std.fs.Session, trunk ref std.fs.Session = {
  use std.fs
  let base = kept s "Lab"
  let was = prepared base "games.pong.main"
  let during = pinned_prepare.watched (granted base "lab") "games.pong.main" { n =>
    if n == 2 then {
      fs_client.save trunk "lab/bindings" (bound (sha256 "during")) 170
      fs_client.save trunk "lab/art/shade.wgsl" SHADE2 171
      fs_client.save trunk "lab/games/pong/physics.g" "fn speed -> int = 7\n" 172
    }
  }
  assert during.steps > 2
  alike was during true true
  alike was (prepared (keep s "Lab during" trunk 173) "games.pong.main") false false
  print "pinned: a shader, bindings and a nearer name saved during a preparation show in the next one only\n"
}

-- A preparation that says where it is and never goes on.
fn stuck s std.fs.Session, at_ wchan int, never rchan int = {
  var hold = never
  let _ = pinned_prepare.watched s "games.pong.main" { n =>
    if n == 3 then {
      let _ = send at_ n
      let _ = recv hold
    }
  }
}

-- More preparations than the filesystem has sessions, each canceled when it
-- has listed and has more to ask.
fn abandoned s ref std.fs.Session = {
  let base = kept s "Lab"
  for _ in 0..24 {
    let at_, reached = channel int 1
    let release, never = channel int 1
    let task = spawn coro stuck (granted base "lab") at_ never
    assert try recv reached == 3
    drop task
    drop release
  }
  assert (prepared base "games.pong.main").ok
  print "pinned: 24 preparations canceled halfway gave their sessions back\n"
}

-- Two branches of the same folder that nobody merged.
fn disputed s ref std.fs.Session = {
  use std.fs
  var lab = fs_project_branches.view (fs_project_branches.entry s "Lab").file
  let start = fs_project_branches.selected (ref lab)
  let hers = fs_project_branches.fork s "Lab hers" start 120
  let his = fs_project_branches.fork s "Lab his" start 121
  var a = fs_project_branches.view hers.file
  var b = fs_project_branches.view his.file
  fs_client.save (ref a) "lab/both.g" "fn x -> int = 1\n" 122
  fs_client.save (ref b) "lab/both.g" "fn x -> int = 2\n" 123
  fs_client.save (ref a) "lab/names.g" "fn main = { print (both.x ()) \"\\n\" }\n" 124
  let quiet = fs_branch_merge.joined (fs_project_branches.selected (ref a)) (fs_project_branches.selected (ref b))
  var named = fs_branch_merge.fork2 s "Lab named" quiet 125
  refused (digest (ref named)) "names.main" fs.Conflict "both.g"
  alike (prepared (kept s "Lab") "games.pong.main") (prepared (digest (ref named)) "games.pong.main") true true
  fs_client.save (ref a) "lab/physics.g" "fn speed -> int = 3\n" 126
  fs_client.save (ref b) "lab/physics.g" "fn speed -> int = 4\n" 127
  let loud = fs_branch_merge.joined (fs_project_branches.selected (ref a)) (fs_project_branches.selected (ref b))
  var bodies = fs_branch_merge.fork2 s "Lab bodies" loud 128
  refused (digest (ref bodies)) "games.pong.main" fs.Conflict "physics.g"
  -- An asset has no namespace to list. Its folder is listed for it alone.
  fs_client.save (ref a) "lab/art/new.wgsl" SHADE 180
  fs_client.save (ref b) "lab/art/new.wgsl" SHADE2 181
  fs_client.save (ref a) "lab/shaded.g" "const NEW str = blob \"./art/new.wgsl\"\nfn main = { print NEW.len \"\\n\" }\nfn fine = { print 1 \"\\n\" }\n" 182
  let drawn = fs_branch_merge.joined (fs_project_branches.selected (ref a)) (fs_project_branches.selected (ref b))
  var assets = fs_branch_merge.fork2 s "Lab assets" drawn 183
  refused (digest (ref assets)) "shaded.main" fs.Conflict "art/new.wgsl"
  refused (digest (ref assets)) "shaded.fine" fs.Conflict "art/new.wgsl"
  fs_client.save (ref a) "lab/bindings" (bound (sha256 "hers")) 184
  fs_client.save (ref b) "lab/bindings" (bound (sha256 "his")) 185
  let linked = fs_branch_merge.joined (fs_project_branches.selected (ref a)) (fs_project_branches.selected (ref b))
  var links = fs_branch_merge.fork2 s "Lab links" linked 186
  refused (digest (ref links)) "plain.main" fs.Conflict "bindings"
  print "pinned: a contested name and a contested body stop only who consults them\n"
}

fn first s ref std.fs.Session = {
  let main = fs_project_branches.entry s "Main"
  var trunk = fs_project_branches.view main.file
  files (ref trunk)
  let _ = during s (ref trunk)
  together s (ref trunk)
  conflicts s
  narrow s (ref trunk)
  canceled s
  literal s
  prepares s (ref trunk)
  disputed s
  folders s
  aliased s
  guesses s
  short s
  saved s (ref trunk)
  abandoned s
  deleted s (ref trunk)
  fs_client.save s "done" "" 99
}

fn main port wchan std.fs.Attach = {
  use std.fs
  root = fs.Root { clone port }
  fs_project_branches.root = fs.Root { port }
  var s = fs_client.connected (ref root)
  if (fs.open (ref s) "One" fs.READ (fs.any ())).status == fs.Missing then {
    first (ref s)
    print "pinned: first boot done\n"
    return
  }
  let _ = asked "restarted" (kept (ref s) "One")
  conflicts (ref s)
  literal (ref s)
  assert (prepared (kept (ref s) "Lab nearer") "games.pong.main").ok
  print "pinned: second boot done\n"
}
