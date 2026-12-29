-- A local operation is interpreted in its author's selected rows. GRDNFIL7
-- retains those inputs, including every ID the author selected for removal.
-- Ordinals in copies.rows refer only to births in this operation.
type Command = rec
  stamp std.fs.Token,
  prior std.fs.Token,
  file int,
  parent int,
  flags int,
  name str,
  removed slice int,
  inlinebody opt buffer compact.LIMIT byte,
  view int,
  deps slice std.fs.Token,
  link collection.Link

-- A save on a branch adds two groups, its own and its branch's advance.
-- The birth of Main is one more.
const GROUPS int = 2 * GENERATIONS + 1

global groups buffer resolver.Group
global facts buffer resolver.Fact
global rows buffer resolver.Row
global domains buffer arr 16 byte

fn file id int -> resolver.File = resolver.File { 1, id }

-- Only this in-memory table uses short names for full filesystem IDs.
fn target info ref std.fs.FileInfo -> resolver.File = {
  if let to = info.alias then {
    for i in 0..domains.len {
      if blobs.same domains[i] to.filesystem then return resolver.File { i + 1, to.file }
    }
    push domains to.filesystem
    return resolver.File { domains.len, to.file }
  }
  resolver.File { }
}

fn body info ref std.fs.FileInfo -> resolver.Value = {
  if !std.fs.hasblob (copy info) then return resolver.Value { }
  resolver.Value { bytes = info.descriptor }
}

fn info row ref resolver.Row -> std.fs.FileInfo = {
  var selected = std.fs.FileInfo { filesystem = filesystem, file = row.file.id }
  if row.fields.body.bytes.len != 0 then {
    selected.descriptor = try decode std.fs.BlobInfo row.fields.body.bytes
    selected.blob = sha256 selected.descriptor
  }
  for c in row.fields.kind.bytes { push selected.kind c }
  let to = row.fields.alias.target
  if to.id > 0 then selected.alias = Some std.fs.FileRef { domains[to.fs - 1], to.id }
  selected
}

fn token stamp resolver.Stamp -> std.fs.Token = std.fs.Token { stamp.replica, stamp.seq }

fn context -> buffer resolver.Stamp = {
  var result = buffer resolver.Stamp
  for g in groups {
    let s = g.edit.stamp
    push result s
    var j = result.len - 1
    while j > 0 && resolver.later result[j - 1] s {
      result[j] = result[j - 1]
      j = j - 1
    }
    result[j] = s
  }
  result
}

fn event stamp std.fs.Token, ctx slice resolver.Stamp -> resolver.Edit = {
  let clock = if ctx.len == 0 then u64 1 else ctx[ctx.len - 1].clock + 1
  let s = resolver.Stamp { clock, stamp.epoch, stamp.serial }
  resolver.Edit { s, 1, s.replica[0], "", ctx }
}

fn covered base view resolver.Row, scope int, id int -> bool = resolver.index.below base (file id) (file scope)

fn subtree node int -> buffer int = {
  let root = file tree.nodes[node].id
  let view = tree.nodes[node].view
  var ids = buffer int
  if view == 0 then {
    for f in resolver.edit.deletion rows root { push ids f.id }
  } else {
    views.show view
    for f in resolver.edit.deletion views.rows root { push ids f.id }
  }
  ids
}

-- Build assignments from the selected field versions, restamping a body
-- write even when it selected the same descriptor. Metadata no-ops only
-- create a recoverable receipt.
fn fields base ref resolver.Fields, item ref std.fs.FileInfo, stamp resolver.Stamp, flags int -> resolver.Fields = {
  var next = copy base
  if u64 flags & archive.BODY != 0 then {
    next.body = body item
    next.body.stamp = stamp
  }
  if !blobs.same base.kind.bytes item.kind then next.kind = resolver.Value { stamp, item.kind }
  let to = target item
  if !resolver.samefile base.alias.target to then next.alias = resolver.Alias { stamp, to }
  next
}

-- A content or metadata close addresses a physical ID. Inherited values
-- must agree with the author's view, including a restored ancestor's body.
fn change base view resolver.Row, row ref resolver.Row, c ref Command, saved ref Saved, stamp resolver.Stamp, out ref buffer resolver.Fact -> bool = {
  if copies.rows.len != 1 || !covered base saved.grant c.file then return false
  let item = ref copies.rows[0].info
  let prev = ref row.fields
  let writing = u64 c.flags & archive.BODY != 0
  let b = body item
  if writing && b.bytes.len == 0 || !writing && !blobs.same prev.body.bytes b.bytes then return false
  if u64 c.flags & archive.KIND == 0 && !blobs.same prev.kind.bytes item.kind then return false
  let to = target item
  if u64 c.flags == archive.ALIAS then {
    if to.id != 0 && (to.fs != 1 || !covered base saved.grant to.id || row.children) then return false
  } else {
    if !resolver.samefile prev.alias.target to || row.active && c.flags != 0 then return false
  }
  var next = fields prev item stamp c.flags
  if !resolver.samefields prev next then push out resolver.Fact { op = resolver.Change, id = c.file, fields = next }
  saved.info = copy item
  true
}

