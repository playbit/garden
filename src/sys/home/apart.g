-- What people saved in one file while they could not see each other's work.
-- The project keeps every such version, and the file has no text of its own
-- until somebody saves it again. This finds those files, shows a person each
-- version and makes the save that settles them. It never says which is
-- better: the versions come in the order of their bytes' digests, which is
-- the same for everybody and means nothing. Of a file with more versions
-- than Home tells apart it shows some, in no such order, and settles none.
--
-- The project's cell reads and saves (sys.home.projects, main). A read is
-- made once for each revision that a page shows.

-- One version of a file: when it was saved, its size and the beginning of its
-- text. save names it by itself. readable says that the beginning is text and
-- whole that it is all of it. drawing says that a revision's page can show
-- what is in it. Of a branch, a row is a file that has several
-- versions, and its text is the path.
type Row = rec
  file int,
  save std.fs.Token,
  digest std.fs.Digest,
  saved int,
  size int,
  start int,
  end int,
  readable bool,
  whole bool,
  drawing bool

-- As many versions as a review tells apart, each with all that the text
-- editor can hold. A branch's page names more files than that.
const VERSIONS int = sys.review.project.SAVES

const FILES int = 16
const PIECE int = text_editor.document.LIMIT
const TEXTS int = VERSIONS * PIECE

-- ---- In the project's cell ----

-- revision names the file with exactly these versions. A save that expects
-- it replaces them and no others.
type Answer = rec
  status std.fs.Status,
  revision std.fs.Token,
  rows int,
  more int,
  size int,
  memory opt cap Memory

global rows buffer FILES Row
global texts buffer byte
global more int

-- The file is 1 for everything that a branch or revision holds.
fn read root ref std.fs.Root, o projects.Order -> Answer = {
  use std.fs
  trim rows
  trim texts
  more = 0
  let view = if std.ap.equal o.revision (arr 32 byte) then fs.branchview o.branch else o.revision
  let status, grant = fs.connect root fs.ReadOnly view 1
  if status != fs.Ok then return Answer { status = projects.crowded status }
  var s = try grant
  var a = Answer { }
  if o.file == 1 then a.status = walk (ref s) else {
    let done, revision = gather root (ref s) o.file
    a.status = done
    a.revision = revision
  }
  if a.status == fs.Ok && rows.len > 0 then {
    var bytes = buffer byte
    for row in rows { sys.review.put (ref bytes) (encode row) }
    sys.review.put (ref bytes) texts
    a.memory = review.worker.lent bytes
    a.size = bytes.len
    a.rows = rows.len
    a.more = more
    let held = if a.memory then true else false
    if !held then a.status = fs.Full
  }
  a
}

-- Two people can save the same bytes. That is one version.
fn gather root ref std.fs.Root, s ref std.fs.Session, file int -> std.fs.Status, std.fs.Token = {
  use std.fs
  let f = fs.lookup s file
  if f.status != fs.Ok || !fs.hasblob f.info then return f.status, fs.any ()
  var blobs = buffer VERSIONS fs.Digest
  var i = 0
  loop {
    let status, head = fs.head s f.file i
    if status == fs.End then break
    if status != fs.Ok then return status, fs.any ()
    i = i + 1
    let row = Row { file = file, save = head.assignment, digest = try decode fs.Digest head.descriptor[32..64], saved = load int head.descriptor 24, size = load int head.descriptor 8, drawing = std.ap.equal f.info.kind std.session.KIND }
    var place = 0
    while place < rows.len && before rows[place].digest row.digest { place = place + 1 }
    if place < rows.len && std.ap.equal rows[place].digest row.digest then continue
    if rows.len == VERSIONS then {
      more = more + 1
      continue
    }
    push rows row
    push blobs head.blob
    for j in 0..rows.len - 1 - place {
      let k = rows.len - 1 - j
      rows[k] = rows[k - 1]
      blobs[k] = blobs[k - 1]
    }
    rows[place] = row
    blobs[place] = head.blob
  }
  if rows.len < 2 then return fs.Ok, f.info.revision
  for n in 0..rows.len {
    let status = beginning root blobs[n] (ref rows[n])
    if status != fs.Ok then return status, fs.any ()
  }
  return fs.Ok, f.info.revision
}

fn before a std.fs.Digest, b std.fs.Digest -> bool = {
  for i in 0..32 { if a[i] != b[i] then return a[i] < b[i] }
  false
}

