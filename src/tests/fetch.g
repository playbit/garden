-- tests.fetch: the coroutine example of lang.md 4 in one cell
-- (docs/lang_plan.md A6b). main starts a server and two fetches, then
-- awaits both; a fetch calls open, which makes a reply channel, sends its
-- wchan to the server inside the request and keeps the rchan, so it suspends
-- inside a call that the signature does not say; the server answers each
-- request with a document, an arr byte, on the reply channel, where it
-- lands on the fetch's own stacks and is copied into main's binding by
-- the await. The request channel's two handles live in a global, so that
-- open finds the server. The server's wchan of each reply drops with the
-- request it came in, which frees the reply channel once the fetch has its
-- rchan dropped too. Exit 0.
-- run: fetch: 100 200
-- run: fetch: aaaa bbbb
-- run: fetch: ok

type Queue = rec tx wchan Req, rx rchan Req;
type Req = rec id int, reply wchan arr byte;

fn document id int -> arr byte = {
  var d = buffer byte;
  for i in 0..id * 100 { push d (if id == 1 then 97 else 98); };
  copy d[0..d.len];
};

fn fetch id int -> arr byte = { let src = open id; try recv src; };

fn main = {
  let s = go serve;
  let a = go fetch 1;
  let b = go fetch 2;
  let x, y = await a, b;
  let dx = try x;
  let dy = try y;
  print "fetch: " dx.len " " dy.len "\n";
  print "fetch: " dx[0..4] " " dy[0..4] "\n";
  print "fetch: ok\n";
  exit 0;
};

fn open id int -> rchan arr byte = {
  let tx, rx = channel arr byte 1;
  try send q.tx Req { id, tx };
  rx;
};

global q Queue = queue ();

fn queue -> Queue = { let t, r = channel Req; Queue { t, r }; };
fn serve = { for r in q.rx { try send r.reply (document r.id); }; };
