#include "Probe.h"
#include <spawn.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/wait.h>
#include <signal.h>
#include <stdio.h>
#include <errno.h>
#include <string.h>
#include <TargetConditionals.h>

// Diagnostic only: a simulator spawn is NOT proof of iPhone support.
int harnesser_probe(const char *binary, const char *home, const char *input, const char *output, const char *error) {
#if TARGET_OS_SIMULATOR
    posix_spawn_file_actions_t actions;
    int rc = posix_spawn_file_actions_init(&actions);
    if (rc) return rc;
    rc = posix_spawn_file_actions_addopen(&actions, 0, input, O_RDONLY, 0);
    if (!rc) rc = posix_spawn_file_actions_addopen(&actions, 1, output, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (!rc) rc = posix_spawn_file_actions_addopen(&actions, 2, error, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    char homeEnv[4096], codexEnv[4096];
    snprintf(homeEnv, sizeof(homeEnv), "HOME=%s", home);
    snprintf(codexEnv, sizeof(codexEnv), "CODEX_HOME=%s", home);
    char *env[] = {homeEnv, codexEnv, "PATH=/usr/bin:/bin", "RUST_LOG=error", NULL};
    char *args[] = {(char *)binary, "app-server", NULL};
    pid_t pid = 0;
    if (!rc) rc = posix_spawn(&pid, binary, &actions, NULL, args, env);
    posix_spawn_file_actions_destroy(&actions);
    if (rc) {
        FILE *log = fopen(error, "w");
        if (log) { fprintf(log, "posix_spawn failed: %s (%d)\n", strerror(rc), rc); fclose(log); }
        return rc;
    }
    int status = 0;
    for (int i = 0; i < 100; i++) {
        pid_t result = waitpid(pid, &status, WNOHANG);
        if (result == pid) return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        if (result < 0 && errno != EINTR) return errno;
        usleep(100000);
    }
    kill(pid, SIGKILL);
    while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return ETIMEDOUT;
#else
    return ENOTSUP;
#endif
}
