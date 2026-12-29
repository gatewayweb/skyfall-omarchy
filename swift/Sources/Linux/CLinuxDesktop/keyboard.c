// The virtual keyboard: text in any script, and keys the person's own layout
// does not have. It brings a layout with just the characters it is about to
// type.
//
// Applications look at which key was pressed as well as at what it writes: a
// browser drops an "Å" that comes from the key where Escape is. So the
// characters only ever lie on keys that write something on a real keyboard.

#define _GNU_SOURCE
#include "linux_desktop.h"
#include "virtual-keyboard-client.h"

#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>

static const uint8_t writing_keys[] = {
    30, 31, 32, 33, 34, 35, 36, 37, 38, 39, 40, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 44,
    45, 46, 47, 48, 49, 50, 51, 52, 53, 2,  3,  4,  5,  6,  7,  8,  9,  10, 11, 12, 13, 41, 43,
};
#define WRITING_KEYS ((int)sizeof writing_keys)
enum { KEY_TAB = 15, KEY_ENTER = 28, KEY_SPACE = 57 };

typedef struct {
    struct wl_display *display;
    struct wl_seat *seat;
    struct zwp_virtual_keyboard_manager_v1 *manager;
    struct zwp_virtual_keyboard_v1 *keyboard;
} link_t;

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static void on_global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    link_t *l = data;
    (void)version;
    if (!l->seat && !strcmp(interface, wl_seat_interface.name)) {
        l->seat = wl_registry_bind(registry, name, &wl_seat_interface, 1);
    } else if (!l->manager && !strcmp(interface, zwp_virtual_keyboard_manager_v1_interface.name)) {
        l->manager = wl_registry_bind(registry, name, &zwp_virtual_keyboard_manager_v1_interface, 1);
    }
}

static void on_global_remove(void *data, struct wl_registry *registry, uint32_t name) {
    (void)data;
    (void)registry;
    (void)name;
}

static const struct wl_registry_listener registry_listener = {on_global, on_global_remove};

static void pause_ms(int ms) {
    struct timespec t = {ms / 1000, (long)(ms % 1000) * 1000000};
    while (nanosleep(&t, &t) < 0 && errno == EINTR) {}
}

static uint32_t event_time(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint32_t)((uint64_t)t.tv_sec * 1000 + (uint64_t)t.tv_nsec / 1000000);
}

static int open_link(link_t *l) {
    memset(l, 0, sizeof *l);
    l->display = wl_display_connect(NULL);
    if (!l->display) return -ENOTCONN;
    struct wl_registry *registry = wl_display_get_registry(l->display);
    wl_registry_add_listener(registry, &registry_listener, l);
    wl_display_roundtrip(l->display);
    wl_registry_destroy(registry);
    return l->manager && l->seat ? 0 : -ENOTSUP;
}

/// The person's own layout comes back when this keyboard goes.
static void drop_keyboard(link_t *l) {
    if (!l->keyboard) return;
    wl_display_roundtrip(l->display);
    zwp_virtual_keyboard_v1_destroy(l->keyboard);
    l->keyboard = NULL;
    wl_display_roundtrip(l->display);
}

static void close_link(link_t *l) {
    drop_keyboard(l);
    if (l->display) wl_display_disconnect(l->display);
}

