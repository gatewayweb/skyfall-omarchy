// AT-SPI over sd-bus.
//
// Reading a window one property at a time costs a round trip each, a second or
// more for a browser. Here every request that can be made is on its way before
// the first answer is read, so a window costs a few round trips in depth and
// the rest is throughput.

#include "linux_desktop.h"

#include <errno.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <systemd/sd-bus.h>
#include <time.h>
#include <unistd.h>

#define ACCESSIBLE "org.a11y.atspi.Accessible"
#define COMPONENT "org.a11y.atspi.Component"
#define TEXT "org.a11y.atspi.Text"
#define PROPERTIES "org.freedesktop.DBus.Properties"
#define REGISTRY "org.a11y.atspi.Registry"
#define ROOT "/org/a11y/atspi/accessible/root"

#define CALL_TIMEOUT_US 900000ULL
// Text longer than this is a document: enough for a question about the screen.
#define MAX_VALUE_CHARS 4000
#define MAX_CHILDREN 400
#define MAX_DEPTH 48
// What a page has further down is read after the rest, for this long.
#define FURTHER_DOWN_MS 250

enum { ROLE_PASSWORD = 40, ROLE_TERMINAL = 60, ROLE_TEXT = 61, ROLE_ENTRY = 79, ROLE_COMBO = 11, ROLE_SPIN = 52 };
#define STATE_SHOWING (1ULL << 25)
#define STATE_VISIBLE (1ULL << 30)
#define STATE_EDITABLE (1ULL << 7)

static pthread_mutex_t bus_lock = PTHREAD_MUTEX_INITIALIZER;
static sd_bus *shared_bus;

static uint64_t now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000 + (uint64_t)t.tv_nsec / 1000000;
}

static int open_a11y_bus(sd_bus **out) {
    sd_bus *session = NULL, *bus = NULL;
    sd_bus_message *reply = NULL;
    const char *address = NULL;
    int r = sd_bus_open_user(&session);
    if (r < 0) return r;
    r = sd_bus_call_method(session, "org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", NULL, &reply, "");
    if (r >= 0) r = sd_bus_message_read(reply, "s", &address);
    if (r >= 0) r = sd_bus_new(&bus);
    if (r >= 0) r = sd_bus_set_address(bus, address);
    if (r >= 0) r = sd_bus_set_bus_client(bus, 1);
    if (r >= 0) r = sd_bus_start(bus);
    if (r >= 0) r = sd_bus_set_method_call_timeout(bus, CALL_TIMEOUT_US);
    sd_bus_message_unref(reply);
    sd_bus_flush_close_unref(session);
    if (r < 0) {
        sd_bus_flush_close_unref(bus);
        return r;
    }
    *out = bus;
    return 0;
}

// Call with the lock held.
static sd_bus *bus_locked(void) {
    if (shared_bus && sd_bus_is_open(shared_bus) > 0) return shared_bus;
    if (shared_bus) {
        sd_bus_flush_close_unref(shared_bus);
        shared_bus = NULL;
    }
    if (open_a11y_bus(&shared_bus) < 0) shared_bus = NULL;
    return shared_bus;
}

int sf_a11y_set_enabled(int enabled) {
    sd_bus *session = NULL;
    int before = 0;
    int r = sd_bus_open_user(&session);
    if (r < 0) return r;
    r = sd_bus_get_property_trivial(session, "org.a11y.Bus", "/org/a11y/bus", "org.a11y.Status", "IsEnabled", NULL, 'b', &before);
    if (r >= 0 && before != enabled) {
        r = sd_bus_set_property(session, "org.a11y.Bus", "/org/a11y/bus", "org.a11y.Status", "IsEnabled", NULL, "b", enabled);
    }
    sd_bus_flush_close_unref(session);
    return r < 0 ? r : before;
}

