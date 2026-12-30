/* lang/ast.h: the syntax tree of the Garden app language and the arena that
 * holds it: the one data structure of the compiler (docs/lang_plan.md 2).
 * A node is an index into one array, never a pointer, so a definition's
 * subtree can be hashed, rendered and compared by index. Index 0 is "none".
 * Lists (fields, parameters, arguments, statements, arms) link through
 * `next`; a node is in at most one list. Text (a name, a literal, a comment)
 * is the token's slice of the source.
 *
 * A unit is every file of one compile: the files of a source tree, each
 * the definitions of one namespace (docs/lang.md 2, "Namespaces and
 * files"), and before them the text named on the command line when there
 * is one, any number of definitions in the root namespace.
 *
 * A name that refers to a definition may be qualified, "scene.put": its
 * node's token is the last word and its qualifier a list of N_NAME, one per
 * namespace word, in a for an N_NAME and an N_TNAME and b for an N_CONS; an
 * N_ARM's heads are N_NAME. The parser builds it where the last word is an upper one;
 * "scene.put" is a field of a value to the parser, and lang/resolve.c turns
 * the N_FIELD into an N_NAME when scene is no local. */
#ifndef LANG_AST_H
#define LANG_AST_H

#include <stdbool.h>
#include <stdint.h>
#include "lang/lex.h"
#include "lang/out.h"

enum node_kind {
    N_NONE,
    /* The definitions. Every definition keeps the comments that precede it,
     * and those inside it, in d (lang.md 2, "Lexical"). */
    N_COMMENT, /* tok = the comment */
    N_TYPE,    /* tok = name, a = N_REC, N_ENUM or a type (a named type), b = the
                  parameters of a generic type (N_TNAME, a letter each), d = comments */
    N_FN,      /* tok = name, a = params (N_PARAM), b = result types, c = body or
                  0 for a builtin's declaration, d = comments, flags & NF_RAW */
    N_GLOBAL,  /* tok = name, a = type, b = initializer or 0, c = attributes
                  (N_ALIGN, N_SECTION), d = comments */
    N_PERSIST, /* tok = name, a = type, b = storage namespace token or 0, d = comments */
    N_CONST,   /* tok = name (an upper word), a = type, b = value, d = comments */
    /* A free comment: comment lines of a tree file that belong to no
     * definition, an entry of the file where they stand (lang.md 2,
     * "Namespaces and files"). */
    N_FREE,    /* tok = its first line, a = its lines (N_COMMENT) */
    N_REC,     /* a = fields (N_PARAM, each with a type) */
    N_ENUM,    /* a = variants, b = the tag type's N_TPRIM for an explicitly tagged enum */
    N_VARIANT, /* tok = constructor, a = fields, b = N_INT of explicit tag or 0,
                  d = its position in an ordinary enum (variant_tag reads either) */
    N_PARAM,   /* tok = name, a = type, or 0 for a generic fn parameter;
                  b = a field's "in" name, a token, or 0 */
    N_ALIGN,   /* a = N_INT */
    N_SECTION, /* a = N_STR */
    /* Types: prefix words of fixed arity (lang.md 2, "Types"). */
    N_TPRIM, /* tok = int byte float bool i8 i16 i32 u16 u32 u64 f32 cell */
    N_TNAME, /* tok = a rec, enum or generic name, a = its qualifier, b = its arguments,
                types: "Pair int (opt str)" */
    N_TCON,  /* tok = arr buffer view ref link opt packed cap wchan rchan task, a = argument */
    N_TFIX,  /* tok = arr or buffer, a = count (N_INT, or N_NAME of a constant), b = element type */
    N_TFN,   /* a = parameter types, b = result types: (fn T, U -> V) */
    /* Expressions. */
    N_INT,
    N_DEC,
    N_STR,
    N_BLOB, /* tok = the string literal of a blob's id: a constant's value alone */
    N_BOOL,
    N_NAME,   /* tok = name, a = qualifier; d on its head expands an unresolved alias */
    N_MULTI,  /* a = values: "a, b", the two results of a fn, where a statement
                 is (lang.md 2, "Definitions") */
    N_FIELD,  /* a = base, tok = field name */
    N_INDEX,  /* a = base, b = index, an N_RANGE for a slice */
    N_RANGE,  /* a = low, b = high */
    N_CALL,   /* a = head, b = arguments; sourceof uses c for the folded digest and d for the next
                 site */
    N_CONS,   /* tok = type name, or its "{" (NF_CONS_BARE), a = fields: expressions or
                 N_NAMED, b = its qualifier; d = with NF_CONS_BARE, once resolved,
                 the type's name token in its definition, which the full form writes */
    N_NAMED,  /* tok = field name, a = value */
    N_BLOCK,  /* a = parameters (N_NAME), b = statements, c = use declarations */
    N_UNARY,  /* tok = - or !, a = operand */
    N_BINARY, /* tok = operator, a = left, b = right */
    N_PREFIX, /* tok = try ref copy spawn, a = operand, b = spawn binding names;
                 a spawn's kind word in flags & NF_SPAWN_KIND */
    N_AWAIT,  /* a = operands */
    N_AT,     /* a = address, b = type */
    N_ASM,    /* a = N_STR, b = operands (N_NAME) */
    N_IF,     /* a = condition, b = then, c = else or 0 */
    N_IFLET,  /* tok = name, a = expression, b = then, c = else or 0 */
    N_MATCH,  /* a = scrutinee, b = arms */
    N_ARM,    /* tok = the first head's last word, or _; a = bound names (N_NAME),
                 b = body, c = the heads joined by |, each an N_NAME (a constructor
                 or a constant) or an N_INT, or 0 for _ */
    N_SELECT, /* a = cases */
    N_CASE,   /* tok = recv, send, until or default; a = channel, or the deadline
                 (until), b = value sent, c = body, d = result binding (recv or send) */
    N_LOOP,   /* a = block */
    N_WHILE,  /* a = condition, b = block */
    N_FOR,    /* tok = name, a = iterated, b = block */
    /* Statements, also the bodies of then, else and => (lang.md 2). */
    N_LET,    /* tok = let or var, a = names (N_NAME), b = value */
    N_ASSIGN, /* a = place, b = value */
    N_RETURN, /* a = value or 0, b = the N_NAME after from, or 0 */
    N_BREAK,
    N_CONTINUE,
    N_ASSERT,  /* a = condition */
    N_PANIC,   /* a = message */
    N_USE,     /* a = namespace paths, in binding order */
    N_NS_PATH, /* tok = last word, a = qualifier, d bit i = visible suffix of i+1 words */
    /* The type of a field of an instance of a generic type, on a node the
     * checker makes and no file holds (lang/check.c type_instance): a = the
     * generic type's field, an N_PARAM, b = the instance, a definition's
     * index and no node. */
    N_TFILL,
    N_KIND_COUNT
};

