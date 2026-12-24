persist visits int

fn main ready wchan int = {
  visits = visits + 1
  commit visits
  print "system: before visit " visits "\n"
  try send ready visits
}
