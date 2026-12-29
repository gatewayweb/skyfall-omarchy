// The C part of Skyfall's Linux layer: the accessibility bus (AT-SPI over
// sd-bus) and the virtual pointer (wlr-virtual-pointer). Swift owns every
// decision; this only reads and posts.
#ifndef LINUX_DESKTOP_H
#define LINUX_DESKTOP_H

#include <stdint.h>

/// One accessible object as it was when the tree was read.
typedef struct {
    int32_t parent;          // index into the tree; -1 for the root
    const char *bus;
    const char *path;
    const char *name;
    const char *description;
    const char *value;       // text of a field; NULL when it has none or is secret
    const char *placeholder;
    uint64_t states;
    uint32_t role;
    int32_t x, y, width, height;   // relative to the window
    uint8_t has_frame;
    uint8_t has_action;
    uint8_t has_editable_text;
    uint8_t has_text;
} sf_node;

typedef struct {
    sf_node *nodes;
    int32_t count;
    uint8_t truncated;       // the budget or the node limit ended the walk
    void *arena;
} sf_tree;

typedef struct {
    char bus[64];
    char name[128];
    int32_t pid;
} sf_app;

/// Tell toolkits that something reads their trees. Returns the previous value
/// (0 or 1), or a negative errno.
int sf_a11y_set_enabled(int enabled);
/// Turn accessibility on and keep it on while this process runs. The bus turns
/// it off again when its last listener leaves, and an application that starts
/// then (Chromium asks only once) stays unreadable until it starts again. May
/// be called often; it repairs a lost connection.
int sf_a11y_hold(void);
/// Applications on the accessibility bus; returns how many were written.
int sf_a11y_apps(sf_app *out, int capacity);
/// Read the subtree under `path`. `hidden` also walks what is not showing
/// (the items of closed menus). NULL when the application does not answer.
sf_tree *sf_a11y_tree(const char *bus, const char *path, int max_nodes, int max_depth, int budget_ms, int hidden);
void sf_a11y_tree_free(sf_tree *tree);

/// 1 on success, 0 when refused, negative errno otherwise.
int sf_a11y_do_action(const char *bus, const char *path, int index);
int sf_a11y_grab_focus(const char *bus, const char *path);
/// Scroll whatever it is in until it shows.
int sf_a11y_scroll_to(const char *bus, const char *path);
int sf_a11y_set_text(const char *bus, const char *path, const char *text);
int sf_a11y_select(const char *bus, const char *path, int start, int end);
/// The object's text from `start`, at most `max` characters; free() it.
char *sf_a11y_text(const char *bus, const char *path, int max);
/// The selected text; NULL when nothing is selected. free() it.
char *sf_a11y_selected_text(const char *bus, const char *path);

/// Called on the watcher's thread for each change an application reports.
typedef void (*sf_a11y_event)(const char *bus, const char *member, const char *detail, void *context);
int sf_a11y_watch(sf_a11y_event callback, void *context);
void sf_a11y_unwatch(void);

/// Virtual pointer. Absolute positions are set through Hyprland; this holds
/// buttons and the wheel. All return 0, or a negative errno.
int sf_pointer_open(void);
int sf_pointer_button(uint32_t button, int pressed);
/// Notches of a wheel: positive is down (or right).
int sf_pointer_scroll(int horizontal, int notches);
/// A move of nothing: makes the window under the pointer look at it again.
int sf_pointer_nudge(void);

/// Type characters (Unicode, "\n" for Return). Returns how many were typed, fewer
/// when `stop` became 1 on the way, or a negative errno.
int sf_keyboard_type(const uint32_t *text, int length, volatile int32_t *stop);
/// Press one key by its xkb name with modifiers held: 1 Shift, 4 Control, 8 Alt, 64 Super.
int sf_keyboard_press(const char *symbol, uint32_t modifiers);

/* -- Programs ----------------------------------------------------------- */

/// Start a program that goes on without Skyfall. 0, or a negative errno.
int sf_launch(const char *program, char *const arguments[]);
/// Returns when the session, systemd or Ctrl+C asks this program to end.
int sf_wait_for_end(void);

/* -- Sockets ------------------------------------------------------------ */

/* The process at the other end of a Unix socket, as the kernel knows it.
 * 0, or -1 when it cannot be told. */
int sf_peer(int socket, int *pid, unsigned *uid);

/// Someone used the mouse or the keyboard after `quiet_ms` without. What was
/// posted through the virtual pointer or keyboard counts too.
typedef void (*sf_activity_callback)(void *context);
int sf_activity_start(uint32_t quiet_ms, sf_activity_callback callback, void *context);
void sf_activity_stop(void);

#endif
