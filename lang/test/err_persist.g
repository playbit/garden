-- expect: E024 cap:0 NotFlat opt cap Memory holds cap Memory
-- expect: E024 held:0 NotFlat Held holds wchan int
-- expect: E024 c:0 NotFlat cell is a handle
-- expect: E033 node:0 Persist Node has no zero value
-- expect: E033 big:0 Persist arr 200000 int is 1600000 bytes, more than an entry holds beside its schema, 1048487
-- expect: E033 choice:0 Persist Choice is 1100004 bytes, more than an entry holds beside its schema, 1048455
-- expect: E004 Huge:0 Limit Huge has a layout larger than 4294967295 bytes
-- What may not persist (lang.md 3, "Persistent roots"), beside a ref or
-- view (err_notflat.g): a handle at any depth, since a capability is this
-- cell's and this run's; a type with no zero value, which is what a root
-- holds before anything was committed; a value larger than an entry.
type Held = rec ch wchan int
type Node = rec key int, next link Node
persist cap opt cap Memory
persist held Held
persist c cell
persist node Node
persist big arr 200000 int
type Empty = rec;
type Choice = enum u32 Have#0 items arr 1100000 Empty | Skip#331
persist choice Choice
type Huge = enum u32 First#0 data arr 4294967292 byte | Last#331
persist huge Huge
fn main = {
  commit cap held c node big choice huge
}
