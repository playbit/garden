-- sys.llm.chat: a conversation made tokens for the model, as Qwen4's chat
-- template renders it with thinking off (tools/qwen4/serve.py) and as
-- tools/qwen4/tokcheck.py makes it tokens (docs/llm_plan.md, step 10):
-- first a system turn that sets the reasoning effort off, then each
-- message as <|im_start|>role\n text <|im_end|>\n, an assistant's as
-- <|im_start|>assistant\n<think></think> its text without white space at
-- either end <|im_end|>\n, and last the turn the model answers in,
-- <|im_start|>assistant\n<think></think>. The template's control tokens go
-- in by id, and the text between two of them is made tokens with control
-- tokens off, so that a person's "<|im_end|>" stays text. sys.llm.tok
-- must be loaded.

-- The text between two control tokens, while it is made.
global between buffer byte

-- Appends the system turn that every conversation starts with.
fn start out ref buffer i32 = {
  control "<|im_start|>" out
  assert text "system\nReasoning effort is set to off." out
  control "<|im_end|>" out
  assert text "\n" out
}

-- Appends a message of the conversation.
fn message role std.llm.Role, t str, out ref buffer i32 -> bool = {
  control "<|im_start|>" out
  let ok = match role {
    std.llm.System => text2 "system\n" t out
    std.llm.User => text2 "user\n" t out
    std.llm.Assistant => {
      if !text "assistant\n" out then return false
      control "<think>" out
      control "</think>" out
      text (strip t) out
    }
  }
  if !ok then return false
  control "<|im_end|>" out
  text "\n" out
}

-- Appends the turn the model answers in.
fn prompt out ref buffer i32 = {
  control "<|im_start|>" out
  let _ = text "assistant\n" out
  control "<think>" out
  control "</think>" out
}

-- Appends a control token by its text; the cell ends when the vocabulary
-- has none of that text.
fn control name str, out ref buffer i32 = {
  let id = tok.special name
  if id < 0 then {
    print "sys.llm.chat: the vocabulary has no " name "\n"
    panic "a control token missing"
  }
  push out id
}

-- Appends the tokens of text between two control tokens.
fn text t str, out ref buffer i32 -> bool = tok.encode t false out

-- Appends the tokens of two texts made one, a role and a message's text.
fn text2 a str, b str, out ref buffer i32 -> bool = {
  trim between
  for x in a { push between x }
  for x in b { push between x }
  tok.encode between false out
}

-- The text without spaces, tabs, carriage returns and line feeds at
-- either end, as tokcheck.py strips an assistant's.
fn strip t str -> str = {
  var a = 0
  var b = t.len
  while a < b && blank t[a] { a = a + 1 }
  while b > a && blank t[b - 1] { b = b - 1 }
  t[a..b]
}

fn blank c byte -> bool = c == 32 || c == 9 || c == 13 || c == 10
