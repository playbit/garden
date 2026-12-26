-- A review kept in its project's catalogue, so it travels with the project.
-- reviews/NAME/candidate is an ordinary branch, which anyone can edit, run
-- and rename. reviews/NAME/record has the inputs and the answers.
--
-- The candidate starts from the target and the source together. It then
-- follows both, whatever bytes a person chooses, and keeps every input of
-- the review reachable. Nothing here changes the target until publish.
global folder buffer 255 byte

-- The candidate's revision that load reads and publish offers.
global checked buffer 80 byte

-- The candidate's files with their icons, as a build takes them.
global whole buffer byte

fn inside leaf str -> buffer byte = {
  var path = buffer byte
  put (ref path) folder
  put (ref path) leaf
  path
}

-- Say which input stopped the review.
fn stop what str, status std.fs.Status -> std.fs.Status = { project.refuse what status }

fn showing root ref std.fs.Root, file int -> std.fs.Status, std.fs.Revision = {
  let status, grant = std.fs.branch root file
  if status != std.fs.Ok then return status, buffer 80 byte
  var s = try grant
  let read, bytes = std.fs.revision s
  return read, bytes
}

-- One folder of the catalogue holds a review, so its name is one word.
fn name id str -> std.fs.Status = {
  if id.len == 0 || id.len > 64 then return stop "name" std.fs.Invalid
  for b in id { if b == 47 then return stop "name" std.fs.Invalid }
  trim folder
  for b in "reviews/" { push folder b }
  for b in id { push folder b }
  std.fs.Ok
}

-- Save a file of the catalogue whatever it held. Only this review does.
fn store c ref std.fs.Session, leaf str, bytes str -> std.fs.Result = {
  use std.fs
  let path = inside leaf
  let old = fs.open c path fs.READ (fs.any ())
  if old.status != fs.Ok && old.status != fs.Missing then return old
  if old.status == fs.Ok then { let _ = fs.close c old.file 0 { } }
  project.saved c path (if old.status == fs.Ok then old.info.revision else fs.any ()) bytes
}

fn keep c ref std.fs.Session -> std.fs.Status = (store c "/record" (record.write ())).status

-- Open a review that was started, here or on another computer. Two
-- computers that answered apart leave two records. The one shown counts,
-- and the rest is asked again.
fn resume c ref std.fs.Session, id str -> std.fs.Status = {
  use std.fs
  let named = name id
  if named != fs.Ok then return named
  var set = buffer byte
  let status = project.alone c (inside "/record") (ref set)
  if status != fs.Ok then return status
  let f = try file set 0
  if record.read set[f.bytes.start..f.bytes.end] then fs.Ok else stop "record" fs.Damaged
}

-- The saves of both revisions, which the filesystem reduces.
fn joined a str, b str -> buffer byte = {
  var out = buffer byte
  put (ref out) a
  put (ref out) b[8..b.len]
  out
}

-- An exact view finds one save by itself. A joined revision needs an entry
-- that names it.
fn pin c ref std.fs.Session, bytes str -> std.fs.Status = {
  use std.fs
  if bytes.len <= 32 then return fs.Ok
  var leaf = buffer byte
  put (ref leaf) "/"
  for b in sha256 bytes {
    push leaf "0123456789abcdef"[int b / 16]
    push leaf "0123456789abcdef"[int b % 16]
  }
  let made = (project.saved c (inside leaf) (fs.any ()) bytes).status
  if made == fs.Occupied then fs.Ok else made
}

-- Start a review of one revision for a target branch. End means that the
-- target already has it, and Occupied that the name has a review. While the review is Preparing, call prepare, load
-- the last comparison for planning, ask Source and call settle.
fn start c ref std.fs.Session, root ref std.fs.Root, id str, target std.fs.FileRef, source str -> std.fs.Status = {
  let named = name id
  if named != std.fs.Ok then return named
  record.start target { }
  compare c root source
}

-- Compare once more after the target moved. What it gained since the last
-- comparison joins the candidate, so a conflict keeps the person's bytes.
fn again c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = compare c root ""

-- A first comparison is given its source. A later one joins the review's
-- target to the candidate.
fn compare c ref std.fs.Session, root ref std.fs.Root, given str -> std.fs.Status = {
  use std.fs
  var side = arr 3 buffer 80 byte
  for i in TARGET..CANDIDATE {
    if i == SOURCE && given.len > 0 then {
      for b in given { push side[SOURCE] b }
      break
    }
    let main = i == TARGET == (given.len > 0)
    let status, now = showing root (if main then record.current.target.file else record.current.candidate.file)
    if status != fs.Ok then return stop (if main then "target" else "candidate") status
    side[i] = now
  }
  let known, base = fs.common c side[TARGET] side[SOURCE]
  if known != fs.Ok then return stop "base" known
  if base.len <= 8 then return stop "base" fs.Missing
  if same base side[SOURCE] then return fs.End
  side[BASE] = base
  if !record.compare side[BASE] side[TARGET] side[SOURCE] then return stop "record" fs.Full
  record.current.phase = record.Preparing
  if given.len == 0 then return keep c
  (project.saved c (inside "/record") (fs.any ()) (record.write ())).status
}

