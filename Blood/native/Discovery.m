#import "Discovery.h"
#import <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct {
    int64_t now;
    NSUInteger warnings;
    NSMutableDictionary<NSString *, NSDictionary *> *rows;
    NSMutableSet<NSString *> *users;
} Scan;

// Pin every component, including home ancestors. No checked path is reopened
// by absolute name; each new descriptor is relative to its checked parent.
static int directory(Scan *s, int parent, NSString *path) {
    int fd = -1;
    for (NSString *part in [path componentsSeparatedByString:@"/"]) {
        if (!part.length || [part isEqual:@"."]) continue;
        if ([part isEqual:@".."]) {
            if (fd >= 0) close(fd);
            s->warnings++;
            return -1;
        }
        int next = openat(fd < 0 ? parent : fd, part.UTF8String,
                          O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
        int error = errno;
        if (fd >= 0) close(fd);
        if (next < 0) {
            if (error != ENOENT) s->warnings++;
            return -1;
        }
        fd = next;
    }
    return fd;
}

// Count even ignored names against the per-tree budget. Never materialize a
// whole directory listing, recurse arbitrarily or follow directory symlinks.
static void entries(Scan *s, int parent, NSString *path, NSUInteger *budget,
                    void (^visit)(int, NSString *, BOOL)) {
    int fd = directory(s, parent, path);
    if (fd < 0) return;
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); s->warnings++; return; }
    while (YES) { @autoreleasepool {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) { if (errno) s->warnings++; break; }
        const char *name = entry->d_name;
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        if (!*budget) { s->warnings++; break; }
        (*budget)--;
        int kind = entry->d_type;
        if (kind == DT_UNKNOWN) {
            struct stat info;
            if (fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW)) { s->warnings++; continue; }
            kind = IFTODT(info.st_mode);
        }
        NSString *file = [NSString stringWithUTF8String:name];
        if (kind == DT_LNK || !file) { s->warnings++; continue; }
        visit(fd, file, kind == DT_DIR);
    } }
    closedir(dir);
}

static BOOL regular(Scan *s, int dir, NSString *file, struct stat *info) {
    if (fstatat(dir, file.UTF8String, info, AT_SYMLINK_NOFOLLOW)) {
        if (errno != ENOENT) s->warnings++;
        return NO;
    }
    if (S_ISREG(info->st_mode) && info->st_nlink == 1) return YES;
    s->warnings++;
    return NO;
}

// Only heartbeat files and the OpenClaw session index enter this reader.
static NSDictionary *readObject(Scan *s, int dir, NSString *file, NSUInteger limit, NSUInteger *remaining) {
    struct stat info, opened;
    if (!regular(s, dir, file, &info)) return nil;
    if (info.st_size <= 0 || (uint64_t)info.st_size > limit || (uint64_t)info.st_size > *remaining) {
        s->warnings++; return nil;
    }
    size_t size = (size_t)info.st_size;
    *remaining -= size;
    int fd = openat(dir, file.UTF8String, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) { s->warnings++; return nil; }
    NSMutableData *data = nil;
    if (!fstat(fd, &opened) && S_ISREG(opened.st_mode) && opened.st_nlink == 1 &&
        opened.st_ino == info.st_ino && opened.st_dev == info.st_dev && opened.st_size == info.st_size) {
        data = [NSMutableData dataWithLength:size+1];
        size_t used = 0;
        while (used < size+1) {
            ssize_t count = read(fd, (char *)data.mutableBytes + used, size+1-used);
            if (count < 0 && errno == EINTR) continue;
            if (count < 0) { data = nil; break; }
            if (!count) break;
            used += count;
        }
        if (used != size) data = nil;
        data.length = size;
    }
    close(fd);
    // JSONSerialization also accepts UTF-16/32. Records must be UTF-8.
    id object = data && !memchr(data.bytes, 0, size) ?
        [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if ([object isKindOfClass:NSDictionary.class]) return object;
    s->warnings++;
    return nil;
}

static BOOL numeric(id value) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID();
}
static BOOL integer(id value) {
    return numeric(value) && strchr("cCsSiIlLqQ", [value objCType][0]) && [value longLongValue] >= 0 &&
           [value unsignedLongLongValue] <= INT64_MAX;
}
static int64_t timestamp(id value, int scale, int64_t latest) {
    if (scale == 1 ? !integer(value) : !numeric(value)) return 0;
    double seconds = [value doubleValue] / scale;
    return seconds >= 1 && seconds < 32503680000.0 && (int64_t)seconds <= latest ? (int64_t)seconds : 0;
}

