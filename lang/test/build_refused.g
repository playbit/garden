-- expect: ok
-- run: refused 4096 9
-- memcreate and map are opt (lang.md 2, "The ABI, generated"): Bedrock's
-- refusal is None, which the program meets with if let or match, and try
-- is the fatal form. A size Bedrock refuses, then an object made, mapped and
-- written through the view that if let binds.
fn main = {
  match memcreate 4097 {
    Some _ => print "made\n"
    None => print "refused"
  }
  if let m = memcreate 4096 then {
    if let bytes = map m then {
      bytes[0] = 9
      print " " bytes.len " " bytes[0] "\n"
    } else {
      print " no window\n"
    }
  } else {
    print " no room\n"
  }
  exit 0
}