int sf_a11y_hold(void) {
    static pthread_mutex_t hold_lock = PTHREAD_MUTEX_INITIALIZER;
    static sd_bus *held;
    pthread_mutex_lock(&hold_lock);
    int r = 0;
    // Nothing is sent here but the end of the connection.
    while (held && (r = sd_bus_process(held, NULL)) > 0) {}
    if (held && (r < 0 || sd_bus_is_open(held) <= 0)) {
        sd_bus_close_unref(held);
        held = NULL;
    }
    if (!held) {
        r = open_a11y_bus(&held);
        if (r < 0) held = NULL;
        // Something that hardly ever happens, so that nothing is reported.
        else r = sd_bus_call_method(held, REGISTRY, "/org/a11y/atspi/registry", REGISTRY, "RegisterEvent", NULL, NULL,
                                    "sass", "object:announcement", 0, "");
    }
    int set = sf_a11y_set_enabled(1);
    pthread_mutex_unlock(&hold_lock);
    return r < 0 ? r : set < 0 ? set : 0;
}

int sf_a11y_apps(sf_app *out, int capacity) {
    pthread_mutex_lock(&bus_lock);
    sd_bus *bus = bus_locked();
    sd_bus_message *reply = NULL;
    int count = 0;
    if (!bus) {
        pthread_mutex_unlock(&bus_lock);
        return -ENOTCONN;
    }
    int r = sd_bus_call_method(bus, REGISTRY, ROOT, ACCESSIBLE, "GetChildren", NULL, &reply, "");
    if (r >= 0) r = sd_bus_message_enter_container(reply, 'a', "(so)");
    const char *name, *path;
    while (r > 0 && count < capacity && sd_bus_message_read(reply, "(so)", &name, &path) > 0) {
        snprintf(out[count].bus, sizeof out[count].bus, "%s", name);
        count++;
    }
    sd_bus_message_unref(reply);
    for (int i = 0; i < count; i++) {
        sd_bus_message *answer = NULL;
        uint32_t pid = 0;
        if (sd_bus_call_method(bus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                               "GetConnectionUnixProcessID", NULL, &answer, "s", out[i].bus) >= 0) {
            sd_bus_message_read(answer, "u", &pid);
        }
        sd_bus_message_unref(answer);
        out[i].pid = (int32_t)pid;
        char *title = NULL;
        out[i].name[0] = 0;
        if (sd_bus_get_property_string(bus, out[i].bus, ROOT, ACCESSIBLE, "Name", NULL, &title) >= 0 && title) {
            snprintf(out[i].name, sizeof out[i].name, "%s", title);
        }
        free(title);
    }
    pthread_mutex_unlock(&bus_lock);
    return r < 0 && count == 0 ? r : count;
}

// ---------------------------------------------------------------------------
// The tree
// ---------------------------------------------------------------------------

typedef struct chunk {
    struct chunk *next;
    size_t used, size;
    char data[];
} chunk;

typedef struct {
    sf_node *nodes;
    uint16_t *depth;
    int count, capacity, max_nodes, max_depth;
    int pending, hidden, truncated, root_answered;
    chunk *strings;
    sd_bus *bus;
    // Scrolled out of view, in the order they were found.
    int *later;
    int later_count, later_capacity;
} walk;

typedef struct {
    walk *w;
    int index;
} request;

static const char *keep(walk *w, const char *text) {
    size_t length = strlen(text) + 1;
    if (!w->strings || w->strings->size - w->strings->used < length) {
        size_t size = length > 65536 ? length : 65536;
        chunk *c = malloc(sizeof(chunk) + size);
        if (!c) return "";
        c->next = w->strings;
        c->used = 0;
        c->size = size;
        w->strings = c;
    }
    char *at = w->strings->data + w->strings->used;
    memcpy(at, text, length);
    w->strings->used += length;
    return at;
}