// As in collect.py, reject the whole label, never extract a safe-looking fragment.
static NSString *label(Scan *s, id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 64) return nil;
    static NSRegularExpression *allowed, *unsafe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        allowed = [NSRegularExpression regularExpressionWithPattern:@"\\A[A-Za-z0-9][A-Za-z0-9 ._-]*\\z" options:0 error:NULL];
        unsafe = [NSRegularExpression regularExpressionWithPattern:
            @"password|passwd|secret|api[ _-]?key|token|bearer|auth|cookie|credential|private[ _-]?key|"
             "sk-|gh[pousr]_|github_pat_|akia|xox[baprs]-|[a-z0-9_-]{32}|[a-z0-9]{24}|\\.\\.|[ .]$|"
             "(?:^| )--|^(?:sudo|sh|bash|zsh|env|curl|wget|ssh|scp|git|rm|cat|echo|ls|cd|"
             "python[0-9.]*|pip[0-9.]*|node|npm|docker|kubectl|chmod|export|make|go|cargo)(?: |$)"
            options:NSRegularExpressionCaseInsensitive error:NULL];
    });
    NSRange range = NSMakeRange(0, [value length]);
    if (!unsafe || ![allowed firstMatchInString:value options:0 range:range] ||
        [unsafe firstMatchInString:value options:0 range:range]) return nil;
    for (NSString *word in [[value lowercaseString] componentsSeparatedByString:@" "])
        if ([s->users containsObject:word]) return nil;
    return value;
}

static NSString *sha256(NSString *text) {
    NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    char hex[2*CC_SHA256_DIGEST_LENGTH+1];
    for (size_t i=0; i<sizeof(digest); i++) {
        hex[2*i] = "0123456789abcdef"[digest[i] >> 4];
        hex[2*i+1] = "0123456789abcdef"[digest[i] & 15];
    }
    hex[sizeof(hex)-1] = 0;
    return @(hex);
}
static NSString *sourceName(NSString *source) {
    static NSDictionary *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{@"openclaw":@"OpenClaw", @"claude":@"Claude Code", @"cursor":@"Cursor", @"crewai":@"CrewAI",
                  @"langgraph":@"LangGraph", @"autogen":@"AutoGen", @"python":@"Python", @"node":@"Node", @"custom":@"Custom"};
    });
    return [source isKindOfClass:NSString.class] ? names[source] : nil;
}
static int64_t updatedAt(NSDictionary *row) {
    return row && row[@"updated"] != NSNull.null ? [row[@"updated"] longLongValue] : 0;
}

// Canonicalize a discovered session to its hook filename. Hash (source, filename)
// as collect.py does, so a hook can replace it without changing the public ID.
static void emit(Scan *s, NSString *source, NSString *identity, NSString *status, int64_t updated,
                 int64_t started, id model, id tokens, NSDictionary *beat) {
    NSString *file = beat ? identity : [NSString stringWithFormat:@"%@-%@.json", source, sha256(identity)];
    NSString *key = [sha256([NSString stringWithFormat:@"%@%C%@", source, (unichar)0, file]) substringToIndex:32];
    NSDictionary *old = s->rows[key];
    if (!beat && old && updatedAt(old) >= updated) return;
    if (![status isKindOfClass:NSString.class] ||
        ![@[@"working", @"blocked", @"error", @"idle", @"finished", @"stale", @"unknown"] containsObject:status]) status = @"unknown";
    if ([status isEqual:@"working"] && (!updated || updated <= s->now-600)) status = @"stale";
    s->rows[key] = @{@"id":key, @"source":source, @"name":label(s, beat[@"name"]) ?: sourceName(source), @"status":status,
                     @"updated":updated ? @(updated) : NSNull.null, @"started":started ? @(started) : NSNull.null,
                     @"model":label(s, model) ?: NSNull.null, @"project":label(s, beat[@"project"]) ?: NSNull.null,
                     @"task":label(s, beat[@"task"]) ?: NSNull.null, @"tokens":integer(tokens) ? tokens : NSNull.null};
}

