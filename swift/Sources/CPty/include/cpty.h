#ifndef CPTY_H
#define CPTY_H

#include <sys/types.h>

/// Forks a child on a new pseudo terminal and execs `path` with `argv` (NULL terminated).
/// Returns 0 on success and sets `*master` and `*pid`. Returns -1 with errno set on failure.
int cpty_spawn(const char *path, char *const argv[], unsigned short rows, unsigned short cols,
               int *master, pid_t *pid);

/// Sets the window size of the terminal behind `fd`. Returns 0 or -1 with errno set.
int cpty_resize(int fd, unsigned short rows, unsigned short cols);

/// Reads the window size of the terminal behind `fd`. Returns 0 or -1 with errno set.
int cpty_get_size(int fd, unsigned short *rows, unsigned short *cols);

#endif
