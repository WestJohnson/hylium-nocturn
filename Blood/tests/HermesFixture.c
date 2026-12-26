// Synthetic stores in a new temporary folder. Never touches the real ~/.hermes.
#include "Store.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define NOW 1800000000LL
#define COLUMNS "id TEXT PRIMARY KEY, source TEXT, parent_session_id TEXT, model TEXT, started_at REAL, ended_at REAL," \
    "end_reason TEXT, input_tokens INTEGER, output_tokens INTEGER, api_call_count INTEGER, cwd TEXT, git_repo_root TEXT," \
    "title TEXT, title_source TEXT, last_activity_at REAL, archived INTEGER DEFAULT 0, hidden INTEGER DEFAULT 0"
#define LEASES "CREATE TABLE session_turn_leases (conversation_id TEXT, acquired_at REAL, expires_at REAL);"
#define USAGE "cache_read_tokens INTEGER, cache_write_tokens INTEGER, reasoning_tokens INTEGER, estimated_cost_usd REAL," \
    "actual_cost_usd REAL, cost_status TEXT, billing_mode TEXT"
#define SCHEMA "CREATE TABLE sessions (" COLUMNS ");" LEASES

static int failures;
#define CHECK(test) ((test) ? (void)0 : (void)(failures++, fprintf(stderr, "line %d: %s\n", __LINE__, #test)))

typedef struct { Observation row; char text[6][128]; } Seen;
static Seen seen[32];
static int count;
static char file[1024];

// Reuses one buffer on purpose: the reader must copy each label.
const char *dashboard_label(const char *raw) {
    static char out[97];
    if (!*raw || strlen(raw) > 96 || strstr(raw, "password") || strchr(raw, '\n')) return NULL;
    strlcpy(out, raw, sizeof out);
    return out;
}

sqlite3 *dashboard_open(const char *path) {
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, NULL) == SQLITE_OK) return db;
    sqlite3_close(db);
    return NULL;
}

static void receive(void *context, const Observation *row) {
    CHECK(context == &count);
    if (count == 32) { CHECK(!"too many rows"); return; }
    Seen *copy = &seen[count++];
    copy->row = *row;
    const char **fields[] = {&copy->row.id, &copy->row.parent, &copy->row.agent,
                             &copy->row.task, &copy->row.project, &copy->row.model};
    for (int i = 0; i < 6; i++) {
        if (!*fields[i]) continue;
        CHECK(!strstr(*fields[i], "CANARY"));
        strlcpy(copy->text[i], *fields[i], sizeof copy->text[i]);
        *fields[i] = copy->text[i];
    }
}

static int read_store(void) {
    count = 0;
    return read_hermes("/CANARY/home", file, "dev", NOW, receive, &count);
}

