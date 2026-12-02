-- expect: E033 kept:0 Persist Kind has a byte tag, and a persistent root holds an enum#u32 or an ordinary enum
-- expect: E033 deep:0 Persist Id has a u64 tag, and a persistent root holds an enum#u32 or an ordinary enum
-- An enum#byte, #u16 or #u64 does not persist at any depth: a root's
-- schema holds a four-byte tag (lib/schema.h, SCHEMA_ENUM_U32).
type Kind = enum#byte Move#1 | Stop#0
type Id = enum#u64 Zero#0 | One#1
type Held = rec ids arr 4 Id
persist kept Kind
persist deep Held
fn main = { commit kept deep }
