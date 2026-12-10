-- tests.llmprobe: a stand-in for the llm cell that checks init's wiring
-- of llm= (docs/llm_plan.md). It prints each struct llm_grant
-- (cell/llm.h) init sends on its boot Channel and holds its ends until the
-- instance halts: the GPU's, kind 2, and the model's, kind 3, and with
-- home= a client's, kind 1, Home's Channel, which the probe holds until
-- the next one replaces it and reads nothing from. It needs no model in
-- the store: it asks for none.
--   ./run.sh agent=1 incognito=1 home=0 gateway=1 source=2 gpu=3 fs=4 llm=5 \
--     _build/apps/home.g.bin _build/apps/gateway.bin _build/apps/source.bin \
--     _build/apps/gpu.bin _build/apps/fs.g.bin _build/tests/llmprobe.g.bin
--   _build/garden halt
-- run: llmprobe: grant 2, the GPU: tx and rx
-- run: llmprobe: grant 3, the model: tx and rx
-- run: llmprobe: grant 1, a client: tx and rx

type Grant = rec
  kind int,
  tx opt wchan arr byte,
  rx opt rchan arr byte,
  gputx opt wchan arr byte,
  gpurx opt rchan arr byte,
  asktx opt wchan arr byte,
  askrx opt rchan arr byte

-- The client's ends, held while the cell runs.
global clientout opt wchan arr byte

global clientin opt rchan arr byte

-- The GPU's and the model's ends, held while the cell runs.
global gpuout opt wchan arr byte

global gpuin opt rchan arr byte
global askout opt wchan arr byte
global askin opt rchan arr byte

fn main = {
  let _, boot = endpoint Grant
  for grant in boot {
    var g = grant
    var both = false
    if g.kind == 1 then if let tx = g.tx then if let rx = g.rx then {
      both = true
      clientout = Some tx
      clientin = Some rx
    }
    if g.kind == 2 then if let tx = g.gputx then if let rx = g.gpurx then {
      both = true
      gpuout = Some tx
      gpuin = Some rx
    }
    if g.kind == 3 then if let tx = g.asktx then if let rx = g.askrx then {
      both = true
      askout = Some tx
      askin = Some rx
    }
    print "llmprobe: grant " g.kind (if g.kind == 1 then ", a client: " else if g.kind == 2 then ", the GPU: " else if g.kind == 3 then ", the model: " else ", of no kind: ") (if both then "tx and rx\n" else "not both ends\n")
  }
}