-- The review's target as the last comparison read it.
fn reviewed -> buffer byte = {
  let r = record.rounds[record.rounds.len - 1]
  let p = if record.rounds.len == 1 then r.target else r.source
  var out = buffer byte
  put (ref out) record.revisions[p.start..p.end]
  out
}

-- Make a branch select more, if it still selects what this call finds. The
-- filesystem refuses a revision that would lose one of its saves.
fn select_more c ref std.fs.Session, entry std.fs.FileRef, bytes str -> std.fs.Status = {
  use std.fs
  let now = fs.lookup c entry.file
  if now.status != fs.Ok then return now.status
  let _ = fs.close c now.file 0 { }
  (fs.publish c entry (project.identity now.info) bytes (project.request ())).status
}

-- Give the last comparison its candidate, before its plan. The record made
-- the review's folder, which a branch cannot do for itself. After a loss
-- of power this and settle find what is there and do the rest.
fn prepare c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let r = record.rounds[record.rounds.len - 1]
  for i in 0..3 {
    let p = if i == BASE then r.base else if i == TARGET then r.target else r.source
    var input = buffer byte
    put (ref input) record.revisions[p.start..p.end]
    let pinned = pin c input
    if pinned != fs.Ok then return stop "inputs" pinned
  }
  if record.current.candidate.file != 0 then {
    let status, now = showing root record.current.candidate.file
    if status != fs.Ok then return stop "candidate" status
    let grown = select_more c record.current.candidate (joined now (reviewed ()))
    return if grown == fs.Ok then fs.Ok else stop "candidate" grown
  }
  let both = joined record.revisions[r.source.start..r.source.end] record.revisions[r.target.start..r.target.end]
  let made = store c "/candidate" both
  if made.status != fs.Ok then return stop "candidate" made.status
  record.current.candidate = fs.FileRef { made.info.filesystem, made.info.file }
  keep c
}

-- Take the candidate as it is now, for load and publish.
fn look c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  trim checked
  let status, now = showing root record.current.candidate.file
  if status != std.fs.Ok then return stop "candidate" status
  for b in now { push checked b }
  pin c now
}

-- Give sys.review one comparison to ask about. Planning leaves out the
-- candidate. Otherwise every comparison is judged against the same one.
fn load root ref std.fs.Root, round int, planning bool -> std.fs.Status = {
  use std.fs
  reset ()
  let r = record.rounds[round]
  for i in 0..5 {
    if i > SOURCE && planning then break
    let p = if i == BASE then r.base else if i == TARGET then r.target else r.source
    let digest = if i > SOURCE then sha256 checked else sha256 record.revisions[p.start..p.end]
    let status, grant = fs.exact root digest
    if status != fs.Ok then return stop (if i == BASE then "base" else if i == TARGET then "target" else if i == SOURCE then "source" else "candidate") status
    var s = try grant
    var set = buffer byte
    let read = project.read s (i > CANDIDATE) (ref set)
    if read != fs.Ok then return read
    if i <= CANDIDATE then give i set else {
      trim whole
      put (ref whole) set
    }
  }
  fs.Ok
}

-- Write the last comparison's plan to the candidate. A review in the
-- Preparing phase asks for its plan and does this again.
fn settle c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let r = record.rounds[record.rounds.len - 1]
  let here, mine = fs.branch root record.current.candidate.file
  if here != fs.Ok then return stop "candidate" here
  let one, ours = fs.exact root (sha256 record.revisions[r.target.start..r.target.end])
  if one != fs.Ok then return stop "target" one
  let two, theirs = fs.exact root (sha256 record.revisions[r.source.start..r.source.end])
  if two != fs.Ok then return stop "source" two
  var work = try mine
  var target = try ours
  var source = try theirs
  var plan = buffer byte
  put (ref plan) planned
  let written = project.write work plan target source
  if written != fs.Ok then return written
  record.current.phase = record.Open
  keep c
}

-- Make the target select the candidate that was checked, if the target
-- still is what the last comparison read. Conflict means that it moved.
-- The caller has settled every comparison for this candidate. Asking again
-- after a lost answer finds the target already there.
fn publish c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  use std.fs
  let there, now = showing root record.current.target.file
  if there != fs.Ok then return stop "target" there
  var next = buffer byte
  put (ref next) checked
  let known, both = fs.common c now next
  if known != fs.Ok then return stop "candidate" known
  if same both next then return fs.Ok
  if !same now (reviewed ()) then return fs.Conflict
  select_more c record.current.target next
}
