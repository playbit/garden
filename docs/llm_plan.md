# A G model in Garden

Garden Home answers a thread with a model that writes G. The model runs
in a system cell, `llm`, which serves text generation to clients. Home
runs one coroutine per thread. Each coroutine holds that thread's
conversation, asks the cell over a Channel, and puts the G it gets back
into the thread's session. [Section 6](#6-any-program-can-use-a-model)
plans the same for every program. The end state is entirely inside Garden: the
engine in G and WGSL through `std.wgpu`, and the weights an immutable blob
in the store, which other instances fetch by its hash.

The engine runs in the cell (section 4): `sys.llm` renders a
conversation into tokens, runs `q4`'s engine (`tools/qwen4`) on the GPU
through `std.wgpu`, and reads the weights from the model's blob, a blob
constant that init grants at the cell's start and the cell maps at its
first read. A first round
bridged the cell over a console port of its own to
`q4 serve` on the Mac, under `garden agent` (steps 2 and 4), so that Home,
the cell's records and the coroutines were built and tried for real
first; step 12 removed the bridge.

```mermaid
flowchart LR
  subgraph home["Home"]
    C1["a coroutine per thread<br/>its conversation"]
  end
  L["llm cell (sys.llm)<br/>template, tokenizer, engine"]
  C1 -- "Open, Say…, Go" --> L
  L -- "Loading or Waiting, Piece…, Done" --> C1
  F["sys.fs<br/>the model's public blob"] -- "MODEL, a blob constant,<br/>mapped at its first read" --> L
  L -- "std.wgpu: qwen4.wgsl" --> G["gpu cell"] --> V["vzrun's Dawn"]
  C1 -- "put complete definitions as pieces arrive<br/>check each block, commit the checked turn" --> GW["gateway and source cell"]
```

## 1) The records

