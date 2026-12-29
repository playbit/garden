-- The model is optional. Its program comes from the selected desktop,
-- its blob grants from the mounted filesystem at admission. Neither the
-- worker nor its GPU stream belongs to a particular Home.
type Service = rec
  worker opt cell,
  grants opt wchan llm.Grant,
  stream opt rchan std.wgpu.Grant,
  models opt wchan std.llm.Open,
  opens opt rchan std.llm.Open

fn start choice opt prog rchan llm.Grant -> Service = {
  if let program = choice then {
    let tx, rx = channel llm.Grant 1
    let models, opens = channel std.llm.Open 4
    if let worker = spawn prog program rx then return Service { worker = Some worker, grants = Some tx, models = Some models, opens = Some opens }
    print "desktop: local model unavailable\n"
  }
  Service { }
}

-- Give the display owner a clone of the writer that opens conversations
-- and, once, the place for the GPU relay to return a new stream. Keep the
-- grant writer private.
fn offer s ref Service, link ref home.Model, first bool = {
  if let models = s.models then {
    link.models = Some (clone models)
    s.models = Some models
    if first then {
      let issue, stream = channel std.wgpu.Grant 1
      link.issue = Some issue
      s.stream = Some stream
    }
  }
}

-- A display that holds the reply writer without using it must not
-- prevent confirmation. Only stream setup is timed, never model loading.
fn grant tx wchan llm.Grant, opens rchan std.llm.Open, stream rchan std.wgpu.Grant -> bool = {
  select {
    until (monotime () + 5sec) => return false
    recv stream result => if let message = result then {
      var g = message
      if g.reason == 0 then if let out = g.tx then if let input = g.rx then {
        return std.mailbox.post tx llm.Grant { opens = Some opens, gputx = Some out, gpurx = Some input }
      }
    }
  }
  false
}

-- Only after init has connected this display can it vouch for a stream.
-- The model gets its grant once. Without a stream it is stopped. Home
-- finds the Channel closed and leaves its threads to the outside agent.
fn connect s ref Service = {
  if let tx = s.grants then if let opens = s.opens then if let stream = s.stream then {
    if !grant tx opens stream then {
      s.models = None
      s.worker = None
    }
  }
}
