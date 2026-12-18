-- Set to the code hash of a separately prepared sys.llm.main.
const PROGRAM str = ""

-- The model is optional. Its program comes from the selected desktop,
-- its blob grants from the mounted filesystem at admission. Neither the
-- worker nor its GPU stream belongs to a particular Home.
type Service = rec
  worker opt cell,
  grants opt wchan llm.Grant,
  stream opt rchan std.wgpu.Grant,
  pending opt llm.Grant

fn start code str -> Service = {
  if code.len == 0 then return Service { }
  if home.look.ishex code then {
    let program = try decode prog rchan llm.Grant (home.look.unhex code)
    let tx, rx = channel llm.Grant 2
    if let worker = spawn prog program rx then return Service { worker = Some worker, grants = Some tx }
  }
  print "desktop: local model unavailable\n"
  Service { }
}

-- Give the display owner only its client and, once, the place for the
-- GPU relay to return a new stream. Keep the grant writer private.
fn offer s ref Service, link ref home.Model, first bool = {
  if s.worker then {
    let asks, input = channel std.scene.Msg 8
    let replies, output = channel std.scene.Msg 8
    link.tx = Some asks
    link.rx = Some output
    s.pending = Some llm.Grant { kind = llm.GRANT_CLIENT, tx = Some replies, rx = Some input }
    if first then {
      let issue, stream = channel std.wgpu.Grant 1
      link.issue = Some issue
      s.stream = Some stream
    }
  }
}

-- A display that holds the reply writer without using it must not
-- prevent confirmation. Only stream setup is timed, never model loading.
fn grantgpu tx wchan llm.Grant, stream rchan std.wgpu.Grant -> bool = {
  select {
    until (monotime () + 5sec) => return false
    recv stream result => if let message = result then {
      var g = message
      if g.reason == 0 then if let out = g.tx then if let input = g.rx then {
        return std.mailbox.post tx llm.Grant { kind = llm.GRANT_GPU, gputx = Some out, gpurx = Some input }
      }
    }
  }
  false
}

-- Only after init has connected this display can it vouch for a stream.
-- A refused grant closes the client and leaves the outside agent available.
fn connect s ref Service = {
  if let tx = s.grants then {
    if let stream = s.stream then if !grantgpu (clone tx) stream then {
      s.pending = None
      s.worker = None
      return
    }
    if let grant = s.pending then if std.mailbox.post tx grant then {
      s.grants = Some tx
      return
    }
    s.worker = None
  }
}
