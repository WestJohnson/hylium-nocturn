#import "Daily.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <zstd.h>

extern int64_t hylium_price(NSString *model, int64_t input, int64_t cached, int64_t output);

static _Thread_local BOOL partial;
BOOL daily_partial(void) { return partial; }

enum { Days = 14, MaxFiles = 4096, MaxEntries = 100000, Block = 512*1024, MaxRecord = 256*1024 };
static const int64_t maxFile = 4LL << 30, maxScan = 16LL << 30;
typedef struct { int64_t start[Days+1], until; } Window; // UTC ms, local calendar boundaries
typedef struct { int64_t input, cached, output; } Usage;
typedef struct { Usage usage; int64_t price; BOOL observed; } Day;

// Only summaries, the current model and continuation state survive a scan. No
// JSON, prompts, partial records, decompression state or open handles persist.
@interface HYDailyLog : NSObject {
@public
    struct stat snapshot;
    off_t resume;
    uint64_t signature;
    BOOL compressed, tail, damaged, haveTotal;
    int64_t sessionStart, future;
    Usage previous;
    NSString *model;
    Day days[Days];
}
@end
@implementation HYDailyLog @end

// Narrow JSON projection. Spans borrow the read buffer. Unknown values are
// skipped structurally; no JSON object tree or unescaped text is constructed.
typedef struct { const char *p, *end; } Span;
typedef struct { const char *key; Span *value; } Field;
static BOOL equal(Span s, const char *text) {
    return s.p && (size_t)(s.end-s.p) == strlen(text) && !memcmp(s.p,text,strlen(text));
}
static void space(Span *s) {
    while (s->p < s->end && (*s->p == ' ' || *s->p == '\t' || *s->p == '\r')) s->p++;
}
static BOOL take(Span *s, char c) {
    space(s);
    if (s->p == s->end || *s->p != c) return NO;
    s->p++;
    return YES;
}
static BOOL quoted(Span *s, Span *out) {
    if (!take(s,'"')) return NO;
    const char *start = s->p, *q;
    while ((q = memchr(s->p,'"',s->end-s->p))) {
        const char *b = q;
        while (b > start && b[-1] == '\\') b--;
        s->p = q+1;
        if ((q-b)%2 == 0) { *out = (Span){start,q}; return YES; }
    }
    return NO;
}
static BOOL skipValue(Span *s, int depth) {
    space(s);
    if (depth > 32 || s->p == s->end) return NO;
    Span key;
    if (*s->p == '"') return quoted(s,&key);
    BOOL map = *s->p == '{';
    if (map || *s->p == '[') {
        char end = map ? '}' : ']';
        s->p++;
        if (take(s,end)) return YES;
        do {
            if (map && (!quoted(s,&key) || !take(s,':'))) return NO;
            if (!skipValue(s,depth+1)) return NO;
        } while (take(s,','));
        return take(s,end);
    }
    const char *start = s->p;
    while (s->p < s->end && !strchr(",}] \r\t",*s->p)) s->p++;
    return s->p > start;
}
static BOOL fields(Span s, const Field *list) {
    if (!s.p || !take(&s,'{')) return NO;
    if (!take(&s,'}')) {
        do {
            Span key;
            if (!quoted(&s,&key) || !take(&s,':')) return NO;
            space(&s);
            const char *start = s.p;
            if (!skipValue(&s,0)) return NO;
            for (const Field *f = list; f->key; f++) if (equal(key,f->key)) {
                if (f->value->p) return NO;
                *f->value = (Span){start,s.p};
            }
        } while (take(&s,','));
        if (!take(&s,'}')) return NO;
    }
    space(&s);
    return s.p == s.end;
}
#define PICK(s, ...) fields(s,(Field[]){__VA_ARGS__,{NULL,NULL}})

