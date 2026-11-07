-- apps/fetch.g: the coroutine example of lang.md 4 in one cell
-- (docs/lang_plan.md A6). main starts a server and two fetches, then
-- awaits both; a fetch calls open, which asks the server for a channel
-- that will carry the answer, so it suspends inside a call, which the
-- signature does not say; the server answers each request on its reply
-- channel. Closing the request channel ends the server's loop. Exit 0.
-- run: fetch: 100 200
-- run: fetch: ok
type Req = rec id int, reply chan int;
global requests chan Req = channel Req;
fn main = {
  let s = go serve;
  let a = go fetch 1;
  let b = go fetch 2;
  let x, y = await a, b;
  print "fetch: " (try x) " " (try y) "\n";
  close requests;
  try await s;
  print "fetch: ok\n";
  exit 0;
};
fn fetch id int -> int = { let ch = open id; try recv ch; };
fn open id int -> chan int = {
  let reply = channel int 1;
  try send requests Req { id, reply };
  reply;
};
fn serve = { for r in requests { try send r.reply (r.id * 100); }; };
