-- Read the gateway's ordered replies into Home's tables. Because source
-- records carry no request ID, the oldest sent request owns every record
-- until Done or Error. Drop replies for a ref that is no longer displayed.
-- Serve thread requests and notifications even between parts of a reply.
-- The queue bounds (pump) leave room in the channel for that traffic.

-- The session digest covers these two hashes in wire order.
type Draft = rec base arr 32 byte, root arr 32 byte

const ZERO_HASH str = "0000000000000000000000000000000000000000000000000000000000000000"

-- A request: its kind, the cell or the thread it is about, the full name
-- it is about, a namespace's, empty for the root; where it reads, a ref,
-- and the second ref of an AskDiff or an AskMerge. An AskOp is a source
-- operation of the G model's, whose fields are in its slot, cell
-- (sys.home.llm).
type RequestKind = enum#u32 NoRequest#0 | AskCells#1 | AskCaps#2 | AskStop#3 | AskList#4 | AskShow#5 | AskFind#6 | AskHash#7 | AskDiff#8 | AskMerge#9 | AskMains#10 | AskRun#11 | AskPause#12 | AskResume#13 | AskCompare#14 | AskShare#15 | AskPreview#16 | AskAdd#17 | AskStatus#18 | AskInstalled#19 | AskCommitted#20 | AskOp#21 | AskLog#22 | AskOnDemand#23 | AskEditor#24 | AskOpener#26 | AskRevision#27 | AskPropose#28 | AskCode#29 | AskPrograms#30 | AskBranches#31 | AskTrialHead#32 | AskEntry#33 | AskCatalog#34 | AskProgramHash#35 | AskWindowType#36 | AskRef#37 | AskTree#38 | AskBody#39 | AskHistory#40 | AskBefore#41 | AskAfter#42 | AskSnapshot#43 | AskBranch#44 | AskDraft#45 | AskDraftHash#46 | AskRefName#47 | AskRelay#48 | AskHostedRoot#49 | AskHostedBuild#50 | AskHostedText#51

type Ask = rec
  kind RequestKind,
  cell int,
  inc u64,
  queued MonoTime,
  sent MonoTime,
  name buffer 128 byte,
  where buffer 64 byte,
  other buffer 64 byte

-- The queue, oldest first: asks[0..nsent] were sent and wait for their
-- answers, asks[nsent..nasks] wait to be sent.
global asks arr 32 Ask = arr 32 Ask

global nasks int = 0
global nsent int = 0

-- At most this many requests out at once.
const OUT int = 4

-- Whether a send failed and the log said so, which it says once.
global unsent bool = false

-- A request queued, unless one like it is queued already; a source
-- operation reads at the entries' ref. An AskShow asks at the code view's
-- columns, which its cell field carries, and they are the columns asked
-- at once the queue has taken it. False, with nothing said, while the
-- queue is full (offer): what asks so is asked again at a later
-- description, and is marked asked only once this is true.
fn ask kind RequestKind, cell int, name str -> bool = {
  let c = if kind == AskShow then columns else cell
  if !offer kind c name data.listedat "" then return false
  if kind == AskShow then askedat = columns
  true
}

-- A request queued as queue does, but false with nothing said while the
-- queue is full, for a request a later description asks again: the log
-- would have a line at every description until the queue has room.
fn offer kind RequestKind, cell int, name str, where str, other str -> bool = nasks < 32 && queue kind cell name where other

-- The columns the code view has (sys.home.source, nodepage), and the
-- columns the last AskShow asked its text at, 0 before any: lang lays the
-- text out at them, 20 to 400 (std.gateway.showat).
global columns int = 0

global askedat int = 0

-- The code view's columns, at every description of it: when they are not
-- the ones the text shown was asked at, its AskShow is asked again at them,
-- once, since then they are. While the queue is full nothing is asked
-- and nothing said: a later description asks when there is room.
fn fitto cols int = {
  columns = look.max 20 (look.min 400 cols)
  let i = data.nodeof
  if !data.live || columns == askedat || i < 0 || i >= data.nentries then return
  if data.entries[i].kind == data.Namespace || data.entries[i].kind == data.Program then return
  if !ask AskShow 0 (data.fullname i) then return
}

-- An AskDiff or an AskMerge of thread t's: where and other its two refs.
fn askgraph kind RequestKind, t int, where str, other str = if !queue kind t "" where other then return

-- A request queued, unless one like it is queued already: false when the
-- queue is full, or a name is longer than its field.
fn queue kind RequestKind, cell int, name str, where str, other str -> bool = {
  for i in 0..nasks {
    if asks[i].kind == kind && asks[i].cell == cell && data.same asks[i].name name && data.same asks[i].where where && data.same asks[i].other other then return true
  }
  if nasks == 32 then {
    print "home: the queue of requests to the gateway is full: a request of kind " (u32 kind) " dropped\n"
    return false
  }
  if name.len > 128 || where.len > 64 || other.len > 64 then {
    print "home: a name longer than its field is not asked for\n"
    return false
  }
  asks[nasks] = Ask { kind = kind, cell = cell }
  if kind == AskBody || kind == AskTree then asks[nasks].queued = monotime ()
  data.add128 (ref asks[nasks].name) name
  data.add (ref asks[nasks].where) where
  data.add (ref asks[nasks].other) other
  nasks = nasks + 1
  true
}

-- Withdraw an agent operation that is still waiting in Home. An operation
-- already on the wire keeps its slot until its reply arrives.
fn withdrawop s int -> bool = {
  for i in nsent..nasks {
    if asks[i].kind == AskOp && asks[i].cell == s then {
      for j in i + 1..nasks { asks[j - 1] = asks[j] }
      nasks = nasks - 1
      return true
    }
  }
  false
}

-- A stop, a pause or a resume of cell queued, for the incarnation inc its
-- row had when it was asked (data.act): the gateway carries it to Bedrock,
-- which refuses the request when another cell has started in the slot
-- since (cell/sys.h, SYS_OP_CELL_STOP), so that it never reaches a cell
-- the person did not see. False when the queue is full.
fn queuecell kind RequestKind, cell int, inc u64 -> bool = {
  for i in 0..nasks {
    if asks[i].kind == kind && asks[i].cell == cell && asks[i].inc == inc then return true
  }
  if nasks == 32 then {
    print "home: the queue of requests to the gateway is full: a request of kind " (u32 kind) " dropped\n"
    return false
  }
  asks[nasks] = Ask { kind = kind, cell = cell, inc = inc }
  nasks = nasks + 1
  true
}