static int64_t integer(Span s) {
    if (!s.p || s.p == s.end || (*s.p == '0' && s.end-s.p > 1)) return -1;
    int64_t n = 0;
    for (; s.p < s.end; s.p++) {
        int digit = *s.p-'0';
        if (digit < 0 || digit > 9 || n > (INT64_MAX-digit)/10) return -1;
        n = n*10+digit;
    }
    return n;
}
static BOOL counters(Span s, Usage *v) {
    Span in = {0}, cached = {0}, out = {0};
    if (!PICK(s,{"input_tokens",&in},{"cached_input_tokens",&cached},{"output_tokens",&out})) return NO;
    *v = (Usage){integer(in),integer(cached),integer(out)};
    return v->input >= 0 && v->output >= 0 && v->input <= INT64_MAX-v->output &&
           (!cached.p || (v->cached >= 0 && v->cached <= v->input));
}
static BOOL accumulate(Usage *sum, Usage v) {
    if (v.input+v.output > INT64_MAX-sum->input-sum->output) return NO;
    sum->input += v.input;
    sum->output += v.output;
    sum->cached = sum->cached < 0 || v.cached < 0 ? -1 : sum->cached+v.cached;
    return YES;
}
static int64_t costSum(int64_t a, int64_t b) {
    return a < 0 || b < 0 || a > INT64_MAX-b ? -1 : a+b;
}

// Standard rollout UTC timestamp. Retain milliseconds for the fork boundary.
static int64_t timestamp(Span s) {
    const char *shape = "dddd-dd-ddTdd:dd:dd", *p = s.p;
    if (!p || s.end-p < 20 || s.end-p > 30 || s.end[-1] != 'Z') return 0;
    for (int i = 0; shape[i]; i++) {
        if (shape[i] == 'd' ? p[i] < '0' || p[i] > '9' : p[i] != shape[i]) return 0;
    }
    int ms = 0;
    if (s.end-p > 20) {
        if (p[19] != '.' || s.end-p < 22) return 0;
        for (int i = 20, scale = 100; p+i < s.end-1; i++, scale /= 10) {
            if (p[i] < '0' || p[i] > '9') return 0;
            ms += (p[i]-'0')*scale;
        }
    }
    #define PAIR(i) ((p[i]-'0')*10 + (p[(i)+1]-'0'))
    struct tm t = {.tm_year=PAIR(0)*100+PAIR(2)-1900, .tm_mon=PAIR(5)-1, .tm_mday=PAIR(8),
                   .tm_hour=PAIR(11), .tm_min=PAIR(14), .tm_sec=PAIR(17)};
    #undef PAIR
    struct tm original = t;
    time_t seconds = timegm(&t);
    if (seconds <= 0 || t.tm_year != original.tm_year || t.tm_mon != original.tm_mon ||
        t.tm_mday != original.tm_mday || t.tm_hour != original.tm_hour ||
        t.tm_min != original.tm_min || t.tm_sec != original.tm_sec) return 0;
    return seconds*1000+ms;
}

