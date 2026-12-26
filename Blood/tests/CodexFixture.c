// Synthetic-store checks for native/Codex.c. Never reads the real home directory.
#include "Store.h"
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>

#define CHECK(ok) do { if (!(ok)) { fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #ok); exit(1); } } while (0)
#define T 1800000000LL

static char home[PATH_MAX];
static const char *const stores[] = {"state_5.sqlite", "thread_history_1.sqlite", "goals_1.sqlite"};

// MARK: Stand-ins for the lead's helpers

static int authorize(void *unused, int action, const char *table, const char *column, const char *db, const char *trigger) {
    static const char *const private[] = {"title", "preview", "first_user_message", "objective", "item_json"};
    (void)unused; (void)table; (void)db; (void)trigger;
    for (int i = 0; action == SQLITE_READ && column && i < 5; i++) CHECK(strcmp(column, private[i]));
    return SQLITE_OK;
}

sqlite3 *dashboard_open(const char *path) {
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, NULL) != SQLITE_OK) {
        sqlite3_close(db);
        return NULL;
    }
    CHECK(sqlite3_exec(db, "PRAGMA query_only=ON", NULL, NULL, NULL) == SQLITE_OK);
    sqlite3_set_authorizer(db, authorize, NULL);
    return db;
}

// Deliberately reuses one buffer, so the adapter must copy.
const char *dashboard_label(const char *label) {
    static char buffer[97];
    if (!*label || strlen(label) > 96 || strstr(label, "password")) return NULL;
    return strcpy(buffer, label);
}

// MARK: Fixtures

static void path_of(char out[PATH_MAX], const char *file) {
    CHECK(snprintf(out, PATH_MAX, "%s/.codex/%s", home, file) < PATH_MAX);
}

static void clear(void) {
    char path[PATH_MAX];
    for (int i = 0; i < 3; i++) { path_of(path, stores[i]); unlink(path); }
}

static void write_store(int store, const char *schema, const char *sql) {
    char path[PATH_MAX];
    sqlite3 *db;
    path_of(path, stores[store]);
    CHECK(sqlite3_open(path, &db) == SQLITE_OK);
    if (sqlite3_exec(db, schema, NULL, NULL, NULL) || sqlite3_exec(db, sql, NULL, NULL, NULL)) {
        fprintf(stderr, "%s\n", sqlite3_errmsg(db));
        exit(1);
    }
    sqlite3_close(db);
}

static void state(const char *sql) {
    write_store(0, "CREATE TABLE threads(id TEXT PRIMARY KEY, name TEXT, title TEXT, preview TEXT, first_user_message TEXT,"
        "agent_nickname TEXT, agent_role TEXT, created_at INTEGER, updated_at INTEGER, cwd TEXT, model TEXT,"
        "tokens_used INTEGER, archived INTEGER DEFAULT 0, attached_thread_parent_id TEXT);"
        "CREATE TABLE thread_spawn_edges(parent_thread_id TEXT, child_thread_id TEXT, status TEXT);", sql);
}

static void history(const char *sql, bool indexed) {
    write_store(1, indexed
        ? "CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, status TEXT, started_at INTEGER, completed_at INTEGER);"
          "CREATE TABLE thread_items(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, item_type TEXT, created_at_ms INTEGER, item_json TEXT);"
          "CREATE INDEX items ON thread_items(thread_id, turn_id, rollout_ordinal);"
        : "CREATE TABLE thread_turns(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, status TEXT, started_at INTEGER, completed_at INTEGER);"
          "CREATE TABLE thread_items(thread_id TEXT, turn_id TEXT, rollout_ordinal INTEGER, item_type TEXT, created_at_ms INTEGER, item_json TEXT);", sql);
}

static void goals(const char *sql) {
    write_store(2, "CREATE TABLE thread_goals(thread_id TEXT, objective TEXT, status TEXT, updated_at_ms INTEGER);", sql);
}

typedef struct { char id[129], parent[129], agent[97], task[97], project[97], model[97]; Observation row; } Seen;
static Seen seen[32];
static int count;

static void copy(char *out, size_t size, const char *value) {
    CHECK(!value || !strstr(value, "CANARY"));
    snprintf(out, size, "%s", value ? value : "(null)");
}