-- One scan at a time. A wake during a scan belongs to the next scan.
-- While a frame is outstanding let further churn fold into its successor.
fn refreshcells = {
  if !data.cellsowed && data.cellsstate != data.Unasked || std.ui.inflight then return
  for i in 0..nasks { if asks[i].kind == AskCells then return }
  if ask AskCells 0 "" then {
    data.cellsowed = false
    if data.cellsstate == data.Unasked then data.cellsstate = data.Asked
  }
}

fn exclusive kind RequestKind -> bool = kind == AskEditor || kind == AskCode || kind == AskBranch || kind == AskRelay

-- The requests that wait, sent while fewer than OUT are out.
-- A namespace can span more messages than the inbox holds. Drain
-- earlier replies before sending its text, and finish its reply first.
-- A permission can have been taken back while this waited here.
fn pump g ref std.gateway.Gateway = {
  refreshcells ()
  if data.mainsowed && ask AskMains data.mainrequest "" then data.mainsowed = false
  if workers.build == workers.Needed && offer AskHostedRoot 0 "" "main" "" then workers.begun ()
  for i in 0..relay.slots.len {
    if relay.next i && ask AskRelay i "" then relay.slots[i].owed = false
  }
  while nsent < nasks && nsent < OUT {
    if nsent > 0 && (exclusive asks[nsent].kind || exclusive asks[0].kind) then return
    if asks[nsent].kind == AskRelay && !relay.allowable asks[nsent].cell then {
      let slot = asks[nsent].cell
      for j in nsent + 1..nasks { asks[j - 1] = asks[j] }
      nasks = nasks - 1
      relay.answered slot relay.FAILED 0
      continue
    }
    if asks[nsent].kind == AskBody || asks[nsent].kind == AskTree then asks[nsent].sent = monotime ()
    if !sendone g nsent then {
      if !unsent then print "home: a request to the gateway was not sent: asked again later\n"
      unsent = true
      return
    }
    nsent = nsent + 1
  }
}

type Query = rec
  op std.gateway.SourceOp,
  session buffer 64 byte,
  flags u32,
  where buffer 64 byte,
  name buffer 592 byte,
  other buffer 64 byte,
  columns u32,
  base arr 32 byte

fn key text str -> buffer 592 byte = {
  var path = buffer 592 byte
  for c in text { push path c }
  path
}

-- A suspending send expands at each call site. Share one send across
-- the browser's Source requests, keeping unused wire fields empty.
fn sendone g ref std.gateway.Gateway, i int -> bool = {
  use std.gateway
  let kind = asks[i].kind
  let name = asks[i].name
  let where = asks[i].where
  if kind == AskBranch then return branch.sendone g asks[i].cell
  if kind == AskCode then return revision.sendone g asks[i].cell
  if kind == AskPropose then return gateway.propose g (look.unhex where)
  if kind == AskCells then return gateway.cells g (data.showingcells || data.acting >= 0)
  if kind == AskCaps then return gateway.caps g (u32 asks[i].cell)
  if kind == AskLog then return gateway.celllog g (u32 asks[i].cell) asks[i].inc
  if kind == AskStop then return gateway.stop g (u32 asks[i].cell) asks[i].inc
  if kind == AskRun then return gateway.launch g name where "" (arr 32 byte)
  if kind == AskPause then return gateway.pause g (u32 asks[i].cell) asks[i].inc
  if kind == AskResume then return gateway.resume g (u32 asks[i].cell) asks[i].inc
  if kind == AskEditor then return editor.sendone g
  if kind == AskRelay then return relay.sendone g asks[i].cell
  if kind == AskOp then return llm.sendop g asks[i].cell
  let other = asks[i].other
  let q = match kind {
    AskDraft => Query { op = gateway.SourceSessions, session = data.workname where }
    AskDraftHash => if other.len == 0 then Query { op = gateway.SourceHash, where = where, name = key name } else Query { op = gateway.SourceHash, flags = gateway.SOURCE_IF_SESSION, session = data.workname where, where = where, name = key name, base = look.unhex other }
    AskHistory => Query { op = gateway.SourceLog, where = where }
    AskBefore | AskAfter => Query { op = gateway.SourceShow, flags = gateway.SOURCE_DEFINITION, where = where, name = key name }
    AskRefName => Query { op = gateway.SourceSessions, session = where }
    AskRef | AskSnapshot => Query { op = gateway.SourceLog, flags = gateway.SOURCE_HEAD, where = where }
    AskTree => Query { op = gateway.SourceList, where = where, name = sources.path asks[i].cell }
    AskBody => Query { op = gateway.SourceShow, flags = gateway.SOURCE_DEFINITION, where = where, name = sources.path asks[i].cell }
    AskPrograms | AskInstalled => Query { op = gateway.SourceInstalled }
    AskBranches => Query { op = gateway.SourceSessions }
    AskRevision => Query { op = gateway.SourceLog, flags = gateway.SOURCE_HEAD, where = look.words "main" }
    AskList => Query { op = gateway.SourceList, where = where, name = key name }
    AskShow => Query { op = gateway.SourceShow, where = where, name = key name, columns = u32 asks[i].cell }
    AskFind => Query { op = gateway.SourceFind, flags = gateway.SOURCE_REFS, where = where, name = key name }
    AskMains | AskCatalog => Query { op = gateway.SourceFind, where = where, name = key "main" }
    AskDiff | AskCompare => Query { op = gateway.SourceDiff, where = where, other = other }
    AskMerge => Query { op = gateway.SourceMerge, where = where, other = other }
    AskHostedRoot => Query { op = gateway.SourceHash, where = where }
    AskHostedText => Query { op = gateway.SourceShow, flags = gateway.SOURCE_NAMESPACE | gateway.SOURCE_TREE, name = key name, base = look.unhex other }
    AskHostedBuild => Query { op = gateway.SourceBuild, flags = gateway.SOURCE_IF_ROOT, where = where, name = key name, base = look.unhex other }
    AskShare => Query { op = gateway.SourcePublish, where = where }
    AskOnDemand => Query { op = gateway.SourceOnDemand, flags = (if asks[i].cell == -2 then gateway.SOURCE_ONE_VERSION else 0), where = where }
    AskAdd => Query { op = gateway.SourceAdd, where = where }
    AskWindowType => Query { op = gateway.SourceHash, flags = gateway.SOURCE_BUILD_PINNED, where = where, name = key "std.start.Grants" }
    AskOpener => Query { op = gateway.SourceHash, flags = gateway.SOURCE_BUILD_PINNED, where = where, name = key name }
    AskStatus => Query { op = gateway.SourceStatus, where = where }
    AskEntry => Query { op = gateway.SourceShow, flags = gateway.SOURCE_BASE | gateway.SOURCE_DEFINITION, base = look.unhex where }
    AskPreview => Query { op = gateway.SourcePreview, where = where }
    AskHash | AskCommitted | AskTrialHead | AskProgramHash => Query { op = gateway.SourceHash, where = where, name = key name }
    _ => return false
  }
  gateway.sourceat g q.op q.flags q.session q.where q.name q.other "" q.columns q.base
}