static void heartbeats(Scan *s, int home) {
    NSUInteger budget = 4096;
    __block NSUInteger bytes = 4 * 1024 * 1024;
    entries(s, home, @".local/state/hylium/agents", &budget, ^(int dir, NSString *file, BOOL folder) {
        if (folder || ![file hasSuffix:@".json"]) return;
        NSDictionary *beat = readObject(s, dir, file, 8192, &bytes);
        if (!beat) return;
        NSString *source = beat[@"source"] ?: @"custom";
        int64_t updated = timestamp(beat[@"updated"], 1, s->now+60);
        if (!updated || !sourceName(source)) { s->warnings++; return; }
        emit(s, source, file, beat[@"status"], updated, timestamp(beat[@"started"], 1, updated),
             beat[@"model"], beat[@"tokens"], beat);
    });
}

static NSString *clawStatus(NSDictionary *session, int64_t ended) {
    NSString *status = session[@"status"];
    if (![status isKindOfClass:NSString.class]) status = @"unknown";
    if (session[@"abortedLastRun"] == (__bridge id)kCFBooleanTrue ||
        [@[@"failed", @"error", @"aborted", @"killed", @"timeout", @"timed_out"] containsObject:status]) return @"error";
    if ([status isEqual:@"blocked"]) return @"blocked";
    if (ended || [@[@"done", @"completed", @"success", @"succeeded", @"ok"] containsObject:status]) return @"finished";
    return [status isEqual:@"running"] ? @"working" : status;
}
static void openClaw(Scan *s, int home) {
    NSUInteger agents = 1024;
    __block NSUInteger bytes = 8*1024*1024, sessions = 2048;
    // Visit main even when a large collection of inactive agent folders hits the cap.
    void (^visit)(int,NSString *)=^(int dir, NSString *name) {
        if (!sessions) return;
        int index = directory(s, dir, [name stringByAppendingString:@"/sessions"]);
        if (index < 0) return;
        NSDictionary *store = readObject(s, index, @"sessions.json", 4*1024*1024, &bytes);
        close(index);
        // Never use dictionary keys, titles, agent directory names or display labels.
        for (NSDictionary *session in store.objectEnumerator) { @autoreleasepool {
            if (!sessions) { s->warnings++; break; }
            sessions--;
            if (![session isKindOfClass:NSDictionary.class]) { s->warnings++; continue; }
            NSString *identity = session[@"sessionId"];
            if (![identity isKindOfClass:NSString.class] || !identity.length || identity.length > 4096) {
                s->warnings++; continue;
            }
            int64_t start = timestamp(session[@"startedAt"], 1000, s->now+60);
            int64_t end = timestamp(session[@"endedAt"], 1000, s->now+60);
            int64_t updated = timestamp(session[@"updatedAt"], 1000, s->now+60);
            id fresh = session[@"totalTokensFresh"];
            id tokens = !fresh || fresh == (__bridge id)kCFBooleanTrue ? session[@"totalTokens"] : nil;
            id model = session[@"model"];
            emit(s, @"openclaw", identity, clawStatus(session, end), MAX(MAX(start, end), updated), start,
                 [identity isEqual:model] ? nil : model, tokens, nil);
        } }
    };
    int root=directory(s,home,@".openclaw/agents");
    if (root<0) return;
    visit(root,@"main");
    close(root);
    entries(s, home, @".openclaw/agents", &agents, ^(int dir, NSString *name, BOOL folder) {
        if (folder && ![name isEqual:@"main"]) visit(dir,name);
    });
}

