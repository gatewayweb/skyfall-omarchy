// The virtual pointer: buttons and the wheel, on a Wayland connection of its
// own that stays open while Skyfall runs.

#include "linux_desktop.h"
#include "virtual-pointer-client.h"

#include <errno.h>
#include <pthread.h>
#include <string.h>
#include <time.h>
#include <wayland-client.h>

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct wl_display *display;
static struct wl_seat *seat;
static struct zwlr_virtual_pointer_manager_v1 *manager;
static struct zwlr_virtual_pointer_v1 *pointer;

static void on_global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    (void)data;
    (void)version;
    if (!seat && !strcmp(interface, wl_seat_interface.name)) {
        seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    } else if (!manager && !strcmp(interface, zwlr_virtual_pointer_manager_v1_interface.name)) {
        manager = wl_registry_bind(registry, name, &zwlr_virtual_pointer_manager_v1_interface, 1);
    }
}

static void on_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data;
    (void)registry;
    (void)name;
}

static const struct wl_registry_listener registry_listener = {on_global, on_global_remove};

static void close_locked(void) {
    if (display) wl_display_disconnect(display);
    display = NULL;
    seat = NULL;
    manager = NULL;
    pointer = NULL;
}

static int open_locked(void) {
    if (pointer && wl_display_get_error(display) == 0) return 0;
    close_locked();
    display = wl_display_connect(NULL);
    if (!display) return -ENOTCONN;
    struct wl_registry *registry = wl_display_get_registry(display);
    wl_registry_add_listener(registry, &registry_listener, NULL);
    wl_display_roundtrip(display);
    wl_registry_destroy(registry);
    if (!manager) {
        close_locked();
        return -ENOTSUP;
    }
    pointer = zwlr_virtual_pointer_manager_v1_create_virtual_pointer(manager, seat);
    wl_display_roundtrip(display);
    return 0;
}

static uint32_t event_time(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint32_t)((uint64_t)t.tv_sec * 1000 + (uint64_t)t.tv_nsec / 1000000);
}

static int sent_locked(void) {
    zwlr_virtual_pointer_v1_frame(pointer);
    // A round trip, not a flush: the next step may read the screen.
    return wl_display_roundtrip(display) < 0 ? -EPIPE : 0;
}

int sf_pointer_open(void) {
    pthread_mutex_lock(&lock);
    int r = open_locked();
    pthread_mutex_unlock(&lock);
    return r;
}

int sf_pointer_button(uint32_t button, int pressed) {
    pthread_mutex_lock(&lock);
    int r = open_locked();
    if (r == 0) {
        zwlr_virtual_pointer_v1_button(pointer, event_time(), button,
                                       pressed ? WL_POINTER_BUTTON_STATE_PRESSED : WL_POINTER_BUTTON_STATE_RELEASED);
        r = sent_locked();
    }
    pthread_mutex_unlock(&lock);
    return r;
}

int sf_pointer_scroll(int horizontal, int notches) {
    pthread_mutex_lock(&lock);
    int r = open_locked();
    if (r == 0) {
        uint32_t axis = horizontal ? WL_POINTER_AXIS_HORIZONTAL_SCROLL : WL_POINTER_AXIS_VERTICAL_SCROLL;
        zwlr_virtual_pointer_v1_axis_source(pointer, WL_POINTER_AXIS_SOURCE_WHEEL);
        zwlr_virtual_pointer_v1_axis_discrete(pointer, event_time(), axis, wl_fixed_from_int(15 * notches), notches);
        r = sent_locked();
    }
    pthread_mutex_unlock(&lock);
    return r;
}

int sf_pointer_nudge(void) {
    pthread_mutex_lock(&lock);
    int r = open_locked();
    if (r == 0) {
        zwlr_virtual_pointer_v1_motion(pointer, event_time(), 0, 0);
        r = sent_locked();
    }
    pthread_mutex_unlock(&lock);
    return r;
}
