-- A root grants the ability to attach private sessions. A payload session
-- accepts only MAP and always names the one revision selected at attach.
const READ int = 1

const WRITE int = 2
const EXCLUSIVE int = 4
const EDIT_INFO int = 8
const SYNC int = 1
const DISCARD int = 2
const OPEN int = 1
const GET int = 2
const PUT int = 3
const INFO int = 4
const CLOSE int = 5
const MAP int = 6
const RECOVER int = 7
const LOOKUP int = 8
const LIST int = 9
const NEXT int = 10
const PATH_PREFIX int = 11
const MOVE int = 12
const DELETE int = 13
const SETINFO int = 14
const REFS int = 15
const COPY int = 18
const COPY_EXPORT int = 19
const COPY_PREPARE int = 20
const COPY_IMPORT int = 21
const COPY_SHALLOW int = 16
const COPY_PLAIN int = 1
const HEAD int = 31
const SHARE_EXPORT int = 35
const SHARE_FETCH int = 36
const SHARE_MAP int = 37
const SHARE_PUT int = 38
const SHARE_GRANT int = 39
const SHARE_WRITE int = 40
const SHARE_HOLDS int = 41
const SHARE_RANGE int = 42
const SHARE_EXPORT_RANGE int = 43
const SHARE_INSTALL_RANGE int = 44
const WAIT int = 45
const SNAPSHOT int = 46
const REVISION int = 47
const LATE int = 1
const PATH_MAX int = 4096

-- The branch that every project has. It can be renamed and never closed.
const MAIN int = 9223372036854775807

const PART int = 2048
const CHUNK int = 256
const WINDOW int = 2097152

type Status = enum#u32 Ok#0 | Missing#1 | Invalid#2 | Conflict#3 | Full#4 | Stale#5 | Denied#6 | Damaged#7 | Offline#8 | Occupied#9 | Unavailable#10 | Busy#11 | End#12 | Cycle#13 | CrossFilesystem#14 | AliasLoop#15 | DanglingAlias#16
type RequestId = rec client u64, number u64
type Epoch = arr 2 u64
type Token = rec epoch Epoch, serial u64

fn any -> Token = Token { }
fn same a Token, b Token -> bool = a.serial == b.serial && a.epoch[0] == b.epoch[0] && a.epoch[1] == b.epoch[1]

type FileRef = rec filesystem arr 16 byte, file int

-- An empty kind clears the UTF-8 type. None clears the immediate alias.
type Patch = enum Kind value buffer 255 byte | Alias target opt FileRef

type FileInfo = rec
  filesystem arr 16 byte,
  file int,
  revision Token,
  blob Digest,
  descriptor BlobInfo,
  kind buffer 255 byte,
  alias opt FileRef

type Request = rec
  op int,
  file Token,
  mode int,
  offset int,
  count int,
  expected Token,
  destination Token,
  filesystem arr 16 byte,
  request RequestId,
  data arr CHUNK byte,
  memory opt cap Memory,
  path str

type Reply = rec
  status Status,
  file Token,
  info FileInfo,
  parent int,
  count int,
  data arr CHUNK byte,
  memory opt cap Memory,
  space opt cap Space

-- A call takes both endpoints until it has the matching reply.
type Session = rec tx opt wchan Request, rx opt rchan Reply, busy bool

-- One scoped pager accepts byte offsets and answers each fault on its own channel.
type PageReply = rec status Status, space opt cap Space

type Page = rec offset int, reply wchan PageReply

-- Keep the tag in the checked byte of Attach. A peer expecting a bool
-- rejects ReadOnly instead of treating a new grant as an ordinary one.
type Access = enum#byte Ordinary#0 | Payload#1 | ReadOnly#2

-- On the public root an acknowledged payload at scope zero queries one
-- blob. Supplying pages binds a pager for its authenticated v2 descriptor.
-- Init may install a page inbox without acknowledgment on the source root,
-- with the negative declared byte length as scope. Its first fault checks it.
type Attach = rec
  rx rchan Request,
  tx wchan Reply,
  access Access,
  blob Digest,
  acknowledge bool,
  scope int,
  pages opt rchan Page

type Root = rec tx wchan Attach

fn connect root ref Root, access Access, blob Digest, scope int -> Status, opt Session = {
  let sendreq, requests = channel Request 1
  let answer, replies = channel Reply 1
  if send root.tx Attach { requests, answer, access, blob, true, scope, None } then if let ready = recv replies then {
    if ready.status != Ok then return ready.status, None
    return Ok, Some Session { Some sendreq, Some replies, false }
  }
  return Offline, None
}

