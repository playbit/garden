-- Take init's optional service-grant reader once. A later call returns
-- None. The standard openers share one read and take grants in either order.
fn envelope -> opt rchan T

-- struct program_grants in apps/init.c, writer then reader for each link.
type Grants = rec
  sceneout opt wchan scene.Msg,
  scenein opt rchan scene.Msg,
  clipout opt wchan arr byte,
  clipin opt rchan arr byte,
  vaultout opt wchan arr byte,
  vaultin opt rchan arr byte

type State = rec reading opt rchan bool, grants Grants

global state State

-- A single-case select can park even for a queued message. It keeps
-- waiting after cancellation. Close done only after publishing all grants.
fn read = {
  let s = ref state
  if let waiting = s.reading then {
    s.reading = Some (clone waiting)
    select { recv waiting _ => { } }
  } else if let boot = envelope Grants then {
    let done, waiting = channel bool
    s.reading = Some waiting
    select { recv boot message => s.grants = try message }
    s.reading = None
    drop done
  }
}