#define NF_FOR_VAR    1u /* N_FOR: receive into a mutable binding */
#define NF_CONS_BARE  1u /* N_CONS: no type name; tok is its "{" (lang/resolve.c bare_cons) */
#define NF_CONS_SHORT 2u /* N_CONS: at a parameter of its type: the short form writes no name */
#define NF_CONS_SAID  4u /* N_CONS: no type, at a parameter whose declared type is its error */
#define NF_BLOCK_IT   4u /* N_BLOCK: a unary callback binds the implicit parameter */
#define NF_RAW        1u /* N_FN: a raw fn */
#define NF_SCRUB      2u /* N_FN: erase its native call stack on return */
#define NF_DEPRECATED 2u /* N_PARAM of a rec or variant: a field read and never written */
/* N_PREFIX of spawn: the kind word after it (lang.md 4), never 0. */
#define NF_SPAWN_CORO 1u /* spawn coro f args: a coroutine of this cell */
#define NF_SPAWN_CELL 2u /* spawn cell f args: a cell of this program */
#define NF_SPAWN_PROG 3u /* spawn prog f end: a cell of another program */
#define NF_SPAWN_KIND 3u
/* N_CALL: the "prog f" that "spawn prog f" stands for when f names a
 * function, which the parser makes of the kind word and the resolver
 * takes away again when f names no function (lang/resolve.c). */
#define NF_PROG_TARGET 1u