static void receive(void *context, const Observation *row) {
    CHECK(context == &count && count < 32);
    Seen *s = &seen[count++];
    copy(s->id, sizeof s->id, row->id);
    copy(s->parent, sizeof s->parent, row->parent);
    copy(s->agent, sizeof s->agent, row->agent);
    copy(s->task, sizeof s->task, row->task);
    copy(s->project, sizeof s->project, row->project);
    copy(s->model, sizeof s->model, row->model);
    s->row = *row;
    CHECK(row->input == -1 && row->output == -1 && row->calls == -1 && row->expires == 0);
}

static int read_all(void) {
    count = 0;
    return read_codex(home, T, receive, &count);
}

static const Seen *get(const char *id) {
    for (int i = 0; i < count; i++) if (!strcmp(seen[i].id, id)) return &seen[i];
    fprintf(stderr, "missing %s\n", id);
    exit(1);
}

// MARK: Tests

static void test_missing_stores(void) {
    clear();
    CHECK(read_all() < 0 && count == 0);
    state("INSERT INTO threads(id, updated_at) VALUES('a', 1800000000);");
    CHECK(read_all() == (1 | 4) && count == 1);
    CHECK(get("a")->row.evidence == 10 && get("a")->row.updated == T);
}

static void test_metadata(void) {
    clear();
    char sql[PATH_MAX + 2048];
    snprintf(sql, sizeof sql,
        "INSERT INTO threads(id, name, title, preview, first_user_message, cwd, updated_at) VALUES"
        "('named', 'Fix the parser', 'CANARY', 'CANARY', 'CANARY', '/work/compiler/', 1800000000),"
        "('unsafe', 'password: CANARY', 'CANARY', 'CANARY', 'CANARY', '%s', 1799999999),"
        "('bad id; CANARY', 'x', '', '', '', '/', 1799999998);"
        "INSERT INTO threads(id, agent_nickname, agent_role, model, tokens_used, archived, attached_thread_parent_id) VALUES"
        "('root', NULL, NULL, 'gpt-5', 0, 0, NULL), ('edge', 'Euclid', 'reviewer', NULL, NULL, 0, 'other'),"
        "('attached', NULL, 'reviewer', NULL, 42, 0, 'root'), ('selfish', NULL, NULL, NULL, -1, 0, 'selfish'),"
        "('archived', 'Hidden', NULL, NULL, 9, 1, NULL);"
        "INSERT INTO thread_spawn_edges VALUES('root', 'edge', 'open');", home);
    state(sql);
    history("", true);
    goals("");
    CHECK(read_all() == 8 && count == 6);
    CHECK(!strcmp(seen[0].id, "named") && !strcmp(seen[1].id, "unsafe")); // Most recent first.
    CHECK(!strcmp(get("named")->task, "Fix the parser") && !strcmp(get("named")->project, "compiler"));
    CHECK(!strcmp(get("unsafe")->task, "(null)") && !strcmp(get("unsafe")->project, "(null)"));
    const Seen *root = get("root"), *edge = get("edge"), *attached = get("attached"), *selfish = get("selfish");
    CHECK(!strcmp(root->agent, "Codex") && !strcmp(root->model, "gpt-5") && !strcmp(root->parent, "(null)"));
    CHECK(root->row.tokens == 0 && root->row.started == 0 && root->row.updated == 0 && root->row.evidence == 10);
    CHECK(!strcmp(edge->agent, "Euclid") && !strcmp(edge->parent, "root") && !strcmp(edge->model, "(null)"));
    CHECK(edge->row.tokens == -1);
    CHECK(!strcmp(attached->agent, "reviewer") && !strcmp(attached->parent, "root") && attached->row.tokens == 42);
    CHECK(!strcmp(selfish->parent, "(null)") && selfish->row.tokens == -1);
}

