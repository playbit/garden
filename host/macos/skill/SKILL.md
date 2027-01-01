---
name: garden
description: Make, run and change programs in Garden, the operating system in Garden.app on this Mac, through its MCP server. Use when the person asks for something in Garden or to build an app or a game "in Garden".
---

# Garden

Garden is an operating system that runs in Garden.app on this Mac, in a window of its own. Every program in it is a cell, a hardware virtual machine; its desktop is a tree of records you can read; and its programs are written in Garden's own app language and kept as source in the instance's source graph, where they are built and run. Garden Home is what is on screen when nothing else is: the person sees the source, the running cells and their threads there.

## Connect

This skill's directory is a part of Garden.app, linked from `~/.agents/skills/garden`. The `garden` in it is a link to the app's own program of that name, which with the argument `mcp` is an MCP server over stdio. In Claude Code, from a shell:

    claude mcp add garden -- ~/.agents/skills/garden/garden mcp

In another harness that takes MCP servers, add a stdio server whose command is that path, the `~` written out as the home directory, and whose one argument is `mcp`. The path stays right when Garden.app is moved or replaced: the app links the directory again when it is next opened.

The server's instructions, given at `initialize`, are the fuller text: read them.

## What you do with it

- `garden_boot` opens Garden when it is not running. Browse namespace defaults with `garden_src` and `find main main`. Use `list main <namespace>` or `show main <definition>` to inspect other choices. Add `--refs` to `find` for callers.
- Check the selected function with `hash main <function>`. The first hash identifies source for sharing. The second is the code hash for `garden_start`. A moving ref can select different code on the next request.
- Write in a session, never on main: on a thread's ref, branch it (`merge thread-<n> main`), `open thread-<n> thread-<n>-work`, `put` a definition or a few at a time, `check`, then `commit`. Without a thread, `open main <session>`.
- Give a program a file's bytes, a font or a shader, with a blob constant: `garden_blob` `put` with the file's `path` keeps the bytes in Garden and gives their id, which you write as `const NAME str = blob "<id>"`; `read` writes a blob's bytes back to a file.
- Build and run in one call: `garden_run` with the program, for example `rsms.pong.main`, `where` the session or ref, and `client` true for a program that draws. It gives the cell.
- Look and give input: `garden_tree` says what is on screen and where, first; `garden_screenshot` when how it looks is the question; `garden_input` to click and type; `garden_console` for its lines; `garden_stop` when done.
- Say in Home's thread what was done: `garden_threads`, `garden_thread_read`, `garden_thread_say`. A thread without a ref is the conversation of a project's branch. `garden_thread_files`, `garden_thread_file`, `garden_thread_edit` and `garden_thread_save` reach that branch's files while the person lets agents edit it. Running needs a second permission: `garden_thread_tests` gives the branch's revision and results, `garden_thread_test` builds that revision and runs one program without a window, `garden_thread_layout` gives the edits that put a G file in the standard layout, and `garden_thread_review` asks the person to review a tested revision. Only the person merges it.
