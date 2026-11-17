-- hash_const_rec_a's app with worker's body changed: APP holds prog
-- worker, so its code hash changes with what worker's program is, and its
-- text does not.

type App = rec name buffer 8 byte, n int, main prog arr byte;
fn worker = exit 2;
const APP App = App { name = "one", n = 1, main = prog worker };
