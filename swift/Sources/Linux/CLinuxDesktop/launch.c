// Starting other programs, and hearing that Skyfall itself should end.
//
// A program inherits which signals are ignored and which are blocked. One that
// ignores SIGTERM or SIGPIPE behaves strangely, and so does everything started
// from it, such as the commands in a terminal.

#define _GNU_SOURCE
#include "linux_desktop.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static void *wait_for(void *pid) {
    while (waitpid((pid_t)(intptr_t)pid, NULL, 0) < 0 && errno == EINTR) {}
    return NULL;
}

// A program that inherits a socket keeps it open when Skyfall has ended: the
// panel in the bar would go on waiting for an answer from nobody.
static void keep_files_private(void) {
    DIR *open_files = opendir("/proc/self/fd");
    if (!open_files) return;
    for (struct dirent *entry; (entry = readdir(open_files));) {
        int file = atoi(entry->d_name);
        if (file <= 2) continue;
        int flags = fcntl(file, F_GETFD);
        if (flags >= 0 && !(flags & FD_CLOEXEC)) fcntl(file, F_SETFD, flags | FD_CLOEXEC);
    }
    closedir(open_files);
}

int sf_launch(const char *program, char *const arguments[]) {
    keep_files_private();
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_t files;
    sigset_t all, none;
    sigfillset(&all);
    sigemptyset(&none);
    posix_spawnattr_init(&attributes);
    posix_spawnattr_setsigdefault(&attributes, &all);
    posix_spawnattr_setsigmask(&attributes, &none);
    // A session of its own: it goes on when Skyfall ends.
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSID);
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&files, 1, "/dev/null", O_WRONLY, 0);
    posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0);
    pid_t pid = 0;
    int r = posix_spawn(&pid, program, &files, &attributes, arguments, environ);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attributes);
    if (r != 0) return -r;
    pthread_t thread;
    if (pthread_create(&thread, NULL, wait_for, (void *)(intptr_t)pid) == 0) pthread_detach(thread);
    return 0;
}

static int end_pipe[2] = {-1, -1};

static void on_end(int number) {
    (void)number;
    int before = errno;
    ssize_t written = write(end_pipe[1], "", 1);
    (void)written;
    errno = before;
}

int sf_wait_for_end(void) {
    if (pipe2(end_pipe, O_CLOEXEC) < 0) return -errno;
    // With a handler, and not ignored: what is started gets the default back.
    struct sigaction action = {.sa_handler = on_end, .sa_flags = SA_RESTART};
    sigemptyset(&action.sa_mask);
    sigaction(SIGTERM, &action, NULL);
    sigaction(SIGINT, &action, NULL);
    sigaction(SIGHUP, &action, NULL);
    char byte;
    while (read(end_pipe[0], &byte, 1) < 0 && errno == EINTR) {}
    return 0;
}
