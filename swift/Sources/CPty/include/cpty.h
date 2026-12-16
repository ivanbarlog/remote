#ifndef CPTY_H
#define CPTY_H

#include <sys/types.h>

/// Forks a child on a new pseudo terminal and execs `path` with `argv` (NULL terminated).
/// The child keeps only stdin, stdout and stderr; every other descriptor is closed before exec. Its signal mask is
/// cleared and every signal has its default action.
/// Returns 0 on success and sets `*master` and `*pid`. Returns -1 with errno set on failure.
int cpty_spawn(const char *path, char *const argv[], unsigned short rows, unsigned short cols,
               int *master, pid_t *pid);

/// Sets the window size of the terminal behind `fd`. Returns 0 or -1 with errno set.
int cpty_resize(int fd, unsigned short rows, unsigned short cols);

/// Reads the window size of the terminal behind `fd`. Returns 0 or -1 with errno set.
int cpty_get_size(int fd, unsigned short *rows, unsigned short *cols);

/// Copies the path of the terminal device behind the master `fd` (for example /dev/ttys004). Returns 0 or -1.
int cpty_slave_name(int fd, char *buffer, unsigned long length);

#endif
