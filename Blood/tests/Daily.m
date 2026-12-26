#import "Daily.h"
#include <assert.h>
#include <fcntl.h>
#include <pthread.h>
#include <sys/stat.h>
#include <unistd.h>
#include <zstd.h>

// Non-additive pricing makes per-request rounding observable.
static int prices;
int64_t hylium_price(NSString *model, int64_t input, int64_t cached, int64_t output) {
    prices++;
    assert(input >= cached && cached >= 0 && output >= 0);
    if ([model isEqual:@"alpha"]) return (input - cached) * 2 + cached + output * 5 + 1;
    if ([model isEqual:@"beta"]) return input + output * 3;
    return -1;
}

// Pacific spring transition: 08:00Z starts March 8; 07:00Z starts March 9.
static const int64_t now = 1773018000; // March 8, 18:00 PDT
static NSString *const yesterday = @"2026-03-08T07:59:59.999Z";
static NSString *const today = @"2026-03-08T08:00:00.000Z";
static NSString *const tomorrow = @"2026-03-09T07:00:00.000Z";
static NSFileManager *fm;
static NSString *home(void) {
    NSString *base = [NSProcessInfo.processInfo.environment[@"TMPDIR"] stringByResolvingSymlinksInPath];
    assert(base.isAbsolutePath);
    return [base stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
}
static NSString *rollout(NSString *root, NSString *folder, NSString *name) {
    NSString *dir = [[root stringByAppendingPathComponent:@".codex"] stringByAppendingPathComponent:folder];
    assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]);
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"rollout-%@.jsonl", name]];
}
static void save(NSString *file, NSString *text) {
    assert([text writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}
static void append(NSString *file, NSString *text) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    int fd = open(file.fileSystemRepresentation,O_WRONLY|O_APPEND);
    assert(fd >= 0 && write(fd,data.bytes,data.length) == (ssize_t)data.length && close(fd) == 0);
}
static NSData *compressed(NSString *text) {
    NSData *input = [text dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *out = [NSMutableData dataWithLength:ZSTD_compressBound(input.length)];
    size_t n = ZSTD_compress(out.mutableBytes,out.length,input.bytes,input.length,1);
    assert(!ZSTD_isError(n)); out.length = n;
    return out;
}
static NSString *context(NSString *stamp, NSString *model) {
    return [NSString stringWithFormat:@"{\"timestamp\":\"%@\",\"type\":\"turn_context\",\"payload\":{\"nested\":{\"model\":\"unknown\"},\"model\":\"%@\"}}\n",stamp,model];
}
static NSString *usage(int input, int cached, int output) {
    return [NSString stringWithFormat:@"{\"input_tokens\":%d,\"cached_input_tokens\":%d,\"output_tokens\":%d,\"reasoning_output_tokens\":1,\"total_tokens\":%d}",input,cached,output,input+output];
}
static NSString *event(NSString *stamp, NSString *total, NSString *last) {
    return [NSString stringWithFormat:@"{\"timestamp\":\"%@\",\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":%@,\"last_token_usage\":%@},\"rate_limits\":null}}\n",stamp,total ?: @"null",last ?: @"null"];
}
static NSString *lines(NSArray<NSString *> *parts) { return [parts componentsJoinedByString:@""]; }
static void removeItem(NSString *file) { assert([fm removeItemAtPath:file error:NULL]); }
static void empty(int64_t v[19]) { for (int i = 0; i < 18; i++) assert(v[i] == -1); }

static void incremental(void) {
    NSString *root = home();
    NSString *file = rollout(root,@"sessions/2024/12/31",@"long-lived");
    int64_t v[19];
    read_daily(root,now,v); empty(v);
    save(file,event(today,usage(0,0,0),nil));
    read_daily(root,now,v); assert(v[13]==0 && v[14]==0 && v[16]==0 && v[17]==0 && !daily_partial());
    save(file,lines(@[context(yesterday,@"alpha"),event(yesterday,usage(100,60,10),nil),
                      event(today,usage(100,60,10),usage(100,60,10)),
                      event(today,usage(130,70,13),usage(30,10,3))]));
    read_daily(root,now,v);
    assert(v[12] == 110 && v[13] == 33 && v[14] == 30 && v[15] == 10 && v[16] == 3);
    assert(v[17] == 66 && v[18] == now && !daily_partial());
    int before = prices;
    read_daily(root,now,v); assert(prices == before && v[13] == 33);
    NSString *next = event(today,usage(135,71,15),nil);
    append(file,[next substringToIndex:100]);
    read_daily(root,now,v); assert(v[13] == 33 && daily_partial());
    append(file,[next substringFromIndex:100]);
    read_daily(root,now,v); assert(prices == before + 1 && v[13] == 40 && v[17] == 86 && !daily_partial());
    append(file,lines(@[context(today,@"beta"),event(today,usage(141,74,16),nil),event(tomorrow,usage(150,76,18),nil)]));
    read_daily(root,now,v); assert(v[13] == 47 && v[17] == 95);
    read_daily(root,1773043200,v); assert(v[11] == 110 && v[12] == 47 && v[13] == 11 && v[15] == 2 && v[17] == 15);
    read_daily(root,now,v); assert(v[13] == 47);
    save(file,event(today,usage(7,2,1),nil));
    read_daily(root,now,v); assert(v[12] == -1 && v[13] == 8 && v[17] == -1);
    // Same inode, truncate and grow past the old cursor.
    assert(truncate(file.fileSystemRepresentation,0) == 0);
    append(file,lines(@[context(today,@"alpha"),event(today,usage(14,3,2),nil)]));
    read_daily(root,now,v); assert(v[13] == 16 && v[17] == 36);
    removeItem(file); read_daily(root,now,v); empty(v);
    removeItem(root);
}

static void history(void) {
    NSString *root = home();
    NSString *file = rollout(root,@"archived_sessions",@"fork");
    NSString *start = @"{\"timestamp\":\"2026-03-08T08:00:00.000Z\",\"type\":\"session_meta\",\"payload\":{\"forked_from_id\":\"parent\"}}\n";
    save(file,lines(@[start,context(today,@"alpha"),event(yesterday,usage(200,90,30),nil),
                      event(today,usage(220,98,35),nil),event(today,usage(220,98,35),usage(20,8,5)),
                      event(today,usage(5,1,2),usage(5,1,2)),event(today,nil,usage(4,2,1)),
                      event(today,usage(10,3,4),nil)]));
    int64_t v[19]; read_daily(root,now,v);
    assert(v[12] == -1 && v[13] == 39 && v[14] == 30 && v[15] == 11 && v[16] == 9 && !daily_partial());
    NSString *other = rollout(root,@"sessions/2022/01/01",@"boundary");
    save(other,lines(@[event(@"2026-02-23T07:59:59Z",usage(10,0,5),nil),
                       event(@"2026-02-23T08:00:00Z",usage(13,0,6),nil),
                       context(today,@"not-priced"),event(today,usage(15,1,7),nil)]));
    read_daily(root,now,v); assert(v[0] == 4 && v[1] == -1 && v[13] == 42 && v[17] == -1);
    assert([fm setAttributes:@{NSFileModificationDate:[NSDate dateWithTimeIntervalSince1970:1]} ofItemAtPath:other error:NULL]);
    read_daily(root,now,v); assert(v[0] == -1 && v[13] == 39 && v[17] >= 0);
    removeItem(root);
}

static void archives(void) {
    NSString *root = home();
    NSString *file = rollout(root,@"archived_sessions",@"archive");
    NSString *zst = [file stringByAppendingString:@".zst"];
    NSString *padding = [@"" stringByPaddingToLength:1800000 withString:@"text" startingAtIndex:0];
    NSString *noise = [NSString stringWithFormat:@"{\"timestamp\":\"%@\",\"type\":\"response_item\",\"payload\":{\"type\":\"token_count\",\"text\":\"%@\",\"fake\":%@}}\n",today,padding,[event(today,usage(500,20,3),nil) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]];
    NSString *user = [NSString stringWithFormat:@"{\"timestamp\":\"%@\",\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"fake\":%@}}\n",today,[event(today,usage(400,10,3),nil) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]];
    // Current Codex adds ordinal ahead of the type. A huge unrelated message
    // must not mark the scan partial or wipe the last turn's pricing context.
    NSString *ordered=[noise stringByReplacingOccurrencesOfString:@",\"type\":\"response_item\"" withString:@",\"ordinal\":104,\"type\":\"response_item\""];
    NSString *large=[NSString stringWithFormat:@"{\"timestamp\":\"%@\",\"ordinal\":105,\"type\":\"event_msg\",\"payload\":{\"type\":\"user_message\",\"text\":\"%@\"}}\n",today,padding];
    NSMutableData *frames = [compressed(lines(@[context(today,@"alpha"),ordered,large,noise,user,event(today,usage(10,1,3),nil)])) mutableCopy];
    [frames appendData:compressed(event(today,usage(20,3,4),nil))];
    assert([frames writeToFile:zst atomically:YES]);
    int64_t v[19]; read_daily(root,now,v);
    assert(v[13] == 24 && v[15] == 3 && v[17] == 59 && !daily_partial());
    int before = prices;
    read_daily(root,now,v); assert(prices == before && v[13] == 24);
    save(file,lines(@[noise,user,context(today,@"beta"),event(today,usage(3,1,2),nil)]));
    read_daily(root,now,v); assert(v[13] == 5 && v[17] == 9 && !daily_partial());
    removeItem(file); read_daily(root,now,v); assert(v[13] == 24);
    frames.length--;
    assert([frames writeToFile:zst atomically:YES]);
    read_daily(root,now,v); assert(daily_partial());
    removeItem(root);
}

static void *isolated(void *arg) { @autoreleasepool {
    NSString *root = (__bridge NSString *)arg;
    int64_t v[19]; read_daily(root,now,v);
    assert(!daily_partial() && v[13] == 5);
    return NULL;
} }
static void guards(void) {
    NSString *root = home(), *other = home();
    NSString *valid = rollout(other,@"sessions/2026/03/08",@"other");
    save(valid,event(today,usage(4,0,1),nil));
    NSString *file = rollout(root,@"sessions/2026/03/08",@"bad");
    NSString *fifo = rollout(root,@"archived_sessions",@"fifo");
    assert(mkfifo(fifo.fileSystemRepresentation,0600) == 0);
    assert(symlink(valid.fileSystemRepresentation,file.fileSystemRepresentation) == 0);
    NSString *link = [root stringByAppendingPathComponent:@".codex/sessions/2025"];
    assert(symlink([other stringByAppendingPathComponent:@".codex/sessions/2026"].fileSystemRepresentation,link.fileSystemRepresentation) == 0);
    int64_t v[19]; read_daily(root,now,v); empty(v); assert(daily_partial());
    pthread_t worker;
    assert(pthread_create(&worker,NULL,isolated,(__bridge void *)other) == 0);
    assert(pthread_join(worker,NULL) == 0 && daily_partial());
    removeItem(file); removeItem(link); removeItem(fifo);
    save(file,@""); assert(truncate(file.fileSystemRepresentation,1LL << 35) == 0);
    read_daily(root,now,v); empty(v); assert(daily_partial());
    for (NSString *n in @[@"-1",@"true",@"1.1",@"\"20\"",@"9223372036854775808"]) {
        NSString *bad = [NSString stringWithFormat:@"{\"input_tokens\":%@,\"cached_input_tokens\":0,\"output_tokens\":1}",n];
        save(file,event(today,bad,nil)); read_daily(root,now,v); empty(v); assert(daily_partial());
    }
    save(file,event(today,usage(2,4,1),nil)); read_daily(root,now,v); empty(v); assert(daily_partial());
    save(file,event(today,@"{\"input_tokens\":10,\"output_tokens\":1}",nil));
    read_daily(root,now,v); assert(v[13] == 11 && v[15] == -1 && v[17] == -1 && daily_partial());
    save(file,@"{\"type\":\"event_msg\",\"payload\":{\"type\":\"token_count\",\"info\":null}}\n");
    read_daily(root,now,v); empty(v); assert(!daily_partial());
    removeItem(root); removeItem(other);
}
int main(void) { @autoreleasepool {
    fm = NSFileManager.defaultManager;
    [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:@"America/Los_Angeles"]];
    incremental(); history(); archives(); guards();
    puts("daily JSONL + zstd aggregates: ok");
} }