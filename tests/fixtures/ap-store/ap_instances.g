-- Keep the real account, Home, Source and KVR grants. The test controls
-- a retained upload independently of the selected-store owner.
fn main = {
  let _, input = endpoint sys.ap.Boot
  var boot = try recv input
  var compartment = try recv input
  ap_store_guest.withupload boot compartment input
}