[std.llm](../src/std/llm.g) defines them. Home opens a conversation on the
Channel it was given, and the conversation is a pair of Channels of its
own ([section 6](#a-conversation-is-a-pair-of-channels)). Home sends each
message as Says of 3,900 bytes at most, then a Go. The answer comes as
Pieces while tokens are decoded, then a Done with a status and token
counts. Until the model is loaded a Go is answered Loading, which Home
shows. Discarding an active thread drops its conversation.

- **Init and the desktop's supervisor give the cell one grant**
  ([cell/llm.h](../cell/llm.h)): the reader of the Channel that
  conversations are opened on, and its Channel to the gpu cell. They keep
  the writer and give each new Home a clone.
- **The model is a blob constant**, `sys.llm.MODEL`, named by its Blob
  ID. The blob is the GGUF put as a public blob with `garden blob put`,
  so that its ID depends only on the bytes:
  `54fYw8DMqkmLPUnQJDFWVdVVHTcdmhk1Myu81Kh6cn6K`, in hex
  `3c5f1453c832a554853c05a114343d10571b7835009f9929d9ddf614743b05d0`.
  Init grants it at the cell's start as any program's blob constant, the
  cell maps its 33.5 GB at its first read of it, and reads the header and
  the weights where they lie, each 2 MiB block loaded from the store and
  checked at its first read
  ([mapping a whole body](file_system.md#mapping-a-whole-body); a byte of
  each page of it takes 25 to 27 s, [measured](measurements/blob-33g.md)).
  A store without the blob starts no llm cell: the role is gone, and the
  outside agent answers Home's threads.
  [Two hosted readers](machines_plan.md#sharing-large-public-inputs) each
  boot a clone of a store that holds just this blob, and share its disk
  bytes. The program's blob constant and grant stay as they are.
- **A conversation is text, never tokens.** `sys.llm.chat` renders the
  template's control tokens by id and tokenizes a message's text with
  control tokens off. A person's `<|im_end|>` stays text.

Home asks for short fenced blocks starting at the left margin. A new declaration or closing fence
delimits the preceding definition, even when a token splits the fence.
Home submits the completed block together so its local names resolve the same
way at every delivery speed. It holds a suffix containing a free heading until
that put so the heading appears once in source order. When a put fails
or a closed block fails its check, Home drops the conversation,
then opens another with the compiler's diagnostic. Repairs update
the draft in place. If repair stops, definitions accepted by the graph
remain in the session. A draft open with edits before the turn is left
uncommitted for its owner. Home compares the draft's complete tree with its base commit,
including free headings, and leaves pending merges to their owner. A turn that
ends with the two equal drops the session, and the next opens it again. Each put,
check, commit and abort identifies the expected ref, base commit and draft tree.
Home reads all three from one session snapshot. A concurrent edit, abort
or rebind that changes the expected state stops the turn. Fenced
examples in lists and quotes and fences tagged with another language stay in chat.
Outside an explicit G block, Home looks for a named declaration before editing.
At the reply limit, Home checks the complete prefix and tells the person
if only that prefix was committed.

The engine accepts 1,048,576 tokens across prompt and reply. On context
exhaustion, Done reports a saturated prompt count of 1,048,576 and the
diagnostic identifies it as a lower bound. The reply
budget is 8,192 tokens. Each attention layer binds its own KV history and
pooled index keys, sized for the prompt and requested reply in multiples
of a prefill chunk. At full capacity KV takes 20 GiB and pooled keys
take 1.25 GiB in addition to the weights. QSA scores all visible pools
in tiles, keeping the best 512 across tiles. Long prompts use fewer
queries per submission to bound the work given to the GPU at once. The engine
keeps this GPU history for the conversation's next answer and releases it when
that conversation is dropped or another is read. A dropped conversation gives
its place back at once, and the engine stops at its next chunk or token.
A program that keeps its conversation and takes nothing for 30 s loses
it, so that it cannot hold up the others.
The tokenizer scans UTF-8 by byte offset and refuses a single pre-tokenization word over 256 KiB to bound its merge scratch.

## 2) Steps

Each step builds and runs before the next. Commit per step.

| Step | What | State |
|---|---|---|
| 1 | `q4 serve` chat, streamed | Done (72b80ac3, af8f3977). The tokens match serve.py's rendering on three conversations, and the streamed pieces match `gen`'s text. The chat request went in step 12. |
| 2 | The llm port and role | Done (fde658b0 to 7ca90343). sv opens console port 6 and gives it to init as `SYS_BOOT_LLM`; init starts `llm=`, grants it the port and Home's Channel and grants Home its end (`SYS_BOOT_CLIENT_LLM`); vzrun bridges the port to `<name>.llm.sock`. `tests.llm_probe` checks the wiring ([recipe](running.md)). Not run: the grant after Home restarts. The port went in step 12; the role stays. |
| 3 | `sys.llm` and `std.llm` | Done (94b188b9). |
| 4 | The engine under `garden agent` | Done (383837bb). A stand-in cell on the socket was answered: garbage skipped, an unknown model NoEngine, a bad record Failed, an 8 KB conversation in three records. It went in step 12. |
| 5 | Home's coroutines | Done (`sys.home.llm`). |
| 6 | Try it | Done on an M5 Max through the bridge (below). |

### Trying it

For the [installed desktop](running.md#an-optional-model-on-the-installed-desktop),
prepare the model separately. The G supervisor keeps the model running
when it replaces Home and gives the new one a clone of the model's writer.

`./run.sh` starts the llm cell beside Home. On a store without the
model's public blob init starts none, and the agent service answers
Home's threads. So put the model once into the store `./run.sh` boots,
and boot again, since init starts the cell at boot. The cell loads the
model in 25 to 45 s; an answer waits for it.

```sh
./run.sh
_build/garden src import src
_build/garden blob put <the model's GGUF>
_build/garden halt
./run.sh
```

Use `qwen4-g-v8b-Q4_K_M-gi-t4-00001-of-00001.gguf`
(33,518,134,848 bytes, SHA-256
`39d58873891385c244be76ecc46e506301a753d286e00bd4e33656c2e81f254c`).
The GGUF digest and the Blob ID above differ because the ID hashes the
blob descriptor. A store with only v6 needs this put and a reboot to
run v8b. Home uses its usual prompt without extra language guidance.

Select a namespace in Home and write a request. Through the bridge, on
`q4 serve` on the M5 Max (step 6), with a namespace `demo.math` of
`larger` and `smaller`, four requests in one thread went as follows; the
cell's engine has not run them yet:

| Request | Answer | Time |
|---|---|---|
| add a function clamp that limits x to the range lo to hi | `smaller hi (larger x lo)`: checks, committed | 266 tokens read in 0.52 s, 35 written in 0.35 s, after q4's start of 3 s |
| add twice that calls the function doubleit on x two times | `doubleit` and `twice`: checks, committed | 407 read in 0.68 s, 40 written in 0.40 s |
| add parse that turns a str of decimal digits into an int | a loop over the bytes: checks, committed | 612 read in 0.83 s, 72 written in 0.73 s |
| add area that returns the area of a std.geometry.rect | does not parse; the repair gave the same answer, so the turn ended and the session was put back | two asks, 1.6 s each |

## 3) Debts

- **The engine keeps its deadline between steps.** `sys.llm` was written
  when a cell had no timer, so it reads the clock between decoded tokens.
  It ends an answer Failed after 15 minutes of reply generation. Prefill can
  take longer. An answer waits with no deadline while the model loads and while
  those before it run, and a GPU step that never returns ends nothing.
  A `select` can now wait [until a deadline](lang.md#timers).
- **The n-gram table on the GPU.** All 33.5 GB is resident while the
  model is loaded, where q4 touches only the table's rows it reads. A
  second model, `q4`'s or another instance's, does not fit beside it.
- **A slow sys.fs at boot leaves the role gone.** Init asks sys.fs for
  the model's blob at the cell's start, as for any program's store blob,
  and waits 10 s for the answer (`apps/init.c`, `await_service`). A
  sys.fs that has not answered by then, or is restarting, refuses the
  start, and the role is gone until the next boot, as on a store without
  the model. It answered in time in every boot of step 15.
- **One answer at a time.** The engine makes the answers in turn, and
  keeps the state of one conversation ([A kept state](#the-queue)).
  Home's follow-up re-reads its thread, since the source in its prompt
  is new each turn. So does the repair of an answer that Home stopped
  midway: the kept state has tokens past what Home took, and recurrent
  layers cannot go back.
- **An idle conversation holds its GPU history** until its program drops it
  or another conversation is read: 21.25 KiB a position with room for the
  reply, so 21 GiB at the longest context.
- **One conversation at a time in Home**, with 64 KiB of answer and 32 KiB
  of earlier tries: Home's share of memory was 212 MiB on a 2 GiB machine
  when this was decided, an eighth of it, and had little room. Its static
  data grown by 200 KB ended it at its first clicks ("sv has no RAM" for
  a stack page), so the slot sends a put from the answer where it is, and
  copies nothing to a stack. A share is a half of the machine now, about
  880 MiB, and one conversation at a time has not been weighed again. Why
  Home holds so much is a question of its own.
- **A thread's message past 3,944 bytes cannot be read by the outside
  agent** (THREAD_READ holds one message), so a long answer of the G
  model's is Home's alone.
- **No choice of agent per thread.** With a model Channel Home answers every
  thread with the model; without it the outside agent answers as before,
  and so it does after the llm cell ends. Init starts no llm cell on a
  store without the model's blob, and the cell ends when the model does
  not load, so either leaves the threads to the outside agent until the
  next boot.
- **Home learns late that the model has gone.** It holds only a writer, so
  an idle Home finds the Channel closed at its next request. It then
  leaves that request, and those after it, to the outside agent.
- **A thread past the model's limits stays failed.** Home sends a
  thread's whole conversation at each turn, so one past 8,192 messages,
  8 MiB of text or the context's 1,048,576 tokens is answered Failed at every turn,
  and the outside agent does not take it while the model answers.
- **Repairs are as good as the model's.** Greedy decoding gives the same
  answer to the same conversation, so each repair carries every answer
  tried and its compiler lines, and an answer given twice ends the turn.

## 4) The engine in Garden

The engine in the llm cell, in G and WGSL, its weights in Garden's
storage. Home and `std.llm`'s calls stayed as they were; the cell runs
the asks itself instead of passing them to the port, and the port went,
with what of the records only the Mac read (step 12).

```mermaid
flowchart LR
  H["Home's coroutines"] -- "Say, Go / Piece, Done" --> L["llm cell<br/>tokenizer, template, op graph"]
  F["sys.fs<br/>the model's public blob"] -- "MODEL's Space, at the cell's start<br/>(init's SHARE_GRANT)" --> L
  L -- "a 2 MiB block of MODEL<br/>at its first read" --> S["Bedrock<br/>the store's blocks"]
  L -- "std.wgpu: buffers, qwen4.wgsl, dispatches" --> G["gpu cell"] --> V["vzrun's Dawn"]
```

| Step | What | Acceptance |
|---|---|---|
| 7 | A deadline and a large ceiling | Done. The engine keeps them where it runs, having been written when a cell had no timer: on the Mac `garden agent` ends an engine that does not start in 5 minutes, says nothing for 2 while it serves, or takes past 15 for an ask, and answers Failed with which (tried with a q4 that never answers, `GARDEN_LLM_LIMITS`); in the cell the engine will check the clock between tokens. Home turns the end of its Channel to the llm cell into Failed for what waits (not run: init does not stop a role's cell). An answer may be 8,192 tokens and 64 KiB, and a put 64 KiB: the gateway assembles a record of Home's over several messages (tried with the first message cut to 512 bytes, a 1.4 KB put over two). |
| 8 | The device | Done. `wgpu.adapter.requestdevicewith` asks for the adapter's limits and `subgroups`; on the M5 Max a buffer and a binding may be 4 GiB less a byte. `tests.wgpu_limits` binds 1 GiB, fills it with `writebuffer` at 4.4 GiB/s and sums it with `subgroupAdd`, right. The request's bytes are Dawn's own client's. |
| 9 | The weights in the store | Done. The store's volume grows as it fills (docs/store.md, "The device"), and the model is a public blob in it (step 14); its first put sealed it with zero times through a put of the agent port's own, at 59 MB/s. |
| 10 | The tokenizer in G | Done. `sys.llm.tok` reads the vocabulary and merges from the blob's GGUF (71 ms) and gives q4's ids on 52 texts of G, prose, five scripts, emoji, whitespace and control-token names, with control tokens off and on, at about 3.5 million tokens a second; `sys.llm.chat` renders a conversation as q4's chat does. Its tables are 10.35 MiB. `tests.llm_tok`'s corpus is a system asset, 49 KB in every image, so the test boots without a source cell. |
| 11 | The engine in G | Done on an M5 Max. Home's requests of step 6 and two more, in one thread on a store with both the source graph and the model's blob, took 8 to 9 s each from the first key to the committed answer, and the answers are the bridge's where the conversation is the same (clamp, sumto, parse, and area, which does not parse and is put back). Init grants the llm cell the gpu cell and a session of the blob it names (`cell/llm.h`); `sys.llm.engine` and `sys.llm.ops` are q4's engine without subgroup matrices, its op list hashing the same as q4's (`Q4_OPS`). The load: 26 s for sys.fs's check of the blob, 60 s to upload 33 GB from it (550 MB/s, the blob's reads), 1.5 s for the pipelines. `tests.llm_engine`'s three prompts (89, 1,022 and 2,830 tokens) give q4's 64 greedy ids; `tests.llm_ask`'s three asks, run by `sys.llm` in turn, give `q4 serve`'s text, counts and status. Decode 106 tokens a second at 89 tokens of context (q4 104), 86 at 2,724 (q4 84); prefill 573 a second for 1,022 tokens (q4 515), 504 for 2,724 (q4 515). [Recipes](running.md#a-models-gguf-in-a-store) |
| 12 | The port goes | Done. Gone with their docs: console port 6 and `SYS_BOOT_LLM`, whose 4 MiB output ring leaves sv's .bss (101,892,309 to 97,693,893 bytes), with `CAP_AHEAD_MAX` back to 5 and sv's refusal of `fspayload=` beside `llm=`, which only the port's boot message needed; the port's grant (the grants are CLIENT 1, GPU 2 and MODEL 3), an ASK's model and `NoEngine` (`Busy` is 3); vzrun's `llm=<socket>`, `garden boot`'s `<name>.llm.sock` and run.sh's; garden agent's `llm.swift` with `GARDEN_LLM` and `GARDEN_LLM_LIMITS`; and `q4 serve`'s chat request. `llm=` stays a role word. `tests.llm_probe` prints the three grants beside Home with no model in the store; `tests.llm_ask`'s three asks give step 11's text, counts and statuses. |
| 13 | On main again | Done. Rebased on main after #107 to #112: the shader and the tests' data are blob constants in the image's catalog, init's sessions are `fs_session(root, blob)` (pinned to a blob, or the source cell's with none), and `TIMELESS` stays without the save pins. A pinned session no longer checks the whole blob before its first range (#108), so the model loads in 33 to 34 s at 970 to 1,023 MB/s. `tests.llm_gguf` and `tests.llm_tok` give q4's lines, `tests.llm_engine` q4's ids, `tests.llm_ask` five answers, each once, two of them to asks asked again before and after their Go, and Home answers a request in `std.math` with a `clamp` that checks and is committed. |
| 14 | A public blob | Done. Merged main after #128, which puts and reads a public blob a piece at a time: `garden blob put` put the model in a new 64 GiB store in 285 s, about 116 MB/s, with the Blob ID the zero-time seal had, and `garden fs put`, `std.fs.TIMELESS`, the agent port's file records and the gateway's filesystem root (`SYS_BOOT_FS`) are deleted. The cell names the blob in base58 (`std.base58.decode32`). On that store `tests.llm_gguf` and `tests.llm_tok` give the Mac's lines, `tests.llm_engine` q4's ids and `tests.llm_ask` its answers, and Home answers two requests in one thread, each checked and committed. The load took 39 to 49 s on the new store and 45 s on the old one in the same hour, with the Mac busier than at step 13. |
| 15 | The model a blob constant | Done. `sys.llm.MODEL` became a blob constant: the cell maps its 33.5 GB (#132, #138), and `sys.llm.gguf`, `sys.llm.tok` and `sys.llm.engine` read the header, the vocabulary and the weights where they lie. Gone with their docs: the model's grant (`LLM_GRANT_MODEL`, `struct llm_model_ask` and `struct llm_model`; `struct llm_grant` is 72 bytes), init's `llm_model` and the session of `sys.fs` it gave, `prepare`, `sys.llm.blob` and `std.base58.decode32`. A store without the blob refuses the llm cell at launch, and init, which ended the run when sv refused the role, leaves it gone: Home starts with no Channel to it and its threads wait for the outside agent. `tests.llm_gguf` and `tests.llm_tok` give the Mac's lines in about a second of the cell's time where the session took 28 to 30 s, `tests.llm_engine` q4's ids and `tests.llm_ask` its answers, and Home answers a request in `std.math` with a `clamp` that checks and is committed. `tests.llm_engine` loads the model in 27 to 33 s, where `main` took 46 to 62 s booted in turn, with 551,000 fewer exits, and in 25 to 27 s once rebased onto #138 and #143 ([measurement](measurements/llm-model-mapped.md)). |
| 16 | By default | Done. `./run.sh` starts `fs=` and `llm=` with Home, so Home's threads go to the G model on a store that holds it, and to the agent service on one that does not. |

What is not decided yet:

- **Subgroup matrices.** Prefill on them needs Dawn's `allow_unsafe_apis`
  on vzrun's instance, Rasmus's to allow. Without them prefill runs on
  the plain kernels, about half as fast.

## 5) Graph tokens (design, not built)

Home currently recognizes fenced G blocks and streams their complete
definitions into the source graph. Qwen's vocabulary has room for something better.

- Ids 248044 to 248076 are control tokens: the template's
  `<|im_start|>` 248045 and `<|im_end|>` 248046, and the base model's
  tool use, `<tool_call>` 248058 to `</tool_call>` 248059 and
  `<tool_response>` 248066 to `</tool_response>` 248067.
- After them come 243 unused `[PAD…]` ids of type 5, whose rows were
  never trained.

Renaming five of the unused ids, made control tokens, gives the model a
way to act on the graph while it writes:

| Token | Meaning |
|---|---|
| `<|g_put|>` namespace `\n` definitions `<|g_end|>` | put these definitions into the session, in this namespace |
| `<|g_show|>` name `<|g_end|>` | read a definition, its comment and the signatures it refers to |
| `<|g_check|>` | check the session; generation pauses here |
| `<|g_result|>` text `<|g_end|>` | written by the cell, never sampled: the answer to a show or a check |

```mermaid
sequenceDiagram
  participant H as Home's coroutine
  participant L as llm cell
  H->>L: the conversation, Go
  L-->>H: Piece "I added a clamp."
  L-->>H: PUT rsms.pong, the definition
  Note over H: source put into the session
  L-->>H: PAUSE check
  Note over H: source check
  H->>L: RESUME, the compiler's lines
  Note over L: prefills only the result#59; the state is kept
  L-->>H: PUT rsms.pong, the fixed definition
  L-->>H: Done stop
```

What it buys:

- **No parsing of model text.** A fence in a comment or a string cannot
  end a definition early.
- **A person's text cannot write to the graph.** The engine tokenizes
  message text with control tokens off, so `<|g_put|>` typed in a thread
  stays text. Only ids the model sampled are acted on.
- **Repairs without starting over.** At `<|g_check|>` the cell stops, the
  coroutine checks, and the engine prefills only the result on the kept
  state, where the repair of a stopped answer now re-reads the whole
  conversation. The model has
  recurrent layers, so a kept state continues only the whole sequence,
  which is exactly this case.
- **Context on demand.** With `<|g_show|>` the model asks for the
  definitions it needs, instead of Home guessing them.
- **Work shown as it grows.** Each `<|g_end|>` of a put is a whole
  definition, which Home puts and shows at once.

Training needs the new rows: PEFT's `trainable_token_indices` for the
five ids in the embedding and the head, beside the LoRA.

- **The data:** today's answers rewritten from fences into puts, plus
  repair traces (a check, its result and the fix) from compiler runs on
  training tasks. The 42 Fable tasks stay out of it, as they do now.
- **A cheaper alternative** reuses the trained `<tool_call>` pair with a G
  body. It needs no new rows, but in the base model that pair means JSON
  tool calls.
- **Until such a model exists**, the coroutine reads the fence, and
  records for PUT, PAUSE and RESUME join `std.llm` with their first
  caller.

## 6) Any program can use a model

Home and the text editor use the llm cell. This section opens models to
every G program and lets the model run in this instance, on another of
the person's machines, at Playbit or at a vendor. The interface is
`std.llm`. **Decided** marks what is settled. The steps say what is built.
The rest is a proposal.

**A program is given a Channel to a model.** It names no vendor, holds no
key and cannot tell where the model runs. What answers is a program too,
and whoever starts the asking program chooses it.

For example, I select a paragraph in the text editor and ask for a
shorter one. Home opened the editor and gave it a writer to the model.
The editor opens a conversation, sends the paragraph and shows the
answer as it arrives. It works the same whether the model is on this Mac
or a hosted one.

```mermaid
flowchart LR
  E["text editor"] -- "Open: a conversation's<br/>two Channel ends" --> Q
  H["Home"] -- "Open" --> Q
  subgraph L["a model program"]
    Q["conversations<br/>run in the order of their Go"] --> R["engine or adapter"]
  end
  E -- "Say, Go" --> Q
  Q -- "Loading, Waiting, Piece, Done" --> E
```

### Models and project agents

The editor can ask a model to rewrite a selection through `std.llm`.
A [project conversation](home.md#people-and-agents) can also use a coding
agent that runs its own turn loop and calls the granted tools. Today's
Claude Code service and the [proposed Codex adapter](m6.md#concurrent-project-conversations)
can operate while steps 19–22 remain open. Keep project history, role,
access, review and test policy outside the model protocol. A future G
agent can use a model Channel and the same project operations. Its
concurrency need not match the queue of any one inference engine.

### A conversation is a pair of Channels

[std.llm](../src/std/llm.g) has the records. A program uses them so:

```g
fn rewrite models wchan std.llm.Open, passage str = {
  use std.llm
  var chat = try llm.open models
  try llm.say (ref chat) llm.User passage
  try llm.answer (ref chat) 512
  for event in chat.events {
    match event {
      llm.Loading => print "loading the model\n"
      llm.Waiting ahead => print ahead " ahead\n"
      llm.Piece text => print text
      llm.Done _ _ _ _ => break
    }
  }
}
```

- **The only grant is a `wchan Open`.** It takes one attachment slot, and
  its holder can clone it for a program it starts.
- **Dropping the `Chat` cancels.** The model program is receiving on
  `turns`, so it hears the close even while it queues or prefills. A
  dropped event reader alone would go unnoticed until its next send
  ([closing](mailbox.md)). Abandoned pieces go with their Channel, so
  records need no ask id, CANCEL or Busy.
- **A conversation only grows.** After a Done the program can send more
  turns and another Go. It cannot edit what was said. To try again from
  an earlier point it opens another conversation. Only the newest turn
  is then new to the model, which is what a kept engine state and a
  vendor's prompt cache both need.
- **A system message comes first, if at all, and the last message before a
  Go is the user's.** Claude takes no other conversation, so the local
  model refuses them too and a program does not come to depend on more.
- **Every Go gets one Done, or the Channel closes.** `Failed` ends the
  conversation. The program keeps its own transcript, and replays it into
  a new conversation when the model program restarts.
- **Messages have a fixed size and hold no Memory**, so they can cross
  [a link](concurrency.md#61-channels-between-machines). A Piece is small
  (`PIECE_MAX` 240 bytes) because all the Channel buffers of a cell share
  64 KiB.

Tools and images join the records with their first caller. A tool call is
an Event and its result a Turn. The program runs the tool with its own
grants, so a model never holds authority. The
[graph tokens](#5-graph-tokens-design-not-built) would use the same two
records instead of PUT, PAUSE and RESUME.

A conversation with two calls was written out in these records and in the
Messages API to see whether tools change what step 17 fixes. They add to
it and change nothing:

| Program and model | Messages API |
|---|---|
| `Say System`, then `Tool` for each tool | `system`, `tools` |
| `Say User` "Which is warmer, Oslo or Rome?", `Go` | a user message, the request |
| `Call 1` weather Oslo, `Call 2` weather Rome, `Done Calls` | thinking, two `tool_use`, `stop_reason: "tool_use"` |
| `Result 1` 4 °C, `Result 2` 14 °C, `Go` | one user message with both `tool_result`, the request |
| `Piece` "Rome.", `Done Stop` | text, `stop_reason: "end_turn"` |

- **The program runs a call after its Done.** An answer that reaches its
  token limit or is refused can leave a call cut short.
- **The adapter gathers the results.** All results of one answer go back
  in one message, so a Go with a result missing is `Failed`.
- **Tools are said before the first Go and stay.** A changed list breaks
  the check on earlier thinking and the prompt cache.
- **A transcript replays without thinking.** The API takes a conversation
  with [all its thinking blocks left out](https://platform.claude.com/docs/en/build-with-claude/thinking/reference/tool-use),
  and Claude then loses that reasoning. A replay sends its text and calls
  back as turns.

### A model is a program

`sys.llm` holds its template, tokenizer and engine as source and its
weights as a blob constant. Its source hash therefore names all of them,
where a hash of the weights leaves out how to run them. To use a model
from a hash is to start the program with that source hash
([Sharing a program](sharing.md)). A second family, such as Glimmer, is a
second program. Garden needs no model registry or format of its own.

| Program | Answers with | Needs |
|---|---|---|
| `sys.llm` | The engine in this instance | A GPU stream and the weights |
| The same program on my other Mac | That Mac's engine, through a link | The [machines plan](machines_plan.md#placing-workers-from-g), step 4 |
| `sys.llm.hosted` | A model Playbit runs | The AP and a signed-in account |
| `sys.llm.claude` | Claude, with the person's API key | A path to the vendor |

Models that make images or hear speech have other inputs, progress and
results. Each gets a protocol of its own beside `std.llm` when it has a
caller. A workflow of several models is a G program that calls them.

### Who chooses

**Decided: the person chooses, through the program that hands out the
Channel.** The desktop's source already names its optional local model
([`sys.garden.model`](../src/sys/garden.g)), and a hosted one is chosen
in the same place. The choice decides who reads the text and who pays, so
the asking program should not make it silently. The desktop shows where a
model runs before text first leaves the person's machines.

The cost is that an author does not know which model answers. A program
that depends on one can start that model program itself, if it is given
the GPU. When two providers exist, Open can also state what a program
requires, such as tools or staying on my machines, and a provider that
cannot comply refuses the conversation.

### The queue

There is one queue per engine, because the GPU's memory is what runs out.
A machine with two engines has two, and a hosted model queues where it
runs.

- Each conversation has at most one answer running or waiting. They run
  in the order of their Go, and `Waiting` says how many are ahead.
- A program that takes no event for 30 s while the engine writes to it
  loses its conversation. Until then the others wait. In the
  [test experiment](native_compiler_plan.md#shortening-the-development-cycle),
  supply a shorter duration only to the mock provider. Check that the
  next conversation waits, then advances through the same timeout path.
- `sys.llm` holds four open conversations and refuses a fifth with
  `Failed`. One that failed counts until its program drops it. An idle conversation holds a place, so a program
  drops one it is done with.
- **Debt:** fairness is per conversation, so a program that opens several
  gets several places. Clones of one writer look alike to the model
  program. A budget or a share for each program needs a Channel for each
  (step 21).
- By need: interactive work ahead of batch work, several answers in one
  GPU step, and swapping models. The 33.5 GB model loads in 25 to 33 s,
  so swapping must group work by model.

**A kept state** saves the most in a long conversation. The last
conversation's history stays on the GPU, and its next Go prefills only
the new turns. Each Go makes the whole conversation tokens again and
compares them with those the state is of. The state goes on only when it
is the start of them, so it is a cache: what the model reads depends on
the conversation alone. An answer's text can make other tokens than the
model chose, and then the conversation is read whole. In 24 further turns
of 12 conversations it never did.

```mermaid
sequenceDiagram
  participant P as Program
  participant L as sys.llm
  participant G as GPU
  P->>L: Say a 2,724-token conversation, Go
  L->>G: read 2,724 tokens
  G-->>P: a 47-token answer
  Note over G: keeps 2,771 tokens
  P->>L: Say one more message, Go
  L->>L: 2,797 tokens, the first 2,771 as kept
  L->>G: read 26 tokens
  G-->>P: the next answer
```

The same ids read in other chunks are summed in another order, so a
close choice later in an answer can be another one. That holds for any
two ways to cut a prompt, with or without a kept state.

### Playbit's hosted models

**Decided: sell the G model first**, before any frontier model. People
whose machine cannot hold 33.5 GB, and everyone running Garden in a
[browser tab](web.md), have no local one. An author needs no server or
key, since use is billed to the account of the person running the
program.

```mermaid
flowchart LR
  P["any program"] -- "Open" --> C["sys.llm.hosted"]
  C -- "a stream per conversation,<br/>on the account's session" --> A["Garden AP<br/>admits, meters, limits"]
  A --> M["the model on a rented GPU"]
```

- A conversation is one bidirectional stream of the
  [AP session](../ap/protocol.md), as a topic or an upload is. Ending the
  stream drops the conversation. The session has already proved the
  account.
- The AP counts tokens by account and refuses past a limit the person
  set. The count is the server's. The desktop shows it.
- **The server reads the text.** Frames between a person's own instances
  are sealed from the relay, and these cannot be. Say so where the person
  chooses, with how long text is kept.
- Before a price: cost per million tokens at real load, and the time from
  no running GPU to the first token with weights this large.

### Claude and other vendors

**Decided: the person's own API key, held on the Mac.** A Mac helper
makes the HTTPS request and `sys.llm.claude` reaches it over a port, as
the first round reached `q4 serve`. No cell holds the key.

- **Garden cannot call the API itself.** Its network path is QUIC, and
  [std.http3](../src/std/http3.g) makes anonymous GETs only. On
  2026-12-27 `api.anthropic.com` answered one request over HTTP/2 and
  advertised no HTTP/3.
- **A Claude subscription is not a route for programs.** Anthropic does
  not let a third-party product send requests through subscription
  credentials for its users
  ([terms](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use)).
  Check how these terms apply to [`garden agent`](m6.md#7-garden-on-the-mac),
  which runs the person's own Claude Code.
- **Resale needs an agreement.** The same page bars reselling usage of
  Claude Code. The API's commercial terms have not been read for this
  plan.
- **The adapter keeps what only Claude understands.** Claude's thinking
  blocks go back unchanged with later turns, and the adapter holds them
  while the conversation is open.
- A refusal by the vendor is a `Failed` that says so.

### Steps

Each step builds and runs before the next.

| Step | What | Acceptance |
|---|---|---|
| 17 | Conversations in `std.llm` | Done. `sys.llm` serves `Open`, and Home uses it. Init and the desktop's supervisor make the Channel once and clone its writer for each new Home. GLM1's records are gone, and `cell/llm.h` keeps init's grant. On the v6 weights `tests.llm_ask` gives the text, counts and statuses it gave before, a second turn reads the first answer, and after a conversation dropped while it is read or answered the next one's text comes in under 0.3 s on an M5 Max. `tests.llm_talk` covers the queue without a model. Home shows the load, repairs, follows up and discards with `tests.home_stream`. Not run: the v8b weights. |
| 18 | A second program | Done. The text editor [rewrites a selection](../src/sys/text_editor/rewrite.g). Home sends it the writer in [`text_editor.Ask`](../src/sys/text_editor.g), since its `Open` already uses all eight attachments. `tests/editor-rewrite.py` has an answer running in a Home thread: the editor shows one ahead, then its text, and closing the editor midway leaves Home's answer whole. On the v6 weights the editor's coroutine answered eight short requests on an M5 Max, seven of them in 0.4 to 1.1 s each and the first after the load. Seven answers did what was asked. That model puts code in a fence although it is told not to, so the editor takes off a fence around the whole answer. Not run: the v8b weights. |
| 19 | A kept state | Done. The second turn of a 2,797-token conversation reads 26 tokens, and its first token comes after 0.14 to 0.16 s in place of 8.9 to 9.1 s on an M5 Max ([measured](measurements/llm-kept-state.md)). Its answer is that of a conversation that replays the same text and is read whole. The engine's ids differ from a whole read's in some cuts, where cuts at the chunk sizes `main` uses differ as much. Home sends the repair of a finished answer in the same conversation. Not run: the v8b weights. |
| 20 | Another machine | Step 4 of the [machines plan](machines_plan.md#placing-workers-from-g), with Home and the editor unchanged. A link has eight directions, so it carries four conversations. |
| 21 | A hosted model | On an instance with no weights and a signed-in account, the editor rewrites a selection. The account's count matches the tokens in Done. A second account's count is unchanged. Past its limit, a Go is `Failed` with the reason. Dropping a `Chat` stops the GPU's work. |
| 22 | Claude | With the person's key, a two-turn conversation that uses a tool. The key appears in no cell's Memory, log or store. A missing key is `Failed` with the reason. |

### Open questions

- Whether the person's choice covers all programs or can differ by
  program, and where a person sees and changes it.
- What Playbit charges by, and whether an author gets a share.
- Which GPU host serves the model. Modal
  [trained the Glimmer adapter](measurements/llm-glimmer.md). Serving
  there is unmeasured.
- Whether the browser tab reaches the hosted model through the AP as
  other instances do.