-- ---- The answers ----

-- The answer being read: the cells and capabilities that came, and a
-- source operation's output and diagnostics.
global fresh arr 64 data.Cell = arr 64 data.Cell

global nfresh int = 0
global stillrunning bool
global freshcaps arr home.cell.CAPS data.Capability
global nfreshcaps int = 0
global text buffer 65536 byte = buffer 65536 byte
global cut bool = false

-- LOG messages may individually fill the entire reply buffer. Keep the
-- hash, date and a UTF-8 prefix of each subject across packet boundaries.
global record buffer 256 byte

fn historybytes part str = {
  for c in part {
    if cut then return
    if c == 10 then {
      if text.len + record.len + 1 > 65536 then {
        cut = true
        return
      }
      var end = record.len
      if end == 256 then {
        end = 252
        while end > 0 && record[end] & 192 == 128 { end = end - 1 }
      }
      for b in record[0..end] { push text b }
      if end < record.len then { for b in "..." { push text b } }
      push text 10
      trim record
    } else if record.len < 256 then push record c
  }
}

global err buffer 512 byte = buffer 512 byte

-- A message from the gateway: a thread request, served at once, or a
-- record of the oldest request's answer.
fn take g ref std.gateway.Gateway, m str = {
  use std.gateway
  let kind = gateway.kind m
  if kind == 0 || int (load u32 m 4) != m.len - 8 then {
    print "home: a message from the gateway that is no record, " m.len " bytes, dropped\n"
    return
  }
  if let a = gateway.asked m then {
    answers.serve g a
    return
  }
  if let t = gateway.told m then {
    told t
    return
  }
  if nsent == 0 then {
    print "home: a record of type " kind " that no request asked for, dropped\n"
    return
  }
  let p = gateway.payload m
  if asks[0].kind == AskRelay && (kind == u32 gateway.MsgSourceOut || kind == u32 gateway.MsgSourceErr) then return relay.receive asks[0].cell kind p
  if kind == u32 gateway.MsgDone then {
    var result = -1
    if sized p 16 then { if let d = decode gateway.Done p then result = d.result }
    finish result
  } else if kind == u32 gateway.MsgError then {
    if sized p 16 then {
      if let e = decode gateway.Error p then print "home: the gateway refused a request of type " e.kind ", reason " (u32 e.reason) "\n"
    }
    finish (-1)
  } else if kind == u32 gateway.MsgCell && asks[0].kind == AskCells then {
    if sized p 256 then { if let c = decode gateway.Cell p then cell c }
  } else if kind == u32 gateway.MsgCap && asks[0].kind == AskCaps then {
    if sized p 48 then { if let c = decode gateway.Cap p then capability c }
  } else if kind == u32 gateway.MsgStarted then {
    if sized p 16 then {
      started = int (load u32 p 0)
      incarnation = load u64 p 8
    }
  } else if kind == u32 gateway.MsgSourceOut || kind == u32 gateway.MsgLogData && asks[0].kind == AskLog then {
    if asks[0].kind == AskHistory then historybytes p else if asks[0].kind == AskTree then {
      for c in p {
        if sources.listing.len < sources.LIST_BYTES then push sources.listing c else cut = true
      }
    } else if asks[0].kind == AskEditor && editor.phase == editor.Loading then editor.receive p else if asks[0].kind == AskMains then mainbytes p else if asks[0].kind == AskHostedBuild then workers.receive p else {
      for c in p { if text.len < 65536 then push text c else cut = true }
    }
  } else if kind == u32 gateway.MsgSourceErr then data.addtext (ref err) p else print "home: a record of type " kind " the request did not ask for, dropped\n"
}

-- What the gateway told unasked (std.gateway.told): the cells asked for again,
-- or the source graph's change taken in (data.touched).
fn told t std.gateway.Told = match t {
  std.gateway.Cells => data.cellsagain ()
  std.gateway.ShareChanged => {
    sharing.statusowed = true
    programs.refresh ()
    if files.available () then devices.refresh ()
  }
  std.gateway.Source where => data.touched where
}

global started int
global incarnation u64

-- Whether a record's payload is the size its type's struct is; if not, a
-- line on the log, and the record is dropped.
fn sized p str, size int -> bool = {
  if p.len == size then return true
  print "home: a record of " p.len " bytes where " size " were due, dropped\n"
  false
}

