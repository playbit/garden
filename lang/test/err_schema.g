-- expect: E025 Loop:0 Schema Loop contains itself
-- expect: E025 Bad:0 Schema buffer 4 arr byte has no inline size
-- expect: E025 Two:0 Schema Two has a variable-size field before its last
-- expect: E026 Two:0 Stacks Two has two growable parts
-- expect: E026 Nested:0 Stacks buffer buffer int has growable elements
-- expect: E026 Strs:0 Stacks buffer arr byte has sized elements
-- expect: E025 Late:0 Schema Late has a variable-size field before its last
-- expect: E025 f:2 Schema a capability in Late has no fixed offset
-- expect: E025 g:1 Schema a capability in Inside has no fixed offset
-- The layout a message descriptor and a stack need (lang.md 3): a type
-- that holds itself has no layout; a counted buffer keeps its capacity inline, so
-- its element is fixed-size; a value grows on top of one stack, so a rec
-- holds at most one growable part and no element grows; a capability in
-- a message lies at a fixed offset, so not after a variable-size field
-- and not inside a variant; every element is fixed-size and a
-- variable-size field is the last, so that every field and element is at
-- a constant offset (A5). Early's capabilities come first, so its
-- descriptor is fine, and a channel carries it whatever its size (A6b).
type Loop = rec next Loop;
type Bad = rec xs buffer 4 arr byte;
type Two = rec a buffer int, b buffer int;
type Nested = rec xs buffer buffer int;
type Strs = rec xs buffer arr byte;
type Early = rec ch cap Channel, m opt cap Memory, name arr byte;
type Late = rec name arr byte, ch cap Channel;
type Inside = enum Give c cap Any | Keep;
fn f = { let a, b = channel Early; let c, d = channel Late; };
fn g = { let c, d = channel Inside; };
