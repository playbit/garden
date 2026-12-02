-- Optional service grants queued by init for an ordinary program. Each
-- service can take its grant once, in either order.
fn envelope -> opt rchan T

global readboot bool

type Grants = rec
  reading opt rchan bool,
  waiters int,
  clip opt clipboard.Link,
  compartment opt clipboard.Link,
  sceneout opt wchan scene.Msg,
  scenein opt rchan scene.Msg

global grants Grants

-- Init queues the scene record and the indicated services before start.
-- A select still waits for its record if this coroutine was canceled.
fn read = {
  if readboot then return
  let state = ref grants
  if let waiting = state.reading then {
    state.reading = Some (clone waiting)
    state.waiters = state.waiters + 1
    select { recv waiting _ => { } }
    return
  }
  if let boot = envelope gateway.Boot then {
    let done, waiting = channel bool
    state.reading = Some waiting
    var left = 1
    while left > 0 {
      select {
        recv boot next => {
          var g = next
          assert g.kind == u32 sys.BootClient
          left = left - 1
          if g.flags == 0 then {
            left = g.code
            grants.sceneout = g.send
            grants.scenein = g.recv
          } else if let tx = g.gpusend then if let rx = g.gpurecv then {
            if g.flags == 0x80000000 then {
              grants.clip = Some clipboard.Link { tx, rx }
            } else if g.flags == 0x20000000 then grants.compartment = Some clipboard.Link { tx, rx }
          }
        }
      }
    }
    readboot = true
    state.reading = None
    while state.waiters > 0 { select { send done true => { state.waiters = state.waiters - 1 } } }
  } else readboot = true
}
