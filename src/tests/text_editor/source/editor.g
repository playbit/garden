-- The text editor with the check by its name. Home has it prepared.
fn main request sys.text_editor.Open = sys.text_editor.run request (Some (prog sys.compiler.constants.main))
