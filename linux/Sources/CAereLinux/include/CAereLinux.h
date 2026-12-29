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

/// Room for deep work on the threads made from now on (musl gives 128 KB, and the main actor runs on such a thread).
void aere_big_stacks(void);
/// Starts a program with `ends` as its input, output and errors, in a process group of its own, and with nothing else of this
/// program's: no other file, no blocked or ignored signal. -1: it didn't start, and `problem` says why (an errno).
/// (`posix_spawn` can't close what it doesn't know, and Foundation's `Process` waits for all who got a copy of its files.)
pid_t aere_spawn(const char *program, char *const arguments[], char *const environment[], const char *folder, const int ends[3], int *problem);

/// A new terminal: the end Aere holds in `ends[0]`, the programs' in `ends[1]`.
int aere_terminal(int ends[2]);
/// Starts `program` in a session of its own on `terminal`, with nothing else open. Its pid, or -1.
pid_t aere_spawn_on(int terminal, const char *program, char *const arguments[], char *const environment[], const char *folder);

#endif
