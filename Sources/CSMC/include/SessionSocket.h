#ifndef SESSION_SOCKET_H
#define SESSION_SOCKET_H
#include <sys/types.h>

int fan_socket_listen(const char *path);
int fan_socket_accept_root(int listener);
int fan_socket_connect(const char *path, uid_t owner, pid_t owner_pid);
int fan_stop_requested(void);
int fan_install_stop_signals(void);
#endif