struct node {
    uint8_t  kind;
    uint8_t  flags;
    uint16_t qualifier_ns; /* namespace of a use path or a word of an unresolved qualifier */
    uint32_t tok;          /* the token that names or begins the node */
    uint32_t a;
    uint32_t b;
    uint32_t c;
    uint32_t d; /* on a block or local binding, the previous visible binding node;
                   other node kinds use it as described above */
    uint32_t next;
};

/* A tree is one unit. The graph reads it back in stored full forms,
 * which include the qualifiers a directory's short forms can omit.
 * Size the arena for the limits here (lang/run.c). The source cell backs
 * it on first use (apps/source.c). */
#define SRC_MAX        (12u << 20)
#define EDIT_BYTES_MAX (SRC_MAX + 2u * LEX_TOKENS_MAX) /* two backticks per quoted identifier */
#define AST_NODES_MAX  LEX_TOKENS_MAX
/* The rendering holds one file or one definition at a time, or a listing
 * (list, show, find). A file's text is at most the unit, and its canonical
 * form may be longer: indentation for each nested block, and in the full
 * form each reference qualified. A rendering past this is refused; its
 * canonical form is past SRC_MAX, and no stored tree holds it either. A
 * listing past it is refused too, and nothing bounds one by the unit: find
 * writes a line, the referrer's full name, for each statement that refers
 * to the name. The checker keeps its nested scopes here too, 8 MiB
 * (lang/check.c). */
#define OUT_MAX         EDIT_BYTES_MAX
#define PARSE_DEPTH_MAX 64u /* nested expressions, blocks and types */

/* The tree's limits (docs/source.md 4): a name of 64 bytes, a namespace
 * depth of 8 and 4,096 entries a namespace, the definitions and the free
 * comments of its file.
 * NS_MAX keeps a namespace's index in a few bits; NS_SLOTS, twice it,
 * keeps the table that finds a namespace by name at most half full; a
 * namespace has one file and the text is one more; PATHS_MAX holds every
 * file's path and every namespace's name. */
#define NAME_MAX_BYTES 64u
#define NS_DEPTH_MAX   8u
#define NS_ENTRIES_MAX 4096u
#define NS_MAX         1024u
#define NS_SLOTS       (2u * NS_MAX)
#define FILES_MAX      (NS_MAX + 1u)
#define PATHS_MAX      (1u << 21)
#define NS_ROOT        1u    /* index 0 is "none" */
#define REF_KEEP_FULL  0xFFu /* unit.ref_keep: no shorter form reads back as the definition */
_Static_assert(
    NS_MAX <= UINT16_MAX, "unit.ref_ns and node.qualifier_ns hold a namespace in 16 bits");

/* A namespace: a file of the tree, a directory of it or both. The root's
 * name is empty. */
struct ns {
    uint8_t  is_binary, digest[32]; /* a content-addressed C leaf */
    uint32_t parent;                /* 0 for the root */
    uint32_t name;                  /* its last word, an offset into unit.paths, NUL-terminated */
    uint32_t depth;                 /* 0 for the root */
    uint8_t  dir;                   /* it has a directory, where the namespaces under it are */
};

/* One file of the unit: the definitions of one namespace, any number of
 * them, in a file of the tree as in the text of the command line. */
struct file {
    uint32_t path;    /* an offset into unit.paths, NUL-terminated */
    uint32_t ns;      /* the namespace its definitions are in */
    uint32_t src_off; /* its bytes in unit.src */
    uint32_t src_len;
    uint32_t tok_first; /* its tokens, the last a T_EOF */
    uint32_t entries;   /* its definitions and, in a tree file, its free comments
                           (N_FREE), in the order written, linked through next */
    uint32_t tail;      /* a text's comments after its last definition */
    uint32_t errors;    /* the parser's */
};

/* A definition renamed by a move of the source graph (lang/graph.c): in
 * the full form, a reference to the definition named name in namespace ns
 * is written as "@" and to, a full name. */
struct fmt_rename {
    uint32_t    ns;
    const char* name;
    const char* to;
};

/* A program's blob slots: the distinct ids of the blob constants it reaches.
 * One message from init to source holds them (cell/sys.h, SYS_ASSETS_MAX). */
#define BLOBS_MAX 60u

/* Selected files of a directory revision. Paths are relative to its root.
 * Only the initial parse and canonical rendering see these bindings. */
