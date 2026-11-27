persist count int in shared

fn reader out wchan int = {
  try send out count
  exit 0
}