static int load(const char *sql) {
    sqlite3 *db = NULL;
    unlink(file);
    CHECK(sqlite3_open(file, &db) == SQLITE_OK);
    CHECK(sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_close(db);
    return read_store();
}

static const Observation *get(const char *id) {
    static const Observation none = {.evidence = -99};
    for (int i = 0; i < count; i++) if (!strcmp(seen[i].row.id, id)) return &seen[i].row;
    fprintf(stderr, "missing row: %s\n", id);
    failures++;
    return &none;
}

static bool same(const char *a, const char *b) { return a && b ? !strcmp(a, b) : a == b; }

static void test_privacy(void) {
    CHECK(load(SCHEMA
        "CREATE TABLE messages (content TEXT); INSERT INTO messages VALUES ('CANARY message');"
        "INSERT INTO sessions (id, title, title_source, hidden) VALUES ('user', 'Fix the build', 'user', 0),"
        "('llm', 'Review release', 'llm', 0), ('derived', 'CANARY', 'derived', 0), ('unsourced', 'CANARY', NULL, 0),"
        "('unsafe', 'CANARY password', 'user', 0), ('hidden', 'CANARY', 'user', 1), ('/CANARY/path', NULL, NULL, 0);"
        "INSERT INTO sessions (id, source, title, title_source) VALUES ('child', 'subagent', 'CANARY', 'derived');"
        "INSERT INTO sessions (id, parent_session_id) VALUES ('kid', '/CANARY/path');"
        "INSERT INTO sessions (id, ended_at, end_reason) VALUES ('failed', 1799999000, 'error: CANARY detail');"
        "INSERT INTO sessions (id, title, title_source, model, cwd, git_repo_root) VALUES"
        "('repo', 'Task', 'user', 'model-x', '/CANARY/repo/sub', '/CANARY/dashboard/'),"
        "('home', NULL, NULL, NULL, '/CANARY/home/', NULL), ('dots', NULL, NULL, NULL, '/CANARY/home/a/..', NULL),"
        "('cwd', NULL, NULL, NULL, '/CANARY/work', '/CANARY/home'), ('root', NULL, NULL, NULL, '/', 'relative');") == 0);
    CHECK(count == 15);
    CHECK(same(get("user")->task, "Fix the build"));
    CHECK(same(get("llm")->task, "Review release"));
    const char *untitled[] = {"derived", "unsourced", "unsafe", "hidden"};
    for (int i = 0; i < 4; i++) CHECK(!get(untitled[i])->task);
    CHECK(same(get("child")->task, "Subagent task"));
    CHECK(get("failed")->evidence == 5);
    const Observation *repo = get("repo");
    CHECK(same(repo->task, "Task") && same(repo->project, "dashboard") && same(repo->model, "model-x"));
    CHECK(same(repo->agent, "dev"));
    CHECK(!get("home")->project && !get("dots")->project && !get("root")->project);
    CHECK(same(get("cwd")->project, "work"));
    const char *parent = get("kid")->parent;
    CHECK(parent && strlen(parent) == 71 && !strncmp(parent, "sha256-", 7));
    if (parent) get(parent); // the hashed parent matches its own row
}

static void test_states(void) {
    CHECK(load(SCHEMA
        "INSERT INTO sessions (id, source, ended_at, end_reason, last_activity_at, archived) VALUES"
        "('leased','cli',NULL,NULL,1799999100,0), ('expired','subagent',NULL,NULL,1799999990,0),"
        "('idle','cli',NULL,NULL,1799999995,0), ('archived','cli',NULL,NULL,1799999995,1),"
        "('failed','cli',1799999940,'cron_failed',NULL,0), ('blocked','cli',1799999940,'Blocked',NULL,0),"
        "('done','cli',1799999940,'user_exit',NULL,0), ('terror','cli',1799999940,'terror',NULL,0),"
        "('accent','cli',1799999940,'\xC3\xA9" "error errors',NULL,0),"
        "('recent','subagent',NULL,NULL,1799999970,0), ('quiet','subagent',NULL,NULL,1799996400,0);"
        "INSERT INTO session_turn_leases VALUES ('leased',1799999980,1800000060), ('leased',1799999500,1799999600),"
        "('expired',1799999100,1799999400), ('done',1799999910,1800000060), ('idle',1,'bad'), ('gone',1,2);") == 0);
    CHECK(count == 11);
    struct { const char *id; int evidence; } expected[] = {
        {"leased", 0}, {"expired", 0}, {"idle", 0}, {"archived", 3}, {"failed", 5}, {"blocked", 4}, {"done", 2},
        {"terror", 2}, {"accent", 2}, {"recent", 1}, {"quiet", 0}};
    for (int i = 0; i < 11; i++) CHECK(get(expected[i].id)->evidence == expected[i].evidence);
    CHECK(get("leased")->turn == NOW - 20 && get("leased")->expires == NOW + 60);
    CHECK(get("leased")->updated == NOW - 20);
    CHECK(get("expired")->expires == NOW - 600);
    CHECK(get("done")->ended == NOW - 60 && get("done")->turn == NOW - 90 && get("done")->expires == NOW + 60);
    CHECK(get("idle")->expires == 0 && get("idle")->turn == 0);
}

static void test_metrics_and_parents(void) {
    CHECK(load(SCHEMA
        "INSERT INTO sessions (id, input_tokens, output_tokens, api_call_count, parent_session_id) VALUES"
        "('absent',NULL,NULL,NULL,NULL), ('zero',0,0,0,'absent'), ('partial',10,NULL,1,'gone'), ('full',10,5,2,'full'),"
        "('negative',-1,5,-1,NULL), ('huge',9223372036854775807,1,1,NULL), ('text','many',1,1,NULL);") == 0);
    const Observation *row = get("absent");
    CHECK(row->tokens == -1 && row->input == -1 && row->output == -1 && row->calls == -1);
    CHECK(!row->started && !row->updated && !row->ended);
    row = get("zero");
    CHECK(row->tokens == 0 && row->input == 0 && row->calls == 0 && same(row->parent, "absent"));
    row = get("partial");
    CHECK(row->tokens == -1 && row->input == 10 && !row->parent);
    CHECK(get("full")->tokens == 15 && get("full")->calls == 2 && !get("full")->parent);
    CHECK(get("negative")->input == -1 && get("negative")->tokens == -1 && get("negative")->calls == -1);
    CHECK(get("huge")->tokens == -1 && get("huge")->input == INT64_MAX);
    CHECK(get("text")->input == -1 && get("text")->tokens == -1);
}

static void test_usage_and_cost(void) {
    CHECK(load("CREATE TABLE sessions (" COLUMNS ", " USAGE ");" LEASES
        "INSERT INTO sessions (id, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, reasoning_tokens,"
        " estimated_cost_usd, actual_cost_usd, cost_status, billing_mode) VALUES"
        "('exact',10,5,100,20,3,1.234567,0.29,'estimated','api'), ('round',1,1,0,0,0,0.0000014,0.0000016,'estimated',NULL),"
        "('zero',0,0,0,0,0,0,0,'estimated',NULL), ('absent',1,1,NULL,NULL,NULL,NULL,NULL,NULL,NULL),"
        "('unknown',1,1,1,1,1,0,NULL,'unknown',NULL), ('unstated',1,1,1,1,1,2.5,NULL,NULL,NULL),"
        "('included',1,1,1,1,1,0,NULL,'included',NULL), ('mode',1,1,1,1,1,0,NULL,'unknown','subscription_included'),"
        "('equivalent',1,1,1,1,1,2.5,NULL,'estimated','subscription_included'), ('whole',1,1,1,1,1,3,4,'estimated',NULL),"
        "('negative',1,1,-1,-1,-1,-0.0000001,-2,'estimated',NULL), ('text',1,1,'x','x',1.5,'x','x','estimated','x'),"
        "('blob',1,1,x'31',x'31',x'31',x'31',x'31',x'657374696d61746564',x'31'),"
        "('huge',1,1,9223372036854775807,0,0,9223372036854.775807,1e300,'estimated',NULL),"
        "('infinite',1,1,1,1,1,9e999,-9e999,'estimated',NULL);") == 0);
    struct { const char *id; int64_t tokens, read, write, reasoning, estimate, actual, included; } expected[] = {
        {"exact", 15, 100, 20, 3, 1234567, 290000, 0}, {"round", 2, 0, 0, 0, 1, 2, 0},
        {"zero", 0, 0, 0, 0, 0, 0, 0}, {"absent", 2, -1, -1, -1, -1, -1, 0},
        {"unknown", 2, 1, 1, 1, -1, -1, 0}, {"unstated", 2, 1, 1, 1, -1, -1, 0},
        {"included", 2, 1, 1, 1, -1, -1, 1}, {"mode", 2, 1, 1, 1, -1, -1, 1},
        {"equivalent", 2, 1, 1, 1, 2500000, -1, 1}, {"whole", 2, 1, 1, 1, 3000000, 4000000, 0},
        {"negative", 2, -1, -1, -1, -1, -1, 0}, {"text", 2, -1, -1, -1, -1, -1, 0},
        {"blob", 2, -1, -1, -1, -1, -1, 0}, {"huge", 2, INT64_MAX, 0, 0, -1, -1, 0},
        {"infinite", 2, 1, 1, 1, -1, -1, 0}};
    CHECK(count == 15);
    for (int i = 0; i < 15; i++) {
        const Observation *row = get(expected[i].id);
        bool match = row->tokens == expected[i].tokens && row->cache_read == expected[i].read
            && row->cache_write == expected[i].write && row->reasoning == expected[i].reasoning
            && row->estimate == expected[i].estimate && row->actual == expected[i].actual
            && row->included == expected[i].included;
        if (!match) fprintf(stderr, "usage row: %s\n", expected[i].id);
        CHECK(match);
    }

    // Stores from before these columns are complete, and one without a status cannot vouch for its estimate.
    CHECK(load(SCHEMA "INSERT INTO sessions (id) VALUES ('old');") == 0);
    const Observation *old = get("old");
    CHECK(old->cache_read == -1 && old->cache_write == -1 && old->reasoning == -1);
    CHECK(old->estimate == -1 && old->actual == -1 && old->included == 0);
    CHECK(load("CREATE TABLE sessions (" COLUMNS ", estimated_cost_usd REAL, cache_read_tokens INTEGER);" LEASES
               "INSERT INTO sessions (id, estimated_cost_usd, cache_read_tokens) VALUES ('some', 1.5, 7);") == 0);
    CHECK(get("some")->estimate == -1 && get("some")->cache_read == 7 && get("some")->cache_write == -1);
}

static void test_older_and_broken_stores(void) {
    CHECK(load("CREATE TABLE sessions (id TEXT, title TEXT); INSERT INTO sessions VALUES ('old','CANARY');") == 3);
    const Observation *old = get("old");
    CHECK(count == 1 && old->evidence == 6 && !old->task && old->tokens == -1 && old->calls == -1 && !old->expires);
    CHECK(load("CREATE TABLE sessions (" COLUMNS ");"
               "INSERT INTO sessions (id, source, last_activity_at) VALUES ('sub','subagent',1799999990);") == 2);
    CHECK(get("sub")->evidence == 1);
    CHECK(load("CREATE TABLE sessions (id TEXT);" LEASES
               "INSERT INTO sessions VALUES ('twice'), ('twice'), (NULL), (''), (CAST(x'ff' AS TEXT)), ('one');") == 5);
    CHECK(count == 2);
    CHECK(load(SCHEMA) == 0 && count == 0);
    CHECK(load("CREATE TABLE other (id TEXT);") == -1 && count == 0);

    sqlite3 *writer = NULL;
    load(SCHEMA);
    CHECK(sqlite3_open(file, &writer) == SQLITE_OK);
    CHECK(sqlite3_exec(writer, "BEGIN EXCLUSIVE", NULL, NULL, NULL) == SQLITE_OK);
    CHECK(read_store() == -2);
    sqlite3_close(writer);

    FILE *broken = fopen(file, "w");
    CHECK(broken && fputs("not a database, CANARY", broken) >= 0);
    if (broken) fclose(broken);
    CHECK(read_store() == -1 && count == 0);
    unlink(file);
    CHECK(read_store() == -1 && count == 0);
}

int main(void) {
    const char *temp = getenv("TMPDIR");
    char folder[900];
    snprintf(folder, sizeof folder, "%s/hermes-fixture-XXXXXX", temp ? temp : "/tmp");
    if (!mkdtemp(folder)) return perror("mkdtemp"), 1;
    snprintf(file, sizeof file, "%s/state.db", folder);
    test_privacy();
    test_states();
    test_metrics_and_parents();
    test_usage_and_cost();
    test_older_and_broken_stores();
    unlink(file);
    rmdir(folder);
    puts(failures ? "hermes fixture: FAILED" : "hermes fixture: ok");
    return failures != 0;
}