-- The oldest request's answer done, with the result of its DONE, or -1
-- for the gateway's refusal: what came is read into the tables, and the
-- next request is the oldest.
-- A definition can immediately ask for its namespace. Remove its old
-- request first so the window's next request isn't coalesced with it.
fn finish result int = {
  let a = asks[0]
  if a.kind == AskBody || a.kind == AskTree then {
    let now = monotime ()
    if now - a.queued >= 100ms then print "home: slow " (if a.kind == AskBody then "definition" else "namespace") " read, queued " ((a.sent - a.queued) / 1ms) " ms, gateway round trip " ((now - a.sent) / 1ms) " ms\n"
  }
  let name = a.name
  let here = data.same a.where data.listedat
  if a.kind == AskLog then {
    tests.logged a.cell a.inc result text
    versions.logged a.cell a.inc result text
  }
  let redraw = a.kind != AskLog || home.cell.readlog a.cell a.inc result text
  if a.kind == AskCells then {
    cells result
    home.cell.verify result
  }
  if a.kind == AskCaps then home.cell.capabilitiesread a.cell a.inc result
  if a.kind == AskStop || a.kind == AskPause || a.kind == AskResume then {
    if result < 0 then {
      let i = data.cellindex a.cell
      if i >= 0 && data.cells[i].incarnation == a.inc then data.refused i (result == std.gateway.ROLE) else if data.acting == a.cell && data.actinginc == a.inc then data.acting = -1
    } else if data.acting == a.cell && data.actinginc == a.inc then data.acted a.cell
  }
  if a.kind == AskList && here then listed name result
  if a.kind == AskShow && here && result == 0 && nodeis name && a.cell == askedat then readshow text
  if a.kind == AskFind && here && result == 0 && nodeis name then readfind name text
  if a.kind == AskOpener && a.cell == 0 then files.resolvedentry result text a.where
  if a.kind == AskCatalog then finder.received result text
  if a.kind == AskProgramHash then finder.resolved a.cell name result text
  if a.kind == AskPrograms || a.kind == AskBranches then programs.answer result text (a.kind == AskBranches)
  if a.kind == AskTrialHead then trial.head a.cell result text
  if a.kind == AskRevision then source.revision result text
  if a.kind == AskPropose then source.proposed = if result == 0 then data.Filled else data.Refused
  if a.cell < -1 && (a.kind == AskStatus || a.kind == AskOpener) then devices.checked a result text
  if a.cell == -1 && a.kind == AskStatus then files.checked result text
  if a.cell == -1 && a.kind == AskOnDemand then files.retained result text
  if a.cell == 0 && a.kind == AskOnDemand then programs.retained result text
  if a.cell == -2 && a.kind == AskHash then launch.resolved (if result == 0 && text.len >= 64 && look.ishex text[0..64] then text[0..64] else "")
  if a.cell == -2 && a.kind == AskOnDemand then launch.checked (if result == 0 && starts text "ready locally" then look.unhex a.where else arr 32 byte)
  if a.kind == AskHash && here && result == 0 then readhash name text
  if a.kind == AskCommitted && a.cell == data.mainrequest && nodeis name && data.same a.where (data.refname current) then {
    source.committed = data.Filled
    source.shareable = result == 0 && text.len > 64 && text[64] == 32 && data.same text[0..64] data.entries[data.nodeof].source
  }
  if a.kind == AskMains then {
    if here && a.cell == data.mainrequest then {
      if result == 0 then readmains ()
      data.cellsagain ()
    }
    installed = 0
    mainhead = buffer 600 byte
  }
  if a.kind == AskDiff then diffed a.cell a.other result
  if a.kind == AskCompare then compared a.cell result
  if a.kind == AskMerge then merged a.cell result
  var outcome = result
  if a.kind == AskRun then {
    if result >= 0 && (incarnation == 0 || result != started) then outcome = -1
    if outcome >= 0 then {
      data.runcell = result
      data.runinc = incarnation
      data.cellsagain ()
      if data.same data.runprogram name && data.same data.runwhere a.where then trim data.runtext
    } else {
      if err.len == 0 then data.addtext (ref err) (look.num "Could not start the program. Status " result)
      if name.len > 0 then data.runerror name a.where err
    }
  }
  if a.kind == AskOp then llm.finished a.cell result text[0..text.len] err[0..err.len]
  if a.kind == AskEditor then editor.answer result text err
  if a.kind == AskEntry && running.item a.cell then running.received a outcome text else sharing.answer a outcome text err
  if cut then print "home: a source operation's output exceeded its buffer\n"
  let absent = result == std.gateway.SOURCE_CHANGED && (a.kind == AskRefName || a.kind == AskBranch && (branch.page a.cell).step == branch.Session)
  if !absent && result != 0 && err.len > 0 && !((a.kind == AskDiff || a.kind == AskCompare) && noref ()) then {
    print "home: the source graph said: "
    printbytes err
  }
  for i in 1..nasks { asks[i - 1] = asks[i] }
  nasks = nasks - 1
  nsent = nsent - 1
  if a.kind == AskBranch then branch.answer a.cell result text err
  if a.kind == AskHistory then {
    trim record
    work.received a (if result != 0 && noref () then 0 else result) text
  } else if a.kind == AskBefore || a.kind == AskAfter then work.received a result text
  if a.kind == AskHostedBuild then workers.built result err
  if a.kind == AskHostedRoot then {
    let good = result == 0 && text.len >= 64 && look.ishex text[0..64]
    if good then workers.root = look.unhex text[0..64]
    if !good || !offer AskHostedText 0 workers.SOURCE a.where text[0..64] then workers.built (-1) err
  }
  if a.kind == AskHostedText then {
    let good = result == 0 && !cut && workers.says text
    if !good || !offer AskHostedBuild 0 workers.TEST a.where a.other then workers.built (-1) (if result == 0 then "Home cannot read what the test should write." else err)
  }
  if a.kind == AskSnapshot then {
    let n = sources.node a.cell
    n.state = data.Refused
    if result == 0 && !cut && text.len == 65 && text[64] == 10 && look.ishex text[0..64] then {
      n.tag = look.words text[0..64]
      n.state = data.Unasked
    }
  }
  if a.kind == AskRef || a.kind == AskRefName then {
    let tip = ref sources.tips[a.cell]
    if tip.dirty then {
      tip.dirty = false
      tip.state = data.Unasked
    } else if a.kind == AskRef then sources.head a.cell result text else sources.checked a.cell result a.other
  }
  if a.kind == AskTree then {
    sources.listed a.cell result sources.listing
    trim sources.listing
  }
  if a.kind == AskBody then sources.received a.cell result text
  if a.kind == AskCode then revision.answer a.cell result text err
  if a.kind == AskRelay then relay.answered a.cell result incarnation
  nfresh = 0
  stillrunning = false
  nfreshcaps = 0
  incarnation = 0
  text = buffer 65536 byte
  cut = false
  err = buffer 512 byte
  if redraw then std.ui.again ()
}

-- Whether the node whose page is shown is the one full names.
fn nodeis full str -> bool = data.nodeof >= 0 && data.nodeof < data.nentries && data.same (data.fullname data.nodeof) full

-- ---- Cells ----

