-- A program's way to one service that the access point reaches for the
-- signed-in account (sys.ap.service). Whoever grants the Channel of Open
-- picks the service. The program cannot name another.
type Door = enum#u32 Offline#0 | Opened#1 | Unavailable#2 | Denied#3 | Busy#4 | Unsupported#5 | Changed#6

-- account is the one that the access point admitted. tx and rx carry the
-- stream's bytes with no message boundaries. Dropping tx gives the
-- conversation up. rx closes when the reply has ended or the connection
-- was lost, which says nothing about work that the service had accepted.
type Conversation = rec
  door Door,
  account arr 16 byte,
  tx opt wchan arr byte,
  rx opt rchan arr byte

-- generation is the account's in this boot, from std.account.MEMBERS. The
-- answer is Changed once another account is current. An Open waits for the
-- conversation before it to end.
type Open = rec generation u64, reply wchan Conversation
