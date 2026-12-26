// Reads session metadata from one Hermes profile store. Never reads messages or prompts,
// and never emits error text, end reasons, full paths, or hidden and derived titles.
#include "Store.h"
#include <CommonCrypto/CommonDigest.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

enum { TEXT_MAX = 4096, KEY_MAX = 129, RECENT = 300 };
enum { MISSING_COLUMNS = 1, NO_LEASES = 2, SKIPPED_ROWS = 4 };
enum { UNAVAILABLE = -1, BUSY = -2 };

// Selected in this order. HIDDEN, TITLE and TITLE_SOURCE are only used inside SQLite.
enum { ID, SOURCE, PARENT, MODEL, STARTED, ENDED, END_REASON, INPUT, OUTPUT, CALLS, CWD, REPO, ACTIVE, ARCHIVED,
       SELECTED, HIDDEN = SELECTED, TITLE, TITLE_SOURCE, COLUMNS };
enum { SAFE_TITLE = SELECTED, HAS_PARENT, USAGE, ACQUIRED = USAGE + 7, EXPIRES };
// Offsets from USAGE. Older stores lack these columns, which is not reported as partial.
enum { CACHE_READ, CACHE_WRITE, REASONING, ESTIMATE, ACTUAL, COST_STATUS, BILLING_MODE, USAGE_COLUMNS };
_Static_assert(ACQUIRED == USAGE + USAGE_COLUMNS, "usage columns sit before the lease columns");
static const char *const session_columns[COLUMNS] = {
    "id", "source", "parent_session_id", "model", "started_at", "ended_at", "end_reason", "input_tokens",
    "output_tokens", "api_call_count", "cwd", "git_repo_root", "last_activity_at", "archived",
    "hidden", "title", "title_source"};
static const char *const usage_columns[USAGE_COLUMNS] = {
    "cache_read_tokens", "cache_write_tokens", "reasoning_tokens", "estimated_cost_usd", "actual_cost_usd",
    "cost_status", "billing_mode"};
static const char *const lease_columns[3] = {"conversation_id", "acquired_at", "expires_at"};

static int failure(int code) {
    code &= 0xff;
    return code == SQLITE_BUSY || code == SQLITE_LOCKED ? BUSY : UNAVAILABLE;
}

// Sets one bit in *found for each named column the table has.
static int find_columns(sqlite3 *db, const char *table, const char *const *names, int count, unsigned *found) {
    sqlite3_stmt *row = NULL;
    int code = sqlite3_prepare_v2(db, "SELECT name FROM pragma_table_info(?1)", -1, &row, NULL);
    if (code == SQLITE_OK) code = sqlite3_bind_text(row, 1, table, -1, SQLITE_STATIC);
    if (code == SQLITE_OK) {
        while ((code = sqlite3_step(row)) == SQLITE_ROW) {
            const char *name = (const char *)sqlite3_column_text(row, 0);
            for (int i = 0; name && i < count; i++)
                if (sqlite3_stricmp(name, names[i]) == 0) *found |= 1u << i;
        }
    }
    sqlite3_finalize(row);
    return code == SQLITE_DONE ? SQLITE_OK : code;
}