/// A keyboard with `symbols[i]` on `keys[i]`. A new one each time: Hyprland
/// tells applications about another keyboard, and not about another layout of
/// the same one.
static int send_layout(link_t *l, const uint8_t *keys, char symbols[][32], int count) {
    int fd = memfd_create("skyfall-keymap", MFD_CLOEXEC);
    if (fd < 0) return -errno;
    FILE *f = fdopen(fd, "w");
    if (!f) {
        close(fd);
        return -errno;
    }
    fprintf(f, "xkb_keymap {\nxkb_keycodes \"skyfall\" {\nminimum = 8;\nmaximum = 255;\n");
    for (int i = 0; i < count; i++) fprintf(f, "<K%d> = %d;\n", keys[i], keys[i] + 8);
    fprintf(f, "indicator 1 = \"Caps Lock\";\n};\nxkb_types \"skyfall\" { include \"complete\" };\n"
               "xkb_compatibility \"skyfall\" { include \"complete\" };\nxkb_symbols \"skyfall\" {\n");
    for (int i = 0; i < count; i++) fprintf(f, "key <K%d> {[%s]};\n", keys[i], symbols[i]);
    fprintf(f, "};\n};\n");
    fputc(0, f);
    fflush(f);
    drop_keyboard(l);
    l->keyboard = zwp_virtual_keyboard_manager_v1_create_virtual_keyboard(l->manager, l->seat);
    zwp_virtual_keyboard_v1_keymap(l->keyboard, WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1, fd, (uint32_t)ftell(f));
    int r = wl_display_roundtrip(l->display) < 0 ? -EPIPE : 0;
    fclose(f);
    // An application reads the layout before the first key that uses it.
    pause_ms(15);
    return r;
}

// Applications that ask an input method about every key (Qt with fcitx) mix up
// what comes faster.
#ifndef KEY_MS
#define KEY_MS 3
#endif
static void tap(link_t *l, uint32_t key) {
    zwp_virtual_keyboard_v1_key(l->keyboard, event_time(), key, WL_KEYBOARD_KEY_STATE_PRESSED);
    wl_display_flush(l->display);
    pause_ms(KEY_MS);
    zwp_virtual_keyboard_v1_key(l->keyboard, event_time(), key, WL_KEYBOARD_KEY_STATE_RELEASED);
    wl_display_flush(l->display);
    pause_ms(KEY_MS);
}

int sf_keyboard_type(const uint32_t *text, int length, volatile int32_t *stop) {
    pthread_mutex_lock(&lock);
    link_t l;
    int r = open_link(&l), at = 0;
    while (r == 0 && at < length && !(stop && *stop)) {
        uint8_t keys[WRITING_KEYS + 3] = {KEY_TAB, KEY_ENTER, KEY_SPACE};
        char symbols[WRITING_KEYS + 3][32] = {"Tab", "Return", "space"};
        uint32_t characters[WRITING_KEYS + 3] = {'\t', '\n', ' '};
        int count = 3, end = at;
        // As much of the text as one layout has keys for.
        for (; end < length; end++) {
            int known = 0;
            while (known < count && characters[known] != text[end]) known++;
            if (known < count) continue;
            if (count == WRITING_KEYS + 3) break;
            keys[count] = writing_keys[count - 3];
            characters[count] = text[end];
            snprintf(symbols[count], sizeof symbols[count], "U%04X", text[end]);
            count++;
        }
        r = send_layout(&l, keys, symbols, count);
        for (; r == 0 && at < end && !(stop && *stop); at++) {
            int i = 0;
            while (characters[i] != text[at]) i++;
            tap(&l, keys[i]);
        }
        if (r == 0 && wl_display_roundtrip(l.display) < 0) r = -EPIPE;
    }
    close_link(&l);
    pthread_mutex_unlock(&lock);
    return r < 0 ? r : at;
}

int sf_keyboard_press(const char *symbol, uint32_t modifiers) {
    pthread_mutex_lock(&lock);
    link_t l;
    uint8_t key = writing_keys[0];
    char symbols[1][32];
    snprintf(symbols[0], sizeof symbols[0], "%s", symbol);
    int r = open_link(&l);
    if (r == 0) r = send_layout(&l, &key, symbols, 1);
    if (r == 0) {
        zwp_virtual_keyboard_v1_modifiers(l.keyboard, modifiers, 0, 0, 0);
        tap(&l, key);
        zwp_virtual_keyboard_v1_modifiers(l.keyboard, 0, 0, 0, 0);
        if (wl_display_roundtrip(l.display) < 0) r = -EPIPE;
    }
    close_link(&l);
    pthread_mutex_unlock(&lock);
    return r;
}
