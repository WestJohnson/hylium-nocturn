#import "Discovery.h"
#include <assert.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <unistd.h>

static const int64_t now = 1700000000;
static NSString *const beats = @".local/state/hylium/agents/";

static NSString *path(NSString *base, NSString *relative) {
    return [base stringByAppendingPathComponent:relative];
}
static NSString *folder(NSString *base, NSString *relative) {
    NSString *dir = path(base, relative);
    assert([NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
    return dir;
}
static NSString *put(NSString *home, NSString *relative, id value) {
    NSString *file = path(home, relative);
    folder(home, [relative stringByDeletingLastPathComponent]);
    NSData *data = [value isKindOfClass:NSData.class] ? value : [value isKindOfClass:NSString.class] ?
        [value dataUsingEncoding:NSUTF8StringEncoding] : [NSJSONSerialization dataWithJSONObject:value options:0 error:NULL];
    assert([data writeToFile:file atomically:NO]);
    return file;
}
static NSString *beat(NSString *home, NSString *name, id data) {
    return put(home, path(beats, [name stringByAppendingString:@".json"]), data);
}
static NSArray *scan(NSString *home, BOOL warnings) {
    NSData *data = discoverAgents(home, now);
    assert(data.length && data.length <= 131072);
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    for (NSString *bad in @[@"private", @"fixture_user", @"sk-", @"password", @"/", @"curl", @"secret"])
        assert([text rangeOfString:bad options:NSCaseInsensitiveSearch].location == NSNotFound);
    NSDictionary *snapshot = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    assert(snapshot.count == 4 && [snapshot[@"v"] isEqual:@1] && [snapshot[@"captured"] isEqual:@(now)]);
    if (([snapshot[@"warnings"] integerValue] > 0) != warnings)
        fprintf(stderr, "%s: unexpected warnings: %s\n", home.lastPathComponent.UTF8String, text.UTF8String);
    assert([snapshot[@"warnings"] isKindOfClass:NSNumber.class] && ([snapshot[@"warnings"] integerValue] > 0) == warnings);
    NSArray *rows = snapshot[@"agents"];
    assert([rows isKindOfClass:NSArray.class] && rows.count <= 128);
    NSMutableSet *ids = [NSMutableSet set];
    for (NSDictionary *r in rows) {
        assert(r.count == 10);
        for (NSString *key in @[@"id", @"source", @"name", @"status", @"updated", @"started", @"tokens", @"model", @"project", @"task"])
            assert(r[key]);
        NSString *key = r[@"id"];
        assert(key.length == 32 && [key rangeOfString:@"[^0-9a-f]" options:NSRegularExpressionSearch].location == NSNotFound);
        assert(![ids containsObject:key]);
        [ids addObject:key];
    }
    return rows;
}
static void heartbeats(NSString *home) {
    assert(scan(home, NO).count == 0);
    beat(home, @"private", @{@"name":@"Builder", @"task":@"Review build", @"project":@"demo", @"model":@"mini-1",
        @"updated":@(now-599), @"started":@(now-600), @"status":@"working", @"tokens":@0,
        @"id":@"private", @"command":@"private", @"session_id":@"private"});
    NSArray *rows = scan(home, NO);
    assert(rows.count == 1);
    NSString *key = rows[0][@"id"];
    NSDictionary *expected = @{@"id":key, @"name":@"Builder", @"source":@"custom", @"task":@"Review build", @"project":@"demo",
        @"model":@"mini-1", @"updated":@(now-599), @"started":@(now-600), @"status":@"working", @"tokens":@0};
    assert([rows[0] isEqual:expected]);
    beat(home, @"private", @{@"name":@"fixture_USER", @"updated":@(now-600), @"status":@"working", @"started":@(now),
        @"tokens":@YES, @"project":@"/private/dir", @"task":@"curl private", @"model":@"sk-demo"});
    beat(home, @"b", @{@"name":@"root", @"updated":@(now+60), @"started":@YES, @"tokens":@-2, @"status":@[],
        @"project":@"abc..xyz", @"task":@"API key private", @"model":@"ABCDEFGHIJKLMNOPQRSTUVWXYZ"});
    rows = scan(home, NO);
    assert(rows.count == 2 && [rows[0][@"id"] isEqual:key] && [rows[0][@"status"] isEqual:@"stale"]);
    assert([rows[1][@"status"] isEqual:@"unknown"]);
    for (NSDictionary *r in rows) {
        assert([r[@"name"] isEqual:@"Custom"]);
        for (NSString *field in @[@"task", @"project", @"model", @"started", @"tokens"]) assert(r[field] == NSNull.null);
    }
    NSArray *sources = @[@"openclaw", @"claude", @"cursor", @"crewai", @"langgraph", @"autogen", @"python", @"node", @"custom"];
    for (NSString *source in sources) beat(home, source, @{@"source":source, @"updated":@(now), @"tokens":@(INT64_MAX)});
    rows = scan(home, NO);
    assert(rows.count == sources.count+2);
    for (NSString *source in sources) {
        BOOL found = NO;
        for (NSDictionary *r in rows) if ([r[@"source"] isEqual:source] && [r[@"tokens"] isEqual:@(INT64_MAX)]) found = YES;
        assert(found);
    }
}
static void invalid(NSString *home) {
    int n = 0;
    for (id bad in @[@{}, @[], @"{", @"{\"updated\":1.0}", @"{\"updated\":true}", @{@"updated":@0},
                     @{@"updated":@(now+61)}, @{@"updated":@"4"}, @{@"updated":@(now), @"source":@"private"},
                     @{@"updated":@(now), @"source":NSNull.null}, [NSData dataWithBytes:"\xff" length:1]])
        beat(home, [@(n++) stringValue], bad);
    NSString *json = @"{\"updated\":1700000000,\"tokens\":0.5}";
    beat(home, @"max", [json stringByPaddingToLength:8192 withString:@" " startingAtIndex:0]);
    beat(home, @"large", [json stringByPaddingToLength:8193 withString:@" " startingAtIndex:0]);
    beat(home, @"overflow", @"{\"updated\":1700000000,\"tokens\":9223372036854775808}");
    put(home, @".openclaw/agents/a/sessions/sessions.json", @[]);
    put(home, @".openclaw/agents/b/sessions/sessions.json", @{@"private":@{}, @"bad":NSNull.null});
    put(home, @".openclaw/agents/c/sessions/sessions.json", [NSMutableData dataWithLength:4*1024*1024+1]);
    NSArray *rows = scan(home, YES);
    assert(rows.count == 2 && rows[0][@"tokens"] == NSNull.null && rows[1][@"tokens"] == NSNull.null);
}
static void claw(NSString *home) {
    for (int i=0;i<300;i++) folder(home,[NSString stringWithFormat:@".openclaw/agents/worker%d",i]);
    put(home, @".openclaw/agents/private/sessions/sessions.json", @{
        @"private-key":@{@"sessionId":@"private-claw", @"updatedAt":@(now*1000+999), @"startedAt":@((now-50)*1000),
            @"status":@"running", @"model":@"mini-2", @"totalTokens":@0, @"totalTokensFresh":@YES,
            @"label":@"private", @"displayName":@"private", @"task":@"private", @"project":@"private"},
        @"failed":@{@"sessionId":@"private2", @"updatedAt":@((now-40)*1000), @"status":@"failed", @"model":@"secret",
            @"totalTokens":@100, @"totalTokensFresh":@NO},
        @"aborted":@{@"sessionId":@"private3", @"endedAt":@((now-50)*1000), @"abortedLastRun":@YES},
        @"stale":@{@"sessionId":@"private4", @"startedAt":@((now-600)*1000), @"status":@"running"},
        @"done":@{@"sessionId":@"private5", @"updatedAt":@((now-20)*1000), @"endedAt":@((now-2)*1000), @"totalTokens":@42},
        @"other":@{@"sessionId":@"private6", @"updatedAt":@YES, @"startedAt":@"2", @"totalTokens":@YES, @"status":@"private"}
    });
    NSArray *rows = scan(home, NO);
    NSArray *states = @[@"working", @"error", @"error", @"stale", @"finished", @"unknown"];
    assert([[rows valueForKey:@"status"] isEqual:states]);
    for (NSDictionary *r in rows) {
        assert([r[@"source"] isEqual:@"openclaw"] && [r[@"name"] isEqual:@"OpenClaw"]);
        assert(r[@"project"] == NSNull.null && r[@"task"] == NSNull.null);
    }
    assert([rows[0][@"model"] isEqual:@"mini-2"] && [rows[0][@"tokens"] isEqual:@0] && [rows[0][@"started"] isEqual:@(now-50)]);
    assert([rows[0][@"updated"] isEqual:@(now)] && rows[1][@"model"] == NSNull.null && rows[1][@"tokens"] == NSNull.null);
    assert([rows[4][@"updated"] isEqual:@(now-2)] && [rows[4][@"tokens"] isEqual:@42]);
    assert(rows[5][@"updated"] == NSNull.null && rows[5][@"tokens"] == NSNull.null);
}

// Mode 000 permits stat, not opening the content. Keep an old access timestamp too.
static NSString *metadata(NSString *home, NSString *relative, int64_t stamp) {
    NSString *file = put(home, relative, @"{\"name\":\"private\",\"status\":\"working\",\"tokens\":42}");
    struct timeval times[2] = {{now-900000,0}, {stamp,0}};
    assert(utimes(file.fileSystemRepresentation, times) == 0);
    assert(chmod(file.fileSystemRepresentation, 0000) == 0);
    return file;
}
static void files(NSString *home) {
    NSString *claude = metadata(home, @".claude/projects/private/private.session-Ω.jsonl", now-1);
    metadata(home, @".claude/projects/private/ignored.txt", now);
    metadata(home, @".claude/projects/private/sub/ignored.jsonl", now);
    metadata(home, @".claude/projects/private/old.jsonl", now-604801);
    metadata(home, @".cursor/projects/private/agent-transcripts/private-chat.txt", now-5);
    metadata(home, @".cursor/projects/private/agent-transcripts/private-chat.jsonl", now-4);
    metadata(home, @".cursor/projects/private/agent-transcripts/a/private-nested.jsonl", now-3);
    metadata(home, @".cursor/projects/private/agent-transcripts/a/ignored.txt", now);
    metadata(home, @".cursor/projects/private/agent-transcripts/private.session-Ω.jsonl", now-604800);
    NSString *db = metadata(home, @".cursor/chats/private/private-chat/store.db", now);
    metadata(home, @".cursor/chats/private/private-db/store.db", now-2);
    NSArray *rows = scan(home, NO);
    NSArray *times = @[@(now), @(now-1), @(now-2), @(now-3), @(now-604800)];
    assert([[rows valueForKey:@"updated"] isEqual:times]);
    for (NSDictionary *r in rows) {
        BOOL isClaude = [r[@"source"] isEqual:@"claude"];
        assert([r[@"name"] isEqual:(isClaude ? @"Claude Code" : @"Cursor")] && [r[@"status"] isEqual:@"unknown"]);
        for (NSString *field in @[@"started", @"tokens", @"task", @"project", @"model"]) assert(r[field] == NSNull.null);
    }
    assert([rows[1][@"source"] isEqual:@"claude"] && [rows[4][@"source"] isEqual:@"cursor"]);
    // Precomputed lowercase SHA-256 of the raw UTF-8 identifiers, not paths or extensions.
    beat(home, @"claude-a6b7f494e736c666e6973aa5d4ef04e4aa2e6c564d1bac13c2b57bcf0d8fd387",
         @{@"source":@"claude", @"updated":@(now-100), @"status":@"working", @"name":@"Builder"});
    beat(home, @"cursor-8c51d2e804f455b0e1d0fb113b347be1b74c1da6debded103c08cc51dca08eda",
         @{@"source":@"cursor", @"updated":@(now-200), @"status":@"blocked"});
    NSArray *hooks = scan(home, NO);
    assert(hooks.count == rows.count && [hooks[0][@"status"] isEqual:@"working"] && [hooks[0][@"name"] isEqual:@"Builder"]);
    assert([hooks[0][@"id"] isEqual:rows[1][@"id"]] && [hooks[1][@"id"] isEqual:rows[0][@"id"]]);
    assert([hooks[1][@"status"] isEqual:@"blocked"] && [hooks[4][@"status"] isEqual:@"unknown"]);
    for (NSString *file in @[claude, db]) {
        struct stat st;
        assert(!stat(file.fileSystemRepresentation, &st) && st.st_atimespec.tv_sec == now-900000);
    }
}
static void links(NSString *home) {
    NSString *outside = folder(home, @"outside");
    NSString *file = put(outside, @"private.json", @{@"updated":@(now)});
    NSString *agents = folder(home, beats);
    assert(!symlink(file.fileSystemRepresentation, path(agents, @"link.json").fileSystemRepresentation));
    assert(!link(file.fileSystemRepresentation, path(agents, @"hard.json").fileSystemRepresentation));
    assert(!mkfifo(path(agents, @"pipe.json").fileSystemRepresentation, 0600));
    metadata(outside, @"private.jsonl", now);
    metadata(outside, @"p/other.jsonl", now);
    NSString *projects = folder(home, @".claude/projects");
    assert(!symlink(outside.fileSystemRepresentation, path(projects, @"bad").fileSystemRepresentation));
    NSString *dir = folder(projects, @"good");
    assert(!symlink(path(outside, @"private.jsonl").fileSystemRepresentation, path(dir, @"link.jsonl").fileSystemRepresentation));
    assert(!symlink(projects.fileSystemRepresentation, path(home, @".cursor").fileSystemRepresentation));
    put(outside, @"sessions.json", @{@"private":@{@"sessionId":@"private"}});
    NSString *agent = folder(home, @".openclaw/agents/a");
    assert(!symlink(outside.fileSystemRepresentation, path(agent, @"sessions").fileSystemRepresentation));
    assert(scan(home, YES).count == 0);
    beat(outside, @"valid", @{@"updated":@(now)});
    NSString *alias = path(home, @"alias");
    assert(!symlink(home.fileSystemRepresentation, alias.fileSystemRepresentation));
    assert(scan(path(alias, @"outside"), YES).count == 0);
    assert(scan(path(home, @"outside/../outside"), YES).count == 0);
}
static void bounds(NSString *home) {
    for (int i=0; i<150; i++) beat(home, [@(i) stringValue], @{@"updated":@(now-i), @"status":@"finished", @"tokens":@(i)});
    beat(home, @"old", @{@"updated":@(now-86401), @"status":@"error"});
    beat(home, @"recent", @{@"updated":@(now-86400), @"status":@"blocked"});
    beat(home, @"active", @{@"updated":@(now-200), @"status":@"working"});
    NSArray *rows = scan(home, YES);
    assert(rows.count == 128 && [rows[0][@"status"] isEqual:@"working"] && [rows[1][@"status"] isEqual:@"blocked"]);
    for (int i=2; i<128; i++) assert([rows[i][@"tokens"] isEqual:@(i-2)]);
}
int main(void) { @autoreleasepool {
    // Foundation may abbreviate /private/var back to the /var symlink.
    char tmp[PATH_MAX];
    assert(realpath(NSTemporaryDirectory().fileSystemRepresentation, tmp));
    NSString *base = folder(@(tmp), NSUUID.UUID.UUIDString);
    heartbeats(folder(base, @"beats/fixture_user"));
    invalid(folder(base, @"invalid"));
    claw(folder(base, @"claw"));
    files(folder(base, @"files"));
    links(folder(base, @"links"));
    bounds(folder(base, @"bounds"));
    assert([NSFileManager.defaultManager removeItemAtPath:base error:NULL]);
    puts("discovery: v1, redaction, validation, timing, metadata-only, dedup, symlinks and bounds OK");
} }