-- A CELL: a row, unless its slot is free or its cell ended. Its label is
-- the last part of its name, a root's role's or its binary's file name
-- without ".bin" or ".g.bin"; its program, for a binary of the language
-- built by tools/build-app.sh, is the namespace encoded in the binary path.
-- A local display owner can be spawned by a parent that has no
-- inspector and cannot supply the slot in INFO. Learn it from CELLS.
-- Stateless program children can have the same entry and printed name.
-- A closed list will not wake when workers exit. Keep display clients
-- in slot order even when ordinary workers filled the table first.
fn cell c std.gateway.Cell = {
  use std.scene.host std.gateway std.ui
  if c.state == gateway.Free || c.state == gateway.Exited then return
  if int c.index == data.acting && c.incarnation == data.actinginc then stillrunning = true
  if nfresh == fresh.len then {
    if c.flags & (CLIENT | HOLDS_DISPLAY) == 0 then return
    var i = nfresh - 1
    while i >= 0 && (fresh[i].client || fresh[i].home || fresh[i].screen == data.HoldsScreen) {
      i = i - 1
    }
    if i < 0 then return
    nfresh = nfresh - 1
    for j in i..nfresh { fresh[j] = fresh[j + 1] }
  }
  let whole = gateway.cellname c
  var s = whole.len
  while s > 0 && whole[s - 1] != 47 { s = s - 1 }
  var e = whole.len
  if ends whole ".g.bin" then e = e - 6 else if ends whole ".bin" then e = e - 4
  if e < s then e = s
  var row = data.Cell { id = int c.index, incarnation = c.incarnation, share = int c.share, held = int c.held, limit = int c.limit, parent = data.NOPARENT, state = (if c.state == gateway.Waiting then data.Idle else if c.state == gateway.Paused then data.Paused else data.Running) }
  if c.flags & HOLDS_DISPLAY != 0 then row.screen = data.HoldsScreen
  row.client = c.flags & CLIENT != 0
  row.role = c.flags & ROLEFLAGS != 0 || rootrole whole
  if starts whole "#system#" then {
    data.add (ref row.label) whole
    data.add (ref row.label) (look.num " (" row.id)
    data.add (ref row.label) ")"
  } else if starts whole "source-" && look.ishex whole[7..whole.len] then {
    row.pin = look.words whole[7..whole.len]
    data.add (ref row.label) "source-"
    data.add (ref row.label) (look.short (look.sourcehash row.pin))
  } else data.add (ref row.label) whole[s..e]
  if ends whole ".g.bin" then binaryprogram (ref row.program) whole[0..e]
  runlabel (ref row) whole
  versions.label (ref row)
  if host.own >= 0 then {
    row.home = c.flags & HOLDS_DISPLAY != 0
    if row.home && ui.mycell != row.id then {
      ui.mycell = row.id
      host.clients[host.own].cell = c.index
      std.scene.store.stamps[host.own].cell = c.index
    }
  } else row.home = row.id == ui.mycell
  if row.home then row.role = true
  fresh[nfresh] = row
  nfresh = nfresh + 1
}

-- What tells this Home and the roles among the cells: Home's own row is
-- the one of its own cell, which the compositor's INFO said (std.ui.mycell),
-- whatever name it runs under, since its picture is the one a home must
-- not show. The
-- flags tell init (the Instance), the compositor (the Display and the
-- Input) and the replicator; the gateway, the source cell and the GPU's
-- cell no flag tells apart from a cell a person started. A root's are
-- told by their names, the labels init starts them under (apps/init.c,
-- root_labels) and refuses a start under while they run, and the source
-- cell's in every run; in a test run, which names the gateway and the
-- GPU's cell by their binaries, their pages offer Pause until init's
-- refusal says otherwise.

-- struct sys_inspect_cell's flags (cell/sys.h, SYS_INSPECT_*): a client
-- of the compositor; the Display, the Input, the Instance and the
-- replicator's, each a role's.
const CLIENT u64 = 8

const ROLEFLAGS u64 = 1 | 2 | 4 | 16

-- Whether whole is the label of a role a root starts.
fn rootrole whole str -> bool = data.same whole "#system" || starts whole "#system#" || starts whole "#system." || data.same whole "compositor" || data.same whole "gateway" || data.same whole "replicator" || data.same whole "source" || data.same whole "gpu"

-- A run's cell, started under <program>@<where> (Source page or garden run):
-- its row reads as the program, its namespace, and what it follows, the
-- ref or the session it was built at, which the sidebar shows beside it.
-- A name that fills the record's field (std.gateway.Cell) may be cut, and
-- is read as a label alone: a run's is shorter (garden run refuses one
-- of 191 bytes or more).
fn runlabel row ref data.Cell, whole str = {
  if whole.len >= 191 then return
  var mark = -1
  for i in 0..whole.len {
    if whole[i] == 47 then return
    if whole[i] == 64 && mark < 0 then mark = i
  }
  if mark <= 0 then return
  let program = whole[0..mark]
  row.program = buffer 128 byte
  if program.len <= 128 then data.add128 (ref row.program) program
  row.label = buffer 64 byte
  data.add (ref row.label) (if ends program ".main" then program[0..program.len - 5] else program)
  row.follows = buffer 64 byte
  data.add (ref row.follows) whole[mark + 1..whole.len]
  row.named = program.len <= 128 && whole.len - mark - 1 <= 64 && row.follows.len > 0
}

-- struct sys_inspect_cell's flags: the cell holds the Display.
const HOLDS_DISPLAY u64 = 1

-- sys cells and tests keep their boot paths. Authored programs carry their
-- whole namespace below _build/programs, e.g. programs/rsms/pong.
fn binaryprogram t ref buffer 128 byte, path str = {
  var i = 0
  while i < path.len {
    if (i == 0 || path[i - 1] == 47) && starts path[i..path.len] "_build/" then {
      i = i + 7
      let suffix = path[i..path.len]
      var prefix = ""
      if starts suffix "apps/" then {
        i = i + 5
        let name = path[i..path.len]
        prefix = "apps."
        for n in 0..4 {
          let old = bootprogram (n * 2)
          if data.same name old[5..old.len] then {
            let currentname = bootprogram (n * 2 + 1)
            if data.isprogram currentname then {
              data.add128 t currentname
              data.add128 t ".main"
              return
            }
            if !data.isprogram old then return
            break
          }
        }
      } else if starts suffix "tests/" then {
        prefix = "tests."
        i = i + 6
      } else if starts suffix "programs/" then {
        i = i + 9
      } else {
        continue
      }
      if prefix.len + path.len - i + 5 > 128 then return
      data.add128 t prefix
      for c in path[i..path.len] { push t (if c == 47 then byte 46 else c) }
      data.add128 t ".main"
      return
    }
    i = i + 1
  }
}