struct blob_file {
    const char* path;
    uint32_t    path_len;
    uint8_t     id[32];
};

/* One compile in one arena. The source, rendering and token positions
 * are fixed from the start. The node array starts at unit_parse_begin.
 * err takes the diagnostics of lang.md 5 and problems with files, the
 * tree or a limit. */
struct unit {
    struct out*  err;
    char*        src;
    uint32_t     src_len;
    uint32_t     quote_bytes; /* editable identifier delimiters, outside SRC_MAX */
    struct tok*  toks;
    uint32_t     tok_count;
    struct node* nodes;
    uint32_t     node_count;
    uint32_t     node_room;      /* nodes backed so far */
    void (*grow)(uintptr_t end); /* NULL for a fully backed arena */
    /* The first node a check made, the fields of an instance of a generic
     * type (lang/check.c type_instance), or 0 for none: the nodes from it
     * on are no file's, and the next check begins without them. */
    uint32_t                made_nodes;
    struct file*            files;
    uint32_t                file_count;
    int                     has_text; /* files[0] is the text of the command line */
    const struct blob_file* blob_files;
    uint32_t                blob_count;
    struct graph*           bound; /* verified source model, until the next parse */
    bool graph_source;             /* stored declarations can outlive their implementations */
    /* A cursor query (cursor_viable, lang/parse.c): the first token that a
     * continuation of the text can change, as its index plus 1, or 0
     * outside a query; whether the parser has read that token or one after
     * it; and whether the first error came before that read, so that no
     * continuation can undo the error. */
    uint32_t   cursor_edge;
    bool       cursor_read;
    bool       cursor_final;
    struct ns* nss;
    uint32_t   ns_count;
    char*      paths;
    uint32_t   paths_len;
    /* The namespaces by parent and name, for ns_child (lang/tree.c): open
     * addressing, each slot a namespace's index or 0. Only lang/tree.c
     * changes nss[].parent, nss[].name and ns_count, and keeps this with
     * them. */
    uint16_t ns_slots[NS_SLOTS];
    /* What lang/resolve.c found, absent (NULL) when a text is only rendered.
     * tok_def: per name token, the definition the name refers to as a name
     * of its namespaces, whatever local hides it; 0 for none, UINT32_MAX
     * where the resolver has not been. ref_ns: per reference node, the
     * namespace of the definition it refers to when no local hides it, 0
     * otherwise. ref_keep: how many words of that namespace the short form
     * writes before the name (docs/lang.md 2), which an alias or the
     * number before a unit can change (lang/fmt.c). tok_local: per name token
     * that is a local's, the position of its binding among the bindings
     * in scope there, from 1; 0 for a name that is no local's. A namespace
     * is below NS_MAX and a position at most POSITIONS_MAX (lang/check.h), so
     * those two take 16 bits. */
    uint32_t* tok_def;
    uint16_t* ref_ns;
    uint8_t*  ref_keep; /* a count of words, or REF_KEEP_FULL: the full name and its "@" */
    uint16_t* tok_local;
    char*     out; /* rendering buffer, also scratch for nested scopes during type checking */
    uint32_t  out_len;
    int       out_overflow; /* the rendering did not fit OUT_MAX */
    /* A move's renames, which only the full form applies: the references
     * renames[0..rename_count) name, and the definition at rename_node,
     * whose own name, where it is defined and after "return ... from", is
     * written as rename_name. 0 and NULL for none. */
    const struct fmt_rename* renames;
    uint32_t                 rename_count;
    uint32_t                 rename_node;
    const char*              rename_name;
    uint32_t                 move_ns;   /* a subtree's original root during a stored rendering */
    const char*              move_path; /* its new full name */
};

/* After lexing, before making the first node of this parse. */
void unit_parse_begin(struct unit* u);

/* Both the parser and the checker append nodes. Grow in batches so the
 * cell only has to ask its pool once per 64K nodes. */
static inline bool unit_node_room(struct unit* u) {
    if (u->node_count < u->node_room)
        return true;
    if (u->node_count == AST_NODES_MAX)
        return false;
    uint32_t room = u->node_count + (1u << 16);
    u->node_room = room < AST_NODES_MAX ? room : AST_NODES_MAX;
    u->grow((uintptr_t)u->nodes + u->node_room * sizeof *u->nodes);
    return true;
}

