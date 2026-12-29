-- expect: ok
-- build: E025 main:1 Schema std.display.info Held holds a handle, which Bedrock's bytes cannot carry
-- build: E025 main:2 Schema std.display.info Grown: a type of variable size, where Bedrock writes a fixed record
-- build: E025 main:4 Schema Held holds a handle, which bytes cannot carry
-- build: E029 main:5 Actor decode of a variable-size type, Grown
-- What Bedrock and decode write into is of fixed size and holds no handle.
type Held = rec h cap Memory
type Grown = rec xs buffer int
type Mode = rec a u64
type Packed = rec a byte, b int
fn main d cap Display = {
  let _ = std.display.info Held d
  let _ = std.display.info Grown d
  let _ = std.display.info Mode d
  let _ = decode Held "x"
  let _ = decode Grown "x"
  let _ = decode Packed "x"
}
