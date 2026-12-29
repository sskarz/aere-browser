#define _GNU_SOURCE
#include "CAereLinux.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

int aere_pipe(int ends[2]) { return pipe2(ends, O_CLOEXEC); }

int aere_accept(int listener) { return accept4(listener, 0, 0, SOCK_CLOEXEC); }

int aere_peer(int fd, pid_t *pid, uid_t *uid) {
    struct ucred who;
    socklen_t size = sizeof who;
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &who, &size) != 0) return -1;
    *pid = who.pid;
    *uid = who.uid;
    return 0;
}

int aere_detach(void) {
    pid_t child = fork();
    if (child < 0) return -1;
    if (child > 0) _exit(0);
    if (setsid() < 0) return -1;
    child = fork();
    if (child < 0) return -1;
    if (child > 0) _exit(0);
    // What the starter left open: one that waits for it to be closed (Foundation's Process does) would wait for ever.
    for (int fd = 3; fd < 1024; fd++) close(fd);
    return 0;
}

void aere_big_stacks(void) {
    pthread_attr_t attributes;
    size_t size = 0;
    if (pthread_attr_init(&attributes) != 0) return;
    pthread_attr_getstacksize(&attributes, &size);
    if (size < 2 * 1024 * 1024 && pthread_attr_setstacksize(&attributes, 2 * 1024 * 1024) == 0) pthread_setattr_default_np(&attributes);
    pthread_attr_destroy(&attributes);
}

// In the child only: nothing here may take a lock or memory, because another thread may have held one at the fork.
static void close_from(int first) {
#ifdef SYS_close_range
    if (syscall(SYS_close_range, first, ~0U, 0) == 0) return;
#endif
    struct rlimit limit;
    long last = getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur != RLIM_INFINITY ? (long)limit.rlim_cur : 65536;
    for (long fd = first; fd < last; fd++) close((int)fd);
}

pid_t aere_spawn(const char *program, char *const arguments[], char *const environment[], const char *folder, const int ends[3], int *problem) {
    int report[2];
    if (pipe2(report, O_CLOEXEC) != 0) { *problem = errno; return -1; }
    sigset_t all, before;
    sigfillset(&all);
    // No handler of this program may run in the child.
    pthread_sigmask(SIG_SETMASK, &all, &before);
    pid_t child = fork();
    if (child == 0) {
        setpgid(0, 0);
        for (int number = 1; number < 65; number++) signal(number, SIG_DFL);
        // Out of the way of 0 to 3 first: each may be any number.
        int from[3], why = 0;
        for (int i = 0; i < 3 && why == 0; i++) if ((from[i] = fcntl(ends[i], F_DUPFD_CLOEXEC, 10)) < 0) why = errno;
        int out = fcntl(report[1], F_DUPFD_CLOEXEC, 10);
        for (int i = 0; i < 3 && why == 0; i++) if (dup2(from[i], i) < 0) why = errno;
        if (why == 0 && dup3(out, 3, O_CLOEXEC) < 0) why = errno;
        if (why == 0) {
            out = 3;
            close_from(4);
            if (folder && chdir(folder) != 0) why = errno;
        }
        if (why == 0) {
            sigset_t none;
            sigemptyset(&none);
            sigprocmask(SIG_SETMASK, &none, 0);
            execve(program, arguments, environment);
            why = errno;
        }
        ssize_t ignored = write(out, &why, sizeof why);
        (void)ignored;
        _exit(127);
    }
    int failed = errno;
    pthread_sigmask(SIG_SETMASK, &before, 0);
    close(report[1]);
    if (child < 0) {
        close(report[0]);
        *problem = failed;
        return -1;
    }
    int why = 0;
    ssize_t count;
    // Ends when the program starts, because the other end is closed by that.
    do count = read(report[0], &why, sizeof why); while (count < 0 && errno == EINTR);
    close(report[0]);
    if (count == (ssize_t)sizeof why) {
        while (waitpid(child, 0, 0) < 0 && errno == EINTR) {}
        *problem = why;
        return -1;
    }
    return child;
}

int aere_terminal(int ends[2]) {
    int own = -1;
    char name[128];
    int ours = posix_openpt(O_RDWR | O_NOCTTY | O_CLOEXEC);
    if (ours < 0) return -1;
    if (grantpt(ours) != 0 || unlockpt(ours) != 0 || ptsname_r(ours, name, sizeof name) != 0 || (own = open(name, O_RDWR | O_NOCTTY | O_CLOEXEC)) < 0) {
        close(ours);
        return -1;
    }
    ends[0] = ours;
    ends[1] = own;
    return 0;
}

pid_t aere_spawn_on(int terminal, const char *program, char *const arguments[], char *const environment[], const char *folder) {
    sigset_t all, before;
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &before);
    pid_t child = fork();
    if (child == 0) {
        setsid();
        for (int number = 1; number < 65; number++) signal(number, SIG_DFL);
        for (int i = 0; i < 3; i++) if (dup2(terminal, i) < 0) _exit(127);
        close_from(3);
        if (chdir(folder) != 0) _exit(127);
        sigset_t none;
        sigemptyset(&none);
        sigprocmask(SIG_SETMASK, &none, 0);
        execve(program, arguments, environment);
        _exit(127);
    }
    pthread_sigmask(SIG_SETMASK, &before, 0);
    return child;
}
