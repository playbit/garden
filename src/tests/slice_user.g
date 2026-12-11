-- Reboot under the same cell path. Start with slice_user_old to exercise a
-- trailing string field and run the older program again to retain it.
type User = rec name str, age int, email str

persist user User
persist scores slice i32

fn main = {
  print "user " user.age ": " user.name ", email " user.email ", scores " scores.len "\n"
  if user.age == 0 then {
    user.name = "Alexandra Richardson"
    user.age = 1
    var numbers = arr 5 i32
    numbers[4] = 123456
    scores = numbers
  } else {
    if user.age == 1 then {
      assert user.name.len == 20 && user.email.len == 0
      assert scores.len == 5 && scores[4] == 123456
      var numbers = arr 6 i32
      numbers[5] = 654321
      scores = numbers
      user.name = "Alexandra Richardson de Oliveira"
      user.email = "alexandra@example.org"
      user.age = 2
    } else {
      assert user.name.len == 32 && user.email.len == 21
      assert scores.len == 6 && scores[5] == 654321
      return
    }
  }
  commit user scores
}