-- An ID names one file for the filesystem's whole history, whichever
-- branch or writer created it and whether or not a view shows it.
fn born id int -> bool = {
  for f in facts { if f.op == resolver.Birth && f.id == id then return true }
  false
}

fn births base view resolver.Row, c ref Command, saved ref Saved, stamp resolver.Stamp, out ref buffer resolver.Fact -> bool = {
  let count = copies.rows.len
  let first = copies.rows[0].info.file
  if first < 2 || count - 1 > 9223372036854775807 - first then return false
  var length = count - 1
  for j in 0..count {
    let item = ref copies.rows[j]
    let id = item.info.file
    if id != first + j || tree.byid id >= 0 || born id then return false
    if if j == 0 then item.parent != -1 else item.parent < 0 || item.parent >= j then return false
    let parent = if j == 0 then c.parent else copies.rows[item.parent].info.file
    let flags = if std.fs.hasblob item.info then int archive.BODY else 0
    var none = resolver.Fields { }
    var state = fields none (ref item.info) stamp flags
    if saved.op == 0 then {
      length = length + item.name.len
      if length > std.fs.PATH_MAX || item.parent != j - 1 then return false
      if j + 1 < count then {
        if !resolver.blank state then return false
      } else {
        let to = state.alias.target
        if u64 c.flags == archive.ALIAS then {
          if flags != 0 || to.fs != 1 || !covered base saved.grant to.id then return false
        } else if flags == 0 || u64 c.flags & archive.BODY == 0 || to.id != 0 then return false
        if u64 c.flags & archive.KIND == 0 && item.info.kind.len != 0 then return false
      }
    }
    push out resolver.Fact { op = resolver.Birth, id = id, fields = state, parent = parent, name = item.name, rank = 1, origin = stamp }
  }
  saved.info = copies.rows[if saved.op == std.fs.COPY then 0 else count - 1].info
  true
}

fn effects base view resolver.Row, e ref resolver.Edit, c ref Command, saved ref Saved, out ref buffer resolver.Fact -> bool = {
  use std.fs resolver.index resolver.edit
  let scope = saved.grant
  let id = c.file
  let i = resolver.rowof base (file id)
  if scope <= 0 || !covered base scope scope || id < 1 then return false
  if c.parent != 0 && !covered base scope c.parent then return false
  var remove = 0
  if saved.op == fs.DELETE || saved.op == fs.MOVE then {
    if i < 0 || id == 1 || !covered base scope base[i].parent || copies.rows.len != 0 then return false
    saved.info = info base[i]
    if saved.op == fs.DELETE then {
      if c.parent != 0 || c.name.len != 0 || c.flags != 0 then return false
      remove = id
    } else {
      if c.flags != 0 && c.flags != fs.EXCLUSIVE || !resolver.names.component c.name || c.parent == 0 || covered base id c.parent then return false
      let occupant = index.lookup base (file c.parent) c.name
      if occupant != 0 && c.flags == fs.EXCLUSIVE then return false
      if occupant != id then {
        out = edit.move base (file id) (file c.parent) c.name e.stamp
        if out.len == 0 then return false
        remove = occupant
      }
    }
  } else {
    let count = copies.rows.len
    if count == 0 || c.name.len != 0 then return false
    if saved.op == fs.COPY then {
      if !copies.modevalid c.flags || u64 c.flags & u64 fs.COPY_SHALLOW != 0 && count != 1 || id != copies.rows[0].info.file || c.parent == 0 then return false
    } else if saved.op != 0 || c.flags < 0 || u64 c.flags > archive.ALIAS || id != copies.rows[count - 1].info.file then return false
    if c.parent == 0 then {
      if i < 0 || !change base base[i] c saved e.stamp out then return false
    } else {
      remove = index.lookup base (file c.parent) copies.rows[0].name
      if remove != 0 && (saved.op != fs.COPY || u64 c.flags & u64 fs.EXCLUSIVE != 0) then return false
      if !births base c saved e.stamp out then return false
    }
  }
  let changed = out.len != 0
  if remove != 0 then {
    let deleted = edit.deletion base (file remove)
    if deleted.len != c.removed.len || saved.op != fs.DELETE && deleted.len != 1 then return false
    for j in 0..deleted.len {
      if deleted[j].id != c.removed[j] then return false
      push out resolver.Fact { op = resolver.Delete, id = c.removed[j] }
    }
  } else if c.removed.len != 0 then return false
  saved.info.revision = if changed then c.stamp else c.prior
  if changed && copies.rows.len > 1 then saved.info.revision = tree.birthrevision c.stamp.epoch (int c.stamp.serial) 0
  if changed then return fs.same c.prior (fs.any ())
  !fs.same c.prior (fs.any ())
}

