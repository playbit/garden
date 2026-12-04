-- Atomic operations on an integer in bytes that more than one party may
-- access at once, such as a mapped Memory object. Each is one sequentially
-- consistent step (docs/lang.md 2, "Atomics"). The integer is an int, a
-- byte, i8 to i32 or u16 to u64. The address, the bytes' start plus off, is
-- a multiple of its size: on a mapped object, which starts on a page, an
-- offset that is a multiple of the size. Out of bounds or misaligned ends
-- the cell.

-- load T bytes off reads the integer of type T at offset off.
fn load bytes str, off int -> T

-- Writes the integer v at offset off.
fn store bytes view byte, off int, v T

-- Adds v to the integer at offset off, wrapping, and gives the value that
-- was there.
fn add bytes view byte, off int, v T -> T

-- Writes v over the integer at offset off and gives the value that was
-- there.
fn swap bytes view byte, off int, v T -> T

-- Writes new at offset off if the integer there is old, and says whether
-- it did.
fn cas bytes view byte, off int, old T, new T -> bool

-- Orders every access before it before every access after it, for each
-- party that shares the bytes, as the operations above are ordered.
fn fence