static void account(HYDailyLog *log, const Window *w, int64_t stamp, Span info) {
    Span total = {0}, last = {0};
    if (!stamp || !PICK(info,{"total_token_usage",&total},{"last_token_usage",&last})) {
        log->damaged = YES; return;
    }
    if (stamp >= w->until) {
        if (!log->future || stamp < log->future) log->future = stamp;
        return;
    }
    Usage cur, recent, delta, prev = log->previous;
    BOOL cumulative = counters(total,&cur), haveLast = counters(last,&recent);
    BOOL first=!log->haveTotal;
    if (cumulative) {
        delta = cur;
        if (log->haveTotal && cur.input >= prev.input && cur.output >= prev.output) {
            delta.input -= prev.input;
            delta.output -= prev.output;
            delta.cached = prev.cached < 0 || cur.cached < prev.cached ? -1 : cur.cached-prev.cached;
            if (delta.cached > delta.input) delta.cached = -1;
        } else if (log->haveTotal && haveLast) {
            delta = recent; // counters restarted between observations
        }
        log->previous = cur;
        log->haveTotal = YES;
        if (delta.cached < 0 && haveLast && recent.input == delta.input && recent.output == delta.output)
            delta.cached = recent.cached;
    } else {
        if (total.p && !equal(total,"null")) log->damaged = YES;
        if (!haveLast) {
            if (last.p && !equal(last,"null")) log->damaged = YES;
            return;
        }
        // Advance the baseline too: the next cumulative snapshot includes this request.
        delta = recent;
        if (!accumulate(&log->previous,recent)) { log->damaged = YES; return; }
        log->haveTotal = YES;
    }
    // Copied pre-fork history and out-of-window counters are baselines, not
    // new spend. Identical cumulative snapshots often accompany limit updates.
    if (stamp < log->sessionStart || stamp < w->start[0]) return;
    // A real first zero is evidence. Later unchanged counters are not new activity.
    if (!first && !(delta.input || delta.output)) return;
    int index = Days-1;
    while (stamp < w->start[index]) index--;
    Day *day = &log->days[index];
    if (!accumulate(&day->usage,delta)) { log->damaged = YES; return; }
    day->observed=YES;
    if (!(delta.input || delta.output)) return;
    if (delta.cached < 0) log->damaged = YES;
    if (index == Days-1) {
        int64_t cost = log->model && delta.cached >= 0 ?
            hylium_price(log->model,delta.input,delta.cached,delta.output) : -1;
        day->price = costSum(day->price,cost);
    }
}

// The compact writer puts both discriminators before message text. Reject
// unrelated lines from their header, even when the line spans many blocks.
static BOOL member(Span *s, const char *name) {
    Span key;
    return quoted(s,&key) && equal(key,name) && take(s,':');
}
static BOOL skipHeader(HYDailyLog *log, Span s) {
    Span stamp, type;
    if (!take(&s,'{') || !member(&s,"timestamp") || !quoted(&s,&stamp) || !take(&s,',')) return NO;
    // Codex can insert a monotonic ordinal before the envelope discriminator.
    Span next=s;
    if (member(&next,"ordinal")) {
        if (!skipValue(&next,0) || !take(&next,',')) return NO;
        s=next;
    }
    if (!member(&s,"type") || !quoted(&s,&type)) return NO;
    if (equal(type,"session_meta") && !log->sessionStart) log->sessionStart = timestamp(stamp);
    if (equal(type,"turn_context")) return NO;
    if (!equal(type,"event_msg")) return YES;
    return take(&s,',') && member(&s,"payload") && take(&s,'{') && member(&s,"type") &&
           quoted(&s,&type) && !equal(type,"token_count");
}
static void record(HYDailyLog *log, const Window *w, const char *bytes, size_t length) {
    Span line = {bytes,bytes+MIN(length,(size_t)MaxRecord)};
    if (!length || skipHeader(log,line)) return;
    Span time = {0}, type = {0}, payload = {0}, stamp = {0};
    if (length > MaxRecord || !PICK(line,{"type",&type},{"timestamp",&time},{"payload",&payload})) {
        log->damaged = YES; log->model = nil; return;
    }
    if (equal(type,"\"turn_context\"")) {
        Span raw = {0}, model;
        log->model = nil;
        if (!PICK(payload,{"model",&raw}) || !raw.p || !quoted(&raw,&model) ||
            model.p == model.end || model.end-model.p > 128) return;
        for (const char *p = model.p; p < model.end; p++) if (*p <= ' ' || *p >= 127 || *p == '\\') return;
        log->model = [[NSString alloc] initWithBytes:model.p length:model.end-model.p encoding:NSASCIIStringEncoding];
        return;
    }
    if (time.p) quoted(&time,&stamp);
    if (equal(type,"\"session_meta\"") && !log->sessionStart) log->sessionStart = timestamp(stamp);
    if (!equal(type,"\"event_msg\"")) return;
    Span kind = {0}, info = {0};
    if (!PICK(payload,{"type",&kind},{"info",&info})) { log->damaged = YES; return; }
    if (equal(kind,"\"token_count\"") && info.p && !equal(info,"null")) account(log,w,timestamp(stamp),info);
}

