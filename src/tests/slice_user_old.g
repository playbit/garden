-- Run as slice_user's cell before and after the upgrade.
type User = rec name str, age int

persist user User
persist scores slice i32

fn main = {
  if user.age == 0 then {
    user.name = "Alexandra Richardson"
    user.age = 1
    var numbers = arr 5 i32
    numbers[4] = 123456
    scores = numbers
  } else {
    assert user.age == 2
    user.age = 3
  }
  commit user scores
}