fn ends s str, tail str -> bool = s.len >= tail.len && data.same s[s.len - tail.len..s.len] tail

-- The cells' answer done: the rows that came are the table, this one
-- machine's.
fn cells result int = {
  if result < 0 then return
  editor.refresh ()
  arrived (data.cellsstate != data.Filled)
  for i in 0..nfresh { data.cells[i] = fresh[i] }
  data.ncells = nfresh
  data.truncated = result > nfresh
  data.cellsstate = data.Filled
  versions.listed ()
  if data.acting >= 0 && !data.actout then {
    if data.action == data.Ending then {
      if stillrunning then return
      data.ended = data.acting
      data.endedinc = data.actinginc
    }
    data.acting = -1
    if !data.showingcells then data.cellsagain ()
  }
}

-- Carry the presentation decision across snapshots, including a
-- deliberate close. One reply may contain several newly arrived clients.
-- Only one of these selects the inspector. An explicit Run wins.
-- A refusal belongs to the occupant, even when its slot is reused
-- before the next scan. Keep learned roles only while the row survives.
fn arrived first bool = {
  var noted = -1
  var old = 0
  for i in 0..nfresh {
    while old < data.ncells && data.cells[old].id < fresh[i].id { old = old + 1 }
    let same = old < data.ncells && data.cells[old].id == fresh[i].id && data.cells[old].incarnation == fresh[i].incarnation
    fresh[i].key = if same then data.cells[old].key else running.key fresh[i].id fresh[i].incarnation
    if same then {
      fresh[i].entry = data.cells[old].entry
      if data.noted == fresh[i].id then noted = data.noted
      if data.cells[old].refusedrole then {
        fresh[i].refusedrole = true
        fresh[i].role = true
      }
    }
    if !fresh[i].client || fresh[i].home then continue
    if same && data.cells[old].client then {
      fresh[i].presented = data.cells[old].presented
    } else if !first then {
      data.showcell = fresh[i].id
      data.showinc = fresh[i].incarnation
    }
  }
  data.noted = noted
  if data.runcell >= 0 then {
    data.showcell = data.runcell
    data.showinc = data.runinc
    data.runcell = -1
  }
}

-- A CAP: a row of the capabilities, its kind and rights in words.
fn capability c std.gateway.Cap = {
  if nfreshcaps == freshcaps.len then return
  var row = data.Capability { handle = int c.slot }
  data.add (ref row.kind) (objectkind c.kind)
  rights (ref row.rights) c.rights
  if c.loan == 1 then data.add (ref row.rights) " (lent)"
  if c.loan == 2 then data.add (ref row.rights) " (borrowed)"
  freshcaps[nfreshcaps] = row
  nfreshcaps = nfreshcaps + 1
}

-- An object's kind in a word (cell/sys.h, SYS_OBJ_*).
fn objectkind k u32 -> str = match k {
  1 => "Memory"
  2 => "Channel"
  3 => "Space"
  4 => "Display"
  5 => "Input"
  6 => "Instance"
  7 => "Cell"
  8 => "virt clipboard"
  _ => "?"
}

-- Rights in words (cell/sys.h, SYS_RIGHT_*): "Read + Write".
fn rights t ref buffer 64 byte, r u32 = {
  if r & 1 != 0 then right t "Read"
  if r & 2 != 0 then right t "Write"
  if r & 4 != 0 then right t "Send"
  if r & 8 != 0 then right t "Receive"
  if r & 16 != 0 then right t "Duplicate"
  if r & 32 != 0 then right t "Transfer"
  if r & 64 != 0 then right t "Snapshot"
}

fn right t ref buffer 64 byte, word str = {
  if t.len > 0 then data.add t " + "
  data.add t word
}

-- ---- The texts ----
--
-- What each source operation prints, the format Home reads; the text is
-- the contract, so each reader names the function in lang/ that writes it.

-- The line of t that starts at s ends at the index this returns, its
-- "\n"'s or t's end.
fn lineend t str, s int -> int = {
  var e = s
  while e < t.len && t[e] != 10 { e = e + 1 }
  e
}

fn starts t str, head str -> bool = t.len >= head.len && data.same t[0..head.len] head

-- The end of the word of t that starts at s, its space's index or t's end.
fn wordend t str, s int -> int = {
  var e = s
  while e < t.len && t[e] != 32 { e = e + 1 }
  e
}

-- Where "  -- " starts in t, the sentence of a list's line, or t's end.
fn sentence t str -> int = {
  var i = 0
  while i + 5 <= t.len {
    if data.same t[i..i + 5] "  -- " then return i
    i = i + 1
  }
  t.len
}

-- A comment's line, "-- words" or "--", added to t: its words after a
-- space, an empty one as a line's end.
fn commentline t ref buffer 512 byte, line str = {
  if line.len <= 3 then {
    data.addtext t "\n"
    return
  }
  if t.len > 0 && t[t.len - 1] != 10 then data.addtext t " "
  data.addtext t line[3..line.len]
}

-- An entry's kind by the word its line starts with: a function, a
-- persistent root, and as a type everything else, a type, a constant or
-- a global.
fn kindof word str -> data.EntryKind = if data.same word "fn" then data.Function else if data.same word "persist" then data.Persistent else data.TypeDef

-- list's answer for the namespace named full, "" for the root. Its text is
-- lang/fmt.c, fmt_list, after lang/graph.c, graph_list: the namespace's
-- comment, its "-- " lines up to the first empty line; then a line per
-- definition in its order, "<the text hash in 64 hex digits> <kind>
-- <name> <what follows the name>", and "  -- <the first sentence of its
-- comment>" when it has one, a free comment between definitions as its
-- "-- " lines with an empty line either side; then after an empty line a
-- line per namespace under it, "namespace <its full name>" and its
-- sentence the same way. The namespaces go into the table first, then
-- the definitions, so that a column shows what opens before what does
-- not, as a list of folders does.
fn listed full str, result int = {
  var parent = data.ROOT
  if full.len > 0 then {
    parent = data.find full
    if parent < 0 then return
  }
  if result != 0 then {
    if parent == data.ROOT then {
      data.rootlisted = data.Refused
      data.rootproblem = buffer 512 byte
      data.addtext (ref data.rootproblem) err
    } else data.entries[parent].listed = data.Refused
    return
  }
  var comment = buffer 512 byte
  var top = true
  var s = 0
  while s < text.len {
    let e = lineend text s
    let line = text[s..e]
    if line.len == 0 then top = false else if starts line "--" then {
      if top then commentline (ref comment) line
    } else {
      top = false
      if starts line "namespace " then namespace parent line[10..line.len]
    }
    s = e + 1
  }
  s = 0
  while s < text.len {
    let e = lineend text s
    let line = text[s..e]
    if line.len > 0 && !starts line "--" && !starts line "namespace " then definition parent line
    s = e + 1
  }
  if parent == data.ROOT then data.rootlisted = data.Filled else {
    data.entries[parent].listed = data.Filled
    if comment.len > 0 then data.entries[parent].comment = comment
  }
}

