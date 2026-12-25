-- Drive the production field and document code without a compositor.
type Step = enum#u32 Paint#0 | Draft#1 | Conflict#2 | Malformed#3 | Repair#4 | Renamed#5 | Recreated#6 | InvalidText#7 | TooBig#8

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
    match action {
      Paint => {
        check ORANGE false
        std.ui.start { kind = std.scene.MsgInfo, w = 400, h = 300 }
        std.scene.store.make 0
        ui_fields.present { text_editor.screen () }
        document.field.anchor = 61
        document.field.caret = 64
        ui_fields.typed "08f"
        ui_fields.key (u32 "s"[0]) std.scene.MOD_META
        ui_fields.present { text_editor.screen () }
        check BLUE true
        assert text_editor.write
        trim document.incoming
        for _ in 0..document.LIMIT { push document.incoming 10 }
        document.changed = true
        text_editor.closing = true
        ui_fields.present { text_editor.screen () }
        assert std.ui.lost == 0 && text_editor.edge 8 == document.LIMIT
        document.changed = false
        save s BLUE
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
      }
      Conflict => {
        assert document.save s == fs.Conflict
        check DRAFT true
        assert document.refresh s == fs.Ok && document.changed
        check DRAFT true
        assert document.save s == fs.Conflict
        assert std.ap.equal document.incoming OTHER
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
