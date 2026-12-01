const RESIDENT int = 1
const MAPPED int = 2
const FENCE int = 3

global format int
global inspect int
global face arr 32 byte
global hits int
global misses int
global prepareticks int
global readticks int
global writeticks int
global writtendata int
global readbytes int
global uploadticks int
global fenceticks int
global uploaded int
global peak int
global temp int
global putpages int
global replaced int

fn finish elapsed int = {
  print "cache " hits " " misses " " (us prepareticks) " " (us readticks) " " (us writeticks) " " (us uploadticks) " " uploaded " " peak " " temp " " readbytes " " writtendata " " putpages " " (us elapsed) " " replaced " " sys.desktop.emoji.capacity "\n"
  if inspect == FENCE then print "waited for uploads " (us fenceticks) " us\n"
}
fn us t int -> int = t * 1000000 / cpuHz ()
