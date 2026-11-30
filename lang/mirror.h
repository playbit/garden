/* lang/mirror.h: the source graph exported to a directory and a
 * directory imported into a session (lang/mirror.c, docs/source.md 7). */
#ifndef LANG_MIRROR_H
#define LANG_MIRROR_H

#include "lang/graph.h"

/* The tree at where written to dir, with dir/.base: a status. */
int mirror_export(struct graph* g, const char* where, const char* dir, enum graph_export_kind kind);
/* The session's tree become dir's: a status. */
int mirror_import(struct graph* g, const char* session, const char* dir, int projection);

/* lang graph store operation [arguments], argv as lang/main.c has it
 * (lang/cmdgraph.c), the graph's sinks out and err lang/main.c's: a
 * status. */
int graph_main(int argc, char** argv, struct out* out, struct out* err);

#endif
