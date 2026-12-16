-- expect: E008 WRONG:1 Type expected prog rchan Msg, got prog0
-- expect: E008 OTHER:1 Type expected prog rchan Msg, got prog rchan int
-- An app names a compositor's client (docs/source.md 11, acceptance 11): a
-- rec like the prelude's App, whose main is a prog rchan Msg, takes a program
-- that takes rchan Msg and refuses one that takes no arguments, a prog arr
-- byte, and one that takes rchan int. A text has the prelude's App
-- beside it, without scene, so this one is Card.
type Msg = arr byte
type Card = rec name buffer 64 byte, about buffer 256 byte, main prog rchan Msg
fn client input rchan Msg = { drop input; exit 0 }
fn hello = exit 0
fn other input rchan int = { drop input; exit 0 }
const GOOD Card = Card { name = "Client", main = prog client }
const WRONG Card = Card { name = "Hello", main = prog hello }
const OTHER Card = Card { name = "Other", main = prog other }
