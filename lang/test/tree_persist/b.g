-- From outside a, a.sub.k is kept under its full name, beside b's own.

persist n int

fn main = {
  n = n + a.sub.k
  commit n a.sub.k
}
