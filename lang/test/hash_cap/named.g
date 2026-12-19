-- A named capability type written as an expression is hashed as the
-- words of its structure, its kind among them (lang/hash.c, put_words):
-- named.get is plain.get, and neither is any.get.

type D = cap Display

fn get = { let _, _ = channel D }

type Boot = prog0

fn program = { let _, _ = channel Boot }
