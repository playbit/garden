-- An inline slice, an out-of-line slice and a nested attachment.
type Route = rec label str, answer wchan int

type Note = rec route Route, body str

fn main note Note = {
  slice_msg.checktext note.route.label "ready"
  slice_msg.checktext note.body "a longer message for the receiver"
  try send note.route.answer 42
}
