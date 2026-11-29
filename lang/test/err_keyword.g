-- expect: E001 f:1 Unexpected expected a name, got the keyword "at"
-- expect: E001 g:0 Unexpected expected the end of the line or ";", got the keyword "from"
-- expect: E001 h:1 Unexpected expected a field name, got the keyword "raw"
-- expect: E001 ?:0 Unexpected expected a name, got the keyword "in"
-- expect: E001 ?:0 Unexpected expected a name, got the keyword "use"
-- A keyword where a name could stand is named as one, so that the reader
-- knows the word is taken (lang.md 2, "Lexical"; docs/lang_plan.md A6d).
fn f = { let at = 1; }
fn g from int = 1
fn h x Item -> int = x.raw;
fn in = 1
fn use = 1