static char *build_query(sqlite3 *db, unsigned has, unsigned usage, bool leases) {
    sqlite3_str *sql = sqlite3_str_new(db);
    sqlite3_str_appendall(sql, "SELECT ");
    for (int i = 0; i < SELECTED; i++)
        sqlite3_str_appendf(sql, has & 1u << i ? "s.%s, " : "NULL AS %s, ", session_columns[i]);
    // Derived titles can quote the chat, so filter them before they leave SQLite.
    if (has & 1u << TITLE && has & 1u << TITLE_SOURCE)
        sqlite3_str_appendf(sql, "CASE WHEN s.title_source IN ('user','llm')%s THEN s.title END, ",
                            has & 1u << HIDDEN ? " AND coalesce(s.hidden, 0) = 0" : "");
    else
        sqlite3_str_appendall(sql, "NULL, ");
    sqlite3_str_appendall(sql, has & 1u << PARENT
        ? "s.parent_session_id IN (SELECT id FROM sessions WHERE typeof(id) = 'text'), " : "0, ");
    for (int i = 0; i < USAGE_COLUMNS; i++)
        sqlite3_str_appendf(sql, usage & 1u << i ? "s.%s, " : "NULL AS %s, ", usage_columns[i]);
    // A bare column beside max() comes from the row that holds the maximum.
    sqlite3_str_appendall(sql, leases
        ? "l.acquired, l.expires FROM sessions s LEFT JOIN (SELECT conversation_id AS id, acquired_at AS acquired,"
          " max(expires_at) AS expires FROM session_turn_leases WHERE typeof(expires_at) IN ('integer','real')"
          " AND expires_at > 0 AND expires_at < 32503680000 GROUP BY conversation_id) l ON l.id = s.id"
        : "NULL, NULL FROM sessions s");
    sqlite3_str_appendall(sql, " ORDER BY s.id"); // makes repeated IDs adjacent
    return sqlite3_str_finish(sql);
}

static bool valid_utf8(const unsigned char *s, int length) {
    for (int i = 0; i < length;) {
        unsigned c = s[i++];
        if (c < 0x80) continue;
        int more = c >= 0xC2 && c <= 0xDF ? 1 : (c & 0xF0) == 0xE0 ? 2 : c >= 0xF0 && c <= 0xF4 ? 3 : 0;
        if (!more || i + more > length) return false;
        unsigned d = s[i];
        if ((c == 0xE0 && d < 0xA0) || (c == 0xED && d > 0x9F) || (c == 0xF0 && d < 0x90) || (c == 0xF4 && d > 0x8F))
            return false;
        while (more--) if ((s[i++] & 0xC0) != 0x80) return false;
    }
    return true;
}

// Valid until the next step. May contain NUL bytes, so use the length.
static const char *bytes(sqlite3_stmt *row, int column, int *length) {
    if (sqlite3_column_type(row, column) != SQLITE_TEXT) return NULL;
    const unsigned char *value = sqlite3_column_text(row, column);
    *length = sqlite3_column_bytes(row, column);
    return value && *length <= TEXT_MAX && valid_utf8(value, *length) ? (const char *)value : NULL;
}

static const char *text(sqlite3_stmt *row, int column) {
    int length = 0;
    const char *value = bytes(row, column, &length);
    return value && strlen(value) == (size_t)length ? value : NULL;
}

static int64_t integer(sqlite3_stmt *row, int column) { // -1 unknown
    if (sqlite3_column_type(row, column) != SQLITE_INTEGER) return -1;
    int64_t value = sqlite3_column_int64(row, column);
    return value >= 0 ? value : -1;
}

static int64_t date(sqlite3_stmt *row, int column) { // 0 unknown
    int type = sqlite3_column_type(row, column);
    if (type != SQLITE_INTEGER && type != SQLITE_FLOAT) return 0;
    double value = sqlite3_column_double(row, column);
    return value > 0 && value < 32503680000.0 ? (int64_t)value : 0;
}

static int64_t micro_usd(sqlite3_stmt *row, int column) { // -1 unknown
    int type = sqlite3_column_type(row, column);
    if (type != SQLITE_INTEGER && type != SQLITE_FLOAT) return -1;
    double value = sqlite3_column_double(row, column) * 1e6;
    return value >= 0 && value < 0x1p63 ? llround(value) : -1; // also rejects NaN and infinity
}

static bool equals(const char *a, const char *b) { return a && strcmp(a, b) == 0; }

static int64_t later(int64_t a, int64_t b) { return a > b ? a : b; }