fn session root ref Root -> Status, opt Session = subtree root 1

-- Move the resulting private session to a client to grant just this subtree.
fn subtree root ref Root, file int -> Status, opt Session = connect root Ordinary (arr 32 byte) file

-- The service also refuses mutations when the mount grants write access.
fn readonly root ref Root, file int -> Status, opt Session = connect root ReadOnly (arr 32 byte) file

-- A read-only session over the subtree selected at admission. Opening,
-- listing and looking up descendants all use that same generation. Drop
-- the session to release it. Wait, recover and refs require a live session.
fn snapshot root ref Root, file int -> Status, opt Session = {
  let status, grant = readonly root file
  if status != Ok then return status, None
  var s = try grant
  let pinned = call (ref s) { op = SNAPSHOT }
  if pinned.status != Ok then return pinned.status, None
  Ok, Some s
}

-- A root whose project has branches names them in one ordinary directory,
-- its catalogue. A session on it lists, renames and deletes branches as
-- files. A new branch is a file whose body is a revision, and a review
-- publishes by replacing the target's body with the revision it checked,
-- on condition of the entry it compared. The service refuses a body that
-- leaves out any save the branch already has.
type Revision = buffer 80 byte

-- What Attach.blob holds to show one branch's files, by its entry's File ID.
-- The one keeps a failed lookup's zero ID from naming the whole catalogue.
fn branchview file int -> Digest = {
  var name = arr 32 byte
  store name 0 file
  store name 8 1
  name
}

fn branch root ref Root, file int -> Status, opt Session = connect root Ordinary (branchview file) 1

-- One immutable revision, by the digest in descriptor[32..64] of an entry.
fn exact root ref Root, digest Digest -> Status, opt Session = {
  var any = byte 0
  for b in digest { any = any | b }
  if any == 0 then return Invalid, None
  let status, s = connect root ReadOnly digest 1
  return status, s
}

-- The bytes of the revision that a branch or exact session shows now.
fn revision s ref Session -> Status, Revision = {
  let status, bytes = revisionof (call s { op = REVISION })
  return status, bytes
}

-- The revision holding every save that two revisions share, for a session
-- on the whole catalogue. Full means that its bytes would name more than
-- three saves.
fn common s ref Session, a str, b str -> Status, Revision = {
  var q = Request { op = REVISION, offset = a.len, count = a.len + b.len }
  if a.len == 0 || b.len == 0 || q.count > CHUNK then return Invalid, buffer 80 byte
  blit q.data[0..a.len] a
  blit q.data[a.len..q.count] b
  let status, bytes = revisionof (call s q)
  return status, bytes
}

-- The bytes of the revision that a branch shows, by its entry's File ID on
-- a catalogue session. Devices that worked apart can leave an entry several
-- assignments. This joins them, and the entry's own digest names just one.
-- Full means more than three saves, until the next save on the branch.
fn selected s ref Session, file int -> Status, Revision = {
  let status, bytes = revisionof (call s { op = REVISION, offset = file })
  return status, bytes
}

-- Make a branch select next if it still shows the reviewed revision, named
-- by the SHA-256 of its bytes. A rename or another change that leaves the
-- selection alone does not stop it. After a lost reply recover the request:
-- a second publish finds another selection and refuses.
fn publish s ref Session, target FileRef, reviewed Digest, next str, request RequestId -> Result = {
  if request.client == 0 || request.number == 0 then return Result { status = Invalid }
  var last = any ()
  loop {
    let entry = lookup s target.file
    if entry.status != Ok then return entry
    let _ = close s entry.file 0 { }
    let status, bytes = selected s target.file
    if status != Ok then return Result { status = status }
    let shown = sha256 bytes
    for i in 0..32 { if shown[i] != reviewed[i] then return Result { status = Conflict } }
    if same entry.info.revision last then return Result { status = Conflict }
    last = entry.info.revision
    let w = replace s target last
    if w.status == Conflict then continue
    if w.status != Ok then return w
    let wrote, _ = write s w.file 0 next
    if wrote != Ok then {
      let _ = close s w.file DISCARD ({ })
      return Result { status = wrote }
    }
    let done = close s w.file SYNC request
    if done.status != Conflict then return done
  }
  Result { status = Offline }
}

fn revisionof r Reply -> Status, Revision = {
  var bytes = buffer 80 byte
  if r.count < 0 || r.count > 80 then return Damaged, bytes
  for b in r.data[0..r.count] { push bytes b }
  return r.status, bytes
}

