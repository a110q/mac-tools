#include "SessionSocket.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static volatile sig_atomic_t stopping;
static void stop_signal(int signal_number) { stopping = 1; }

int fan_install_stop_signals(void) {
    struct sigaction action = { .sa_handler = stop_signal };
    sigemptyset(&action.sa_mask);
    return sigaction(SIGTERM, &action, NULL) || sigaction(SIGINT, &action, NULL) || sigaction(SIGHUP, &action, NULL);
}

static int address_for(const char *path, struct sockaddr_un *address) {
    if (strlcpy(address->sun_path, path, sizeof(address->sun_path)) >= sizeof(address->sun_path)) {
        errno = ENAMETOOLONG;
        return -1;
    }
    address->sun_family = AF_UNIX;
    address->sun_len = SUN_LEN(address);
    return 0;
}

static int close_with_errno(int fd, int error) {
    close(fd);
    errno = error;
    return -1;
}

int fan_socket_listen(const char *path) {
    struct sockaddr_un address = {0};
    if (address_for(path, &address)) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return fd;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0 ||
        bind(fd, (struct sockaddr *)&address, address.sun_len) < 0 || listen(fd, 2) < 0)
        return close_with_errno(fd, errno);
    return fd;
}

int fan_socket_accept_root(int listener) {
    int fd = accept(listener, NULL, NULL);
    if (fd < 0) return fd;
    uid_t user;
    gid_t group;
    if (getpeereid(fd, &user, &group) < 0 || user != 0) return close_with_errno(fd, EPERM);
    int no_sigpipe = 1;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ||
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &no_sigpipe, sizeof(no_sigpipe)) < 0)
        return close_with_errno(fd, errno);
    return fd;
}

int fan_socket_connect(const char *path, uid_t owner, pid_t owner_pid) {
    struct sockaddr_un address = {0};
    if (address_for(path, &address)) return -1;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return fd;
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || connect(fd, (struct sockaddr *)&address, address.sun_len) < 0)
        return close_with_errno(fd, errno);
    uid_t user;
    gid_t group;
    pid_t pid;
    socklen_t size = sizeof(pid);
    if (getpeereid(fd, &user, &group) < 0 || user != owner ||
        getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) < 0 || pid != owner_pid)
        return close_with_errno(fd, EPERM);
    int no_sigpipe = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &no_sigpipe, sizeof(no_sigpipe)) < 0)
        return close_with_errno(fd, errno);
    return fd;
}

int fan_stop_requested(void) {
    return stopping != 0;
}
