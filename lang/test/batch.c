// Each fixture worker starts lang once. Fork a clean compiler for each command
// so globals, open files and a failing command cannot affect the next case.
#define _POSIX_C_SOURCE 200809L
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

int lang_test_batch(char* program, int (*run)(int, char**)) {
    // capture sends six NUL-terminated strings: stdout, stderr, command,
    // source, optional name and optional width. The reply is the exit status.
    char*  field[6] = { 0 };
    size_t cap[6] = { 0 };
    for (;;) {
        for (int i = 0; i < 6; i++) {
            ssize_t n = getdelim(&field[i], &cap[i], 0, stdin);
            if (n < 0 && i == 0 && feof(stdin))
                return 0;
            if (n < 1 || field[i][n - 1] != 0) {
                fputs("lang batch: incomplete fixture command\n", stderr);
                return 125;
            }
        }
        pid_t pid = fork();
        if (pid < 0) {
            perror("lang batch: fork");
            return 125;
        }
        if (pid == 0) {
            if (!freopen("/dev/null", "r", stdin) || !freopen(field[0], "w", stdout)
                || (strcmp(field[0], field[1]) == 0
                        ? dup2(STDOUT_FILENO, STDERR_FILENO) < 0
                        : !freopen(field[1], "w", stderr)))
                _exit(125);
            char* args[] = { program, field[2], field[3], field[4], field[5], NULL };
            int   argc = 3 + (field[4][0] != 0) + (field[5][0] != 0);
            args[argc] = NULL;
            int status = run(argc, args);
            _exit(fflush(stdout) || fflush(stderr) ? 125 : status);
        }
        int status;
        while (waitpid(pid, &status, 0) < 0) {
            if (errno == EINTR)
                continue;
            perror("lang batch: waitpid");
            return 125;
        }
        int code = WIFSIGNALED(status) ? 128 + WTERMSIG(status) : WEXITSTATUS(status);
        if (code == 125) {
            fprintf(
                stderr, "lang batch: %s %s failed (wait status %d)\n", field[2], field[3], status);
            return 125;
        }
        if (printf("%d\n", code) < 0 || fflush(stdout))
            return 125;
    }
}