static void test_turns_items_goals(void) {
    clear();
    state("INSERT INTO threads(id, updated_at) VALUES('working', 1799990000), ('completed', 1799990000),"
          "('interrupted', 1799990000), ('failed', 1799990000), ('novel', 1799990000), ('none', 1799990000), ('future', 1800086400);");
    history("INSERT INTO thread_turns VALUES('working', 'turn1', 1, 'failed', 1799990000, 1799990005),"
            "('working', 'turn2', 2, 'inProgress', 1799992800, NULL),"
            "('completed', 'turn2', 2, 'completed', 1799995000, 1799996000), ('completed', 'turn1', 1, 'failed', 1799990000, 1799990005),"
            "('interrupted', 'turn1', 1, 'interrupted', 1799995000, 1799996000),"
            "('failed', 'turn1', 1, 'failed', 1799995000, 1799996000), ('novel', 'turn1', 1, 'somethingNew', 1799995000, NULL),"
            "('future', 'turn1', 1, 'inProgress', 1799992800, NULL);"
            "INSERT INTO thread_items VALUES('working', 'turn2', 3, 'commandExecution', 1799999980900, 'CANARY'),"
            "('working', 'turn2', 2, 'fileChange', 1799999990000, 'CANARY'), ('working', 'turn1', 9, 'plan', 1800000000000, 'CANARY'),"
            "('future', 'turn1', 1, 'CANARY type', 1799993000000, 'CANARY');", true);
    goals("INSERT INTO thread_goals VALUES('completed', 'CANARY', 'blocked', 1799994999999),"
          "('interrupted', 'CANARY', 'blocked', 1799995000000), ('interrupted', 'CANARY', 'complete', 1799995500000),"
          "('interrupted', 'CANARY', NULL, 1799995600000), ('failed', 'CANARY', 'blocked', 1799995000000),"
          "('none', 'CANARY', 'blocked', 1800000000000);");
    CHECK(read_all() == 0 && count == 7);
    const Observation *r = &get("working")->row;
    CHECK(r->evidence == 11 && r->item == 1 && r->updated == T - 20 && r->turn == T - 7200 && r->ended == 0);
    r = &get("completed")->row;
    CHECK(r->evidence == 12 && r->goal == 0 && r->ended == T - 4000 && r->updated == T - 4000);
    r = &get("interrupted")->row;
    CHECK(r->evidence == 13 && r->goal == 2);
    r = &get("failed")->row;
    CHECK(r->evidence == 14 && r->goal == 1);
    r = &get("novel")->row;
    CHECK(r->evidence == 10 && r->turn == T - 5000);
    r = &get("none")->row;
    CHECK(r->evidence == 10 && r->turn == 0 && r->goal == 0);
    r = &get("future")->row;
    CHECK(r->item == 0 && r->updated == T - 7000);
}

static void test_unindexed_items(void) {
    clear();
    state("INSERT INTO threads(id, updated_at) VALUES('a', 1799992800);");
    history("INSERT INTO thread_turns VALUES('a', 'turn1', 1, 'inProgress', 1799992800, NULL);"
            "INSERT INTO thread_items VALUES('a', 'turn1', 1, 'fileChange', 1800000000000, '');", false);
    goals("");
    CHECK(read_all() == 2);
    CHECK(get("a")->row.evidence == 11 && get("a")->row.item == 0 && get("a")->row.updated == T - 7200);
}

static void test_old_schema(void) {
    clear();
    write_store(0, "CREATE TABLE threads(id TEXT, updated_at INTEGER);", "INSERT INTO threads VALUES('a', 1800000000);");
    history("INSERT INTO thread_turns VALUES('a', 'turn1', 1, 'completed', 1799999990, 1799999995);", true);
    goals("");
    CHECK(read_all() == 16);
    CHECK(get("a")->row.evidence == 12 && get("a")->row.tokens == -1 && !strcmp(get("a")->agent, "Codex"));
    clear();
    write_store(0, "CREATE TABLE threads(name TEXT);", "");
    CHECK(read_all() < 0 && count == 0);
}

// Every read must release its connections.
static void test_no_leaked_handles(void) {
    test_turns_items_goals();
    struct rlimit limit;
    CHECK(!getrlimit(RLIMIT_NOFILE, &limit));
    limit.rlim_cur = 32;
    CHECK(!setrlimit(RLIMIT_NOFILE, &limit));
    for (int i = 0; i < 64; i++) CHECK(read_all() == 0 && count == 7);
}

int main(void) {
    const char *tmp = getenv("TMPDIR");
    char base[PATH_MAX], dir[PATH_MAX];
    CHECK(realpath(tmp ? tmp : "/tmp", base)); // Stores are opened with NOFOLLOW.
    CHECK(snprintf(home, sizeof home, "%s/codex-fixture.XXXXXX", base) < PATH_MAX && mkdtemp(home));
    path_of(dir, "");
    CHECK(!mkdir(dir, 0700));

    test_missing_stores();
    test_metadata();
    test_turns_items_goals();
    test_unindexed_items();
    test_old_schema();
    test_no_leaked_handles();

    clear();
    CHECK(!rmdir(dir) && !rmdir(home));
    puts("codex fixture: ok");
    return 0;
}