/* Builds the tree of every file's tokens into u->nodes, each file's
 * definitions in its files[] entry. Says one line per syntax error on
 * u->err in the format of lang.md section 5 and returns the error count;
 * after an error inside a definition it resumes at the next one. */
uint32_t parse(struct unit* u);

/* What a text that ends where a model is writing can still become
 * (docs/lang.md 6, "The cursor"): definitions of the root namespace that
 * parse as they stand, a prefix of such definitions, or neither, its first
 * error before anything a continuation can change. The text becomes the
 * unit's one file; its errors are said on u->err. */
enum cursor_verdict { CURSOR_COMPLETE, CURSOR_VIABLE, CURSOR_FINAL, CURSOR_REFUSED };
enum cursor_verdict cursor_viable(struct unit* u, const char* text, uint32_t len);
/* The 32 bytes a blob literal's token names (lang.md 2, "Blobs"): 0 when the
 * string is not the base58 of exactly 32 bytes. */
int blob_id(const struct unit* u, uint32_t tok, uint8_t out[32]);
/* The base58 of 32 bytes, at most 44 digits and a NUL. */
void base58_encode32(const uint8_t in[32], char out[45]);
int  base58_decode32(const char* s, uint32_t len, uint8_t out[32]);
int  tok_u64(const struct unit* u, uint32_t tok, uint64_t* v);
/* The tag of the variant node v: its position in an ordinary enum, the
 * number written after "#" in an explicitly tagged one, up to 64 bits. */
uint64_t variant_tag(const struct unit* u, uint32_t v);

/* Advance the statement or use list, whichever comes first in the source.
 * Only resolution and formatting need both. The executable passes use N_BLOCK.b. */
uint32_t block_next_item(const struct unit* u, uint32_t* statements, uint32_t* uses);

/* A chain of lower names, "a" or "a.b.c" as an N_NAME under N_FIELDs, turned
 * in place into a qualifier: a list of N_NAME. 0 when chain is not one. */
uint32_t chain_qualifier(struct unit* u, uint32_t chain);

/* How a reference to a definition is written: as the text has it, in the
 * shortest form that resolves, which is the full name where nothing
 * shorter does, or as "@" and the full name (docs/lang.md 2). The last two
 * need lang/resolve.c's tables. A full name of nothing is written as the
 * text has it in every form. */
enum fmt_form {
    FMT_WRITTEN,
    FMT_SHORT,
    FMT_FULL,
    FMT_STORED, /* full, with pre-keyword identifiers in their original hash spelling */
};

/* Renders one file canonically into u->out, from its start (lang.md 2,
 * "Syntax"), its entries in the order written: a text's definitions one
 * after another for FMT_WRITTEN; else a tree file's definitions and free
 * comments, an empty line before and after a free comment and between two
 * definitions unless both are of one kind, a line each and without a
 * comment (lang.md 2, "Namespaces and files"). Sets u->out_overflow when
 * it does not fit. */
void fmt_file(struct unit* u, uint32_t file, enum fmt_form form);
/* The same for one definition, def its node. */
void fmt_one(struct unit* u, uint32_t def, enum fmt_form form);
/* One definition in the short form, laid out for a reader at columns,
 * FMT_COLUMNS_MIN to FMT_COLUMNS_MAX (docs/lang.md 2, "Syntax"): what passes
 * the width breaks, a record's fields, an enum's variants and then a
 * variant's fields, a fn's parameters, a construction's fields, and an
 * expression after an operator, "=", "then", "else" or "=>". A call's
 * arguments stand on one line, each broken inside against those after
 * it, so a line passes the width where a call's arguments have nothing
 * inside to break at, at a comment, a string or a name longer than it,
 * and by the head of what follows an "else" on a branch's line. 0 is the
 * canonical form, fmt_one's. */
void fmt_shown(struct unit* u, uint32_t def, uint32_t columns);
#define FMT_COLUMNS_MIN 20u
#define FMT_COLUMNS_MAX 400u
/* The columns a command's word names, decimal digits alone: the number, or
 * 0 when it is no number of FMT_COLUMNS_MIN to FMT_COLUMNS_MAX. */
