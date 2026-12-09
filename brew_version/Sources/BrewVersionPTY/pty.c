#include "BrewVersionPTY.h"
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <unistd.h>
#include <util.h>

static void close_pair(int p[2]) { if (p[0] >= 0) close(p[0]); if (p[1] >= 0) close(p[1]); }
static pthread_mutex_t spawn_lock = PTHREAD_MUTEX_INITIALIZER;
static int cloexec_pipe(int p[2]) {
    if (pipe(p) < 0) return -1;
    if (fcntl(p[0], F_SETFD, FD_CLOEXEC) < 0 || fcntl(p[1], F_SETFD, FD_CLOEXEC) < 0) {
        int e = errno; close_pair(p); p[0] = p[1] = -1; errno = e; return -1;
    }
    return 0;
}
int bv_pty_spawn(const char *path, char *const argv[], char *const envp[], int *master, int *ready, int *release, int *exec_error, pid_t *pid) {
    int lock_error = pthread_mutex_lock(&spawn_lock);
    if (lock_error) { errno = lock_error; return -1; }
    int r[2] = {-1,-1}, g[2] = {-1,-1}, e[2] = {-1,-1};
    if (cloexec_pipe(r) < 0 || cloexec_pipe(g) < 0 || cloexec_pipe(e) < 0) goto fail;
    int pty = -1;
    pid_t child = forkpty(&pty, NULL, NULL, NULL);
    if (child < 0) goto fail;
    if (child == 0) {
        close(r[0]); close(g[1]); close(e[0]);
        struct sigaction action = {0}; action.sa_handler = SIG_DFL; sigemptyset(&action.sa_mask);
        sigaction(SIGINT, &action, NULL); sigaction(SIGTERM, &action, NULL); sigaction(SIGHUP, &action, NULL); sigaction(SIGQUIT, &action, NULL); sigaction(SIGPIPE, &action, NULL);
        sigaction(SIGWINCH, &action, NULL); sigaction(SIGTSTP, &action, NULL); sigaction(SIGTTIN, &action, NULL); sigaction(SIGTTOU, &action, NULL); sigaction(SIGCHLD, &action, NULL);
        sigset_t mask; sigemptyset(&mask); sigprocmask(SIG_SETMASK, &mask, NULL);
        char byte = 1; ssize_t n;
        do { n = write(r[1], &byte, 1); } while (n < 0 && errno == EINTR);
        close(r[1]);
        if (n != 1) _exit(126);
        do { n = read(g[0], &byte, 1); } while (n < 0 && errno == EINTR);
        close(g[0]);
        if (n != 1) _exit(126);
        if (chdir("/") == 0) execve(path, argv, envp);
        int error = errno; const char *p = (const char *)&error; size_t left = sizeof(error);
        while (left) { n = write(e[1], p, left); if (n < 0 && errno == EINTR) continue; if (n <= 0) break; p += n; left -= (size_t)n; }
        _exit(127);
    }
    if (fcntl(pty, F_SETFD, FD_CLOEXEC) < 0) {
        int error = errno;
        close(g[1]); g[1] = -1;
        close(pty);
        while (waitpid(child, NULL, 0) < 0 && errno == EINTR) {}
        errno = error;
        goto fail;
    }
    close(r[1]); close(g[0]); close(e[1]);
    *master = pty; *ready = r[0]; *release = g[1]; *exec_error = e[0]; *pid = child;
    pthread_mutex_unlock(&spawn_lock);
    return 0;
fail: {
    int error = errno; close_pair(r); close_pair(g); close_pair(e); pthread_mutex_unlock(&spawn_lock); errno = error; return -1;
}
}

#include <sys/ioctl.h>
#include <termios.h>
static struct termios saved_tty;
static int tty_saved;
static struct sigaction old_int, old_term, old_hup, old_pipe;
static volatile sig_atomic_t cancelled;
static int previous_master = -1;
static struct winsize previous_size;
static void terminal_cancel(int signal_number) { cancelled = signal_number; }
int bv_terminal_begin(void) {
    struct sigaction action = {0}, ignored = {0};
    action.sa_handler = terminal_cancel; sigemptyset(&action.sa_mask);
    ignored.sa_handler = SIG_IGN; sigemptyset(&ignored.sa_mask);
    cancelled = 0;
    if (sigaction(SIGINT, &action, &old_int)) return -1;
    if (sigaction(SIGTERM, &action, &old_term)) { sigaction(SIGINT, &old_int, NULL); return -1; }
    if (sigaction(SIGHUP, &action, &old_hup)) { sigaction(SIGTERM, &old_term, NULL); sigaction(SIGINT, &old_int, NULL); return -1; }
    if (sigaction(SIGPIPE, &ignored, &old_pipe)) { sigaction(SIGHUP, &old_hup, NULL); sigaction(SIGTERM, &old_term, NULL); sigaction(SIGINT, &old_int, NULL); return -1; }
    if (isatty(STDIN_FILENO)) {
        if (tcgetattr(STDIN_FILENO, &saved_tty)) { bv_terminal_end(); return -1; }
        struct termios raw = saved_tty;
        cfmakeraw(&raw);
        raw.c_lflag |= ISIG | NOFLSH;
        raw.c_cc[VINTR] = 3;
        raw.c_cc[VQUIT] = _POSIX_VDISABLE;
        raw.c_cc[VSUSP] = _POSIX_VDISABLE;
        if (tcsetattr(STDIN_FILENO, TCSANOW, &raw)) { bv_terminal_end(); return -1; }
        tty_saved = 1;
    }
    return 0;
}
void bv_terminal_end(void) {
    if (tty_saved) { tcsetattr(STDIN_FILENO, TCSANOW, &saved_tty); tty_saved = 0; }
    sigaction(SIGINT, &old_int, NULL); sigaction(SIGTERM, &old_term, NULL);
    sigaction(SIGHUP, &old_hup, NULL); sigaction(SIGPIPE, &old_pipe, NULL);
}
int bv_terminal_cancelled(void) { return cancelled; }
void bv_terminal_reset_size(void) { previous_master = -1; }
int bv_terminal_resize(int master) {
    struct winsize size;
    if (ioctl(STDIN_FILENO, TIOCGWINSZ, &size) < 0) return -1;
    if (master == previous_master && size.ws_row == previous_size.ws_row && size.ws_col == previous_size.ws_col && size.ws_xpixel == previous_size.ws_xpixel && size.ws_ypixel == previous_size.ws_ypixel) return 0;
    if (ioctl(master, TIOCSWINSZ, &size) < 0) return -1;
    previous_master = master; previous_size = size;
    return 0;
}
