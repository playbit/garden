fn main = exit shared.count
fn launch = shared.each {
  let bytes = arr 32 byte
  let p = try decode prog int (encode bytes)
  let w, _ = channel int
  let _ = spawn prog p w
}
