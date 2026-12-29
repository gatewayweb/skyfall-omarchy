// Whether anyone touches the mouse or the keyboard. Wayland does not say what
// was pressed, and this does not ask: only that something was.

#include "idle-notify-client.h"
#include "linux_desktop.h"

#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <unistd.h>
#include <wayland-client.h>

struct watch {
    struct wl_display *display;
    struct wl_seat *seat;
    struct ext_idle_notifier_v1 *notifier;
    uint32_t version;
    sf_activity_callback callback;
    void *context;
    int stop;
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_t thread;
static struct watch *running;

static void on_global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    struct watch *w = data;
    if (!w->seat && !strcmp(interface, wl_seat_interface.name)) {
        w->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    } else if (!w->notifier && !strcmp(interface, ext_idle_notifier_v1_interface.name)) {
        w->version = version < 2 ? version : 2;
        w->notifier = wl_registry_bind(registry, name, &ext_idle_notifier_v1_interface, w->version);
    }
}

static void on_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data;
    (void)registry;
    (void)name;
}

static const struct wl_registry_listener registry_listener = {on_global, on_global_remove};

static void on_idled(void *data, struct ext_idle_notification_v1 *notification) {
    (void)data;
    (void)notification;
}

static void on_resumed(void *data, struct ext_idle_notification_v1 *notification) {
    (void)notification;
    struct watch *w = data;
    w->callback(w->context);
}

static const struct ext_idle_notification_v1_listener notification_listener = {on_idled, on_resumed};

static void free_watch(struct watch *w) {
    if (w->display) wl_display_disconnect(w->display);
    if (w->stop >= 0) close(w->stop);
    free(w);
}

static void *listen_for_activity(void *data) {
    struct watch *w = data;
    struct pollfd fds[2] = {{wl_display_get_fd(w->display), POLLIN, 0}, {w->stop, POLLIN, 0}};
    for (;;) {
        while (wl_display_prepare_read(w->display) != 0) wl_display_dispatch_pending(w->display);
        wl_display_flush(w->display);
        int r = poll(fds, 2, -1);
        if ((r < 0 && errno != EINTR) || fds[1].revents || (fds[0].revents & (POLLERR | POLLHUP))) {
            wl_display_cancel_read(w->display);
            break;
        }
        if (fds[0].revents & POLLIN) {
            if (wl_display_read_events(w->display) < 0) break;
        } else {
            wl_display_cancel_read(w->display);
        }
        if (wl_display_dispatch_pending(w->display) < 0) break;
    }
    return NULL;
}

int sf_activity_start(uint32_t quiet_ms, sf_activity_callback callback, void *context) {
    sf_activity_stop();
    struct watch *w = calloc(1, sizeof *w);
    if (!w) return -ENOMEM;
    w->callback = callback;
    w->context = context;
    w->stop = eventfd(0, EFD_CLOEXEC);
    w->display = wl_display_connect(NULL);
    if (!w->display || w->stop < 0) {
        free_watch(w);
        return -ENOTCONN;
    }
    struct wl_registry *registry = wl_display_get_registry(w->display);
    wl_registry_add_listener(registry, &registry_listener, w);
    wl_display_roundtrip(w->display);
    if (!w->notifier || !w->seat) {
        free_watch(w);
        return -ENOTSUP;
    }
    // The second version is not held up by a video that keeps the screen on.
    struct ext_idle_notification_v1 *notification = w->version >= 2
        ? ext_idle_notifier_v1_get_input_idle_notification(w->notifier, quiet_ms, w->seat)
        : ext_idle_notifier_v1_get_idle_notification(w->notifier, quiet_ms, w->seat);
    ext_idle_notification_v1_add_listener(notification, &notification_listener, w);
    wl_display_flush(w->display);
    pthread_mutex_lock(&lock);
    int r = pthread_create(&thread, NULL, listen_for_activity, w);
    if (r == 0) running = w;
    pthread_mutex_unlock(&lock);
    if (r != 0) free_watch(w);
    return -r;
}

void sf_activity_stop(void) {
    pthread_mutex_lock(&lock);
    struct watch *w = running;
    pthread_t ending = thread;
    running = NULL;
    pthread_mutex_unlock(&lock);
    if (!w) return;
    eventfd_write(w->stop, 1);
    // From the callback itself the thread cannot wait for its own end.
    if (pthread_equal(ending, pthread_self())) {
        pthread_detach(ending);
        return;
    }
    pthread_join(ending, NULL);
    free_watch(w);
}
