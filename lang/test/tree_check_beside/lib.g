-- A build makes lib.made, so these two name nothing yet.
fn start = print made.NUMBER (size made.PLACE)

type Item = rec place made.Place, n int

persist kept buffer int

fn forget = trim kept

fn size n int -> int = n + 1

-- What uses them is checked as far as it can be: this is clean.
fn whole item Item -> int = {
  let n = item.n
  let place = item.place
  size n
}

-- The same definition has another error, which waits for the name.
fn both -> int = {
  let n = made.NUMBER
  size true
}

fn text -> int = "text"

-- It is checked for each block it is given. It says its error once.
fn each f (fn) = {
  let wrong = 1 + "text"
  f ()
}

fn one = each { print 1 }

fn two = each { print 2 }

-- Two programs reach this. It is said once.
fn holds = {
  let v = kept[0..1]
  forget ()
  assert v.len == 1
}

fn source = print (sourceof size)[0]

fn no_source = print (sourceof 1)[0]