-- The bytes of one version, whatever else the file has.
fn beginning root ref std.fs.Root, blob std.fs.Digest, row ref Row -> std.fs.Status = {
  use std.fs
  row.start = texts.len
  row.end = texts.len
  row.whole = row.size <= PIECE
  row.readable = row.size == 0
  if row.size == 0 then return fs.Ok
  let status, grant = fs.pin root blob
  if status != fs.Ok then return projects.crowded status
  var s = try grant
  var part = fs.maprange (ref s) { } 0 (look.min row.size PIECE)
  if part.status != fs.Ok then return part.status
  let held = part.memory
  let memory = if let m = held then m else return fs.Damaged
  var bytes = arr PIECE byte
  if part.count < 1 || part.count > PIECE || !memread memory 0 bytes[0..part.count] then return fs.Damaged
  let shown = bytes[0..(if row.whole then part.count else look.fit bytes[0..part.count] (part.count - 4))]
  row.readable = text_editor.document.plain shown
  if row.readable then sys.review.put (ref texts) shown
  row.end = texts.len
  fs.Ok
}

type Folder = rec file int, start int, end int

-- Every file with several versions and its path. A folder is read once its
-- parent is done, so no call here has another inside it.
fn walk s ref std.fs.Session -> std.fs.Status = {
  use std.fs
  var folders = buffer Folder
  var names = buffer byte
  push folders Folder { file = 1 }
  var n = 0
  while n < folders.len {
    let folder = folders[n]
    n = n + 1
    let place = fs.lookup s folder.file
    if place.status != fs.Ok then return place.status
    let it = fs.list s place.file
    if it.status != fs.Ok then return it.status
    loop {
      let row = fs.next s it.file
      if row.status == fs.End then break
      if row.status != fs.Ok then return row.status
      var path = buffer byte
      sys.review.put (ref path) names[folder.start..folder.end]
      if path.len > 0 then push path 47
      sys.review.put (ref path) row.data[0..row.count]
      if fs.hasblob row.info then {
        let status, count = drawings.alternatives s row.file row.info
        if status != fs.Ok then return status
        if count > 0 then name row.info.file path
      } else if let _ = row.info.alias then { } else {
        push folders Folder { row.info.file, names.len, names.len + path.len }
        sys.review.put (ref names) path
      }
      let closed = fs.close s row.file 0 { }
      if closed.status != fs.Ok then return closed.status
    }
    let _ = fs.close s it.file 0 { }
    let _ = fs.close s place.file 0 { }
  }
  fs.Ok
}

fn name file int, path str = {
  if rows.len == FILES then {
    more = more + 1
    return
  }
  let start = texts.len
  sys.review.put (ref texts) path[0..look.fit path (TEXTS / FILES)]
  push rows Row { file = file, start = start, end = texts.len, readable = true, whole = true }
}

-- Save one version again, over exactly the ones a person was shown. Its bytes
-- are copied from where the project keeps them, so a long file or a drawing
-- stays what it was. Conflict means that somebody saved meanwhile.
fn keep root ref std.fs.Root, o projects.Order -> std.fs.Status = {
  use std.fs
  let status, grant = fs.branch root o.branch
  if status != fs.Ok then return projects.crowded status
  var s = try grant
  let f = fs.lookup (ref s) o.file
  if f.status != fs.Ok then return f.status
  if !fs.same f.info.revision o.expected then return fs.Conflict
  var chosen = fs.ContentHead { }
  var i = 0
  loop {
    let read, head = fs.head (ref s) f.file i
    if read != fs.Ok then return if read == fs.End then fs.Conflict else read
    chosen = head
    if std.ap.equal head.descriptor[32..64] o.seen then break
    i = i + 1
  }
  let _ = fs.close (ref s) f.file 0 { }
  let found, pinned = fs.pin root chosen.blob
  if found != fs.Ok then return projects.crowded found
  var source = try pinned
  let w = fs.replace (ref s) fs.FileRef { f.info.filesystem, f.info.file } o.expected
  if w.status != fs.Ok then return w.status
  let size = load int chosen.descriptor 8
  var offset = 0
  var wrote = fs.Ok
  while wrote == fs.Ok && offset < size {
    var part = fs.maprange (ref source) { } offset (look.min fs.WINDOW (size - offset))
    wrote = part.status
    let held = part.memory
    if let memory = held then {
      let put, n = fs.writememory (ref s) w.file offset memory part.count
      wrote = if put == fs.Ok && n != part.count then fs.Damaged else put
      offset = offset + n
    } else if wrote == fs.Ok then wrote = fs.Damaged
  }
  let done = fs.close (ref s) w.file (if wrote == fs.Ok then fs.SYNC else fs.DISCARD) o.request
  if wrote == fs.Ok then done.status else wrote
}

-- The file that stopped a reading of a whole project, by the path it stopped
-- at. The reviewing and the building cell ask this.
fn stopper path str -> int = {
  use sys.review.project
  for e in project.entries { if data.same project.names[e.start..e.end] path then return e.file }
  0
}

-- ---- In Home ----

