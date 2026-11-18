-- A function named main is held to what a build of it refuses, beyond
-- what lang check dir a.main says.

fn declared -> int

fn main = {
  let x = declared ()
  exit x
}
