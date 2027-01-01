-- Permission to work on one Playbit worker, as an ordinary argument.
-- Whoever starts a program with a Grant has decided that it may have a
-- worker, which size, and for how long. The program gets that one worker
-- and never another, however often it asks, from however many cells it
-- passes the writer on to. When the last writer goes the worker is
-- released. The program learns no account, no address and no key, and it
-- has nothing to manage the worker with.

type Grant = rec asks wchan Ask

-- Acquire answers once the worker is ready, and again gives the same one.
-- Run starts there what the person agreed to and answers when its outcome
-- is known. That happens once, so asking again gives the same outcome.
-- Release ends the worker and the grant with it.
type Op = enum#u32 Acquire#0 | Run#1 | Release#2

type Ask = rec op Op, reply wchan Answer

-- Refused says that nothing was started. Unknown says that it may have
-- been, and that nobody can tell how it ended: never read it as a failure
-- and never run the program again because of it.
type Answer = enum#u32 Refused#0 why Refusal | Ready#1 | Done#2 result Result | Unknown#3 | Released#4

type Refusal = enum#u32 Denied#0 | Quota#1 | Capacity#2 | Spent#3 | Busy#4 | Offline#5 | Expired#6 | Failed#7

const OUTPUT int = 2048

-- How a program ended on the worker. Only an exit has a code. A stopped
-- program says nothing about what it tests.
-- cut says that output is only the end of what it wrote. lost says that
-- nobody kept what it wrote, so an empty output does not mean silence.
type End = enum#u32 Exited#0 | Faulted#1 | Stopped#2

-- Whether it wrote what its source says. Nobody can tell when the source
-- does not say, or when not all that it wrote is known.
type Said = enum#u32 Unchecked#0 | Same#1 | Other#2

type Result = rec
  end End,
  code int,
  cut bool,
  lost bool,
  output buffer OUTPUT byte,
  said Said

fn passed r ref Result -> bool = r.end == Exited && r.code == 0 && r.said == Same

-- One question and its answer. A grant whose owner is gone refuses. It
-- cannot say so of a run, which an earlier question may have started.
fn ask g ref Grant, op Op -> Answer = {
  let reply, answers = channel Answer 1
  if send g.asks Ask { op, reply } then if let answer = recv answers then return answer
  if op == Run then Unknown else Refused { Offline }
}

-- The smallest tool: use the worker once and give it back.
fn once grant Grant = {
  var g = grant
  match ask g Acquire {
    Ready => {
      let _ = ask g Run
      let _ = ask g Release
    }
    _ => { }
  }
}
