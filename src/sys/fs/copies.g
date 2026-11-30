-- One private staging area. Namespace operations run to completion without
-- suspension. Rows have parent-before-child order and never follow an alias.
type Row = rec parent int, name buffer 255 byte, info std.fs.FileInfo

global rows buffer tree.NODES Row

-- Every copied child retains its own initial fields and revision.
global births buffer tree.NODES std.fs.FileInfo

type Reservation = rec request std.fs.RequestId, mode int, occupied int

fn modevalid mode int -> bool = {
  use std.fs
  mode == 0 || mode == fs.EXCLUSIVE || mode == fs.COPY_SHALLOW || mode == fs.COPY_SHALLOW + fs.EXCLUSIVE
}

fn gather scope int, node int, generation int, mode int -> std.fs.Status = {
  use std.fs
  trim rows
  let allowed = tree.access scope node
  if allowed != fs.Ok then return allowed
  push rows Row { parent = -1, info = tree.infoat node generation }
  if u64 mode & u64 fs.COPY_SHALLOW != 0 then return fs.Ok
  var slots = buffer tree.NODES int
  push slots node
  var index = 0
  while index < slots.len {
    var binding = tree.visible tree.nodes[slots[index]].child generation
    while binding != 0 {
      let b = ref tree.bindings[binding]
      let access = tree.access scope b.node
      if access != fs.Ok then return access
      if slots.len == tree.NODES then return fs.Full
      push slots b.node
      push rows Row { index, b.name, tree.infoat b.node generation }
      binding = tree.visible b.sibling generation
    }
    index = index + 1
  }
  fs.Ok
}

fn room first int -> bool = {
  let n = rows.len
  n > 0 && n <= tree.NODES - tree.nodes.len && n <= tree.BINDINGS - tree.bindings.len && history.len < GENERATIONS && first >= 2 && n - 1 <= 9223372036854775807 - first
}

fn destcheck scope int, parent int, occupied int, mode int -> std.fs.Status = {
  use std.fs
  let allowed = tree.access scope parent
  if allowed != fs.Ok then return allowed
  if tree.visible tree.nodes[parent].child history.len == 0 then if let target = (tree.infoat parent history.len).alias then return fs.Conflict
  if occupied >= 0 && (u64 mode & u64 fs.EXCLUSIVE != 0 || tree.visible tree.nodes[occupied].child history.len != 0) then return fs.Occupied
  fs.Ok
}

-- Renumber all immediate references against the complete source map before
-- overwriting any source ID. An external file may have the same numeric ID.
fn renumber first int, stamp std.fs.Token = {
  for i in 0..rows.len {
    if let target = rows[i].info.alias then {
      var mapped = target
      if blobs.same target.filesystem rows[0].info.filesystem then {
        for j in 0..rows.len {
          if rows[j].info.file == target.file then {
            mapped = std.fs.FileRef { filesystem, first + j }
            break
          }
        }
      }
      rows[i].info.alias = Some mapped
    }
  }
  for i in 0..rows.len {
    rows[i].info.file = first + i
    rows[i].info.filesystem = filesystem
    rows[i].info.revision = stamp
  }
}

fn apply parent int, occupied int, saved ref Saved = {
  let start = tree.nodes.len
  let gen = history.len + 1
  if occupied >= 0 then tree.bindings[tree.nodes[occupied].binding].retired = gen
  for i in 0..rows.len {
    let row = ref rows[i]
    let p = if i == 0 then parent else start + row.parent
    if rows.len > 1 then row.info.revision = tree.birthrevision row.info.revision.epoch gen i
    push births row.info
    push tree.nodes tree.Node { id = row.info.file, born = gen, content = gen, aliasversion = gen, copybirth = births.len }
    tree.bind (start + i) p row.name
  }
  let highest = rows[rows.len - 1].info.file
  if highest >= nextid && rows[0].info.file <= lastid then nextid = (if highest < lastid then highest else lastid) + 1
  saved.info = rows[0].info
  push history (copy saved)
  if occupied >= 0 then backlinks.refresh occupied
  backlinks.refresh parent
  for i in start..tree.nodes.len { backlinks.refresh i }
}

-- Imported IDs are independent. The destination allocates every birth.
fn publish scope int, parent int, occupied int, name str, mode int, request std.fs.RequestId -> std.fs.Reply = {
  use std.fs
  if blobs.same rows[0].info.filesystem filesystem && occupied >= 0 && rows[0].info.file == tree.nodes[occupied].id then return fs.Reply { status = fs.Occupied }
  if !room nextid || nextid > lastid || rows.len - 1 > lastid - nextid then return fs.Reply { status = fs.Full }
  renumber nextid fs.Token { epoch, u64 (history.len + 1) }
  trim rows[0].name
  for c in name { push rows[0].name c }
  var saved = Saved { grant = tree.nodes[scope].id, op = fs.COPY, request = request }
  let installed = copywire.install (ref saved) parent mode
  if installed != fs.Ok then return fs.Reply { status = installed }
  apply parent occupied (ref saved)
  fs.Reply { info = saved.info }
}

fn start owner int, scope int, q ref std.fs.Request, path str -> std.fs.Reply = {
  use std.fs
  if !modevalid q.mode || q.request.client == 0 || q.request.number == 0 then return fs.Reply { status = fs.Invalid }
  if !blobs.same q.filesystem filesystem then return fs.Reply { status = fs.CrossFilesystem }
  let prev = receipt tree.nodes[scope].id q.request
  if prev != 0 then {
    if history[prev - 1].op != fs.COPY then return fs.Reply { status = fs.Conflict }
    return fs.Reply { info = history[prev - 1].info }
  }
  if fs.same q.destination (fs.any ()) then return fs.Reply { status = fs.Invalid }
  var trace = tree.emptytrace ()
  let access, base = parentnode owner scope q.destination trace
  if access != fs.Ok then return fs.Reply { status = access }
  let followed, parent, occupied, start = tree.walk scope base path trace
  if followed != fs.Ok then return fs.Reply { status = followed }
  if tree.endof path start != path.len then return fs.Reply { status = fs.Missing }
  let allowed = destcheck scope parent occupied q.mode
  if allowed != fs.Ok then return fs.Reply { status = allowed }
  let name = path[start..path.len]
  if q.op == fs.COPY_PREPARE then {
    let i = issue owner parent fs.COPY_PREPARE history.len
    if i < 0 then return fs.Reply { status = fs.Full }
    let f = ref files[i]
    f.parent = base
    f.prefix = trace
    f.reservation = Reservation { q.request, q.mode, occupied }
    for c in path { push f.path c }
    return fs.Reply { file = f.token }
  }
  let i = slot owner q.file
  if i < 0 then return fs.Reply { status = fs.Stale }
  let f = ref files[i]
  if f.mode != fs.READ then return fs.Reply { status = fs.Invalid }
  let source = current scope f true
  if source != fs.Ok then return fs.Reply { status = source }
  let status = gather scope f.node f.generation q.mode
  if status != fs.Ok then return fs.Reply { status = status }
  publish scope parent occupied name q.mode q.request
}
