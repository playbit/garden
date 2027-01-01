"""Add the experiment's counters to the lang and apps/source.c under a directory."""
import sys
P=sys.argv[1]+'/'
def sub(f,a,b,n=1):
    s=open(P+f).read(); assert s.count(a)==n,(f,a,s.count(a)); open(P+f,'w').write(s.replace(a,b))
sub('lang/graph.h','''    uint32_t trees_read; /* by graph_tree_read, counted for the model test */
''','''    uint32_t trees_read; /* by graph_tree_read, counted for the model test */
    /* The experiment's counts since graph_begin: verified object reads and
     * their bytes, units parsed, and the largest unit and model text. */
    struct {
        uint32_t objects, parses, tokens, nodes, defs, text, names;
        uint64_t bytes, parsed;
    } cost;
''')
sub('lang/graph_in.h','''int graph_read_checked(struct graph* g);
''','''int graph_read_checked(struct graph* g);
void graph_cost_parse(struct graph* g);
''')
sub('lang/graph.c','''static int stored_unit(struct graph* g) {
    if (!unit_make(g) || parse(&g->u) != 0 ||''','''void graph_cost_parse(struct graph* g) {
    g->cost.parses++;
    g->cost.parsed += g->u.tok_count;
    if (g->u.tok_count > g->cost.tokens)
        g->cost.tokens = g->u.tok_count;
    if (g->u.node_count > g->cost.nodes)
        g->cost.nodes = g->u.node_count;
    if (g->m->bound_defs > g->cost.defs)
        g->cost.defs = g->m->bound_defs;
    if (g->m->text_len > g->cost.text)
        g->cost.text = g->m->text_len;
    if (g->m->ns_count > g->cost.names)
        g->cost.names = g->m->ns_count;
}

static int stored_unit(struct graph* g) {
    int made = unit_make(g) && parse(&g->u) == 0;
    graph_cost_parse(g);
    if (!made ||''')
sub('lang/graph.c','''    sha256(e.value, e.value_len, h);
''','''    sha256(e.value, e.value_len, h);
    g->cost.objects++;
    g->cost.bytes += e.value_len;
''')
sub('lang/graph.c','''    g->closure_kept = false;
''','''    g->closure_kept = false;
    memset(&g->cost, 0, sizeof g->cost);
''')
sub('lang/share.c','''    sha256(*bytes, (uint32_t)n, actual);
''','''    sha256(*bytes, (uint32_t)n, actual);
    g->cost.objects++;
    g->cost.bytes += (uint64_t)n;
''')