// Feed plain and decompressed blocks to the same newline scanner. Most rows
// are consumed in place. Only a bounded prefix of split rows needs copying.
typedef struct { char input[Block], decoded[Block], prefix[MaxRecord]; size_t pending; } Buffers;
static void feed(HYDailyLog *log, const Window *w, Buffers *b, const char *p, size_t n) {
    const char *end = p+n;
    while (p < end) {
        const char *nl = memchr(p,'\n',end-p);
        size_t length = (nl ? nl : end)-p;
        if (nl && !b->pending) record(log,w,p,length);
        else {
            if (b->pending < MaxRecord) memcpy(b->prefix+b->pending,p,MIN(length,MaxRecord-b->pending));
            b->pending += length;
            if (!nl) return;
            record(log,w,b->prefix,b->pending);
            b->pending = 0;
        }
        p = nl+1;
    }
}
static BOOL stream(int fd, HYDailyLog *log, const Window *w, Buffers *b, int64_t *budget) {
    off_t offset = log->resume, end = log->snapshot.st_size;
    if (end-offset > *budget) return NO;
    ZSTD_DCtx *z = NULL;
    if (log->compressed) {
        z = ZSTD_createDCtx();
        if (!z || ZSTD_isError(ZSTD_DCtx_setParameter(z,ZSTD_d_windowLogMax,25))) {
            ZSTD_freeDCtx(z); return NO;
        }
        // Bound input work too, including empty and skippable frames.
        *budget -= end-offset;
    }
    int64_t available = MIN(maxFile,*budget);
    b->pending = 0;
    size_t hint = z ? 1 : 0;
    BOOL ok = YES;
    while (offset < end && ok) {
        ssize_t n = pread(fd,b->input,MIN(end-offset,Block),offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { ok = NO; break; }
        offset += n;
        if (!z) {
            @autoreleasepool { feed(log,w,b,b->input,n); }
            *budget -= n;
            continue;
        }
        ZSTD_inBuffer input = {b->input,(size_t)n,0};
        ZSTD_outBuffer output;
        do {
            output = (ZSTD_outBuffer){b->decoded,Block,0};
            hint = ZSTD_decompressStream(z,&output,&input);
            if (ZSTD_isError(hint) || (int64_t)output.pos > available) { ok = NO; break; }
            available -= output.pos;
            *budget -= output.pos;
            @autoreleasepool { feed(log,w,b,b->decoded,output.pos); }
        } while (input.pos < input.size || (hint && output.pos == Block));
    }
    ZSTD_freeDCtx(z);
    if (!ok) return NO;
    // Never commit an unterminated row. Resume a compressed stream only on
    // a complete frame AND row boundary (otherwise restart when it grows).
    log->tail = b->pending || hint;
    log->resume = log->compressed ? (log->tail ? 0 : end) : end-(off_t)b->pending;
    return YES;
}

static BOOL sameTime(struct timespec a, struct timespec b) {
    return a.tv_sec == b.tv_sec && a.tv_nsec == b.tv_nsec;
}
static BOOL unchanged(const struct stat *a, const struct stat *b) {
    return a->st_size == b->st_size && sameTime(a->st_mtimespec,b->st_mtimespec) &&
           sameTime(a->st_ctimespec,b->st_ctimespec);
}
// Distinguish a true append from truncate-and-regrow on the same inode.
// Store only a small non-cryptographic fingerprint, never the sampled bytes.
static BOOL fingerprint(int fd, off_t size, uint64_t *out) {
    unsigned char bytes[4096];
    uint64_t hash = 0;
    size_t n = MIN((off_t)sizeof bytes,size);
    for (int i = 0; i < 2; i++) {
        if (pread(fd,bytes,n,i ? size-n : 0) != (ssize_t)n) return NO;
        for (size_t j = 0; j < n; j++) hash = hash*16777619u ^ bytes[j];
        if ((off_t)n == size) break;
    }
    *out = hash;
    return YES;
}
static HYDailyLog *scanFile(int fd, HYDailyLog *old, BOOL compressed, const Window *w,
                            int shift, Buffers *b, int64_t *budget) {
    struct stat st, after;
    if (fstat(fd,&st) || !S_ISREG(st.st_mode) || st.st_size > maxFile || st.st_size < 0) return nil;
    HYDailyLog *log = nil;
    if (old && old->compressed == compressed && (!old->future || old->future >= w->until)) {
        const struct stat *prev = &old->snapshot;
        if (st.st_ino == prev->st_ino && st.st_dev == prev->st_dev && sameTime(st.st_birthtimespec,prev->st_birthtimespec)) {
            uint64_t signature;
            if (unchanged(&st,prev) || (st.st_size > prev->st_size && old->resume &&
                fingerprint(fd,prev->st_size,&signature) && signature == old->signature)) log = old;
        }
    }
    if (log && shift) {
        memmove(log->days,log->days+shift,(Days-shift)*sizeof(Day));
        memset(log->days+Days-shift,0,shift*sizeof(Day));
    }
    if (log && unchanged(&st,&log->snapshot)) return log;
    if (!log) log = [HYDailyLog new];
    log->compressed = compressed;
    log->snapshot = st;
    if (!stream(fd,log,w,b,budget) || !fingerprint(fd,st.st_size,&log->signature) ||
        fstat(fd,&after) || after.st_size < st.st_size || (after.st_size == st.st_size && !unchanged(&after,&st))) return nil;
    if (after.st_size > st.st_size) partial = YES;
    return log;
}

static const int dirFlags = O_RDONLY|O_DIRECTORY|O_CLOEXEC|O_NOFOLLOW;
// Date directories are only a layout constraint. A years-old session can
// still be active. Filter individual files by mtime, never directory date.
static void discover(int parent, const char *name, NSString *path, int depth, int64_t since,
                     NSMutableDictionary<NSString *,NSString *> *files, int *remaining) {
    int fd = openat(parent,name,dirFlags);
    if (fd < 0) { if (errno != ENOENT) partial = YES; return; }
    DIR *dir = fdopendir(fd);
    if (!dir) { close(fd); partial = YES; return; }
    for (;;) { @autoreleasepool {
        errno = 0;
        struct dirent *entry = readdir(dir);
        if (!entry) { if (errno) partial = YES; break; }
        if (--*remaining < 0) { partial = YES; break; }
        const char *leaf = entry->d_name;
        if (depth) {
            size_t count = depth == 3 ? 4 : 2;
            if (strlen(leaf) == count && strspn(leaf,"0123456789") == count)
                discover(fd,leaf,[path stringByAppendingPathComponent:@(leaf)],depth-1,since,files,remaining);
            continue;
        }
        if (strncmp(leaf,"rollout-",8)) continue;
        NSString *file = [NSString stringWithUTF8String:leaf];
        BOOL zst = [file hasSuffix:@".jsonl.zst"];
        if (!zst && ![file hasSuffix:@".jsonl"]) continue;
        struct stat st;
        if (fstatat(fd,leaf,&st,AT_SYMLINK_NOFOLLOW) || !S_ISREG(st.st_mode)) { partial = YES; continue; }
        if (st.st_mtimespec.tv_sec < since) continue;
        NSString *key = zst ? file.stringByDeletingPathExtension : file;
        if (zst && files[key]) continue;
        if (files.count >= MaxFiles && !files[key]) { partial = YES; continue; }
        files[key] = [path stringByAppendingPathComponent:file];
    }}
    closedir(dir);
}
static int openLog(int root, NSString *path) {
    int fd = root;
    NSArray<NSString *> *parts = path.pathComponents;
    for (NSUInteger i = 0; i < parts.count; i++) {
        int flags = i+1 == parts.count ? O_RDONLY|O_CLOEXEC|O_NOFOLLOW|O_NONBLOCK : dirFlags;
        int next = openat(fd,parts[i].fileSystemRepresentation,flags);
        if (fd != root) close(fd);
        if (next < 0) return -1;
        fd = next;
    }
    return fd;
}

void read_daily(NSString *home, int64_t now, int64_t out[19]) {
    static NSDictionary<NSString *,HYDailyLog *> *cache;
    static NSString *lastHome;
    static Window prior;
    for (int i = 0; i < 19; i++) out[i] = -1;
    partial = NO;
    @synchronized (HYDailyLog.class) { @autoreleasepool {
        if (!home.isAbsolutePath || now <= 0 || now >= INT64_MAX/1000) { partial = YES; return; }
        NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        calendar.timeZone = NSTimeZone.defaultTimeZone;
        NSDate *today = [calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:now]];
        Window w = {.until = (now+1)*1000};
        for (int i = 0; i <= Days; i++) {
            NSDate *day = [calendar dateByAddingUnit:NSCalendarUnitDay value:i-(Days-1) toDate:today options:0];
            w.start[i] = (int64_t)[calendar startOfDayForDate:day].timeIntervalSince1970*1000;
        }
        int shift = 0;
        while (shift < Days && prior.start[shift] != w.start[0]) shift++;
        if (shift == Days || w.until < prior.until || ![home isEqual:lastHome] ||
            memcmp(w.start,prior.start+shift,(Days+1-shift)*sizeof(int64_t))) cache = nil;
        prior = w;
        lastHome = [home copy];
        int base = open(home.fileSystemRepresentation,dirFlags);
        int root = base < 0 ? -1 : openat(base,".codex",dirFlags);
        if (root < 0 && errno != ENOENT) partial = YES;
        if (base >= 0) close(base);
        if (root < 0) { cache = nil; return; }
        NSMutableDictionary *files = [NSMutableDictionary dictionary];
        int remaining = MaxEntries;
        discover(root,"sessions",@"sessions",3,w.start[0]/1000,files,&remaining);
        discover(root,"archived_sessions",@"archived_sessions",0,w.start[0]/1000,files,&remaining);
        NSMutableDictionary *next = [NSMutableDictionary dictionary];
        Buffers *buffers = malloc(sizeof(Buffers));
        int64_t budget = maxScan;
        Day sums[Days] = {0};
        for (NSString *key in files) { @autoreleasepool {
            if (!buffers || !budget) { partial = YES; break; }
            NSString *path = files[key];
            int fd = openLog(root,path);
            if (fd < 0) { partial = YES; continue; }
            HYDailyLog *log = scanFile(fd,cache[key],[path hasSuffix:@".zst"],&w,shift,buffers,&budget);
            close(fd);
            if (!log) { partial = YES; continue; }
            next[key] = log;
            if (log->tail || log->damaged) partial = YES;
            for (int i = 0; i < Days; i++) {
                if (!accumulate(&sums[i].usage,log->days[i].usage)) { partial = YES; continue; }
                sums[i].observed |= log->days[i].observed;
                sums[i].price = costSum(sums[i].price,log->days[i].price);
            }
        }}
        free(buffers);
        close(root);
        cache = next; // omit deleted, stale and no-longer-readable files
        for (int i = 0; i < Days; i++) {
            Usage v = sums[i].usage;
            if (!sums[i].observed) continue;
            out[18] = now;
            out[i] = v.input+v.output;
            if (i == Days-1) {
                out[14] = v.input; out[15] = v.cached; out[16] = v.output; out[17] = sums[i].price;
            }
        }
    }}
}