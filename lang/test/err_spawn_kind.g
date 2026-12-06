-- expect: E001 bare:1 Unexpected expected coro, cell or prog after spawn, got "worker"
-- expect: E001 old:1 Unexpected go f args is written spawn coro f args
-- expect: E001 typo:1 Unexpected expected coro, cell or prog after spawn, got "cells"
-- expect: E001 paren:1 Unexpected expected coro, cell or prog after spawn, got "("
-- spawn names what it starts with a kind word (lang.md 4, "Coroutines"):
-- spawn coro, spawn cell or spawn prog. A spawn without one is refused,
-- and so is go, which stays reserved so that the old form is told the new.
fn worker = print "w\n"
fn bare = { let _ = try spawn worker }
fn old = { let t = go worker; await t }
fn typo = { let _ = try spawn cells worker }
fn paren = { let _ = try spawn (prog worker) }
