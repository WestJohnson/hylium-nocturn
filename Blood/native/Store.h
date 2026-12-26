#pragma once
#include <stdint.h>
#include <stdbool.h>
// An adapter borrows all pointers for the duration of sink(). Null means unknown.
// Counters use -1 for unknown, timestamps use Unix seconds (zero unknown).
typedef struct {
    const char *id, *parent, *agent, *task, *project, *model;
    int64_t started, updated, ended, turn, expires, tokens, input, output, calls;
    int32_t evidence, goal, item;
    int64_t cache_read, cache_write, reasoning, estimate, actual, included;
} Observation;
// Hermes evidence: 0 idle, 1 subagent, 2 ended, 3 archived, 4 blocked,
// 5 failed, 6 open with no lease table. Return lease acquired/expiry independently.
// Codex evidence: 10 unknown, 11 inProgress, 12 completed, 13 interrupted, 14 failed.
// goal: 0 none, 1 blocked, 2 complete (only if current relative to turn start).
// item: 0 unknown, 1 command, 2 file, 3 web, 4 tool, 5 collaboration,
// 6 compaction, 7 message, 8 plan, 9 image. No payloads.
typedef void (*Receive)(void *context, const Observation *row);
// 0 success, >0 partial (missing optional columns/store), <0 unavailable.
// Emit RAW source IDs (validated), not namespaced. Lead supplies dashboard_label:
// returns safe pointer or NULL; use on *all* labels, NOT ids. No free required.
const char *dashboard_label(const char *label);
int read_hermes(const char *home, const char *dbfile, const char *agent, int64_t now, Receive sink, void *context);
int read_codex(const char *home, int64_t now, Receive sink, void *context);
// Lead supplies read-only SQLite open; caller always closes handle on success.
#include <sqlite3.h>
sqlite3 *dashboard_open(const char *path);
