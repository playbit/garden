-- expect: ok
-- run: replaced: 1 5 10 9
-- Replacing a handle in a global keeps references into the global valid.
type Ends = rec out opt wchan int, poke opt wchan int, count int
type Grant = rec tx wchan int, n int
type Slot = rec question opt cap Memory, busy bool

global ends Ends
global grants arr 4 opt Grant
global ports buffer Ends
global slots arr 2 Slot

fn close rx rchan int = { let _ = rx }

-- Through a reference to the whole record, as sys.home.llm.pump does.
fn field tx wchan int -> int = {
  let e = ref ends
  e.out = Some (clone tx)
  e.poke = Some tx
  e.count = e.count + 1
  e.count
}

-- One element of an array, as sys.home.views.root does.
fn element tx wchan int -> int = {
  let table = ref grants
  let kept = ref grants
  table[1] = Some Grant { tx, 5 }
  if let g = kept[1] then g.n else 0
}

-- A growable global, as sys.clipboard.main does with a fixed one.
fn grown tx wchan int -> int = {
  let p = ref ports[0]
  ports[1].out = Some (clone tx)
  ports[1] = Ends { out = Some tx, count = 7 }
  p.count = 3
  p.count + ports[1].count
}

-- A memory capability, through the one reference that is live, as
-- sys.home.relay.question does.
fn asked -> int = {
  let s = ref slots[1]
  s.question = Some (try memcreate 4096)
  let held = s.question
  s.busy = true
  if let m = held then {
    s.question = Some (clone m)
    if let v = map m then {
      v[0] = 9
      return int v[0]
    }
  }
  0
}

fn main = {
  let tx, rx = channel int 2
  close rx
  push ports Ends { }
  push ports Ends { }
  let a = field (clone tx)
  let b = element (clone tx)
  print "replaced: " a " " b " " (grown tx) " " (asked ()) "\n"
  exit 0
}
