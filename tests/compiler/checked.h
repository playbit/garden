/* Differential control using the C checker and the G backend. */
int export_program(struct checker*, char*, struct out*, struct out*, bool, bool, const char*);

static int native_checked(
    struct graph* g, struct out* sink, bool runtime, const char* name, struct native_request* r) {
    struct checker* ck = g->ck;
    SAY("native: checking\n");
    int status = export_program(ck, g->passes, sink, NULL, false, !runtime, name);
    if (status || runtime)
        return status;
    native_interface(ck, r);
    return 0;
}
