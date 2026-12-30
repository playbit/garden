-- expect: ok
-- build: E026 slow:3 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 both:2 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 both:2 Stacks Item converted to opt Item here needs an explicit Some
-- build: E026 plain:2 Stacks Item converted to opt Item here needs an explicit Some
-- build: E010 last:2 Literal unknown escape \q
-- build: E026 last:3 Stacks Item converted to opt Item here needs an explicit Some
-- The last checks of a program go through what suspends first, then the
-- functions in the order they are called from the root. A function given two
-- blocks is two instances, and each is refused.
type Item = rec n int, name arr byte
fn take o opt Item -> int = if let i = o then i.n else 0
fn slow n int -> int = { yield (); let i = Item { n, encode n }; take i }
fn plain n int -> int = { let i = Item { n, encode n }; take i }
fn last n int -> int = { let i = Item { n, encode n }; print "\q"; take i }
fn both f (fn int -> int) -> int = { let i = Item { 1, encode 2 }; f (take i) }
fn main = {
  let t = spawn coro slow 1
  let k = try await t
  print (plain 1) k (last 2) (both { it + 1 }) (both { it + 2 }) "\n"
}
