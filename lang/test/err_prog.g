-- expect: E008 starter:1 Type expected prog Msg, got prog arr byte
-- expect: E008 starter:2 Type expected prog arr byte, got prog Msg
-- expect: E008 starter:3 Type prog takes a function, and Msg is a type
-- expect: E008 starter:4 Type prog takes a function, and LIMIT is a constant
-- expect: E008 starter:5 Type prog takes a function, and n is a local
-- expect: E008 starter:6 Type prog takes a function of the tree, and write is a builtin
-- expect: E009 starter:7 Arity prog count: a program takes no parameters, got 1
-- expect: E011 starter:8 Generic prog none: a function with type variables or block parameters has no code hash
-- expect: E011 starter:9 Generic prog each: a function with type variables or block parameters has no code hash
-- expect: E008 starter:10 Type prog left: the boot channel's messages are Msg in left and arr byte in right
-- expect: E011 starter:11 Generic prog caller: the boot channel's messages in boot name T, a type variable
-- prog f refused (docs/source.md 8, 11). Its type is prog T, T what the
-- program speaks on its boot endpoint: client's program names endpoint
-- Msg and is a prog Msg, silent's names none and is a prog arr byte, and
-- the two do not fit each other. A prog takes a function, with no
-- parameters, since a start gives a program its boot endpoint alone, and
-- no template, which has no code hash. A program has one boot type, here
-- two in what left reaches; and one that names a type variable, which
-- only an instance of boot binds, is no program's.
type Msg = arr byte;
const LIMIT int = 3;
fn client = { let out, inbox = endpoint Msg; exit 0; };
fn silent = exit 0;
fn want p prog Msg = { };
fn bytes p prog arr byte = { };
fn count n int = exit n;
fn none -> opt T = None;
fn each f (fn int) = f 1;
fn left = { let a, b = endpoint Msg; right (); };
fn right = { let c, d = endpoint arr byte; };
fn boot x T -> bool = { let o, i = endpoint T; send o x; };
fn caller = { let ok = boot 7; };
fn starter n int = {
  want (prog silent);
  bytes (prog client);
  let a = prog Msg;
  let b = prog LIMIT;
  let c = prog n;
  let d = prog write;
  let e = prog count;
  let f = prog none;
  let g = prog each;
  let h = prog left;
  let i = prog caller;
};
