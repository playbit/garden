-- expect: E018 SHAPE:0 Case SHAPE and Shape differ only in case
-- expect: E018 LIMIT:0 Case LIMIT and Limit differ only in case
-- Two names of one kind that differ only in case would be one file where
-- the file system does not tell case apart (lang.md 2). Kind the type and
-- KIND the constant are two kinds, so two files; variants are no files.
type Shape = rec a int;
type SHAPE = rec b int;
const Limit int = 1;
const LIMIT int = 2;
type Kind = enum One | ONE;
const KIND int = 3;
