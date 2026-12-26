// Streams Codex's local SQLite metadata. Only named metadata columns are selected:
// never titles, previews, messages, goal objectives, or item payloads.
//
// read_codex returns a negative value if threads are unavailable; discard any rows
// already received, since a failure can surface partway through. Otherwise it returns
// 0 or a sum of the flags below. Without HISTORY, evidence 10 means no turn was
// recorded (turn == 0) or its status is unrecognized.
#include "Store.h"
#include <limits.h>
#include <stdio.h>
#include <string.h>

enum { HISTORY = 1, ITEMS = 2, GOALS = 4, SKIPPED_IDS = 8, OLD_SCHEMA = 16 };
enum { TEXT_LIMIT = 4096, CLOCK_SKEW = 60 };

// MARK: Values

static const char *text(sqlite3_stmt *row, int i) {
    if (sqlite3_column_type(row, i) != SQLITE_TEXT) return NULL;
    const char *value = (const char *)sqlite3_column_text(row, i);
    int size = sqlite3_column_bytes(row, i);
    return value && size <= TEXT_LIMIT && strlen(value) == (size_t)size ? value : NULL;
}

static const char *identifier(const char *id) {
    if (!id) return NULL;
    size_t n = strspn(id, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-");
    return n >= 1 && n <= 128 && !id[n] ? id : NULL;
}

// Zero means unknown.
static double date(sqlite3_stmt *row, int i, double scale) {
    int type = sqlite3_column_type(row, i);
    if (type != SQLITE_INTEGER && type != SQLITE_FLOAT) return 0;
    double value = sqlite3_column_double(row, i) / scale;
    return value > 0 && value < 32503680000.0 ? value : 0;
}

// dashboard_label may reuse its storage, so keep a copy for the row.
static const char *label(const char *raw, char out[TEXT_LIMIT + 1]) {
    const char *safe = raw ? dashboard_label(raw) : NULL;
    if (!safe || strlen(safe) > TEXT_LIMIT) return NULL;
    return strcpy(out, safe);
}

// The last path component, unless the path is the root or the home directory.
static const char *project(const char *cwd, const char *home, char out[TEXT_LIMIT + 1]) {
    if (!cwd || cwd[0] != '/') return NULL;
    size_t end = strlen(cwd);
    while (end && cwd[end - 1] == '/') end--;
    if (!end || (strlen(home) == end && !memcmp(cwd, home, end))) return NULL;
    size_t start = end;
    while (cwd[start - 1] != '/') start--;
    char name[TEXT_LIMIT + 1];
    memcpy(name, cwd + start, end - start);
    name[end - start] = 0;
    return label(name, out);
}

static int evidence(const char *status) {
    static const char *const names[] = {"inProgress", "completed", "interrupted", "failed"};
    for (int i = 0; status && i < 4; i++) if (!strcmp(status, names[i])) return 11 + i;
    return 10;
}

static int item_kind(const char *type) {
    static const struct { const char *name; int kind; } kinds[] = {
        {"commandExecution", 1}, {"fileChange", 2}, {"webSearch", 3}, {"mcpToolCall", 4}, {"dynamicToolCall", 4},
        {"collabAgentToolCall", 5}, {"subAgentActivity", 5}, {"contextCompaction", 6}, {"agentMessage", 7},
        {"plan", 8}, {"imageGeneration", 9},
    };
    for (size_t i = 0; type && i < sizeof kinds / sizeof *kinds; i++)
        if (!strcmp(type, kinds[i].name)) return kinds[i].kind;
    return 0;
}

// MARK: Stores

static sqlite3 *open_store(const char *home, const char *file) {
    char path[PATH_MAX];
    int n = snprintf(path, sizeof path, "%s/.codex/%s", home, file);
    return n > 0 && (size_t)n < sizeof path ? dashboard_open(path) : NULL;
}

static sqlite3_stmt *prepare(sqlite3 *db, const char *sql) {
    sqlite3_stmt *statement = NULL;
    if (!db || sqlite3_prepare_v2(db, sql, -1, &statement, NULL) != SQLITE_OK) return NULL;
    return statement;
}

// Bit i is set when names[i] is a column of the table.
static unsigned columns(sqlite3 *db, const char *pragma, const char *const *names, int count) {
    unsigned found = 0;
    sqlite3_stmt *info = prepare(db, pragma);
    while (info && sqlite3_step(info) == SQLITE_ROW) {
        const char *name = text(info, 1);
        for (int i = 0; name && i < count; i++) if (!strcmp(name, names[i])) found |= 1u << i;
    }
    sqlite3_finalize(info);
    return found;
}

// The item table is large: look items up only when SQLite can use an index.
static sqlite3_stmt *prepare_items(sqlite3 *db) {
#define ITEM_QUERY "SELECT item_type, created_at_ms FROM thread_items " \
                   "WHERE thread_id = ?1 AND turn_id = ?2 ORDER BY rollout_ordinal DESC LIMIT 1"
    sqlite3_stmt *plan = prepare(db, "EXPLAIN QUERY PLAN " ITEM_QUERY);
    if (!plan) return NULL;
    bool scans = false;
    int rc;
    while ((rc = sqlite3_step(plan)) == SQLITE_ROW) {
        const char *detail = text(plan, 3);
        if (!detail || !strncmp(detail, "SCAN", 4)) scans = true;
    }
    sqlite3_finalize(plan);
    return rc == SQLITE_DONE && !scans ? prepare(db, ITEM_QUERY) : NULL;
}

// Steps to the first match. A failing store is dropped, so it is not retried for every thread.
static bool find(sqlite3_stmt **statement, const char *thread, const char *turn, int *flags, int flag) {
    if (!*statement) return false;
    sqlite3_reset(*statement);
    int rc = sqlite3_bind_text(*statement, 1, thread, -1, SQLITE_TRANSIENT);
    if (rc == SQLITE_OK && turn) rc = sqlite3_bind_text(*statement, 2, turn, -1, SQLITE_TRANSIENT);
    if (rc == SQLITE_OK) rc = sqlite3_step(*statement);
    if (rc == SQLITE_ROW) return true;
    if (rc != SQLITE_DONE) {
        sqlite3_finalize(*statement);
        *statement = NULL;
        *flags |= flag;
    }
    return false;
}

static sqlite3_stmt *prepare_threads(sqlite3 *db, int *flags) {
    enum { WANTED = 10, ARCHIVED = WANTED, COUNT };
    static const char *const names[COUNT] = {
        "id", "name", "agent_nickname", "agent_role", "created_at", "updated_at", "cwd", "model",
        "tokens_used", "attached_thread_parent_id", "archived"};
    static const char *const edge[] = {"parent_thread_id", "child_thread_id"};
    unsigned found = columns(db, "PRAGMA table_info(threads)", names, COUNT);
    if (!(found & 1)) return NULL;
    bool edges = columns(db, "PRAGMA table_info(thread_spawn_edges)", edge, 2) == 3;
    if (found != (1u << COUNT) - 1 || !edges) *flags |= OLD_SCHEMA;

    char sql[768] = "SELECT ";
    for (int i = 0; i < WANTED; i++) {
        if (!(found & 1u << i)) strlcat(sql, "NULL AS ", sizeof sql);
        strlcat(sql, names[i], sizeof sql);
        strlcat(sql, ", ", sizeof sql);
    }
    strlcat(sql, edges ? "(SELECT parent_thread_id FROM thread_spawn_edges WHERE child_thread_id = threads.id)" : "NULL",
            sizeof sql);
    strlcat(sql, " FROM threads", sizeof sql);
    if (found & 1u << ARCHIVED) strlcat(sql, " WHERE COALESCE(archived, 0) = 0", sizeof sql);
    strlcat(sql, " ORDER BY updated_at DESC", sizeof sql);
    return prepare(db, sql);
}

int read_codex(const char *home, int64_t now, Receive sink, void *context) {
    int flags = 0;
    sqlite3 *state = open_store(home, "state_5.sqlite");
    if (!state) return -1;
    sqlite3_stmt *threads = prepare_threads(state, &flags);
    if (!threads) { sqlite3_close(state); return -1; }

    // One read transaction per store keeps its lookups on a single snapshot.
    sqlite3 *history = open_store(home, "thread_history_1.sqlite"), *goal_store = open_store(home, "goals_1.sqlite");
    if (history) sqlite3_exec(history, "BEGIN", NULL, NULL, NULL);
    if (goal_store) sqlite3_exec(goal_store, "BEGIN", NULL, NULL, NULL);
    sqlite3_stmt *turns = prepare(history,
        "SELECT turn_id, status, started_at, completed_at FROM thread_turns "
        "WHERE thread_id = ?1 ORDER BY rollout_ordinal DESC, started_at DESC LIMIT 1");
    sqlite3_stmt *goals = prepare(goal_store,
        "SELECT status, updated_at_ms FROM thread_goals WHERE thread_id = ?1 AND typeof(status) = 'text' "
        "AND updated_at_ms > 0 AND updated_at_ms < 32503680000000 ORDER BY updated_at_ms DESC LIMIT 1");
    sqlite3_stmt *items = NULL;
    bool items_prepared = false;
    if (!turns) flags |= HISTORY;
    if (!goals) flags |= GOALS;

    int rc;
    while ((rc = sqlite3_step(threads)) == SQLITE_ROW) {
        const char *id = identifier(text(threads, 0));
        if (!id) { flags |= SKIPPED_IDS; continue; }

        char agent[TEXT_LIMIT + 1], task[TEXT_LIMIT + 1], folder[TEXT_LIMIT + 1], model[TEXT_LIMIT + 1];
        Observation row = {.id = id, .tokens = -1, .input = -1, .output = -1, .calls = -1, .evidence = 10};
        row.parent = identifier(text(threads, 10));
        if (!row.parent) row.parent = identifier(text(threads, 9));
        if (row.parent && !strcmp(row.parent, id)) row.parent = NULL;
        row.agent = label(text(threads, 2), agent);
        if (!row.agent) row.agent = label(text(threads, 3), agent);
        if (!row.agent) row.agent = "Codex";
        row.task = label(text(threads, 1), task);
        row.project = project(text(threads, 6), home, folder);
        row.model = label(text(threads, 7), model);
        row.started = (int64_t)date(threads, 4, 1);
        if (sqlite3_column_type(threads, 8) == SQLITE_INTEGER && sqlite3_column_int64(threads, 8) >= 0)
            row.tokens = sqlite3_column_int64(threads, 8);

        double seen[4] = {date(threads, 5, 1)};
        if (find(&turns, id, NULL, &flags, HISTORY)) {
            const char *turn = identifier(text(turns, 0));
            double started = date(turns, 2, 1), completed = date(turns, 3, 1);
            row.evidence = evidence(text(turns, 1));
            row.turn = (int64_t)started;
            seen[1] = started;
            seen[2] = completed;
            if (row.evidence != 11) {
                row.ended = (int64_t)completed;
            } else if (turn) {
                if (!items_prepared) {
                    items_prepared = true;
                    items = prepare_items(history);
                    if (!items) flags |= ITEMS;
                }
                if (find(&items, id, turn, &flags, ITEMS)) {
                    row.item = item_kind(text(items, 0));
                    seen[3] = date(items, 1, 1000);
                }
            }
            // A goal state set before the latest turn began is obsolete.
            if (started > 0 && find(&goals, id, NULL, &flags, GOALS) && date(goals, 1, 1000) >= started) {
                const char *status = text(goals, 0);
                row.goal = !status ? 0 : !strcmp(status, "blocked") ? 1 : !strcmp(status, "complete") ? 2 : 0;
            }
        }
        // Latest activity, ignoring timestamps from the future.
        double updated = 0;
        for (int i = 0; i < 4; i++)
            if (seen[i] > updated && seen[i] - (double)now <= CLOCK_SKEW) updated = seen[i];
        row.updated = (int64_t)updated;
        sink(context, &row);
    }

    sqlite3_finalize(items);
    sqlite3_finalize(turns);
    sqlite3_finalize(goals);
    sqlite3_finalize(threads);
    sqlite3_close(goal_store);
    sqlite3_close(history);
    sqlite3_close(state);
    return rc == SQLITE_DONE ? flags : -1;
}