-- The first closed branch after a File ID that has late saves, ones no close
-- of it had seen, and the revision they make up. Missing says there is none.
-- Start at zero and pass the last ID on. A closed branch stays closed: create
-- another with this body to go on from it, which also ends its place here.
fn late catalogue ref Session, after int -> Status, int, Revision = {
  let r = call catalogue { op = REVISION, mode = LATE, offset = after }
  var bytes = buffer 80 byte
  if r.count < 0 || r.count > 80 then return Damaged, 0, bytes
  for b in r.data[0..r.count] { push bytes b }
  return r.status, r.info.file, bytes
}

fn pin root ref Root, blob Digest -> Status, opt Session = connect root Payload blob 0

-- Only one caller takes the endpoints. An ambiguous send or receive drops
-- them and retires all handles, including any open whose reply was lost.
-- A path over PART bytes takes two frames because Garden messages hold
-- 4000 bytes. Keep both channel ends for the whole exchange.
fn exchange s ref Session, q Request, prefix str -> Reply = {
  if q.op == PATH_PREFIX || prefix.len != 0 && (prefix.len != PART || q.op != OPEN && q.op != MOVE && q.op != COPY && q.op != COPY_PREPARE) then return Reply { status = Invalid }
  if let tx = s.tx then if let rx = s.rx then {
    s.busy = true
    if (prefix.len == 0 || send tx Request { op = PATH_PREFIX, path = prefix }) && send tx q then if let reply = recv rx then {
      s.tx = Some tx
      s.rx = Some rx
      s.busy = false
      return reply
    }
    s.busy = false
  }
  Reply { status = (if s.busy then Busy else Offline) }
}

-- Most calls have no prefix. Sending directly keeps each one small.
fn call s ref Session, q Request -> Reply = {
  if q.op == PATH_PREFIX then return Reply { status = Invalid }
  if let tx = s.tx then if let rx = s.rx then {
    s.busy = true
    if send tx q then if let reply = recv rx then {
      s.tx = Some tx
      s.rx = Some rx
      s.busy = false
      return reply
    }
    s.busy = false
  }
  Reply { status = (if s.busy then Busy else Offline) }
}

type Result = rec status Status, file Token, info FileInfo

fn result r Reply -> Result = Result { r.status, r.file, r.info }

-- A zero parent token selects this session's granted root.
fn openat s ref Session, parent Token, path str, mode int, expected Token -> Result = {
  if path.len < 1 || path.len > PATH_MAX then return Result { status = Invalid }
  let split = if path.len > PART then PART else 0
  let q = Request { op = OPEN, file = parent, mode = mode, expected = expected, path = path[split..path.len] }
  result (exchange s q path[0..split])
}

-- Both read results must belong to the mount named in the request.
-- A request ID belongs to the session's grant and can be recovered on reconnect.
fn move s ref Session, source Result, parent Result, path str, mode int, request RequestId -> Result = {
  if source.status != Ok || parent.status != Ok || source.info.file < 1 || parent.info.file < 1 then return Result { status = Invalid }
  if path.len < 1 || path.len > PATH_MAX then return Result { status = Invalid }
  let split = if path.len > PART then PART else 0
  for i in 0..source.info.filesystem.len {
    if source.info.filesystem[i] != parent.info.filesystem[i] then return Result { status = CrossFilesystem }
  }
  let q = Request { op = MOVE, file = source.file, destination = parent.file, filesystem = parent.info.filesystem, mode = mode, request = request, path = path[split..path.len] }
  result (exchange s q path[0..split])
}

fn setinfo s ref Session, file Token, patch Patch -> Result = {
  match patch {
    Kind kind => result (call s { op = SETINFO, file = file, path = kind })
    Alias target => {
      var q = Request { op = SETINFO, file = file, mode = 1 }
      if let to = target then {
        if to.file <= 0 then return Result { status = Invalid }
        q.offset = to.file
        q.filesystem = to.filesystem
      }
      result (call s q)
    }
  }
}

-- G reserves the word copy. copyat takes two results from this session.
fn copyat s ref Session, source Result, parent Result, path str, mode int, request RequestId -> Result = {
  if source.status != Ok || parent.status != Ok || source.info.file < 1 || parent.info.file < 1 || path.len < 1 || path.len > PATH_MAX then return Result { status = Invalid }
  for i in 0..source.info.filesystem.len {
    if source.info.filesystem[i] != parent.info.filesystem[i] then return Result { status = CrossFilesystem }
  }
  let split = if path.len > PART then PART else 0
  let q = Request { op = COPY, file = source.file, destination = parent.file, filesystem = parent.info.filesystem, mode = mode, request = request, path = path[split..path.len] }
  result (exchange s q path[0..split])
}

