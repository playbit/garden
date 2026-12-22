-- Skip an absent Memory before importing six Programs from programs.c.
type Startup = rec
  unused opt cap Memory,
  editor opt cap prog std.open_file.OpenFile,
  quiet opt cap prog0,
  data opt cap prog arr byte,
  pending opt cap prog arr byte,
  abandoned opt cap prog arr byte,
  model opt cap prog rchan std.start.Grants,
  reached wchan int,
  proceed rchan int

fn open inbox rchan cap prog std.open_file.OpenFile = {
  let editor = try recv inbox
  for n in 0..2 {
    let tx, reads = channel std.fs.Request
    let replies, rx = channel std.fs.Reply
    let session = std.fs.Session { Some tx, Some rx, false }
    let ready, answers = channel std.fs.Status
    let views, requests = channel std.open_file.View
    let saves, checks = channel std.open_file.Save
    var selected = std.session.Record { }
    selected.target.file = 10 + n
    let file = std.open_file.OpenFile { session, selected, ready, requests, checks }
    let c = try spawn prog editor "edit" file
    let read = try recv reads
    assert read.count == 10 + n
    try send replies std.fs.Reply { status = std.fs.Ok }
    assert try recv answers == std.fs.Ok
    assert try await c == 0
    drop views
    drop saves
  }
}

fn later out wchan rchan std.start.Grants, reader rchan std.start.Grants = try send out reader

fn model inbox rchan opt cap prog rchan std.start.Grants = {
  if let _ = try recv inbox then panic "expected None"
  let program = try try recv inbox
  let refused, reader = channel std.start.Grants
  if let _ = spawn prog program "invalid" reader then panic "named anonymous child"
  if send refused std.start.Grants { } then panic "reader leaked on refusal"
  let grant, requests = channel std.start.Grants
  let deliver, arg = channel rchan std.start.Grants
  let delayed = spawn coro later deliver requests
  let c = try spawn prog program (try recv arg)
  assert await delayed
  drop program
  -- The child still needs its executable. Give it work after the last drop.
  let tx, rx = channel arr byte
  try send grant std.start.Grants { vaultout = Some tx }
  assert try decode int (try recv rx) == 73
  assert try await c == 0
}

global evaluations int

fn value -> arr byte = {
  evaluations = evaluations + 1
  return encode (int 42)
}

fn twice program cap prog arr byte = {
  let offer = Offer { false, program }
  if let _ = spawn prog offer.target "invalid" (value ()) then panic "named anonymous child"
  assert evaluations == 1
  let child = try spawn prog offer.target (value ())
  assert evaluations == 2 && try await child == 0
}

fn pending p cap prog arr byte, arg rchan arr byte = {
  let _ = spawn prog p (if let data = recv arg then data else { return })
}

fn take value opt T -> T = try value

fn forward p cap prog0, tag byte = {
  assert tag == 42
  let child = try spawn prog p ()
  assert try await child == 0
}

-- A false flag beside a required Program is not an absent option.
type Offer = rec flag bool, target cap prog arr byte
type Envelope = rec offer Offer

fn main input Startup = {
  var q = input
  let offers, inbox = channel cap prog std.open_file.OpenFile
  let opener = try spawn cell open inbox
  try send offers (take q.editor)
  assert try await opener == 0

  let set, settings = channel opt cap prog rchan std.start.Grants
  let owner = try spawn cell model settings
  try send set None
  try send set q.model
  assert try await owner == 0

  let quiet = take q.quiet
  let a = try spawn prog quiet ()
  let b = try spawn prog quiet ()
  let another = try spawn cell forward quiet (byte 42)
  assert try await a == 0 && try await b == 0
  assert try await another == 0

  twice (take q.data)
  let writer, blocked = channel arr byte
  let task = spawn coro pending (take q.pending) blocked
  yield ()
  drop task
  if send writer (encode (int 42)) then panic "reader leaked"
  let sendend, receiveend = channel Envelope 1
  try send sendend Envelope { Offer { false, take q.abandoned } }
  drop receiveend
  -- Check release before this cell exits and closes its entire table.
  try send q.reached 1320
  assert try recv q.proceed == 1
  print "programs: typed starts and cancellation verified\n"
}
