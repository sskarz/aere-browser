// (Linux host, 2026-12-23) The few calls that Swift's Glibc and Musl modules leave out.
#ifndef CAERELINUX_H
#define CAERELINUX_H

#include <sys/types.h>

/// A pipe whose ends no other program gets.
int aere_pipe(int ends[2]);
/// The next connection, closed to other programs from the start.
int aere_accept(int listener);
/// The program at the other end of a Unix socket.
int aere_peer(int fd, pid_t *pid, uid_t *uid);
/// Lets go of the terminal and the login that started this program. Returns only in the program that goes on.
int aere_detach(void);

#endif
