-- scene: the compositor's protocol in the language (cell/scene.h, docs/m4.md
-- 3). A client's boot channel to the compositor carries Msg both ways.

-- What a compositor's client puts on its boot endpoint and gets back: the
-- bytes of one of cell/scene.h's messages, its leading word the kind, under
-- a name of its own, so that a program that names endpoint Msg is a
-- prog Msg, a compositor's client to the checker, and no other program
-- that sends bytes (docs/source.md 11). To the code it is arr byte.
type Msg = arr byte;