-- A transfer uses a read grant on the exporting service and a separate
-- destination session. Preparing the destination captures the binding and
-- checks its receipt before asking the source for any data.
fn copybetween readsession ref Session, source Result, writesession ref Session, parent Result, path str, mode int, request RequestId -> Result = {
  if source.status != Ok || parent.status != Ok || source.info.file < 1 || parent.info.file < 1 || path.len < 1 || path.len > PATH_MAX then return Result { status = Invalid }
  if let tx = writesession.tx then if let rx = writesession.rx then {
    writesession.busy = true
    var destination = Session { Some tx, Some rx, false }
    let reply = transfer readsession source (ref destination) parent path mode request
    writesession.tx = destination.tx
    writesession.rx = destination.rx
    writesession.busy = false
    return reply
  }
  Result { status = (if writesession.busy then Busy else Offline) }
}

-- The task owns the destination endpoints throughout prepare, export and
-- import. Dropping it releases the prepared handle with the private session.
fn transfer readsession ref Session, source Result, writesession ref Session, parent Result, path str, mode int, request RequestId -> Result = {
  let split = if path.len > PART then PART else 0
  let prepare = Request { op = COPY_PREPARE, destination = parent.file, filesystem = parent.info.filesystem, mode = mode, request = request, path = path[split..path.len] }
  let ready = result (exchange writesession prepare path[0..split])
  if ready.status != Ok || ready.info.file != 0 then return ready
  var snapshot = call readsession { op = COPY_EXPORT, file = source.file, mode = mode, filesystem = source.info.filesystem, expected = ready.file }
  if snapshot.status != Ok then {
    close writesession ready.file DISCARD ({ })
    return Result { status = snapshot.status }
  }
  result (call writesession { op = COPY_IMPORT, file = ready.file, request = request, memory = snapshot.memory, count = snapshot.count })
}

fn delete s ref Session, file Token, request RequestId -> Result = result (call s { op = DELETE, file = file, request = request })

-- Delete a file that still is at the revision that was read, by its bytes,
-- place and name. Conflict means that it changed. A recursive delete would
-- take what is inside along, so Occupied refuses that.
fn delete_exact s ref Session, file Token, expected Token, request RequestId -> Result = if same expected (any ()) then Result { status = Invalid } else result (call s { op = DELETE, file = file, expected = expected, request = request })

fn open s ref Session, path str, mode int, expected Token -> Result = openat s (any ()) path mode expected
fn lookup s ref Session, id int -> Result = result (call s { op = LOOKUP, offset = id })

-- Stage a replacement of the resolved identity, even at the grant root.
fn replace s ref Session, target FileRef, expected Token -> Result = result (call s { op = LOOKUP, mode = WRITE, filesystem = target.filesystem, offset = target.file, expected = expected })

-- Sleep until a lookup of this file would show another revision than the
-- one last read. Ok means reread by identity: several changes can share one
-- wake. Any other status ends the watch: Missing means that the file left
-- the grant or was deleted. With any () for a file never read, sleep until
-- it is there, as for a link to a file that a peer has yet to deliver. The
-- session is busy until the wait ends, and canceling the caller closes it.
fn wait s ref Session, target FileRef, seen Token -> Status = {
  let r = call s { op = WAIT, filesystem = target.filesystem, offset = target.file, expected = seen }
  r.status
}

-- Ask for the wait and leave its reply to the caller, who may receive it
-- beside other things. Give it a session that nothing else uses, and take the
-- reply from s.rx before any other call, which would take it for its own.
fn follow s ref Session, target FileRef, seen Token -> bool = {
  if let tx = s.tx then {
    s.busy = send tx Request { op = WAIT, filesystem = target.filesystem, offset = target.file, expected = seen }
    s.tx = Some tx
  }
  s.busy
}

fn list s ref Session, parent Token -> Result = result (call s { op = LIST, file = parent })

-- Sleep until list would give other entries than this open listing does: a
-- file came, left, or has another name. An edit to a file here ends no wait,
-- and neither does anything deeper down. An alias that led to this folder and
-- has another target now ends it too. Ok means list again. Missing means that
-- the folder is gone. Otherwise the same as wait.
fn waitlist s ref Session, iterator Token -> Status = {
  let r = call s { op = WAIT, file = iterator }
  r.status
}

