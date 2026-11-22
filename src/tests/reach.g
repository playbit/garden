-- tests.reach: what the home reaches through the gateway
-- (docs/home.md 6): started as the home it prints the
-- instance's cells, pauses each live cell and resumes it by the index and
-- the incarnation its record gave (cell/sys.h, "Pausing a cell"), has a
-- stop of each cell it resumed by another incarnation refused, prints the
-- entries of the namespace tests.hello of the source graph's main and the
-- text of tests.hello.main, each asked on its Channel to the gateway, then
-- exits; started as any other cell it says that it
-- has no such Channel and exits. It opens no scene: the compositor holds
-- it as a client that never draws. As the home of a test line, on a store
-- whose graph has src/ (garden src import src on an earlier boot of it):
-- _build/garden boot offscreen=1 compositor=0 gateway=1 source=2 home=3
-- gpu=4 _build/apps/compositor.g.bin _build/apps/gateway.bin
-- _build/apps/source.bin _build/tests/reach.g.bin _build/apps/gpu.bin
-- run: reach: a home, with a Channel to the gateway
-- run: reach: cell <index> <label>, <state>        one a cell
-- run: reach: <n> cells
-- run: reach: pause cell <index>: paused       or refused: a role of the root, the
--                                             home's own and init's among them
-- run: reach: cell <index> <label>, paused     one a cell paused, listed again when
--                                             one was: a cell beside the roles,
--                                             _build/tests/wait.bin last on the line
-- run: reach: resume cell <index>: resumed
-- run: reach: stop cell <index> of incarnation <n>: refused, not the cell there
-- run: reach: list main tests.hello: <the lines of garden src list main tests.hello>
-- run: reach: show main tests.hello.main: <its text>
-- run: reach: ok
-- With home= and no gateway= on the line:
-- run: reach: a home, with no gateway
-- And as a client, without home= or loaded, garden load _build/tests/reach.g.bin client:
-- run: reach: no Channel to a gateway: this cell is not the home

fn main = {
  if let opened = std.gateway.open () then {
    var h = opened
    if let held = h.gateway then {
      var g = held
      print "reach: a home, with a Channel to the gateway\n"
      reach g
    } else print "reach: a home, with no gateway\n"
  } else print "reach: no Channel to a gateway: this cell is not the home\n"
}

fn reach g ref std.gateway.Gateway = {
  var live = buffer u32
  var incarnations = buffer u64
  cells g live incarnations
  pauses g live incarnations
  try std.gateway.list g "main" "tests.hello"
  text g "list main tests.hello"
  try std.gateway.show g "main" "tests.hello.main"
  text g "show main tests.hello.main"
  print "reach: ok\n"
}

-- The cells, printed a line each, and the live ones' indices into live
-- and their incarnations into incarnations.
fn cells g ref std.gateway.Gateway, live ref buffer u32, incarnations ref buffer u64 = {
  try std.gateway.cells g
  var more = true
  while more {
    let m = try recv g.inbox
    if let c = std.gateway.cell m then {
      print "reach: cell " c.index " "
      printbytes (std.gateway.cellname c)
      print ", " (state c.state) "\n"
      if c.state == std.gateway.Runnable || c.state == std.gateway.Waiting then {
        push live c.index
        push incarnations c.incarnation
      }
    }
    if let d = std.gateway.done m then {
      print "reach: " d.result " cells\n"
      more = false
    }
    refused m
  }
}

-- Each live cell paused through the gateway, the cells listed again, those
-- paused said so, and each resumed: init refuses the roles of the root,
-- this home among them, and itself. A stop of a cell resumed, by an
-- incarnation its record did not give, is refused, and the cell runs on.
fn pauses g ref std.gateway.Gateway, live ref buffer u32, incarnations ref buffer u64 = {
  var paused = 0
  for i in 0..live.len {
    try std.gateway.pause g live[i] incarnations[i]
    let r = answer g
    print "reach: pause cell " live[i] ": " (outcome r "paused") "\n"
    if r == 0 then paused = paused + 1
  }
  if paused != 0 then {
    var again = buffer u32
    var againincarnations = buffer u64
    cells g again againincarnations
  }
  for i in 0..live.len {
    try std.gateway.resume g live[i] incarnations[i]
    let r = answer g
    if r != std.gateway.ROLE then print "reach: resume cell " live[i] ": " (outcome r "resumed") "\n"
    if r == 0 then {
      try std.gateway.stop g live[i] (incarnations[i] + 1)
      if answer g != -1 then fail "a stop of another incarnation"
      print "reach: stop cell " live[i] " of incarnation " (incarnations[i] + 1) ": refused, not the cell there\n"
    }
  }
}

-- The DONE's result of the request asked last.
fn answer g ref std.gateway.Gateway -> int = {
  while true {
    let m = try recv g.inbox
    refused m
    if let d = std.gateway.done m then return d.result
  }
  return 0
}

fn outcome r int, done str -> str = if r == 0 then done else if r == 1 then "so already" else if r == std.gateway.ROLE then "refused: a role of the root" else "refused"

-- A source operation's answer: its output and diagnostics printed after
-- what, until its DONE, whose status is 0.
fn text g ref std.gateway.Gateway, what str = {
  print "reach: " what ":\n"
  var more = true
  while more {
    let m = try recv g.inbox
    let k = std.gateway.kind m
    if k == u32 std.gateway.MsgSourceOut || k == u32 std.gateway.MsgSourceErr then {
      printbytes (std.gateway.payload m)
      printflush ()
    }
    if let d = std.gateway.done m then {
      if d.result != 0 then fail what
      more = false
    }
    refused m
  }
}

fn refused m str = if let e = std.gateway.fault m then {
  print "reach: FAILED: the gateway refused a request of type " e.kind ", reason " (u32 e.reason) "\n"
  exit 1
}

fn state s std.gateway.CellState -> str = if s == std.gateway.Runnable then "runnable" else if s == std.gateway.Waiting then "waiting" else if s == std.gateway.Paused then "paused" else if s == std.gateway.Exited then "done" else "free"

fn fail what str = {
  print "reach: FAILED: " what "\n"
  exit 1
}
