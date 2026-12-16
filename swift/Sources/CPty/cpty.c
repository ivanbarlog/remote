#include "cpty.h"

#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include <util.h>

int cpty_spawn(const char *path, char *const argv[], unsigned short rows, unsigned short cols,
               int *master, pid_t *pid) {
    struct winsize ws = {.ws_row = rows, .ws_col = cols, .ws_xpixel = 0, .ws_ypixel = 0};
    pid_t p = forkpty(master, NULL, NULL, &ws);
    if (p < 0) {
        return -1;
    }
    if (p == 0) {
        // Start with a clean signal state. The parent may be a libdispatch worker thread, which blocks most
        // signals; a child inheriting that mask cannot be interrupted and never sees SIGCHLD.
        sigset_t empty;
        sigemptyset(&empty);
        sigprocmask(SIG_SETMASK, &empty, NULL);
        for (int sig = 1; sig < NSIG; sig++) {
            signal(sig, SIG_DFL);
        }
        // Do not leak the agent's sockets and pipes into the command (or a tmux server it starts).
        int limit = getdtablesize();
        for (int fd = 3; fd < limit; fd++) {
            close(fd);
        }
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

int cpty_get_size(int fd, unsigned short *rows, unsigned short *cols) {
    struct winsize ws;
    if (ioctl(fd, TIOCGWINSZ, &ws) != 0) {
        return -1;
    }
    *rows = ws.ws_row;
    *cols = ws.ws_col;
    return 0;
}

int cpty_slave_name(int fd, char *buffer, unsigned long length) {
    const char *name = ptsname(fd);
    if (name == NULL || strlen(name) + 1 > length) {
        return -1;
    }
    strcpy(buffer, name);
    return 0;
}
