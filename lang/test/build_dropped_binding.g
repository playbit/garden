-- expect: ok
-- build: E026 received:1 Stacks opt str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- build: E026 matched:1 Stacks arr str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- build: E026 tested:1 Stacks arr arr int has sized elements
-- build: E026 variant:1 Stacks arr arr str has sized elements
-- build: E026 selected:1 Stacks arr arr bool has sized elements
-- build: E026 offers:1 Stacks arr arr byte has sized elements
-- What a for, a case or an arm binds is dropped at the end of its body,
-- also where the program does not drop the place it was taken out of. What
-- a case of a select offers is dropped where another case is taken.
type Kept = rec n int, a rchan task opt str, b opt task arr str, c opt task arr arr int
type Held = enum Holds t task arr arr str | Nothing
global hinted opt rchan task arr arr bool
fn mk -> Kept = { panic "no" }
global kept Kept = mk ()
fn received q ref Kept = for _ in q.a { print 1 }
fn matched q ref Kept = match q.b { Some _ => print 1; None => print 2 }
fn tested q ref Kept = if let _ = q.c then print 1
fn variant q ref Held = match q { Holds _ => print 1; Nothing => print 2 }
global offered opt wchan task arr arr byte
fn sent -> task arr arr byte = { panic "no" }
fn offers = select { send offered (sent ()) _ => print 1; default => print 2 }
fn hold -> Held = { panic "no" }
global held Held = hold ()
fn selected = select { recv hinted _ => print 1; default => print 2 }
fn main = { received (ref kept); matched (ref kept); tested (ref kept); variant (ref held); selected (); offers () }