uint32_t fmt_columns(const char* word);

/* The lines of the free comment at node e, each "--", its text and a line
 * feed, added where u->out ends. */
void fmt_free(struct unit* u, uint32_t e);
/* Whether the free comment at node e says nothing: every line a bare "--",
 * which at the top of a file marks that the namespace has no comment. */
int fmt_free_empty(const struct unit* u, uint32_t e);

/* Listings, which read like the source and are not it (docs/lang.md 2,
 * "Reading"; lang/read.c), in the short form.
 * fmt_list renders the listing of namespace ns into u->out, from its
 * start: its file's entries in their order, a definition as its head and
 * the first sentence of its comment on one line, a free comment as its
 * lines with an empty line around it, but for the empty one at the top,
 * which only marks that the namespace has no comment; then, after an
 * empty line, the
 * namespaces under it, each "namespace", its full name and the first
 * sentence of its comment. */
/* With hashes, 32 bytes for each definition of the namespace's file in
 * its order, each definition's line begins with its hash in hexadecimal
 * and a space: the source graph's listing (lang/graph.c). */
void fmt_list(struct unit* u, uint32_t ns, const uint8_t* hashes);
/* The pieces of the other listings, each added where u->out ends:
 * fmt_start empties it. fmt_text adds s. fmt_head adds the head of the
 * definition at node def, on one line with no line end: all of it but a
 * function's body and a global's value, and no ";"; name, when one is
 * given, stands where its own name does; with columns, not 0, it breaks to
 * fit them as fmt_shown does, on as many lines as it needs. fmt_comments
 * adds its comment, a line each. */
void fmt_start(struct unit* u);
void fmt_text(struct unit* u, const char* s);
void fmt_head(struct unit* u, uint32_t def, const char* name, uint32_t columns);
void fmt_comments(struct unit* u, uint32_t def);

/* ---- lang/tree.c: the files and namespaces of a unit, from memory ------- */

/* Readies an empty unit for its files: the root namespace. Does nothing to
 * one that has it. */
void tree_begin(struct unit* u);
/* After loading the files, drop directories with no source anywhere below them. */
void tree_finish(struct unit* u);
/* A binary leaf or a pinned digest in source, in lowercase hexadecimal. */
int tree_digest(const char hex[64], uint8_t digest[32]);
/* The child of namespace ns named by the len bytes at s, made when ns has
 * none of the name. 0, said with path as what is at fault, when the name
 * is no namespace's or a limit is met. */
int tree_binary(
    struct unit* u,
    uint32_t     parent,
    const char*  name,
    uint32_t     len,
    const char*  bytes,
    uint32_t     size,
    const char*  path);
uint32_t tree_ns(struct unit* u, uint32_t ns, const char* s, uint32_t len, const char* path);
/* Where the next file's bytes go, and in room how many fit; one byte more
 * may be written there, which is how a reader sees that a file is too
 * large. NULL, said, when the unit has all the files it can. */
char* tree_room(struct unit* u, uint32_t* room);
/* The len bytes at tree_room become a file of namespace ns: its tokens are
 * appended to the unit's. path names it in the unit's list of files and in
 * messages. Returns its files[] entry, or NULL, said. */
struct file* tree_file(struct unit* u, uint32_t ns, const char* path, uint32_t len);
/* Lex the next file's bytes in unit.src, including when rebuilding canonical build files. */
int tree_lex(struct unit* u, struct file* file, uint32_t len);
/* The child of ns named s, 0 for none. */
uint32_t ns_child(const struct unit* u, uint32_t ns, const char* s, uint32_t len);
uint32_t ns_full(const struct unit* u, const char* path);
/* "tests.clicker" for a namespace, "" for the root; returns buf. */
const char* ns_str(const struct unit* u, uint32_t ns, char* buf, uint32_t max);

/* ---- lang/dir.c: a unit from the file system ---------------------------- */

/* Reads the text at path as files[0], in the root namespace. */
int tree_text(struct unit* u, const char* path);
/* Reads the tree at dir. Standalone texts use shallow to read the prelude
 * and standard device bindings. Returns 0 and reports an error on failure. */
int tree_load(struct unit* u, const char* dir, int shallow);

#endif