-- What one browser window last showed of a version's files, file is 1, and of
-- one file. Going back to the version finds its list still there. seen is the revision that it was read in,
-- and asked and tried are of a read for the revision that the version has now.
-- known says that there was an answer.
type Page = rec
  view int,
  file int,
  seen std.fs.Digest,
  asked bool,
  tried MonoTime,
  known bool,
  failed bool,
  revision std.fs.Token,
  more int,
  rows buffer FILES Row,
  texts arr TEXTS byte,
  chosen std.fs.Digest,
  expected std.fs.Token

const PAGES int = 2 * files.BROWSERS

global pages arr PAGES Page

fn slot window int, file int -> int = 2 * (frame.FILES - window) + (if file == 1 then 0 else 1)
fn page pane ref files.Browser, file int -> ref Page = ref pages[slot pane.window file]

-- The page keeps what it shows until a newer answer is here.
fn check pane ref files.Browser, v int, file int = {
  let p = page pane file
  if p.view != v || p.file != file then pages[slot pane.window file] = Page { view = v, file = file }
  let now = versions.revision v
  if !views.granted v || std.ap.equal now (arr 32 byte) || p.known && !p.failed && std.ap.equal p.seen now || p.asked then return
  if p.tried + projects.AGAIN * 1sec > monotime () && p.failed then return projects.soon projects.AGAIN
  let s = views.all[v].selector
  if projects.fetch (projects.find s.filesystem) { kind = projects.Versions, branch = s.branch, revision = s.revision, file = file, window = pane.window } then {
    p.asked = true
    p.tried = monotime ()
    p.seen = now
  } else projects.soon 1
}

fn take e ref projects.Event = {
  let p = ref pages[slot e.window e.file]
  let s = views.Selector { filesystem = projects.all[e.project].filesystem, branch = e.branch, revision = e.revision }
  std.ui.again ()
  if !p.asked || p.file != e.file || !views.same views.all[p.view].selector s then return
  p.asked = false
  let a = ref e.answer
  p.failed = a.status != std.fs.Ok && a.status != std.fs.Missing
  if p.failed || !filled p a then {
    p.failed = true
    return
  }
  p.known = true
  p.more = a.more
  p.revision = a.revision
  let row = views.place views.Target { p.view, p.file }
  if row != 0 then (views.node row).entry.conflict = p.rows.len > 1
}

fn filled p ref Page, a ref Answer -> bool = {
  trim p.rows
  if a.rows == 0 then return true
  let size = (encode Row { }).len
  let start = a.rows * size
  if a.rows > FILES || start > a.size || a.size - start > TEXTS then return false
  let held = a.memory
  let m = if let memory = held then memory else return false
  var bytes = arr 256 byte
  for i in 0..a.rows {
    if !memread m (i * size) bytes[0..size] then return false
    push p.rows (try decode Row bytes[0..size])
  }
  start == a.size || memread m start p.texts[0..a.size - start]
}

-- The project's cell ended, so an answer will not come.
fn lost i int = {
  for n in 0..PAGES {
    let p = ref pages[n]
    if !p.asked || projects.find (views.filesystem p.view) != i then continue
    p.asked = false
    p.failed = true
  }
}

fn text p ref Page, row Row -> str = p.texts[row.start..row.end]

-- On a version's page, the files that wait for somebody. No build takes such
-- a file, and no review takes a branch that has one.
fn standing pane ref files.Browser, v int = {
  use std.ui
  check pane v 1
  let p = page pane 1
  let whole = p.known && p.rows.len == 0
  if !p.known || whole && (!views.all[v].apart || p.asked || p.failed) then return
  ui.box { w = ui.FILL, padx = 8, pady = 6, gap = 6 } {
    if whole then return ui.para "No file has more than one version. The next save here, in any file, joins what was saved apart, and then this branch can run." look.colors.quiet
    ui.title (if p.rows.len + p.more == 1 then "One file has more than one version" else "These files have more than one version") look.colors.text
    for i in 0..p.rows.len {
      let row = p.rows[i]
      let path = text p row
      if review.line (1 + i) ui.icons.File path "" true then show pane v row.file path
    }
    if p.more > 0 then ui.para (look.num2 p.more " more are not shown here.") look.colors.quiet
    if views.exact v then return
    ui.para (if views.all[v].apart then "The next save here, in any file, joins what was saved apart. This branch cannot run before that." else "Run stops only at G source and at a file that a constant names.") look.colors.quiet
    ui.para "Someone has to settle these files before a review can use this branch." look.colors.quiet
  }
}

fn show pane ref files.Browser, v int, file int, path str = {
  var start = 0
  for i in 0..path.len { if path[i] == 47 then start = i + 1 }
  let row = views.visit views.Target { v, file } path[start..path.len]
  if row != 0 then files.reveal pane row
}

-- A reading stopped at this file in version v.
fn lead pane ref files.Browser, key int, v int, file int, path str = {
  if v >= 0 && file != 0 && views.granted v && files.button key "Show File" std.ui.icons.File false then show pane v file path
}

