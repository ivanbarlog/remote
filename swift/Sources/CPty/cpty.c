#include "cpty.h"

#include <sys/ioctl.h>
#include <unistd.h>

#if defined(__APPLE__)
#include <util.h>
#else
#include <pty.h>
#endif

int cpty_spawn(const char *path, char *const argv[], unsigned short rows, unsigned short cols,
               int *master, pid_t *pid) {
    struct winsize ws = {.ws_row = rows, .ws_col = cols, .ws_xpixel = 0, .ws_ypixel = 0};
    pid_t p = forkpty(master, NULL, NULL, &ws);
    if (p < 0) {
        return -1;
    }
    if (p == 0) {
        execv(path, argv);
        _exit(127);
    }
    *pid = p;
    return 0;
}

int cpty_resize(int fd, unsigned short rows, unsigned short cols) {
    struct winsize ws = {.ws_row = rows, .ws_col = cols, .ws_xpixel = 0, .ws_ypixel = 0};
    return ioctl(fd, TIOCSWINSZ, &ws);
}
