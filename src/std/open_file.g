-- A session opener gets a file-scoped grant and the exact selection
-- that led to it. It answers ready after checking that revision. Only
-- the program knows how to present its work or finish publishing it.
type OpenFile = rec
  grant fs.Session,
  selected session.Record,
  ready wchan fs.Status,
  views rchan View,
  saves rchan Save

-- The caller can detach a view and wait for it to finish input before
-- asking the program to save. A replacement needs no second file grant.
type View = rec out wchan scene.Msg, inbox rchan scene.Msg, reply wchan Result

type Result = rec status fs.Status, child opt cell
type Save = rec retry fs.Session, reply wchan Saved
type Saved = rec status fs.Status, revision fs.Token
