#import "Data.h"
#include <sys/stat.h>

static NSString *str(const char *s) { return s ? [NSString stringWithUTF8String:s] : nil; }
@implementation Metadata @end
@interface Metered : Metadata { @public dashboard_Meter usage; }
@end
@implementation Metered @end
@implementation Snapshot @end
@interface Chunk : NSObject {
@public NSMutableArray<Metadata *> *rows;
    NSString *profile, *prefix;
    NSMutableSet *labels;
    NSData *stamp;
    int result;
    time_t readAt;
}
@end
@implementation Chunk @end

// Intern only approved labels within this store read. No global user data cache.
static NSString *sharedLabel(Chunk *chunk,const char *s) {
    NSString *name=str(s); if (!name) return nil;
    NSString *known=[chunk->labels member:name]; if (known) return known;
    if (chunk->labels.count<512) [chunk->labels addObject:name];
    return name;
}
static void accept(void *context, const Observation *r) { @autoreleasepool {
    Chunk *chunk=(__bridge Chunk *)context;
    NSString *raw=str(r->id);
    if (!raw.length) return;
    Metadata *m=chunk->profile ? [Metered new] : [Metadata new];
    if (chunk->profile) ((Metered *)m)->usage=(dashboard_Meter){r->cache_read,r->cache_write,r->reasoning,r->estimate,r->actual,r->included};
    m->identity=[chunk->prefix stringByAppendingString:raw];
    NSString *parent=str(r->parent); if (parent.length) m->parentID=[chunk->prefix stringByAppendingString:parent];
    m->agent=chunk->profile ?: sharedLabel(chunk,r->agent) ?: @"Codex";
    m->task=str(r->task); m->project=sharedLabel(chunk,r->project); m->model=sharedLabel(chunk,r->model);
    m->record=(dashboard_Record){.source=chunk->profile ? 1:2, .evidence=r->evidence, .goal=r->goal, .item=r->item,
        .started=r->started, .updated=r->updated, .ended=r->ended, .turn=r->turn, .expires=r->expires,
        .tokens=r->tokens, .input=r->input, .output=r->output, .calls=r->calls, .day=-1, .searched=1, .parent=-1};
    [chunk->rows addObject:m];
}}
// A stamp covers both checkpoints and in-place WAL rewrites. Do not include
// shared-memory locks: a reader that touches them must not invalidate itself.
static NSData *fingerprint(NSArray<NSString *> *files) {
    NSMutableData *result=[NSMutableData data];
    for (NSString *file in files) for (NSString *suffix in @[@"",@"-wal",@"-shm",@"-journal"]) {
        struct stat st={0};
        lstat([file stringByAppendingString:suffix].fileSystemRepresentation,&st);
        BOOL lock=[suffix isEqualToString:@"-shm"];
        I fields[]={st.st_dev,(I)st.st_ino,st.st_mode,st.st_size,lock?0:st.st_mtimespec.tv_sec,lock?0:st.st_mtimespec.tv_nsec};
        [result appendBytes:fields length:sizeof fields];
    }
    return result;
}
static time_t start(time_t now,int delta) {
    struct tm tm;
    localtime_r(&now,&tm); tm.tm_mday+=delta; tm.tm_hour=tm.tm_min=tm.tm_sec=0; tm.tm_isdst=-1;
    return mktime(&tm);
}
static NSArray *alphabetical(NSArray *names) { return [names sortedArrayUsingSelector:@selector(localizedStandardCompare:)]; }
static NSDictionary *positions(NSArray *names) {
    NSMutableDictionary *ids=[NSMutableDictionary dictionaryWithCapacity:names.count];
    NSUInteger i=0;
    for (NSString *name in names) ids[name]=@(++i);
    return ids;
}
@implementation Reader {
    NSDictionary<NSString *,Chunk *> *_cache;
    Snapshot *_last;
}
- (Snapshot *)load:(NSString *)home at:(time_t)now force:(BOOL)force {
    NSString *root=[home stringByAppendingPathComponent:@".hermes"];
    NSString *profiles=[root stringByAppendingPathComponent:@"profiles"];
    NSString *codex=[home stringByAppendingPathComponent:@".codex"];
    NSMutableDictionary *stores=[NSMutableDictionary dictionary];
    NSMutableArray *bots=[NSMutableArray array];
    int warnings=0, unnamed=0;
    if (dashboard_kind(root)==S_IFDIR) {
        NSString *db=[root stringByAppendingPathComponent:@"state.db"];
        [bots addObject:@"Default"];
        if (dashboard_kind(db)) stores[db]=@"Default";
        if (dashboard_kind(profiles)==S_IFDIR) {
            NSArray *names=[NSFileManager.defaultManager contentsOfDirectoryAtPath:profiles error:nil];
            if (!names) warnings++;
            for (NSString *name in alphabetical(names)) {
                if ([name hasPrefix:@"."]) continue;
                NSString *dir=[profiles stringByAppendingPathComponent:name];
                if (dashboard_kind(dir)!=S_IFDIR) continue;
                NSString *file=[dir stringByAppendingPathComponent:@"state.db"];
                NSString *label=dashboard_label(name.UTF8String) ? name : [NSString stringWithFormat:@"Unnamed profile %d",++unnamed];
                if ([label.lowercaseString isEqualToString:@"default"]) label=@"Default profile";
                [bots addObject:label];
                if (dashboard_kind(file)) stores[file]=label;
            }
        } else if (dashboard_kind(profiles)) warnings++;
    }
    if (dashboard_kind(codex)==S_IFDIR) stores[codex]=@"";
    NSMutableDictionary *next=[NSMutableDictionary dictionary];
    NSArray *ordered=alphabetical(bots);
    BOOL changed=force || !_last || ![ordered isEqual:_last->bots] || _last->midnight!=start(now,0) || stores.count!=_cache.count;
    I h=-1, c=-1;
    for (NSString *key in alphabetical(stores.allKeys)) { @autoreleasepool {
        NSString *profile=stores[key];
        NSArray *files=profile.length ? @[key] : [key stringsByAppendingPaths:@[@"state_5.sqlite",@"thread_history_1.sqlite",@"goals_1.sqlite"]];
        NSData *stamp=fingerprint(files);
        Chunk *chunk=_cache[key];
        if (force || !chunk || chunk->result<0 || (chunk->result>0 && llabs(now-chunk->readAt)>=60) || ![chunk->stamp isEqual:stamp] || ![(chunk->profile ?: @"") isEqual:profile]) {
            changed=YES;
            chunk=[Chunk new]; chunk->readAt=now; chunk->stamp=stamp; chunk->profile=profile.length?profile:nil;
            // Store-relative namespace: do not duplicate the full home path per ID.
            chunk->prefix=profile.length?[[key substringFromIndex:root.length] stringByAppendingString:@"\n"]:@"C:";
            chunk->rows=[NSMutableArray array]; chunk->labels=[NSMutableSet set];
            chunk->result=profile.length ? read_hermes(home.fileSystemRepresentation,key.fileSystemRepresentation,profile.UTF8String,now,accept,(__bridge void *)chunk)
                                        : read_codex(home.fileSystemRepresentation,now,accept,(__bridge void *)chunk);
            chunk->labels=nil;
            // A read can fail after emitting rows. Do not keep partial data as live evidence.
            if (chunk->result<0) [chunk->rows removeAllObjects];
            if (!profile.length && chunk->result>0 && (chunk->result & 1)) {
                for (Metadata *m in chunk->rows) {
                    m->record.evidence=10;
                    m->record.turn=m->record.ended=m->record.item=m->record.goal=0;
                }
            }
        }
        next[key]=chunk;
        if (chunk->result) warnings++;
        if (chunk->result<0) continue;
        if (profile.length) { h=MAX(h,0)+(I)chunk->rows.count; }
        else c=chunk->rows.count;
    }}
    if (h<0 || c<0) warnings++;
    if (!changed && _last->warnings==warnings) return _last;
    _cache=next;
    Snapshot *snap=[Snapshot new]; snap->hermes=h; snap->codex=c; snap->warnings=warnings; snap->bots=ordered;
    NSMutableArray *rows=[NSMutableArray array];
    for (NSString *key in alphabetical(next.allKeys)) {
        Chunk *chunk=next[key]; if (chunk->result>=0) [rows addObjectsFromArray:chunk->rows];
    }
    NSMutableDictionary *map=[NSMutableDictionary dictionary];
    NSUInteger position=0;
    NSMutableSet *projects=[NSMutableSet set];
    for (Metadata *m in rows) {
        map[m->identity]=@(position++);
        if (m->project) [projects addObject:m->project];
    }
    snap->indices=map; snap->items=rows; snap->projects=alphabetical(projects.allObjects);
    NSMutableData *records=[NSMutableData dataWithLength:sizeof(dashboard_Record)*rows.count];
    NSMutableData *meters=[NSMutableData dataWithCapacity:sizeof(dashboard_Meter)*MAX(0,h)];
    dashboard_Record *p=records.mutableBytes;
    time_t days[15]; for (int i=0;i<15;i++) days[i]=start(now,i-13);
    snap->midnight=days[13];
    NSDictionary *botIDs=positions(snap->bots), *projectIDs=positions(snap->projects);
    for (Metadata *m in rows) {
        *p=m->record;
        if (p->source==1) {
            p->bot=[botIDs[m->agent] longLongValue];
            p->meter=1+meters.length/sizeof(dashboard_Meter);
            [meters appendBytes:&((Metered *)m)->usage length:sizeof(dashboard_Meter)];
        }
        if (m->project) p->project=[projectIDs[m->project] longLongValue];
        if (m->parentID && map[m->parentID]) p->parent=[map[m->parentID] longLongValue];
        if (p->started<days[14]) for (int i=13;i>=0;i--) if (p->started>=days[i]) {p->day=i;break;}
        p++;
    }
    snap->records=records; snap->meters=meters;
    _last=snap; return snap;
}
@end