-- A definition's line of list's answer, an entry under parent.
fn definition parent int, line str = {
  if line.len < 67 || line[64] != 32 || !look.ishex line[0..64] then {
    print "home: a line of list that is no definition's, dropped\n"
    return
  }
  let head = line[65..line.len]
  let k = sentence head
  let w = wordend head 0
  let n = wordend head (look.min k (w + 1))
  let i = entry parent (kindof head[0..w]) head[look.min k (w + 1)..look.min k n] head[look.min k (n + 1)..k] head[look.min head.len (k + 5)..head.len]
  if i >= 0 then { data.add (ref data.entries[i].source) line[0..64] }
}

-- A namespace's line of list's answer, its full name and its sentence: an
-- entry under parent named by the full name's last part.
fn namespace parent int, rest str = {
  let k = sentence rest
  let full = rest[0..k]
  var s = full.len
  while s > 0 && full[s - 1] != 46 { s = s - 1 }
  let i = entry parent (if data.isprogram full then data.Program else data.Namespace) full[s..full.len] "" rest[look.min rest.len (k + 5)..rest.len]
  if i >= 0 then data.entries[i].listed = data.Unasked
}

-- An entry put into the table: its index, or -1 when the table is full.
fn entry parent int, kind data.EntryKind, name str, sig str, about str -> int = {
  let i = data.nentries
  if i == 1024 then {
    print "home: the table of the source graph's entries is full\n"
    return -1
  }
  data.entries[i] = data.Entry { parent = parent, kind = kind }
  data.add (ref data.entries[i].name) name
  data.add (ref data.entries[i].sig) sig
  data.addtext (ref data.entries[i].comment) about
  data.nentries = i + 1
  i
}

-- show's answer for the node shown. Its text is lang/read.c, read_show:
-- the definition as lang/fmt.c, fmt_shown lays it out at the columns asked, its
-- comment's "-- " lines and then its text, which has no empty line; then
-- for each definition it refers to, after an empty line or, for one
-- without a comment after one without, directly, that one's comment's
-- lines and its head with its full name, "<kind> <full name> ...", laid
-- out at the columns asked like the definition: a head's lines after its
-- first begin with a space. A text asked again at other columns takes the
-- place of the one shown, and its edges, the same, are there already.
fn readshow t str = {
  data.nodecomment = buffer 512 byte
  data.nodetext = buffer 16384 byte
  data.nodeserial = data.nodeserial + 1
  var known = false
  for r in 0..data.nrefs { if data.refs[r].dir == data.RefersTo then known = true }
  var s = 0
  var body = true
  while s < t.len {
    let e = lineend t s
    let line = t[s..e]
    s = e + 1
    if body then {
      if line.len == 0 then body = false else if data.nodetext.len == 0 && starts line "--" then commentline (ref data.nodecomment) line else {
        for c in line { if data.nodetext.len < 16383 then push data.nodetext c }
        if data.nodetext.len < 16384 then push data.nodetext 10
      }
    } else if !known && line.len > 0 && line[0] != 32 && !starts line "--" then {
      let w = wordend line 0
      let n = wordend line (look.min line.len (w + 1))
      edge data.RefersTo (kindof line[0..w]) line[look.min line.len (w + 1)..n]
    }
  }
}

-- find with --refs for the node's full name. Its text is lang/read.c,
-- read_find: each definition whose full name is the name or ends in it,
-- its head with its full name, "<kind> <full name> ...", or "variant
-- <full name> of <its enum>", and under each the places that refer to it
-- (place), "  <the referring definition's full name>:<statement>", a
-- definition once a statement. The places under the node's own head are
-- its Referred to by, each definition once.
fn readfind full str, t str = {
  var mine = false
  var s = 0
  while s < t.len {
    let e = lineend t s
    let line = t[s..e]
    s = e + 1
    if starts line "  " then {
      if mine then {
        var c = line.len
        while c > 2 && line[c - 1] != 58 { c = c - 1 }
        let by = line[2..look.max 2 (c - 1)]
        if !hasedge data.ReferredBy by then {
          let q = data.find by
          edge data.ReferredBy (if q >= 0 then data.entries[q].kind else data.Function) by
        }
      }
    } else if line.len > 0 then {
      let w = wordend line 0
      let n = wordend line (look.min line.len (w + 1))
      mine = data.same line[look.min line.len (w + 1)..n] full
    }
  }
}

fn hasedge dir data.Direction, name str -> bool = {
  for r in 0..data.nrefs {
    if data.refs[r].dir == dir && data.same data.refs[r].name name then return true
  }
  false
}

fn edge dir data.Direction, kind data.EntryKind, name str = {
  if data.nrefs == 64 || name.len == 0 then return
  data.refs[data.nrefs] = data.Ref { dir = dir, kind = kind }
  data.add128 (ref data.refs[data.nrefs].name) name
  data.nrefs = data.nrefs + 1
}

-- Each installed binary has a historical and a current source namespace. Its
-- historical namespace after "apps." is also the basename used for its store.
fn bootprogram n int -> str = {
  if n == 0 then return "apps.home"
  if n == 1 then return "sys.home"
  if n == 2 then return "apps.compositor"
  if n == 3 then return "sys.compositor"
  if n == 4 then return "apps.gardenap"
  if n == 5 then return "sys.ap"
  if n == 6 then return "apps.quicprovider"
  "sys.quic"
}

-- Keep just the name at the start of each function header in find main's
-- streamed reply. A qualified name fits
-- in 600 bytes (eight namespace words and a definition, each at most 64).
global mainhead buffer 600 byte = buffer 600 byte

