-- What one recordread costs as an archive's index grows. The program owns
-- its archive as sys.fs does and has nothing else mapped. With last File ID
-- 101 it keeps its records in its default store, as a project in Home does.
--   python3 -B tests/record-lookup.py
const SAMPLES int = 64
const RECORDS int = 1024

fn us ticks int -> int = ticks * 1000000 / cpuHz ()

fn key kind int, i int -> std.fs.Digest = {
  var b = arr 16 byte
  store b 0 kind
  store b 8 i
  sha256 b
}

-- The records, or as many keys that name none.
fn lookups kind int, count int -> int = {
  var probe = arr 8 byte
  let start = cpuTicks ()
  for n in 0..SAMPLES {
    let i = n * count / SAMPLES
    let size = recordread (key kind i) 0 probe
    if kind == 0 then {
      assert size == 300 && load int probe 0 == i
    } else assert size == -66
  }
  us (cpuTicks () - start) / SAMPLES
}

fn main boot rchan sys.fs.Mount = {
  var m = try recv boot
  assert m.error == 0
  if m.last != 101 then {
    let storage = m.archive
    assert recordmount (try storage) == 0
  }
  var body = arr 300 byte
  var count = 0
  var probe = arr 8 byte
  if recordread (key 0 (RECORDS - 1)) 0 probe == 300 then {
    print "record_lookup: cold " RECORDS " records, absent " (lookups 1 RECORDS) " us, present " (lookups 0 RECORDS) " us\n"
  } else {
    var next = SAMPLES
    while count < RECORDS {
      let start = cpuTicks ()
      let first = count
      while count < next {
        store body 0 count
        assert recordstage body.len == 0 && recordwrite 0 body == 0 && recordpublish (key 0 count) > 0
        count = count + 1
      }
      let made = us (cpuTicks () - start) / (count - first)
      print "record_lookup: " count " records, publish " made " us, absent " (lookups 1 count) " us, present " (lookups 0 count) " us\n"
      next = next * 2
    }
    assert recordfinish "" > 0
  }
  print "record_lookup: done\n"
}
