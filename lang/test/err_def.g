-- expect: E001 ?:0 Unexpected expected a definition, got "stray"
-- expect: E001 ?:0 Unexpected expected a name, got "="
-- expect: E001 ?:0 Unexpected expected a name, got "1"
-- expect: E001 ?:0 Unexpected expected a type name, got "item"
-- expect: E001 Item:0 Unexpected expected a type, got "4"
-- expect: E001 Item:0 Unexpected expected a type, got the end of the line
-- expect: E001 Shape:0 Unexpected expected a variant, got "circle"
-- expect: E001 Shape:0 Unexpected expected a variant, got ";"
-- expect: E001 f:0 Unexpected expected a parameter, got "->"
-- expect: E001 f:0 Unexpected expected the end of the line or ";", got "b"
-- expect: E001 f:0 Unexpected expected a type, got "="
-- expect: E001 f:0 Unexpected expected a type, got "="
-- expect: E001 f:1 Unexpected expected the end of the line or ";", got the keyword "fn"
-- expect: E001 x:0 Unexpected expected a type, got "="
-- expect: E001 x:0 Unexpected expected an alignment, got ";"
-- expect: E001 x:0 Unexpected expected a section name, got "4"
-- expect: E001 x:0 Unexpected expected the end of the line or ";", got the keyword "align"
-- expect: E001 doc:0 Unexpected expected the end of the line or ";", got "4"
-- expect: E001 n:0 Unexpected expected a type, got the end of the line
-- expect: E001 ?:0 Unexpected expected "fn", got the keyword "type"
-- expect: E001 ?:0 Unexpected expected a definition, got ";"
-- Definitions: what each keyword must be followed by.
stray
fn = 1
fn 1 = 1
type item = rec a int
type Item = 4
type Item = rec a
type Shape = enum circle
type Shape = enum Circle r float | ;
fn f a int, -> int = a
fn f a int b int = a
fn f -> = a
fn f -> int, = a
fn f = 1 fn g = 2
global x = 1
global x int align;
global x int section 4
global x int section ".s" align 8
persist doc Doc 4
persist n
raw type T = rec;
fn h = 1;;