// Metadata-only sources terminate at fstatat. No SQLite, sidecars or transcript reads.
static void metadata(Scan *s, int dir, NSString *file, NSString *source, NSString *chat) {
    struct stat info;
    if (!regular(s, dir, file, &info)) return;
    int64_t stamp = info.st_mtimespec.tv_sec;
    if (stamp < 1 || stamp < s->now-7*86400 || stamp > s->now+60) return;
    NSString *identity = chat ?: file.stringByDeletingPathExtension;
    if (identity.length) emit(s, source, identity, @"unknown", stamp, 0, nil, nil, nil);
}
static void transcripts(Scan *s, int home, BOOL cursor) {
    __block NSUInteger budget = 4096;
    NSString *projects = cursor ? @".cursor/projects" : @".claude/projects";
    entries(s, home, projects, &budget, ^(int dir, NSString *project, BOOL folder) {
        if (!folder) return;
        NSString *path = cursor ? [project stringByAppendingString:@"/agent-transcripts"] : project;
        entries(s, dir, path, &budget, ^(int root, NSString *name, BOOL nested) {
            if (!nested && ([name hasSuffix:@".jsonl"] || (cursor && [name hasSuffix:@".txt"]))) {
                metadata(s, root, name, cursor ? @"cursor" : @"claude", nil);
            } else if (cursor && nested) {
                entries(s, root, name, &budget, ^(int sub, NSString *file, BOOL isDir) {
                    if (!isDir && [file hasSuffix:@".jsonl"]) metadata(s, sub, file, @"cursor", nil);
                });
            }
        });
    });
}
static void chats(Scan *s, int home) {
    __block NSUInteger budget = 4096;
    entries(s, home, @".cursor/chats", &budget, ^(int dir, NSString *project, BOOL folder) {
        if (!folder) return;
        entries(s, dir, project, &budget, ^(int root, NSString *chat, BOOL nested) {
            if (!nested) return;
            int sub = directory(s, root, chat);
            if (sub < 0) return;
            metadata(s, sub, @"store.db", @"cursor", chat);
            close(sub);
        });
    });
}

static int rank(NSDictionary *row, int64_t now) {
    NSString *status = row[@"status"];
    if ([status isEqual:@"working"]) return 0;
    int64_t stamp = updatedAt(row);
    return stamp >= now-86400 && stamp <= now && ([status isEqual:@"blocked"] ||
        [status isEqual:@"error"] || [status isEqual:@"stale"]) ? 1 : 2;
}
static NSData *snapshot(Scan *s) {
    NSArray *sorted = [s->rows.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        int x = rank(a, s->now), y = rank(b, s->now);
        if (x != y) return x < y ? NSOrderedAscending : NSOrderedDescending;
        int64_t u = updatedAt(a), v = updatedAt(b);
        if (u != v) return u > v ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"id"] compare:b[@"id"]];
    }];
    NSUInteger count = MIN(sorted.count, 128);
    if (count < sorted.count) s->warnings++;
    for (;;) {
        NSDictionary *result = @{@"v":@1, @"captured":@(s->now), @"warnings":@(s->warnings),
                                 @"agents":[sorted subarrayWithRange:NSMakeRange(0, count)]};
        NSMutableData *json = [[NSJSONSerialization dataWithJSONObject:result options:0 error:NULL] mutableCopy];
        [json appendBytes:"\n" length:1];
        if (json.length <= 131072 || !count) return json;
        count--;
        s->warnings++;
    }
}

NSData *discoverAgents(NSString *home, int64_t now) {
    Scan scan = {.now=now, .rows=[NSMutableDictionary dictionary], .users=[NSMutableSet setWithObject:@"root"]};
    if (![home hasPrefix:@"/"] || [home rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        scan.warnings++;
        return snapshot(&scan);
    }
    int root = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (root < 0) { scan.warnings++; return snapshot(&scan); }
    int base = directory(&scan, root, home);
    close(root);
    if (base >= 0) {
        [scan.users addObject:home.lastPathComponent.lowercaseString];
        for (const char **key = (const char *[]){"USER", "LOGNAME", NULL}; *key; key++) {
            const char *value = getenv(*key);
            NSString *user = value ? [NSString stringWithUTF8String:value] : nil;
            if (user.length) [scan.users addObject:user.lowercaseString];
        }
        openClaw(&scan, base);
        transcripts(&scan, base, NO);
        transcripts(&scan, base, YES);
        chats(&scan, base);
        heartbeats(&scan, base); // Valid hooks replace even newer metadata for the same identity.
        close(base);
    }
    return snapshot(&scan);
}