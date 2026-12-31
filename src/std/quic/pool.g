-- Stream payload for every connection of one provider, in small pages.
-- Credit is a promise to store what the peer sends. Reserve the pages for a
-- promise before making it, so a page is there when its bytes arrive. Pages
-- are touched as they are first used and the last one freed goes out first,
-- which keeps resident memory at the most ever stored.
const PAGE int = 2048

const BITMAP int = PAGE / 8

-- 6 MiB: four connections' first windows take 4 MiB. The rest admits more
-- streams and holds what a lost connection's readers have not read yet.
const PAGES int = 3072

type Page = rec bytes arr PAGE byte, seen arr BITMAP byte

global pages arr PAGES Page
global free arr PAGES u16
global nfree int
global touched int
global reserved int
global held int

fn reserve n int -> bool = {
  assert n >= 0
  if n > PAGES - reserved then return false
  reserved = reserved + n
  true
}

fn unreserve n int = {
  assert n >= 0 && n <= reserved - held
  reserved = reserved - n
}

-- A page number is one past its index. Zero means no page.
fn take -> u16 = {
  assert held < reserved
  held = held + 1
  if nfree > 0 then {
    nfree = nfree - 1
    let page = free[nfree]
    pages[int page - 1].seen = arr BITMAP byte
    return page
  }
  touched = touched + 1
  u16 touched
}

fn give page u16 = {
  assert page != 0 && held > 0
  held = held - 1
  free[nfree] = page
  nfree = nfree + 1
}
