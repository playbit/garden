-- expect: E025 tags:0 Schema slice str has elements that hold a slice
-- expect: E025 refs:0 Schema slice ref int has elements that hold a reference
-- expect: E025 caps:0 Schema slice cap Memory has elements that hold a handle
-- expect: E025 links:0 Schema slice Node has elements that hold a link
-- expect: E026 texts:0 Stacks slice arr byte has sized elements
-- What a slice's element may be (lang.md 3, "Slices"): a value of a fixed
-- size that a holder can keep as bytes, so no slice, which waits for a
-- program that needs one, no reference, handle or link, and nothing of a
-- size set at construction.
type Node = rec next opt link Node;
fn tags t slice str = { };
fn refs r slice ref int = { };
fn caps c slice cap Memory = { };
fn links n slice Node = { };
fn texts t slice arr byte = { };