static int on_role(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_state(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_name(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_description(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_extents(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_interfaces(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_children(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_text(sd_bus_message *m, void *data, sd_bus_error *e);
static int on_attributes(sd_bus_message *m, void *data, sd_bus_error *e);

// `free` as the destroy callback: a request that never gets an answer, because
// the walk ran out of time, is let go with its slot.
#define ASK(w, i, handler, interface, member, ...)                                                              \
    do {                                                                                                        \
        request *rq = malloc(sizeof *rq);                                                                       \
        if (!rq) break;                                                                                         \
        *rq = (request){(w), (i)};                                                                              \
        sd_bus_slot *slot = NULL;                                                                               \
        if (sd_bus_call_method_async((w)->bus, &slot, (w)->nodes[i].bus, (w)->nodes[i].path, interface, member, \
                                     handler, rq, __VA_ARGS__) >= 0) {                                          \
            sd_bus_slot_set_destroy_callback(slot, free);                                                       \
            sd_bus_slot_set_floating(slot, 1);                                                                  \
            sd_bus_slot_unref(slot);                                                                            \
            (w)->pending++;                                                                                     \
        } else {                                                                                                \
            free(rq);                                                                                           \
        }                                                                                                       \
    } while (0)

static int add_node(walk *w, int parent, const char *bus, const char *path) {
    if (w->count >= w->max_nodes) {
        w->truncated = 1;
        return -1;
    }
    if (w->count == w->capacity) {
        int capacity = w->capacity ? w->capacity * 2 : 256;
        sf_node *nodes = realloc(w->nodes, (size_t)capacity * sizeof *nodes);
        if (!nodes) return -1;
        w->nodes = nodes;
        uint16_t *depth = realloc(w->depth, (size_t)capacity * sizeof *depth);
        if (!depth) return -1;
        w->depth = depth;
        w->capacity = capacity;
    }
    int index = w->count++;
    memset(&w->nodes[index], 0, sizeof(sf_node));
    w->nodes[index].parent = parent;
    w->nodes[index].bus = parent >= 0 && !strcmp(w->nodes[parent].bus, bus) ? w->nodes[parent].bus : keep(w, bus);
    w->nodes[index].path = keep(w, path);
    w->depth[index] = parent >= 0 ? (uint16_t)(w->depth[parent] + 1) : 0;
    ASK(w, index, on_role, ACCESSIBLE, "GetRole", "");
    ASK(w, index, on_state, ACCESSIBLE, "GetState", "");
    return index;
}

#define BEGIN                                   \
    (void)e;                                    \
    request *rq = data;                         \
    walk *w = rq->w;                            \
    int i = rq->index;                          \
    w->pending--;                               \
    if (sd_bus_message_is_method_error(m, NULL)) return 1

static int on_role(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    if (sd_bus_message_read(m, "u", &w->nodes[i].role) >= 0 && i == 0) w->root_answered = 1;
    return 1;
}

static int in_page(const walk *w, int i) {
    for (; i >= 0; i = w->nodes[i].parent) {
        uint32_t role = w->nodes[i].role;
        if (role == 82 || role == 95) return 1;
    }
    return 0;
}

static void read_node(walk *w, int i) {
    ASK(w, i, on_name, PROPERTIES, "Get", "ss", ACCESSIBLE, "Name");
    ASK(w, i, on_description, PROPERTIES, "Get", "ss", ACCESSIBLE, "Description");
    ASK(w, i, on_interfaces, ACCESSIBLE, "GetInterfaces", "");
    if (w->depth[i] < w->max_depth) ASK(w, i, on_children, ACCESSIBLE, "GetChildren", "");
}

static void read_later(walk *w, int i) {
    if (w->later_count == w->later_capacity) {
        int capacity = w->later_capacity ? w->later_capacity * 2 : 128;
        int *later = realloc(w->later, (size_t)capacity * sizeof *later);
        if (!later) return;
        w->later = later;
        w->later_capacity = capacity;
    }
    w->later[w->later_count++] = i;
}

static int on_state(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    const uint32_t *words = NULL;
    size_t bytes = 0;
    if (sd_bus_message_read_array(m, 'u', (const void **)&words, &bytes) < 0 || bytes < 8) return 1;
    w->nodes[i].states = (uint64_t)words[0] | (uint64_t)words[1] << 32;
    // What is on another tab is not on the screen, and nothing in it is. What
    // is further down a page can still be asked for: that comes last.
    if (i != 0 && !w->hidden && !(w->nodes[i].states & STATE_SHOWING)) {
        if ((w->nodes[i].states & STATE_VISIBLE) && in_page(w, i)) read_later(w, i);
        return 1;
    }
    read_node(w, i);
    return 1;
}

static int on_name(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    const char *text = NULL;
    if (sd_bus_message_read(m, "v", "s", &text) >= 0 && text && *text) w->nodes[i].name = keep(w, text);
    return 1;
}

static int on_description(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    const char *text = NULL;
    if (sd_bus_message_read(m, "v", "s", &text) >= 0 && text && *text) w->nodes[i].description = keep(w, text);
    return 1;
}

static int on_extents(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    sf_node *n = &w->nodes[i];
    if (sd_bus_message_read(m, "(iiii)", &n->x, &n->y, &n->width, &n->height) >= 0) n->has_frame = 1;
    return 1;
}

static int on_interfaces(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    const char *name;
    int component = 0;
    if (sd_bus_message_enter_container(m, 'a', "s") < 0) return 1;
    while (sd_bus_message_read(m, "s", &name) > 0) {
        if (!strcmp(name, COMPONENT)) component = 1;
        else if (!strcmp(name, "org.a11y.atspi.Action")) w->nodes[i].has_action = 1;
        else if (!strcmp(name, "org.a11y.atspi.EditableText")) w->nodes[i].has_editable_text = 1;
        else if (!strcmp(name, TEXT)) w->nodes[i].has_text = 1;
    }
    // 1 is "relative to the window": Wayland tells no client where it is.
    if (component) ASK(w, i, on_extents, COMPONENT, "GetExtents", "u", 1u);
    uint32_t role = w->nodes[i].role;
    int field = role == ROLE_ENTRY || role == ROLE_TEXT || role == ROLE_COMBO || role == ROLE_SPIN
        || (w->nodes[i].states & STATE_EDITABLE);
    // A password never leaves the application that asks for it.
    if (field && role != ROLE_PASSWORD) {
        if (w->nodes[i].has_text) ASK(w, i, on_text, TEXT, "GetText", "ii", 0, MAX_VALUE_CHARS);
        ASK(w, i, on_attributes, ACCESSIBLE, "GetAttributes", "");
    }
    return 1;
}

static int on_children(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    const char *bus, *path;
    int seen = 0;
    if (sd_bus_message_enter_container(m, 'a', "(so)") < 0) return 1;
    while (sd_bus_message_read(m, "(so)", &bus, &path) > 0) {
        if (!strcmp(path, "/org/a11y/atspi/null")) continue;
        if (++seen > MAX_CHILDREN) {
            w->truncated = 1;
            break;
        }
        if (add_node(w, i, bus, path) < 0) break;
    }
    return 1;
}

static int on_text(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    const char *text = NULL;
    if (sd_bus_message_read(m, "s", &text) >= 0 && text) w->nodes[i].value = keep(w, text);
    return 1;
}

static int on_attributes(sd_bus_message *m, void *data, sd_bus_error *e) {
    BEGIN;
    const char *key, *value;
    if (sd_bus_message_enter_container(m, 'a', "{ss}") < 0) return 1;
    while (sd_bus_message_read(m, "{ss}", &key, &value) > 0) {
        if (!strcmp(key, "placeholder-text") || !strcmp(key, "placeholder")) w->nodes[i].placeholder = keep(w, value);
    }
    return 1;
}

static void free_strings(chunk *c) {
    while (c) {
        chunk *next = c->next;
        free(c);
        c = next;
    }
}

sf_tree *sf_a11y_tree(const char *bus_name, const char *path, int max_nodes, int max_depth, int budget_ms, int hidden) {
    pthread_mutex_lock(&bus_lock);
    // A connection of its own: when the budget ends the walk, closing it drops
    // the answers still on their way.
    sd_bus *bus = NULL;
    if (open_a11y_bus(&bus) < 0) {
        pthread_mutex_unlock(&bus_lock);
        return NULL;
    }
    walk w = {.max_nodes = max_nodes, .max_depth = max_depth < MAX_DEPTH ? max_depth : MAX_DEPTH, .hidden = hidden, .bus = bus};
    uint64_t deadline = now_ms() + (uint64_t)budget_ms;
    add_node(&w, -1, bus_name, path);
    int next = 0, is_later = 0;
    while (w.pending > 0 || next < w.later_count) {
        // The part on the screen is complete.
        if (w.pending == 0) {
            if (!is_later) {
                uint64_t end = now_ms() + FURTHER_DOWN_MS;
                if (end < deadline) deadline = end;
                is_later = 1;
            }
            // In portions, so that the top of a very long page comes first.
            for (int end = next + 64; next < end && next < w.later_count; next++) read_node(&w, w.later[next]);
        }
        int r = sd_bus_process(bus, NULL);
        if (r < 0) break;
        uint64_t now = now_ms();
        if (now >= deadline) {
            if (!is_later) w.truncated = 1;
            break;
        }
        if (r == 0 && sd_bus_wait(bus, (deadline - now) * 1000) < 0) break;
    }
    sd_bus_close_unref(bus);
    pthread_mutex_unlock(&bus_lock);
    free(w.depth);
    free(w.later);
    if (!w.root_answered) {
        free(w.nodes);
        free_strings(w.strings);
        return NULL;
    }
    sf_tree *tree = malloc(sizeof *tree);
    if (!tree) {
        free(w.nodes);
        free_strings(w.strings);
        return NULL;
    }
    *tree = (sf_tree){w.nodes, w.count, (uint8_t)w.truncated, w.strings};
    return tree;
}

void sf_a11y_tree_free(sf_tree *tree) {
    if (!tree) return;
    free_strings(tree->arena);
    free(tree->nodes);
    free(tree);
}

// ---------------------------------------------------------------------------
// Acting on one object
// ---------------------------------------------------------------------------

#define CALL_BOOL(interface, member, ...)                                                               \
    pthread_mutex_lock(&bus_lock);                                                                      \
    sd_bus *bus = bus_locked();                                                                         \
    sd_bus_message *reply = NULL;                                                                       \
    int answer = 0;                                                                                     \
    int r = bus ? sd_bus_call_method(bus, bus_name, path, interface, member, NULL, &reply, __VA_ARGS__) \
                : -ENOTCONN;                                                                            \
    if (r >= 0) r = sd_bus_message_read(reply, "b", &answer);                                           \
    sd_bus_message_unref(reply);                                                                        \
    pthread_mutex_unlock(&bus_lock);                                                                    \
    return r < 0 ? r : answer

int sf_a11y_do_action(const char *bus_name, const char *path, int index) {
    CALL_BOOL("org.a11y.atspi.Action", "DoAction", "i", index);
}

int sf_a11y_grab_focus(const char *bus_name, const char *path) {
    CALL_BOOL(COMPONENT, "GrabFocus", "");
}

int sf_a11y_scroll_to(const char *bus_name, const char *path) {
    CALL_BOOL(COMPONENT, "ScrollTo", "u", 6u);  // anywhere on the screen
}

int sf_a11y_set_text(const char *bus_name, const char *path, const char *text) {
    CALL_BOOL("org.a11y.atspi.EditableText", "SetTextContents", "s", text);
}

int sf_a11y_select(const char *bus_name, const char *path, int start, int end) {
    CALL_BOOL(TEXT, "AddSelection", "ii", start, end);
}

// Call with the lock held.
static char *text_locked(sd_bus *bus, const char *bus_name, const char *path, int start, int end) {
    sd_bus_message *reply = NULL;
    const char *text = NULL;
    char *copy = NULL;
    if (sd_bus_call_method(bus, bus_name, path, TEXT, "GetText", NULL, &reply, "ii", start, end) >= 0
        && sd_bus_message_read(reply, "s", &text) >= 0 && text) {
        copy = strdup(text);
    }
    sd_bus_message_unref(reply);
    return copy;
}

char *sf_a11y_text(const char *bus_name, const char *path, int max) {
    pthread_mutex_lock(&bus_lock);
    sd_bus *bus = bus_locked();
    char *text = bus ? text_locked(bus, bus_name, path, 0, max) : NULL;
    pthread_mutex_unlock(&bus_lock);
    return text;
}

char *sf_a11y_selected_text(const char *bus_name, const char *path) {
    pthread_mutex_lock(&bus_lock);
    sd_bus *bus = bus_locked();
    sd_bus_message *reply = NULL;
    char *text = NULL;
    int32_t start = 0, end = 0;
    if (bus && sd_bus_call_method(bus, bus_name, path, TEXT, "GetSelection", NULL, &reply, "i", 0) >= 0
        && sd_bus_message_read(reply, "ii", &start, &end) >= 0 && end > start) {
        text = text_locked(bus, bus_name, path, start, end);
    }
    sd_bus_message_unref(reply);
    pthread_mutex_unlock(&bus_lock);
    return text;
}

// ---------------------------------------------------------------------------
// Changes
// ---------------------------------------------------------------------------

static pthread_mutex_t watch_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_t watch_thread;
static int watching, wake_fd = -1;
static atomic_int stop_watching;
static struct {
    sf_a11y_event callback;
    void *context;
} watcher;

static int on_event(sd_bus_message *m, void *data, sd_bus_error *e) {
    (void)data;
    (void)e;
    const char *detail = "";
    // The first argument of every AT-SPI event is its detail.
    sd_bus_message_read(m, "s", &detail);
    const char *sender = sd_bus_message_get_sender(m), *member = sd_bus_message_get_member(m);
    if (sender && member) watcher.callback(sender, member, detail ? detail : "", watcher.context);
    return 0;
}

static const char *const event_names[] = {
    "object:state-changed", "object:children-changed", "object:text-changed", "object:property-change",
    "object:active-descendant-changed", "object:selection-changed", "window:", "document:",
};

static void *watch_main(void *unused) {
    (void)unused;
    sd_bus *bus = NULL;
    if (open_a11y_bus(&bus) < 0) return NULL;
    sd_bus_add_match(bus, NULL, "type='signal',interface='org.a11y.atspi.Event.Object'", on_event, NULL);
    sd_bus_add_match(bus, NULL, "type='signal',interface='org.a11y.atspi.Event.Window'", on_event, NULL);
    sd_bus_add_match(bus, NULL, "type='signal',interface='org.a11y.atspi.Event.Document'", on_event, NULL);
    for (size_t i = 0; i < sizeof event_names / sizeof *event_names; i++) {
        sd_bus_call_method(bus, REGISTRY, "/org/a11y/atspi/registry", REGISTRY, "RegisterEvent", NULL, NULL, "sass",
                           event_names[i], 0, "");
    }
    while (!atomic_load(&stop_watching)) {
        int r = sd_bus_process(bus, NULL);
        if (r < 0) break;
        if (r > 0) continue;
        struct pollfd fds[2] = {{sd_bus_get_fd(bus), (short)sd_bus_get_events(bus), 0}, {wake_fd, POLLIN, 0}};
        uint64_t until = UINT64_MAX;
        int timeout = -1;
        if (sd_bus_get_timeout(bus, &until) >= 0 && until != UINT64_MAX) {
            uint64_t now = now_ms() * 1000;
            timeout = until <= now ? 0 : (int)((until - now) / 1000 + 1);
        }
        if (poll(fds, 2, timeout) < 0 && errno != EINTR) break;
    }
    // Leaving the bus takes the registrations back: applications stop
    // reporting once nobody listens.
    sd_bus_flush_close_unref(bus);
    return NULL;
}

int sf_a11y_watch(sf_a11y_event callback, void *context) {
    pthread_mutex_lock(&watch_lock);
    int r = 0;
    if (!watching) {
        watcher.callback = callback;
        watcher.context = context;
        atomic_store(&stop_watching, 0);
        wake_fd = eventfd(0, EFD_CLOEXEC);
        r = wake_fd < 0 ? -errno : -pthread_create(&watch_thread, NULL, watch_main, NULL);
        watching = r == 0;
    }
    pthread_mutex_unlock(&watch_lock);
    return r;
}

void sf_a11y_unwatch(void) {
    pthread_mutex_lock(&watch_lock);
    if (watching) {
        atomic_store(&stop_watching, 1);
        uint64_t one = 1;
        ssize_t written = write(wake_fd, &one, sizeof one);
        (void)written;
        pthread_join(watch_thread, NULL);
        close(wake_fd);
        wake_fd = -1;
        watching = 0;
    }
    pthread_mutex_unlock(&watch_lock);
}
