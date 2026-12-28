# Pairing two Gardens

Plan for [milestone 13](project.md#6-milestones-after-m0). Nothing here is
built. Home can already [share a project](home.md) with the Garden at the
other end of [one link](kvts.md#projects-on-one-port). That link is a
developer's command on one Mac, and neither end can tell who the other is.
This plan replaces it with something two people can do on two Macs.

## What a person does

Anna and Ben sit at one table. Each has Garden.app, and neither has an account.

1. Both open **Pair with a Garden...** in Home. Anna's page says "This is Blue
   Heron". The name is made up for as long as the page is open. Ben's page
   lists Blue Heron, and he chooses it.
2. Both screens show the same four symbols. Anna and Ben look at each
   other's screen, or read them aloud. Each presses **They Match**.
3. Each types a name for the other. Ben's Garden is now **Ben** in Anna's Home.
4. Anna opens Weather and chooses **Share with Ben...**. Ben gets the offer and
   presses **Open Here**.
5. The next day they meet again. Their Gardens find each other and catch up,
   and nobody presses anything.

Anna does the same once for her laptop and her studio Mac.

## Three questions, kept apart

| Question | Answered by | What the answer allows |
| --- | --- | --- |
| **Find.** Where could Ben's Garden be? | The local network, or the [access point](../ap/protocol.md) (AP) | Trying to connect. Anybody can claim to be there. |
| **Verify.** Is this Ben's Garden? | The symbols the first time, a shared secret after that | An encrypted connection. It opens no file. |
| **Allow.** What may Ben's Garden have? | Anna, for each project | That project, whole. |

A fourth question stays with [membership](file_system.md#membership-and-epochs-step-7-design):
*who wrote this save?* Pairing knows which Garden handed a save over, and that
Garden can name any writer in it. See [what pairing does not do](#what-pairing-does-not-do).

```mermaid
flowchart LR
  N["Local network"] -->|a candidate| C["Encrypted connection"]
  R["AP"] -->|a candidate| C
  Y["Four symbols, once"] -->|make| S["Pair secret<br/>in both vaults"]
  S -->|proves who it is| C
  C --> P["Projects that Anna<br/>shares with Ben"]
```

## Verify

**A pairing is one 32-byte secret that two vaults share.** There is no device
identity, certificate or list of keys. Each pairing has its own secret, so Ben
and Carol can't tell from it that they know the same Garden. Forgetting a
pairing deletes the secret. Whoever steals it can pose as either one to the
other until both have forgotten it. A Garden keeps at most eight pairings.

One handshake serves both the first meeting and every later one. Only the
proof at its end differs.

```mermaid
sequenceDiagram
  participant A as Anna's link cell, called
  participant B as Ben's link cell, calling
  Note over A,B: Each makes a fresh key pair and a random number
  A->>B: Hash of A's public key and number
  B->>A: B's public key and number
  A->>B: A's public key and number
  Note over B: Check them against the hash
  Note over A,B: Symbols = hash of both keys and both numbers
  A->>B: Fresh secret a, sealed to B's key
  B->>A: Fresh secret b, sealed to A's key
  Note over A,B: Connection keys = a, b and everything sent
  alt First time
    A->>B: They match
    B->>A: They match
    Note over A,B: Derive the pair secret and keep it in the vault
  else Known
    B->>A: Eight proofs, one of them for Anna
    A->>B: Anna's own proof for that pairing
  end
```

- **Why the hash goes first.** Four symbols from a set of 64 are 24 bits. Somebody
  in the middle could otherwise try keys until both screens agree. With the
  hash they must choose before they see the other key, so each attempt has one
  chance in 16.7 million.
  [ZRTP](https://www.rfc-editor.org/rfc/rfc6189.html) uses the same idea.
- **No quiet second try.** Whoever sends the hash knows the symbols before the
  other end does, and could hang up and try again until they fit. So the one
  who is called always sends it, and only a person's press makes a first call.
  Anna's page shows each call that ended after her key went out, and closes
  after three. If both choose each other at once, the made-up name that sorts
  first is the one called. A page shows one set of symbols at a time.
- **Why the symbols cover only keys and numbers.** Whoever seals a secret last
  could try many of them. If the sealed secrets counted, that would let them
  choose the symbols after all.
- **Which cryptography.** What Garden has. The [hybrid envelope](../src/std/fs_wrap.g)
  with ML-KEM-768 and X25519 seals the two secrets, under a purpose of its
  own. HKDF-SHA256 derives keys, and AES-256-GCM seals the traffic with one key
  for each direction and a counter. Fresh keys each time mean that a pair secret
  stolen later doesn't open recorded traffic. Erase them once the connection
  keys exist.
- **Whose proof.** Pairing makes one end side 1 and the other side 2, and derives
  a proof key for each from the pair secret. A proof is an HMAC with the sender's
  key over everything sent so far. Without sides, somebody could connect Anna's
  call to her own Garden, which would take itself for Ben.
- **Eight proofs.** The caller doesn't know which candidate is Ben, so it sends one
  proof for each pairing and random bytes for the rest, in random order. Somebody
  listening can't tell how many are real. Somebody who passes Anna's call on
  to other Gardens can still see which one answers.
- **Where it runs.** In the guest, in the link cell. The pair secret is a
  [vault item](vault.md) that never syncs. The Mac app and the AP carry sealed
  bytes. The app could read the guest's memory anyway, but it needs no code
  that must be right.

**This is a design by somebody who isn't a cryptographer.** Step 2 needs an
independent review of the handshake before anything uses it on a network, as
[Spaces](spaces.md#implementation-plan) already requires.

If one side stops between the two approvals, one vault can hold a secret that
the other lacks. The proof then fails. Home says only that it hasn't found Ben,
since a stranger can cause the same silence. It never suggests pairing again. A
person can start that from Ben's page. The new secret replaces the old one only
after the symbols matched.

**A connection that died quietly.** A sleeping laptop or a pulled cable leaves
the other end waiting. Send a sealed ping when there is nothing else to send, and
end a connection that stays silent past a deadline. A new connection that proves
to be Ben replaces the old one at once.

## Find

### On the local network

Garden.app announces a Bonjour service and listens on a TCP port. It hands
each connection to the guest through the peer port, which an
installed Garden.app doesn't attach when it runs Home. The [cable test](measurements/direct-link.md)
showed that this path works between two Macs.

| Another way | Why not first |
| --- | --- |
| The guest's own network device on the local network | Needs a bridging entitlement that Garden.app lacks, and a QUIC cell that accepts connections. Today's only calls out. |
| TLS or QUIC in the Mac app | Its keys would live in the Mac, outside the vault, and a Pi would need another design. |

- **What strangers see.** That a Garden is here, and a random name that changes
  at each start. With the Pair page closed, that also says it has a pairing.
  Bonjour normally gives the Mac's own name beside it. Check what the app
  can leave out. Blue Heron shows only while the page is open.
- **Strangers who call.** Without a proof they are refused unless the page is
  open. A few may be unproven at a time, one for each address, for five seconds,
  or a minute with symbols on screen. **Accepted:** somebody on the same network
  can still keep two Gardens apart. It gains them nothing else.
- **When.** A Garden with no pairing announces nothing until somebody opens the page.
  One with pairings announces itself while it runs, so the other can find it.
- **macOS asks.** Announcing, looking and calling out need the
  [local network permission](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).
  Accepting a call doesn't. The app can't ask in advance or read the answer,
  so Home explains first and then tries. If a person
  refused, Bonjour fails with −65570 and Home says where to change it.
  Programs started from Terminal are allowed without asking. Only the signed
  app shows what a person will see.

**The port needs edges.** It is one stream of bytes today. It keeps what is sent
while nobody is linked and gives it to whoever comes next, which is why
[a project's name](kvts.md#projects-on-one-port) may go out only as an answer.
Give it a few records instead: a candidate came or went, call it, connected,
bytes, closed. Each connection has a number, and the app drops bytes for one that has
closed, so nothing left over from Ben reaches Carol.
`garden link` becomes one more way to be connected and goes through the same
handshake, so there is one path to test.

**Debt:** a Pi has no Mac app and Garden has no TCP. Until a Garden can accept
connections itself, a Pi is reached through the AP. The handshake and what
follows stay the same.

### Through the access point

Two paired Gardens that aren't on one network can meet at the AP, as
[Channels between instances](../ap/guest.md#channels-between-instances) do.
Both derive the topic from the pair secret instead of the account key.
Nobody else can compute it, and the handshake runs again inside, with side 1 as
the one called. The AP sees which accounts meet, when, and how much they send.

Each Garden needs an account here, and the two can differ. Today's client
looks for a member of its own account, so that check has to become the proof.

**An account finds, and never vouches.** Anna's laptop and studio Mac, signed
in to one account, already [see each other](../ap/guest.md#instance-discovery).
Home can offer to pair them from that list, over a topic made from the account
key. She still compares the symbols. A stolen account key then can't add a Garden
to hers, and there is one rule for her own Macs and for a friend's. Two people with
different accounts pair on one network first.

A connection may move from one way to the other. A project's transport
[compares both ends again](kvts.md#paired-filesystem-link) at each new connection, so
nothing has to be carried over. Prefer the local one when both work.

## Allow

- **Share with Ben...** replaces **Share...**. Home keeps the list of who has which
  project. Carol's Garden never hears the name of a project that is only Ben's.
- Only a person's press can share or pair, as [today](home.md). An agent can do neither.
- **Stop Sharing with Ben** ends that project's transport at once. **Forget Ben**
  stops them all and deletes the secret. Ben keeps what he has.
- Personal can't be shared.

One project has [one transport at a time](kvts.md#projects-on-one-port). With
three Gardens, first let one hold the connection and pass the others' saves on.
They converge, but Carol waits until Ben has gone. Serving several at once is step 6.

## What pairing does not do

| | |
| --- | --- |
| Prove who wrote a save | Ben's Garden can write in Carol's name, though not in the name of Anna's running Garden. Shared projects are for people who trust each other, as now. |
| Limit Ben to reading, or to one branch | A shared project is whole. |
| Take anything back | Forget ends the connection. It can't erase Ben's copy, or stop him from passing it on. |
| Remove a lost laptop everywhere | Anna forgets it on her studio Mac. Ben has to forget it too. |
| Open a Space, or Personal | A [Space](spaces.md#membership-and-removal) has a roster and a key for each device. Joining one takes its own approval. |

[Membership](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts) answers
these, except that no design can take back what Ben has read, and it has no grant
for a single branch yet. It needs a connection to the right Garden first. A
pairing introduces a device to it and grants nothing. Its checks stay as they
are, and a paired project must never be shown as one with members.

## Steps

Each is a change of its own with its own review.

1. **Two Macs by hand.** No product code. Two installed Gardens on two Macs, their
   peer ports joined over TCP. The cable test's
   [helper](../tools/sharing/direct-link.py) boots a program of its own and stops
   after a minute, so this needs a small one that joins again after a cut, and a
   way for [`tests/home-link.py`](../tests/home-link.py) to drive a Garden on another
   Mac. Time a small edit until the other Home can show it. **Accept** the whole
   story, with the cable pulled and a power cut on each side.
2. **The handshake.** A G module with no network in it, test vectors made by an
   independent program, and two cells that pair. **Accept** the vectors. Then put a
   program in the middle that swaps keys, repeats an old conversation, cuts and
   reorders messages, hangs up before a key is shown, and connects a Garden to
   itself. With the symbols cut to 8 bits it must win as often as chance says and
   no more. Nothing may reach a project before both approvals or a valid proof.
   Then the cryptographic review.
3. **Pair in Home.** The Pair page, vault items, sealed records on the port and
   **Share with Ben...**, still between two Gardens on one Mac with
   `garden link`. The test Gardens need a vault that opens. **Accept** the story of
   `tests/home-link.py` with pairing in front. Link Carol instead of Ben: she gets
   no project, name or old byte. Decline on either side, and neither vault keeps
   anything. This deletes the raw link in Home and its rules for left-over bytes.
4. **Nearby.** Bonjour and TCP in Garden.app. **Accept** the opening story with two
   signed apps, no accounts and no internet. Repeat with the permission refused,
   after sleep, and on another network. The
   [two strangers test](spaces.md#acceptance-test-for-two-strangers) stays open. It
   wants a Channel between two programs for one conversation, with nothing kept. It
   can use the same connection and symbols, and skip the vault.
5. **Away from home.** The AP as a second way. **Accept** two accounts behind two
   routers, a Pi with a Mac, and a move between the two ways during a save.
   A recording at the AP must show no name or content.
6. **Several at once.** One project with two others connected. Count data stacks and
   channel records first, with [all ten sessions](file_system_plan.md#sessions-and-data-stacks) in use.

Then remove this plan and keep what is true in [kvts.md](kvts.md), [vault.md](vault.md)
and [home.md](home.md).

```mermaid
flowchart LR
  A["1 · Two Macs by hand"] --> D["4 · Nearby"]
  B["2 · Handshake and review"] --> C["3 · Pair in Home"]
  C --> D
  C --> E["5 · Away from home"]
  C --> F["6 · Several at once"]
  C --> M["Introduce a device<br/>to a Space"]
```

**For human review:** steps 3 and 4 widen authority. Today Home can hand an account key
to the vault but [keeps nothing there](vault.md#who-holds-what). In step 3 it needs a
compartment for pair secrets, and the peer port's bytes change. In step 4 the packaged
Garden listens on a network for the first time, gets the peer port, two `Info.plist`
keys and its first permission request.

## Open decisions

1. **Nearby or the AP first?** Recommended: nearby. It needs no account, which is
   what [the vision](project.md#the-vision) asks for. The AP needs no Mac code
   or permission and reaches a Pi. It would come sooner for one person with two Macs and an account.
2. **Do Macs on one account compare symbols?** Recommended: yes, once for each pair.
   Trusting the account key saves that minute, but then whoever has the key
   can connect.
3. **Ship paired projects before membership?** Recommended: yes, with the page saying
   that Ben can change everything. The alternative is to hold sharing between
   people until saves are signed, and pair only one's own Macs until then.