fn several pane ref files.Browser, v int, file int -> bool = {
  let p = page pane file
  views.granted v && p.view == v && p.file == file && p.rows.len > 1
}

-- Every version gets the same room and the same buttons.
fn view pane ref files.Browser, file int, w int = {
  use std.ui
  let p = page pane file
  let v = p.view
  let n = p.rows.len
  let wide = (w - 40 - 12 * (n - 1)) / n
  let beside = wide >= 230
  ui.box { w = ui.FILL, padx = 20, pady = 16, gap = 12 } {
    var title = look.words (if p.more > 0 then "More than " else "")
    data.add (ref title) (look.num2 n " versions of this file")
    ui.title title look.colors.text
    ui.para "They were saved apart, and each is kept until somebody settles this file." look.colors.text
    if p.more > 0 then ui.para "There are more versions than Home can show, so it cannot settle this file." look.colors.text else if !views.exact v then {
      var editable = false
      for i in 0..n { if p.rows[i].readable && p.rows[i].whole then editable = true }
      var words = buffer 512 byte
      data.addtext (ref words) (if editable then "Keep one, or begin from one and save what the file should say. That save" else "Keep one. It")
      data.addtext (ref words) " takes the place of the versions shown here"
      data.addtext (ref words) (if projects.local v then "." else ", for everyone who has this project.")
      ui.para words look.colors.quiet
    }
    launch.refusal pane.window
    ui.box { row = beside, w = ui.FILL, gap = 12 } {
      for i in 0..n {
        ui.key i
        side pane p i (if beside then wide else w - 40) (200 / n)
      }
    }
  }
}

-- An outlined box, stronger around the version that a person chose.
fn card marked bool -> std.ui.Box = std.ui.Box { w = std.ui.FILL, gap = 8, pad = 8, radius = 6, border = (if marked then 2 else 0.5), bordercolor = (if marked then look.colors.accent else look.colors.outline) }

fn side pane ref files.Browser, p ref Page, i int, w int, most int = {
  use std.ui
  let row = p.rows[i]
  let v = p.view
  let settles = p.more == 0 && !views.exact v && !p.asked && !p.failed && pane.editing == files.Browse
  let marked = pane.editing == files.KeepVersion && std.ap.equal row.digest p.chosen
  ui.box (card marked) {
    var when = look.words "Saved "
    data.add (ref when) (settings.words (row.saved / int 1minute + clock.offset) false)
    ui.cuttitle when look.colors.text ui.Start
    var about = look.num2 row.size (if row.size == 1 then " byte" else " bytes")
    if !row.readable then {
      let id = std.base58.encode row.digest
      data.add (ref about) ", contents "
      data.add (ref about) id[0..6]
    }
    ui.label about look.colors.quiet 11 false
    if settles then ui.box { row = true, w = ui.FILL, h = 24, gap = 6 } {
      if files.button 1 "Keep This..." ui.icons.Checkmark false then {
        p.chosen = row.digest
        p.expected = p.revision
        files.edit pane files.KeepVersion ""
      }
      if row.readable && row.whole && files.button 2 "Edit This..." ui.icons.PencilLine false then begin pane p row
    }
    if !row.readable then {
      ui.para (if row.drawing then "This is a drawing." else "This is no text, and Home cannot show what is in it.") look.colors.quiet
      if row.drawing && files.button 3 "Look at It" ui.icons.File false then alone pane v row
    } else {
      let words = text p row
      let more = if words.len == 0 then false else revision.snippet words 0 most w look.colors.window
      if words.len == 0 then ui.para "Empty" look.colors.quiet
      if more || !row.whole then ui.para "Only the beginning is shown." look.colors.quiet
      if !row.whole then ui.para "It is too long for the text editor." look.colors.quiet
    }
  }
}

-- The editor begins from this text. Its save takes the place of the versions
-- on this page.
fn begin pane ref files.Browser, p ref Page, row Row = {
  let words = text p row
  let made = memcreate PIECE
  let memory = if let m = made then m else return
  if words.len > 0 && !memwrite memory 0 words then return
  let target = views.Target { p.view, p.file }
  if let root = views.root p.view then launch.edit pane.window p.view root std.fs.FileRef { views.filesystem p.view, p.file } (views.caption target) (views.path target) text_editor.document.Version { p.revision, words.len, Some memory }
}

-- One save by itself is a revision, and its page shows a drawing.
fn alone pane ref files.Browser, v int, row Row = {
  var bytes = arr 32 byte
  std.blit bytes[0..8] projects.MAGIC
  std.blit bytes[8..32] (encode row.save)
  let made = projects.reveal (projects.find (views.filesystem v)) (sha256 bytes)
  if made < 0 then return launch.note pane.window projects.CROWDED
  show pane made row.file (views.node pane.place.id).entry.name
}
