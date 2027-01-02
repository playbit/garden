-- One version of a project, run from exactly its files. The cell reads
-- them, asks Source for the programs among them, and starts one. Nothing
-- is saved, published or installed. A test is a named program that gets no
-- window. With a file nothing is started. Source says what `lang fmt` writes
-- for that one, which goes to the memory. path says that program is the place
-- of a G file in the project, whose main is meant.
type Start = rec
  root std.fs.Root,
  revision std.fs.Digest,
  program buffer 128 byte,
  path bool,
  file buffer std.gateway.THREAD_PATH_MAX byte,
  test bool,
  expected opt cap Memory,
  line relay.Line,
  reports wchan Report

-- status is of reading the files, stopped names the one that stopped it and
-- file is its ID. rejected says that Source could not build the files.
-- programs has the program that ran, or a full name a line when a person has
-- to choose. said is why none ran. input names the files that Source was
-- given. For a test base is what this version and Main share. Once it runs
-- size bytes of the memory in Start are the lines that its source says it
-- prints, and more says that they are not all there. For a file ran says that
-- size bytes of it are the standard layout. cut says that said is
-- only the start of what there was to say. unformatted counts the test's G
-- files that `lang fmt` would change, and paths has a line for each that fits.
type Report = rec
  status std.fs.Status,
  stopped buffer 128 byte,
  file int,
  ran bool,
  rejected bool,
  programs buffer 1024 byte,
  said buffer std.gateway.TEST_OUTPUT_MAX byte,
  input std.fs.Digest,
  base std.fs.Digest,
  size int,
  more bool,
  cut bool,
  unformatted int,
  paths buffer std.gateway.TEST_PATHS_MAX byte

fn main start Start = {
  var s = start
  let report = run (ref s)
  let _ = send s.reports report
}

fn run start ref Start -> Report = {
  use sys.review.project sys.review std.fs
  let status, grant = fs.exact (ref start.root) start.revision
  if status != fs.Ok then return Report { status = status }
  var s = try grant
  var files = buffer byte
  let read = project.inputs (ref s) true (ref files)
  if read != fs.Ok then return stopped read
  var port = if let p = relay.open (ref start.line) then p else return Report { status = fs.Full }
  let form = start.file.len > 0
  var program = start.program
  if program.len == 0 && !form then {
    var plain = buffer byte
    let again = project.inputs (ref s) false (ref plain)
    if again != fs.Ok then return stopped again
    let found = programs (ref port) plain
    if found.programs.len == 0 then return found
    let line = first found.programs
    if line == 0 || line + 1 < found.programs.len then return found
    program = buffer 128 byte
    for b in found.programs[0..line] { push program b }
  }
  let digest = sha256 files
  var r = Report { input = digest }
  if start.path then {
    program = mainof files start.program
    if program.len == 0 then {
      let below = review.same start.program[0..look.min start.program.len project.above.len] project.above
      note (ref r) (if below then "This file has no main that opens a window, so nothing started." else "This file is not below the folder with the project's G source, so nothing started.")
      return r
    }
  }
  if start.test && !form then { r.base = shared (ref start.root) (ref s) }
  let above = project.above.len
  if form && (start.file.len <= above || !review.same start.file[0..above] project.above) then {
    note (ref r) "This file is not below the folder with the project's G source."
    return r
  }
  var sent = 0
  loop {
    let answer = relay.ask (ref port) (if form then std.gateway.format start.file[above..start.file.len] files digest sent else std.gateway.preview program files digest sent start.test)
    sent = std.gateway.next sent files.len
    if sent == files.len && form then {
      r.ran = answer == 0 && hold start review.answer
      r.size = review.answer.len
      if !r.ran then note (ref r) (if review.said.len > 0 then review.said else if answer == FULL || answer == 0 then "The standard layout of this file is too long." else "Source could not say this now. Ask again.")
      return r
    }
    if sent == files.len then {
      r.ran = answer >= 0
      r.rejected = answer == REJECTED
      if start.test then unformatted (ref r) review.answer
      if r.ran then {
        for b in program { push r.programs b }
        if start.test then expect (ref r) start files program
      } else note (ref r) (if review.said.len > 0 then review.said else if start.test then untested answer else refused answer)
      return r
    }
    if answer != std.gateway.SOURCE_CONTINUE then return Report { status = fs.Unavailable, input = digest }
  }
}

const FULL int = -5

-- The full name of a G file's main, or nothing when it has none. Source has
-- its path below the folder with the G source.
fn mainof files str, path str -> buffer 128 byte = {
  var name = buffer 128 byte
  let above = sys.review.project.above.len
  if path.len <= above + 2 || path.len - above + 3 > 128 || !sys.review.same path[0..above] sys.review.project.above then return name
  let f = if let found = sys.review.find files path[above..path.len] then found else return name
  if !starts files[f.bytes.start..f.bytes.end] then return name
  for b in path[above..path.len - 1] { push name (if b == 47 then byte 46 else b) }
  for b in "main" { push name b }
  name
}

-- Whether G source has a main that takes what a window's program is given.
fn starts text str -> bool = {
  for i in 0..text.len {
    if i > 0 && text[i - 1] != 10 then continue
    let named = word text i "fn"
    let given = if named < 0 then -1 else word text named "main"
    if given < 0 then continue
    var end = blank text given
    while end < text.len && letter text[end] { end = end + 1 }
    return word text end "std.start.Grants" >= 0
  }
  false
}

