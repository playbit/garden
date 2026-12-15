persist visits int

fn main = {
  let report, _ = endpoint int
  visits = visits + 1
  commit visits
  var line = copy "offline: visit 0\n"
  line[15] = "0123456789"[visits]
  write line
  try send report 7
}