-- Reverse lookup pins the physical entries representing this blob within the
-- session grant. Use next and close just as for a directory listing.
fn refs s ref Session, blob Digest -> Result = {
  var q = Request { op = REFS, count = blob.len }
  blit q.data[0..blob.len] blob
  result (call s q)
}

-- NEXT returns End or an entry's pinned read handle, FileInfo and exact name
-- in data[0..count]. The grant root has parent ID zero and an empty name.
-- Close each entry and the iterator with close(..., 0).
fn next s ref Session, iterator Token -> Reply = call s { op = NEXT, file = iterator }

-- Bodyless ancestors have no descriptor. A sealed empty blob has a v1 descriptor.
fn hasblob info FileInfo -> bool = info.descriptor[0] != 0

fn read s ref Session, file Token, offset int, dest view byte -> Status, int = {
  let n = if dest.len < CHUNK then dest.len else CHUNK
  var r = call s { op = GET, file = file, offset = offset, count = n }
  if r.count < 0 || r.count > n then return Damaged, 0
  blit dest[0..r.count] r.data[0..r.count]
  return r.status, r.count
}

fn write s ref Session, file Token, offset int, bytes str -> Status, int = {
  let n = if bytes.len < CHUNK then bytes.len else CHUNK
  var q = Request { op = PUT, file = file, offset = offset, count = n }
  blit q.data[0..n] bytes[0..n]
  var r = call s q
  return r.status, r.count
}

-- Reuse a bounded Memory window for bulk PUTs. Keep its bytes stable
-- until the reply confirms that the service copied them into its edit.
fn writememory s ref Session, file Token, offset int, memory cap Memory, count int -> Status, int = {
  let r = call s { op = PUT, file = file, offset = offset, count = count, memory = Some memory }
  return r.status, r.count
}

fn info s ref Session, file Token -> Result = result (call s { op = INFO, file = file })
fn close s ref Session, file Token, flags int, request RequestId -> Result = result (call s { op = CLOSE, file = file, mode = flags, request = request })
fn recover s ref Session, request RequestId -> Result = result (call s { op = RECOVER, request = request })

-- The whole body of a pinned file, mapped read-only with no copy made: the
-- store's own blocks, loaded as they are read and shared with every cell
-- that maps them. The bytes stay mapped until the cell ends. Full means the
-- cell has no run of addresses left for the body, or that the cell or the
-- file service has no object left for it, Invalid that one of its 16 MiB
-- extents was never written and has no block to map, and Damaged that its
-- record cannot be read. Read such a body with read or maprange. A damaged
-- block of a mapped body ends the cell where it is read, and so does a
-- part of it the cell has no object or window left to open.
fn mapping s ref Session, file Token -> Status, FileInfo, str = {
  var r = call s { op = MAP, file = file }
  if r.status != Ok then return r.status, r.info, ""
  if let space = r.space then {
    let code, bytes = recordmap space r.count
    if code == 0 then return Ok, r.info, bytes
    return (if code == -5 then Full else if code == -66 then Invalid else Damaged), r.info, ""
  }
  if load int r.info.descriptor 8 != 0 then return Damaged, r.info, ""
  return Ok, r.info, ""
}

-- A page-rounded Memory window on the pinned body. Count is the number
-- of valid bytes. At EOF the count is zero and there is no Memory gift.
fn maprange s ref Session, file Token, offset int, count int -> Reply = {
  if offset < 0 || count <= 0 || count > WINDOW then return Reply { status = Invalid }
  call s { op = MAP, file = file, offset = offset, count = count }
}

fn mappayload s ref Session -> Status, FileInfo, str = mapping s { }

-- Canonical unencrypted blob descriptor, independent of its local placement.
type Digest = arr 32 byte

type BlobInfo = arr 64 byte

fn blobinfo length int, created int, modified int, payload Digest -> BlobInfo = {
  assert length >= 0
  var d = arr 64 byte
  blit d[0..8] "GRDNBLB1"
  store d 8 length
  store d 16 created
  store d 24 modified
  store d 32 payload
  d
}

-- One immutable body assignment of a pinned reader. The assignment names
-- its edit group; FileInfo.revision names the complete conditional view.
type ContentHead = rec assignment Token, blob Digest, descriptor BlobInfo

fn head s ref Session, reader Token, ordinal int -> Status, ContentHead = {
  let r = call s { op = HEAD, file = reader, offset = ordinal }
  return r.status, ContentHead { r.info.revision, r.info.blob, r.info.descriptor }
}
