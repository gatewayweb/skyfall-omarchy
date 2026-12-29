#define _GNU_SOURCE
#include "linux_desktop.h"
#include <sys/socket.h>

int sf_peer(int socket, int *pid, unsigned *uid) {
    struct ucred who;
    socklen_t size = sizeof who;
    if (getsockopt(socket, SOL_SOCKET, SO_PEERCRED, &who, &size) != 0) return -1;
    *pid = who.pid;
    *uid = who.uid;
    return 0;
}
