/* The emitted-C half of the one-app SDK. Make owns every tool, flag and
 * linker input in app.env. A worker and a direct build use this same main. */
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>
#include "cell/build.h"

extern char** environ;
struct recipe {
    char *cc, *ld, *flat, *objects, *nm, *copy, *start;
};
static struct build_error error;
static int                failure(unsigned stage, unsigned status, const char* why) {
    error.stage = stage;
    error.status = status;
    if (why)
        fprintf(stderr, "app-backend: %s\n", why);
    return -1;
}

/* Make writes a single-quoted word list per line. No shell expansion. */
static int read_recipe(FILE* f, struct recipe* r) {
    struct {
        const char* key;
        char**      value;
    } fields[] = {
        { "APP_CC", &r->cc },        { "APP_LD", &r->ld }, { "APP_FLAT_LD", &r->flat },
        { "APP_OBJS", &r->objects }, { "APP_NM", &r->nm }, { "APP_OBJCOPY", &r->copy },
        { "APP_START", &r->start }
    };
    char*   line = NULL;
    size_t  cap = 0;
    ssize_t n;
    while ((n = getline(&line, &cap, f)) > 0) {
        char* equals = strchr(line, '=');
        if (line[0] == '#' || !equals)
            continue;
        *equals++ = 0;
        for (size_t i = 0; i < sizeof fields / sizeof fields[0]; i++) {
            if (strcmp(fields[i].key, line))
                continue;
            if (equals[0] != '\'' || line[n - 2] != '\'' || *fields[i].value)
                goto bad;
            line[n - 2] = 0;
            *fields[i].value = strdup(equals + 1);
            if (!*fields[i].value)
                goto bad;
        }
    }
    free(line);
    return !ferror(f) && r->cc && r->objects
        && (r->flat || (r->ld && r->nm && r->copy && r->start));
bad:
    free(line);
    return 0;
}

static int invoke(
    unsigned          stage,
    const char*       command,
    const char*       objects,
    const char* const args[],
    int               output) {
    char*       argv[1024];
    size_t      n = 0;
    const char* lists[] = { command, objects };
    char*       copies[2] = { NULL, NULL };
    int         result = -1;
    for (int i = 0; i < 2 && lists[i]; i++) {
        char* save = NULL;
        copies[i] = strdup(lists[i]);
        if (!copies[i])
            goto setup;
        for (char* w = strtok_r(copies[i], " ", &save); w; w = strtok_r(NULL, " ", &save)) {
            if (n >= 1016)
                goto setup;
            argv[n++] = w;
        }
    }
    if (!n)
        goto setup;
    for (size_t i = 0; args[i]; i++)
        argv[n++] = (char*)args[i];
    argv[n] = NULL;
    posix_spawn_file_actions_t actions;
    if (posix_spawn_file_actions_init(&actions))
        goto setup;
    pid_t pid;
    int   e = posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO);
    if (!e)
        e = posix_spawnp(&pid, argv[0], &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    if (e) {
        fprintf(stderr, "%s: %s\n", argv[0], strerror(e));
        goto setup;
    }
    int status;
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR)
            goto setup;
    result =
        WIFEXITED(status) && !WEXITSTATUS(status)
            ? 0
            : failure(
                  stage,
                  WIFSIGNALED(status) ? 0x80000000u | WTERMSIG(status)
                                      : (unsigned)WEXITSTATUS(status),
                  NULL);
    goto done;
setup:
    failure(BUILD_SERVICE, BUILD_SETUP, "could not run recorded tool");
done:
    free(copies[0]);
    free(copies[1]);
    return result;
}

/* argv paths are chosen by build-app.sh or the service. Each job owns dir. */
static int build(struct recipe* r, const char* source, const char* dir) {
    char obj[PATH_MAX], elf[PATH_MAX], bin[PATH_MAX], symbols[PATH_MAX];
    if (strlen(dir) + 20 >= sizeof obj)
        return failure(0, BUILD_SETUP, "job path too long");
    snprintf(obj, sizeof obj, "%s/app.o", dir);
    snprintf(elf, sizeof elf, "%s/app.elf", dir);
    snprintf(bin, sizeof bin, "%s/app.bin", dir);
    snprintf(symbols, sizeof symbols, "%s/symbols", dir);
    const char* cc[] = { "-c", source, "-o", obj, NULL };
    if (invoke(BUILD_COMPILE, r->cc, NULL, cc, 2))
        return -1;
    const char* ld[] = { obj, "-o", r->flat ? bin : elf, NULL };
    if (invoke(BUILD_LINK, r->flat ? r->flat : r->ld, r->objects, ld, 2))
        return -1;
    if (r->flat)
        return 0;
    FILE* f = fopen(symbols, "w+");
    if (!f)
        return failure(0, BUILD_IO, strerror(errno));
    const char* nm[] = { elf, NULL };
    int         status = invoke(BUILD_LINK, r->nm, NULL, nm, fileno(f));
    if (status == 0) {
        rewind(f);
        char line[1024], address[32], name[128], type;
        int  found = 0;
        while (fgets(line, sizeof line, f))
            if (sscanf(line, "%31s %c %127s", address, &type, name) == 3 && !strcmp(name, "_start"))
                found += !strcmp(address, r->start);
        if (found != 1)
            status = failure(0, BUILD_OUTPUT, "wrong _start address");
    }
    fclose(f);
    const char* flatten[] = { "-O", "binary", elf, bin, NULL };
    return status ? status : invoke(BUILD_FLATTEN, r->copy, NULL, flatten, 2);
}

int main(int argc, char** argv) {
    if (argc != 5)
        return 2;
    if (!strcmp(argv[1], "--worker")) {
        /* The largest shipped object's 3 MiB. Bound every intermediate
         * independently of the final flat binary size, including core files. */
        struct rlimit file = { 64u << 20, 64u << 20 }, core = { 0, 0 };
        if ((getpgrp() != getpid() && setpgid(0, 0) < 0) || setrlimit(RLIMIT_FSIZE, &file) < 0
            || setrlimit(RLIMIT_CORE, &core) < 0)
        {
            perror("app-backend: worker limits");
            return 2;
        }
    }
    struct recipe r = { 0 };
    FILE*         f = fopen(argv[2], "r");
    int           ok = f && read_recipe(f, &r);
    if (f)
        fclose(f);
    /* Installed cc1 has a fixed toolchain. As in release-sdk, ambient
     * compiler paths and options never enter its tools' environment. */
    char* clean[] = { "PATH=/usr/bin:/bin", NULL };
    if (ok && r.flat && !strcmp(argv[1], "--direct"))
        environ = clean;
    int result = ok ? build(&r, argv[3], argv[4]) : failure(0, BUILD_SETUP, "invalid SDK record");
    if (!strcmp(argv[1], "--worker") && result)
        if (fwrite(&error, sizeof error, 1, stdout) != 1)
            return 2;
    return result != 0;
}
