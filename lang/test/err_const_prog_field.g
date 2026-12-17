-- expect: E008 WRONG:1 Type expected prog rchan Msg, got prog0
-- expect: E008 OTHER:1 Type expected prog rchan Msg, got prog rchan int
-- A record field of type prog rchan Msg accepts a function taking
-- rchan Msg. A function taking no arguments or rchan int fails.
type Msg = arr byte
type Card = rec name buffer 64 byte, about buffer 256 byte, main prog rchan Msg
fn client input rchan Msg = { drop input; exit 0 }
fn hello = exit 0
fn other input rchan int = { drop input; exit 0 }
const GOOD Card = Card { name = "Client", main = prog client }
const WRONG Card = Card { name = "Hello", main = prog hello }
const OTHER Card = Card { name = "Other", main = prog other }
