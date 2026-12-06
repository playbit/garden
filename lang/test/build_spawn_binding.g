-- expect: ok
-- build: E030 main:1 Persistent chess needs shared
-- build: E030 main:2 Persistent chess writes shared
persist count int in shared
fn read -> int = count
fn save = { commit count }
fn reader = { print (read ()) }
fn writer = { save () }
fn main = {
  let _ = try spawn cell reader "chess"
  let _ = try spawn cell writer "chess" in shared
}
