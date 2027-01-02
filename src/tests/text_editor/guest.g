-- Drive the production field and document code without a compositor.
type Step = enum#u32 Paint#0 | Draft#1 | Conflict#2 | Malformed#3 | Repair#4 | Renamed#5 | Recreated#6 | InvalidText#7 | TooBig#8 | Large#9

type Start = rec
  grant std.fs.Session,
  target std.fs.FileRef,
  outside int,
  input rchan Step,
  reply wchan bool

fn check expected str, dirty bool = {
  use sys.text_editor.document
  assert std.ap.equal document.text[0..document.field.len] expected
  assert document.dirty () == dirty
}

fn edit bytes str = {
  use sys.text_editor.document
  document.room bytes.len
  assert std.ui.set (ref document.field) document.text bytes
  check bytes true
}

fn save s ref std.fs.Session, expected str = {
  let start = monotime ()
  assert sys.text_editor.document.save s == std.fs.Ok
  let us = (monotime () - start) / 1us
  check expected false
  print "text editor: save through SYNC " expected.len " bytes " us " us\n"
}

-- A peer published metadata without the blob. Watch that
-- revision, while Save must still compare against the old one.
fn main supplied Start = {
  use sys.text_editor.document sys.text_editor std.fs
  var start = supplied
  let s = ref start.grant
  document.target = start.target
  assert (fs.lookup s 1).status == fs.Missing
  assert (fs.lookup s start.outside).status == fs.Missing
  let begin = monotime ()
  assert document.refresh s == fs.Ok
  let us = (monotime () - begin) / 1us
  print "text editor: first refresh " document.field.len " bytes " us " us\n"
  for action in start.input {
    use std.scene std.ui
    match action {
      Paint => {
        check ORANGE false
        ui.start { kind = scene.MsgInfo, w = 400, h = 300 }
        scene.store.make 0
        ui_fields.present { text_editor.screen () }
        document.field.anchor = 61
        document.field.caret = 64
        ui_fields.typed "08f"
        ui_fields.key (u32 "s"[0]) scene.MOD_META
        ui_fields.present { text_editor.screen () }
        check BLUE true
        assert text_editor.write
        var feeds = document.zeros document.LIMIT
        for i in 0..feeds.len { feeds[i] = 10 }
        document.put (ref document.incoming) feeds
        document.changed = true
        text_editor.closing = true
        ui_fields.present { text_editor.screen () }
        assert ui.lost == 0 && text_editor.edge (document.LIMIT / text_editor.PAGE) == document.LIMIT
        document.changed = false
        save s BLUE
      }
      Large => {
        let size = document.field.len
        ui.start { kind = scene.MsgInfo, w = 400, h = 300 }
        scene.store.make 0
        ui_fields.present { text_editor.screen () }
        document.field.anchor = size / 2
        document.field.caret = size / 2
        ui_fields.typed "x"
        ui_fields.key (u32 "s"[0]) scene.MOD_META
        ui_fields.present { text_editor.screen () }
        assert text_editor.write && document.dirty () && document.field.len == size + 1 && ui.lost == 0
        let tail = 200000
        document.field.anchor = size + 1 - tail
        document.field.caret = size + 1
        ui_fields.key (u32 "c"[0]) scene.MOD_META
        ui_fields.key ui.edit.KEY_RIGHT 0
        ui_fields.key (u32 "v"[0]) scene.MOD_META
        ui_fields.present { text_editor.screen () }
        assert text_editor.clipboard.len == tail && document.field.len == size + 1 + tail
        ui_fields.key (u32 "z"[0]) scene.MOD_META
        ui_fields.present { text_editor.screen () }
        assert document.field.len == size + 1
        ui_fields.key (u32 "a"[0]) scene.MOD_META
        ui_fields.key (u32 "c"[0]) scene.MOD_META
        ui_fields.present { text_editor.screen () }
        assert text_editor.clipboard.len == size + 1
        ui_fields.key (u32 "x"[0]) scene.MOD_META
        ui_fields.key (u32 "v"[0]) scene.MOD_META
        ui_fields.present { text_editor.screen () }
        assert document.field.len == size + 1 && document.dirty ()
        let begun = monotime ()
        assert document.save s == fs.Ok && !document.dirty ()
        let spent = (monotime () - begun) / 1ms
        print "text editor: save through SYNC " document.field.len " bytes " spent " ms\n"
        var page = document.zeros 600
        for i in 0..page.len { page[i] = document.text[i] }
        page[511] = 0xC3
        page[512] = 0xA9
        document.put (ref document.incoming) page
        assert text_editor.edge 1 == 511 && text_editor.changed () == 1
      }
      InvalidText => {
        assert document.refresh s == fs.Invalid
        check BLUE false
        edit ORANGE
      }
      TooBig => {
        assert document.refresh s == fs.Full
        check ORANGE true
        assert document.save s == fs.Conflict
      }
      Draft => {
        check INITIAL false
        edit DRAFT
        let tx, requests = channel fs.Request 1
        let answer, rx = channel fs.Reply 1
        var unavailable = fs.Session { Some tx, Some rx, false }
        let missing = fs.Token { serial = 900 }
        let base = document.revision
        try send answer fs.Reply { status = fs.Unavailable, info = fs.FileInfo { filesystem = start.target.filesystem, file = start.target.file, revision = missing } }
        assert document.refresh (ref unavailable) == fs.Unavailable
        let request = try recv requests
        assert request.op == fs.LOOKUP
        assert fs.same (try document.seen) missing && fs.same document.revision base
        check DRAFT true
      }
      Conflict => {
        assert document.save s == fs.Conflict
        check DRAFT true
        assert document.refresh s == fs.Ok && document.changed
        check DRAFT true
        assert document.save s == fs.Conflict
        assert std.ap.equal (document.of (ref document.incoming)) OTHER
      }
      Malformed => {
        document.keep ()
        check DRAFT true
        assert document.save s == fs.Conflict
        assert document.refresh s == fs.Ok && document.changed
        check DRAFT true
        document.accept ()
        check INITIAL false
        edit BROKEN
        save s BROKEN
      }
      Repair => {
        edit INITIAL
        save s INITIAL
      }
      Renamed => {
        assert document.refresh s == fs.Ok
        if document.changed then document.accept ()
        check INITIAL false
        edit DRAFT
        save s DRAFT
        edit OTHER
      }
      Recreated => {
        assert document.refresh s == fs.Missing
        assert document.save s == fs.Missing
        check OTHER true
      }
    }
    try send start.reply true
  }
}