// Copies, because dashboard_label may reuse its result between calls.
static const char *label(const char *raw, char out[TEXT_MAX + 1]) {
    const char *safe = raw ? dashboard_label(raw) : NULL;
    if (!safe || strlcpy(out, safe, TEXT_MAX + 1) > TEXT_MAX) return NULL;
    return out;
}

// Ordinary IDs pass through. Anything else could be private, so only its hash leaves.
static void make_key(const char *id, int length, char out[KEY_MAX]) {
    static const char plain[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.:-";
    if (length < KEY_MAX && strspn(id, plain) == (size_t)length) {
        memcpy(out, id, (size_t)length + 1);
        return;
    }
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(id, (CC_LONG)length, hash);
    memcpy(out, "sha256-", 7);
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(out + 7 + i * 2, 3, "%02x", hash[i]);
}

// Resolves repeated slashes, "." and ".." by text alone. False unless it is an absolute path below the root.
static bool normalize(const char *path, char out[TEXT_MAX + 1]) {
    if (!path || path[0] != '/' || strlen(path) > TEXT_MAX) return false;
    size_t used = 0;
    while (*path) {
        path += strspn(path, "/");
        size_t part = strcspn(path, "/");
        if (part == 2 && path[0] == '.' && path[1] == '.') {
            while (used && out[--used] != '/') {}
        } else if (part && !(part == 1 && path[0] == '.')) {
            out[used++] = '/';
            memcpy(out + used, path, part);
            used += part;
        }
        path += part;
    }
    out[used] = 0;
    return used > 0;
}

// Last path component only, and never the home folder, whose name is the user's.
static const char *project(const char *path, const char *home, char out[TEXT_MAX + 1]) {
    char full[TEXT_MAX + 1];
    if (!normalize(path, full) || strcmp(full, home) == 0) return NULL;
    return label(strrchr(full, '/') + 1, out);
}

// Matches whole words, so "terror" is not "error". Bytes above ASCII count as letters.
static bool has_word(const char *reason, const char *const *words) {
    while (reason && *reason) {
        size_t length = 0;
        while ((reason[length] | 32) >= 'a' && (reason[length] | 32) <= 'z') length++;
        bool clean = !(reason[length] & 0x80);
        for (int i = 0; clean && length && words[i]; i++)
            if (strlen(words[i]) == length && sqlite3_strnicmp(reason, words[i], (int)length) == 0) return true;
        reason += length;
        if (!clean) while (*reason & 0x80 || ((*reason | 32) >= 'a' && (*reason | 32) <= 'z')) reason++;
        else if (*reason) reason++;
    }
    return false;
}

static int32_t find_evidence(sqlite3_stmt *row, const Observation *seen, bool subagent, bool leases, int64_t now) {
    static const char *const failed[] = {"failed", "failure", "error", "crash", "crashed", "timeout", NULL};
    static const char *const blocked[] = {"blocked", NULL};
    const char *reason = text(row, END_REASON);
    if (has_word(reason, failed)) return 5;
    if (has_word(reason, blocked)) return 4;
    if (seen->ended) return 2;
    if (integer(row, ARCHIVED) > 0) return 3;
    int64_t active = date(row, ACTIVE);
    if (subagent && !seen->expires && active && active >= now - RECENT && active <= now + RECENT) return 1;
    return leases ? 0 : 6;
}

static void emit(sqlite3_stmt *row, const char *id, const char *agent, const char *home, bool leases, int64_t now,
                 Receive sink, void *context) {
    char parent[KEY_MAX], task[TEXT_MAX + 1], folder[TEXT_MAX + 1], model[TEXT_MAX + 1];
    const char *source = text(row, SOURCE);
    bool subagent = source && strcmp(source, "subagent") == 0;
    Observation seen = {
        .id = id, .agent = agent, .task = label(text(row, SAFE_TITLE), task), .model = label(text(row, MODEL), model),
        .started = date(row, STARTED), .ended = date(row, ENDED),
        .turn = date(row, ACQUIRED), .expires = date(row, EXPIRES),
        .tokens = -1, .input = integer(row, INPUT), .output = integer(row, OUTPUT), .calls = integer(row, CALLS),
        .cache_read = integer(row, USAGE + CACHE_READ), .cache_write = integer(row, USAGE + CACHE_WRITE),
        .reasoning = integer(row, USAGE + REASONING), .estimate = -1, .actual = micro_usd(row, USAGE + ACTUAL)};
    // On a subscription the estimate is an equivalent price, not a charge. Other statuses store placeholders.
    const char *status = text(row, USAGE + COST_STATUS);
    if (equals(status, "estimated")) seen.estimate = micro_usd(row, USAGE + ESTIMATE);
    seen.included = equals(status, "included") || equals(text(row, USAGE + BILLING_MODE), "subscription_included");
    if (!seen.task && subagent) seen.task = "Subagent task";
    seen.project = project(text(row, REPO), home, folder);
    if (!seen.project) seen.project = project(text(row, CWD), home, folder);
    int length = 0;
    const char *raw = sqlite3_column_int(row, HAS_PARENT) ? bytes(row, PARENT, &length) : NULL;
    if (raw && length) {
        make_key(raw, length, parent);
        if (strcmp(parent, id) != 0) seen.parent = parent;
    }
    seen.updated = later(later(seen.started, date(row, ACTIVE)), later(seen.ended, seen.turn));
    if (seen.input >= 0 && seen.output >= 0 && __builtin_add_overflow(seen.input, seen.output, &seen.tokens))
        seen.tokens = -1;
    seen.evidence = find_evidence(row, &seen, subagent, leases, now);
    sink(context, &seen);
}

// Positive results combine the partial flags above. After a negative result, discard any rows already received.
int read_hermes(const char *home, const char *dbfile, const char *agent, int64_t now, Receive sink, void *context) {
    sqlite3 *db = dashboard_open(dbfile);
    if (!db) return UNAVAILABLE;
    unsigned has = 0, usage = 0, lease = 0;
    int partial = 0;
    sqlite3_stmt *row = NULL;
    int code = find_columns(db, "sessions", session_columns, COLUMNS, &has);
    if (code == SQLITE_OK) code = find_columns(db, "sessions", usage_columns, USAGE_COLUMNS, &usage);
    if (code == SQLITE_OK) code = find_columns(db, "session_turn_leases", lease_columns, 3, &lease);
    if (code == SQLITE_OK && !(has & 1u << ID)) code = SQLITE_ERROR;
    if (code == SQLITE_OK) {
        if (has != (1u << COLUMNS) - 1) partial |= MISSING_COLUMNS;
        if (lease != 7) partial |= NO_LEASES;
        char *sql = build_query(db, has, usage, lease == 7);
        code = sql ? sqlite3_prepare_v2(db, sql, -1, &row, NULL) : SQLITE_NOMEM;
        sqlite3_free(sql);
    }
    if (code == SQLITE_OK) {
        char name[TEXT_MAX + 1], root[TEXT_MAX + 1], id[KEY_MAX], previous[KEY_MAX] = "";
        const char *safe_agent = label(agent, name);
        if (!normalize(home, root)) root[0] = 0;
        while ((code = sqlite3_step(row)) == SQLITE_ROW) {
            int length = 0;
            const char *raw = bytes(row, ID, &length);
            if (raw && length) make_key(raw, length, id);
            if (!raw || !length || strcmp(id, previous) == 0) {
                partial |= SKIPPED_ROWS;
                continue;
            }
            memcpy(previous, id, KEY_MAX);
            emit(row, id, safe_agent, root, lease == 7, now, sink, context);
        }
    }
    sqlite3_finalize(row);
    sqlite3_close(db);
    return code == SQLITE_DONE ? partial : failure(code);
}
