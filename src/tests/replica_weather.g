-- One person's side of the two-replica test, tests/fs-replicas.py. The test
-- builds this program once per PART. Every part can run again after a power
-- cut and continues from its own receipts.
const PART int = 0

-- The save descends from the first one and from nothing else.
fn fromfirst save replica_branches.Save = { assert save.parents.len == 1 && save.parents[0] == 103 }

fn seed w ref replica_branches.Writer = {
  assert (replica_branches.create w "Weather" "project" 0).file == replica_branches.WEATHER
  replica_branches.create w "Weather/branches" "" 0
  replica_branches.create w "Weather/saves" "" 0
  let first = replica_branches.create w "Weather/saves/Celsius" "|Celsius" 0
  var text = buffer byte
  replica_branches.decimal text first.file
  assert (replica_branches.create w "Weather/branches/Main" text 0).file == replica_branches.MAIN
  assert (replica_branches.create w "Weather/branches/Anna" text 0).file == replica_branches.ANNA
  let last = replica_branches.create w "Weather/branches/Ben" text std.fs.SYNC
  assert last.file == replica_branches.BEN
  fs_peer_left.author last
}

-- One writer alternates between two branches, once Ben is there to see it.
-- Each branch keeps its own line.
fn alternate w ref replica_branches.Writer = {
  replica_branches.advance w replica_branches.MAIN "Fahrenheit"
  let ben = replica_branches.watch w replica_branches.BEN 1 "Newton"
  fromfirst ben.heads[0]
  replica_branches.advance w replica_branches.ANNA "Kelvin"
  replica_branches.advance w replica_branches.MAIN "Rankine"
  replica_branches.advance w replica_branches.ANNA "Delisle"
}

-- Started on an empty disk with nothing but the three links. Fahrenheit is
-- here and in view when Ben saves, and still not an ancestor of his save.
fn receive w ref replica_branches.Writer = {
  use std.fs sys.fs.blobs
  let early = replica_branches.watch w replica_branches.MAIN 1 "Fahrenheit"
  fromfirst early.heads[0]
  assert (fs.open (ref w.session) "Clock" fs.READ (fs.any ())).status == fs.Missing
  replica_branches.advance w replica_branches.BEN "Newton"
  let main = replica_branches.watch w replica_branches.MAIN 1 "Rankine"
  let anna = replica_branches.watch w replica_branches.ANNA 1 "Delisle"
  let fahrenheit = replica_branches.fetch w main.heads[0].parents[0]
  let kelvin = replica_branches.fetch w anna.heads[0].parents[0]
  assert blobs.same fahrenheit.value "Fahrenheit" && blobs.same kelvin.value "Kelvin"
  fromfirst fahrenheit
  fromfirst kelvin
}

-- The first of the two is the one whose arrival leaves just these.
fn conflict w ref replica_branches.Writer, a str, b str -> replica_branches.View = {
  let view = replica_branches.watch w replica_branches.MAIN 2 a
  assert sys.fs.blobs.same view.heads[0].value b || sys.fs.blobs.same view.heads[1].value b
  view
}

-- The close and the save are concurrent. The branch stays closed and the
-- late save stays readable on it.
fn retired w ref replica_branches.Writer = {
  let anna = replica_branches.watch w replica_branches.ANNA 1 "Reaumur"
  assert anna.closed
}

fn resolved w ref replica_branches.Writer = {
  let view = replica_branches.watch w replica_branches.MAIN 1 "Merged"
  assert view.heads[0].parents.len == 2
}

fn main tx wchan std.fs.Attach = {
  var w = replica_branches.writer tx (u64 (100 + PART))
  match PART {
    0 => seed w
    1 => alternate w
    2 => receive w
    3 => {
      replica_branches.advance w replica_branches.MAIN "Left"
      replica_branches.close w replica_branches.ANNA
    }
    4 => {
      replica_branches.advance w replica_branches.MAIN "Right"
      replica_branches.advance w replica_branches.ANNA "Reaumur"
    }
    5 => {
      resolved w
      retired w
    }
    6 => {
      if !replica_branches.saved w then {
        let both = conflict w "Left" "Right"
        replica_branches.save w replica_branches.MAIN both "Merged"
      }
      retired w
    }
    7 => replica_branches.advance w replica_branches.MAIN "Late"
    8 => conflict w "Merged" "Late"
    9 => { }
    _ => panic "unknown part"
  }
  print "replica: part " PART " done\n"
}
