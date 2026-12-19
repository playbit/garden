fn main = { exit 0 }
fn draw d cap Display = { let _ = std.display.present d 0 }
fn receive m cap Mailbox = { let _ = std.mailbox.packets m }
fn convert r rchan int = { let _ = std.replica.adapt r }
