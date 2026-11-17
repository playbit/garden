-- expect: E008 WRONG:1 Type expected prog Msg, got prog arr byte
-- expect: E008 OTHER:1 Type expected prog Msg, got prog int
-- An app names a compositor's client (docs/source.md 11, acceptance 11): a
-- rec like the prelude's App, whose main is a prog Msg, takes a program
-- that names endpoint Msg and refuses one that names none, a prog arr
-- byte, and one that names endpoint int. A text has the prelude's App
-- beside it, without scene, so this one is Card.
type Msg = arr byte;
type Card = rec name buffer 64 byte, about buffer 256 byte, main prog Msg;
fn client = { let out, inbox = endpoint Msg; exit 0; };
fn hello = exit 0;
fn other = { let out, inbox = endpoint int; exit 0; };
const GOOD Card = Card { name = "Client", main = prog client };
const WRONG Card = Card { name = "Hello", main = prog hello };
const OTHER Card = Card { name = "Other", main = prog other };