-- The eight boot namespaces have reserved places so Show Source still works
-- when the source browser's general program list fills up.
global installed u32 = 0

fn mainbytes chunk str = {
  for c in chunk {
    if c == 10 then {
      if starts mainhead "fn " then {
        let name = mainhead[3..wordend mainhead 3]
        if name.len > 5 && ends name ".main" then keepmain name[0..name.len - 5]
      }
      mainhead = buffer 600 byte
    } else if mainhead.len < 600 then push mainhead c
  }
}

fn keepmain name str = {
  for i in 0..8 {
    if data.same name (bootprogram i) then {
      installed = installed | u32 1 << u32 i
      return
    }
  }
  if text.len + name.len + 1 <= data.ORDINARY_PROGRAM_BYTES then {
    for c in name { push text c }
    push text 10
  }
}

-- Publish a successful reply for the displayed ref. The caller refreshes
-- cell links even for a ref with no main functions.
fn readmains = {
  data.programs = buffer data.PROGRAM_BYTES byte
  for i in 0..8 { if installed & u32 1 << u32 i != 0 then data.addprogram (bootprogram i) }
  var s = 0
  while s < text.len {
    let e = lineend text s
    data.addprogram text[s..e]
    s = e + 1
  }
}

-- hash's answer for the definition full names. Its text is lang/hash.c,
-- hash_print: "<the text hash> <the code hash> <name>", each hash 64 hex
-- digits, the code hash "-" for a template, which has none. The code hash
-- of a function is its program's.
fn readhash full str, t str = {
  let i = data.find full
  if i < 0 || t.len < 130 || t[64] != 32 || !look.ishex t[65..129] then return
  let code = look.unhex t[65..129]
  data.entries[i].program = buffer 64 byte
  let b = std.base58.encode code[0..32]
  data.add (ref data.entries[i].program) b
}

-- ---- A thread's changes ----

-- Whether the source graph said that the ref asked of does not exist:
-- lang/graph.c's refusal of a where that names nothing, "no session, ref
-- or commit is named thread-3", status 2.
fn noref -> bool = has err "no session, ref or commit is named"

fn has s str, part str -> bool = {
  var i = 0
  while i + part.len <= s.len {
    if data.same s[i..i + part.len] part then return true
    i = i + 1
  }
  false
}

-- diff's answer for thread t, main against its ref. Its text is
-- lang/graph.c's diff: a line a full name that differs, "+ name" for one
-- the ref has and main has not, "- name" for one main has and the ref has
-- not, "~ name" for one both hold otherwise; and "~ namespace <full
-- name>" for a namespace whose definitions agree and whose comment or
-- order differ, the root's as "~ namespace (the root)", which is listed
-- under data.ROOTNAME, since it is a change that Merge lands though no
-- row of the columns is the root. A thread's session is asked first
-- (data.wantchanges): open, its changes are the thread's and the source is
-- read there; not open, which lang says as of a ref, its ref is asked
-- next, or, while the queue has no room for that, the thread's changes
-- are asked anew at a later description. A ref that does not exist is no
-- changes, and the source is read at main.
-- Never offer a clipped path or an incomplete comparison.
fn diffed t int, other str, result int = {
  if t < 0 || t >= data.threads.len then return
  let session = data.same other (data.sessionname t) && other.len > 0
  if session && result != 0 && noref () then {
    data.hassession[t] = false
    let r = data.refname t
    if !offer AskDiff t "" "main" r then data.diffs[t] = data.Unasked
    return
  }
  data.dropchanges t
  if result == 0 && !cut then {
    if session then data.hassession[t] = true else data.hasref[t] = true
    var s = 0
    while s < text.len {
      let e = lineend text s
      let line = text[s..e]
      s = e + 1
      if line.len > 2 && line[1] == 32 then {
        let mark = line[0]
        let name = line[2..line.len]
        if data.nchanges == data.CHANGES_MAX || name.len > 128 then {
          data.dropchanges t
          data.diffs[t] = data.Refused
          return
        }
        if mark == 126 && starts name "namespace " then {
          let space = name[10..name.len]
          data.change t data.Namespace (if data.same space "(the root)" then data.ROOTNAME else space) 0 0 false false
        } else if mark == 43 || mark == 45 || mark == 126 then data.change t None name 0 0 (mark == 43) (mark == 45)
      }
    }
    data.diffs[t] = data.Filled
  } else if noref () then {
    data.hasref[t] = false
    data.diffs[t] = data.Filled
  } else data.diffs[t] = data.Refused
}

-- The comparison's answer for thread t, its ref against its session, the
-- same text as diffed's: no line, and the session holds nothing its ref
-- does not; a line, or a ref that does not exist, and it holds edits
-- that no commit of the ref has. Dropped when the graph changed since it
-- was asked (data.rediff).
fn compared t int, result int = {
  if t < 0 || t >= data.threads.len || data.compared[t] != data.Asked then return
  if result == 0 || noref () then {
    data.uncommitted[t] = result != 0 || text.len > 0
    data.compared[t] = data.Filled
  } else data.compared[t] = data.Refused
}

-- merge's answer for thread t, its ref into main, or for STABLE, main
-- into stable (Promote). Done: every thread's changes and the source are
-- asked again, since main moved, and the thread lands once the graph's
-- answers say that its session holds nothing its ref did not
-- (data.landings): one whose session gained edits while its Merge waited
-- in the queue stays open, what its ref had on main, its page saying
-- that edits are uncommitted. A merge that needs
-- a person, or one refused otherwise, leaves the thread open with a note
-- that says so; a Promote refused says so on main's page.
fn merged t int, result int = {
  if t < 0 || t >= data.threads.len then return
  data.mergenote = buffer 128 byte
  if result == 0 then {
    for k in 0..data.threads.len { data.rediff k }
    if t != data.STABLE then data.landwait[t] = true
    data.listedat = buffer 64 byte
    return
  }
  var note = buffer 512 byte
  if t == data.STABLE then data.addtext (ref note) "Not promoted: " else data.addtext (ref note) "Not merged into main: "
  if has err "not clean" then data.addtext (ref note) "main and this thread changed the same definitions, or what they make together does not check. That needs a person." else if err.len > 0 then data.addtext (ref note) err[0..lineend err 0] else data.addtext (ref note) "the source graph refused it."
  if t == data.STABLE then data.add128 (ref data.mergenote) note else if data.post t data.Note 0 "Home" note then data.save ()
}