fn letter c byte -> bool = c >= 97 && c <= 122 || c >= 65 && c <= 90 || c >= 48 && c <= 57 || c == 95

fn blank text str, start int -> int = {
  var i = start
  while i < text.len && (text[i] == 32 || text[i] == 9) { i = i + 1 }
  i
}

-- Where the word want ends when it comes next, or -1.
fn word text str, start int, want str -> int = {
  let i = blank text start
  let end = i + want.len
  if end > text.len || !std.ap.equal text[i..end] want || end < text.len && letter text[end] then return -1
  end
}

fn hold start ref Start, bytes str -> bool = {
  let held = start.expected
  let memory = if let m = held then m else return false
  if bytes.len > relay.ANSWERED then return false
  var pos = 0
  while pos < bytes.len {
    let end = look.min bytes.len (pos + 65536)
    if !memwrite memory pos bytes[pos..end] then return false
    pos = end
  }
  true
}

-- What Source said of the layout, a struct source_unformatted and paths, comes
-- before the program's hash. Nothing comes when the files did not check. Source
-- has paths below the folder with the G source, which project.inputs put first.
fn unformatted r ref Report, answer str = {
  if answer.len < 8 then return
  r.unformatted = int (load u32 answer 0)
  let end = 8 + int (load u32 answer 4)
  if end > answer.len then return
  let above = sys.review.project.above[0..sys.review.project.above.len]
  var start = 8
  for i in 8..end {
    if answer[i] != 10 then continue
    if r.paths.len + above.len + i + 1 - start <= std.gateway.TEST_PATHS_MAX then {
      for b in above { push r.paths b }
      for b in answer[start..i + 1] { push r.paths b }
    }
    start = i + 1
  }
}

-- What the gateway answers when Source refused the build (INIT_E_BUILD),
-- also when the compiler took too long. What it said tells them apart.
const REJECTED int = -37

fn untested answer int -> str = if answer == REJECTED then "This could not be built." else if answer == -5 then "There is no room to run a test now." else "This was built, but it could not be started. A test gets no window, no files and no other access."

-- The program was not started, or not even built. A desktop whose
-- gateway cannot start programs answers INVALID.
fn refused answer int -> str = {
  if answer == REJECTED then "This could not be built." else if answer == -1 then "Programs cannot be started from this desktop." else if answer == -5 then "Too many programs are running. Close one, and try again." else "This was built, but it could not be started. Try again."
}

fn stopped status std.fs.Status -> Report = {
  var r = Report { status = status }
  let name = sys.review.project.stopped[0..sys.review.project.stopped.len]
  for b in name[0..look.fit name 128] { push r.stopped b }
  r.file = apart.stopper name
  r
}

fn note r ref Report, text str = {
  let end = look.fit text std.gateway.TEST_OUTPUT_MAX
  for b in text[0..end] { push r.said b }
  r.cut = end < text.len
}

fn first names str -> int = {
  for i in 0..names.len { if names[i] == 10 then return if i <= 128 then i else 0 }
  0
}

-- A version against itself has no questions, and Source names its programs.
fn programs port ref relay.Port, files str -> Report = {
  use sys.review
  if files.len == 0 then {
    var none = Report { }
    note (ref none) "This version has no G files."
    return none
  }
  review.reset ()
  for side in 0..4 { review.give side files }
  if !relay.compare port { } then return Report { status = std.fs.Unavailable }
  var r = Report { }
  if review.outcome == review.Compared then {
    var pos = 0
    while pos < review.programs.len {
      let n = first review.programs[pos..review.programs.len]
      if n == 0 || r.programs.len + n + 1 > 1024 then break
      for b in review.programs[pos..pos + n + 1] { push r.programs b }
      pos = pos + n + 1
    }
    if r.programs.len == 0 then note (ref r) "This version has no program that opens a window."
  } else {
    r.rejected = true
    note (ref r) (once review.said)
  }
  r
}

-- Source read one version as all sides, and says for each what is wrong with
-- it. The first time is enough.
fn once text str -> str = {
  let side = "source: the "
  var start = 0
  for i in 0..text.len {
    if text[i] != 10 then continue
    start = i + 1
    if start + side.len <= text.len && std.ap.equal text[start..start + side.len] side then return text[0..i]
  }
  text
}

fn expect r ref Report, start ref Start, files str, program str = {
  var want = buffer byte
  r.more = !lines.expected files program (ref want)
  if r.more || want.len == 0 then return
  r.size = want.len
  let held = start.expected
  r.more = if let m = held then !memwrite m 0 want[0..want.len] else true
}

-- The revision that this version and Main have in common, or zeros when the
-- project cannot say.
fn shared root ref std.fs.Root, s ref std.fs.Session -> std.fs.Digest = {
  use std.fs
  let none = arr 32 byte
  let read, mine = fs.revision s
  let status, grant = fs.readonly root 1
  if read != fs.Ok || status != fs.Ok then return none
  var c = try grant
  let known, main = fs.selected (ref c) fs.MAIN
  if known != fs.Ok then return none
  let both, bytes = fs.common (ref c) main mine
  if both == fs.Ok then sha256 bytes else none
}
