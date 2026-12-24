#define _GNU_SOURCE
#include "CAereLinux.h"
#include <fcntl.h>
#include <sys/socket.h>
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
