-- tests.panic: a message, then a panic: the run ends with a fault record
-- whose ELR is the panic, after the message (docs/lang_plan.md A4).
-- run: panic: about to panic
-- run: panic: the message
-- run: bedrock: cell 0: fault: BRK instruction, with elr inside main

fn main = {
  write "panic: about to panic\n"
  panic "panic: the message\n"
}