fn closecmd view int, parent int, path str, first int, flags u64, saved ref Saved -> Command = {
  trim copies.rows
  let id = saved.info.file
  var c = Command { stamp = saved.info.revision, file = id, flags = int flags, view = view }
  if first == 0 then {
    let prev = tree.infoat (tree.byidin view id) history.len
    if flags & archive.BODY == 0 && tree.sametarget prev.alias saved.info.alias && blobs.same prev.kind saved.info.kind then c.prior = prev.revision
    push copies.rows copies.Row { parent = -1, info = saved.info }
  } else {
    c.parent = tree.nodes[parent].id
    var start = 0
    for j in 0..id - first + 1 {
      let end = tree.endof path start
      var item = copies.Row { parent = j - 1, info = std.fs.FileInfo { filesystem = filesystem, file = first + j } }
      for b in path[start..end] { push item.name b }
      if end == path.len then item.info = saved.info
      push copies.rows item
      start = end + 1
    }
  }
  c
}

fn bindingcmd stamp std.fs.Token, node int, parent int, name str, occupied int, mode int -> Command = {
  trim copies.rows
  var c = Command { stamp = stamp, file = tree.nodes[node].id, flags = mode, name = name, view = tree.nodes[node].view }
  if parent < 0 then c.removed = subtree node else {
    c.parent = tree.nodes[parent].id
    if occupied >= 0 && occupied != node then c.removed = subtree occupied
  }
  if parent < 0 || occupied == node then c.prior = (tree.infoat node history.len).revision
  c
}

fn copycmd stamp std.fs.Token, parent int, occupied int, mode int -> Command = {
  var c = Command { stamp = stamp, file = copies.rows[0].info.file, parent = tree.nodes[parent].id, flags = mode, view = tree.nodes[parent].view }
  if occupied >= 0 then c.removed = subtree occupied
  c
}

-- All earlier groups have already been admitted. A local edit observes the
-- whole current log. For a branched record replay supplies the projection
-- of exactly its encoded context as the author's base.
-- Validate the saved selection against the author's own outcome.
-- Its receipt may legitimately differ from the merged visible row.
fn apply base view resolver.Row, e ref resolver.Edit, c ref Command, saved ref Saved, writing bool, sync bool -> std.fs.Status = {
  use std.fs
  if c.stamp.serial == 0 || c.stamp.serial > u64 GENERATIONS || saved.request.client == 0 || saved.request.number == 0 then return fs.Damaged
  for past in history { if fs.same past.stamp c.stamp then return fs.Damaged }
  saved.stamp = c.stamp
  var changes = buffer resolver.Fact
  if !effects base e c saved changes then return fs.Damaged
  if !fs.same c.prior (fs.any ()) && e.context.len == groups.len then {
    let node = tree.byid c.file
    if node < 0 || !fs.same (tree.infoat node history.len).revision c.prior then return fs.Damaged
  }
  if changes.len == 0 then {
    if writing then {
      if peer.lacking c then return fs.Unavailable
      let r = group_wire.install c saved e.context sync
      if r != fs.Ok then return r
    }
    push history (copy saved)
    if writing then changed ()
    return fs.Ok
  }
  var nextgroups = groups
  var nextfacts = facts
  if !resolver.receive nextgroups nextfacts (copy e) changes || !resolver.validbase base changes e then return fs.Damaged
  var ready = buffer resolver.Admission
  for _ in 0..nextgroups.len { push ready resolver.Ready }
  var nextrows = buffer resolver.Row
  var nextheads = buffer resolver.Head
  var work = resolver.Work { }
  if !resolver.snapshot 1 nextgroups nextfacts ready nextrows nextheads (ref work) then return fs.Damaged
  if !projection.room nextrows then return fs.Full
  if writing then {
    if peer.lacking c then return fs.Unavailable
    let r = group_wire.install c saved e.context sync
    if r != fs.Ok then return r
  }
  if e.context.len == groups.len then projection.remember changes nextrows nextheads c saved.op else {
    var authorrows = buffer resolver.Row
    var authorheads = buffer resolver.Head
    for i in 0..groups.len {
      if !resolver.includes e.context groups[i].edit.stamp then ready[i] = resolver.Pending
    }
    assert resolver.snapshot 1 nextgroups nextfacts ready authorrows authorheads (ref work)
    projection.remember changes authorrows authorheads c saved.op
  }
  projection.install saved nextrows nextheads nextgroups.len
  projection.currentheads = nextheads
  groups = nextgroups
  facts = nextfacts
  rows = nextrows
  fs.Ok
}

fn local c ref Command, saved ref Saved, writing bool, sync bool -> std.fs.Status = {
  if epoch_archive.active () then return std.fs.Denied
  if collection.active then return if writing then collection.local c saved sync else std.fs.Damaged
  if receipt saved.grant saved.request != 0 then return std.fs.Damaged
  let ctx = context ()
  var base = rows
  var e = event c.stamp ctx
  apply base e c saved writing sync
}
