#import "Data.h"
#include <assert.h>

int main(void) { @autoreleasepool {
    // A deliberately incomplete fixture exercises partial-result backoff.
    NSString *base=[NSProcessInfo.processInfo.environment[@"TMPDIR"] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *dir=[base stringByAppendingPathComponent:@".hermes"];
    NSString *file=[dir stringByAppendingPathComponent:@"state.db"];
    NSFileManager *fm=NSFileManager.defaultManager;
    assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    sqlite3 *db=NULL;
    assert(sqlite3_open(file.fileSystemRepresentation,&db)==SQLITE_OK);
    assert(sqlite3_exec(db,"CREATE TABLE sessions(id TEXT PRIMARY KEY); INSERT INTO sessions VALUES ('one')",NULL,NULL,NULL)==SQLITE_OK);
    Reader *r=[Reader new];
    time_t now=1700000000;
    Snapshot *a=[r load:base at:now force:NO];
    assert(a->warnings>0 && a->hermes==1 && a->codex<0);
    assert([r load:base at:now+5 force:NO]==a);
    Snapshot *b=[r load:base at:now+60 force:NO];
    assert(b!=a && b->hermes==1);
    assert(sqlite3_exec(db,"INSERT INTO sessions VALUES ('two')",NULL,NULL,NULL)==SQLITE_OK);
    Snapshot *c=[r load:base at:now+65 force:NO];
    assert(c!=b && c->hermes==2 && a->hermes==1);
    assert([r load:base at:now+66 force:YES]!=c);
    sqlite3_close(db);
    assert([fm removeItemAtPath:base error:nil]);
    puts("partial cache, expiry, write invalidation, snapshot isolation and manual bypass passed");
    return 0;
}}
