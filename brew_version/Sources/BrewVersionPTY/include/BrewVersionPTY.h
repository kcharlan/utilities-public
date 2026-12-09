#ifndef BREW_VERSION_PTY_H
#define BREW_VERSION_PTY_H
#include <sys/types.h>
int bv_pty_spawn(const char *path, char *const argv[], char *const envp[], int *master, int *ready, int *release, int *exec_error, pid_t *pid);
int bv_terminal_begin(void);
void bv_terminal_end(void);
int bv_terminal_cancelled(void);
void bv_terminal_reset_size(void);
int bv_terminal_resize(int master);
#endif
