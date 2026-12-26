#import "Data.h"
#include <assert.h>
#include <unistd.h>

// Link the real host guard against disposable files, with adapters unreachable.
int main(void) { @autoreleasepool {
    assert(!dashboard_label("token: example"));
    assert(!dashboard_label("https://example.test"));
    assert(!dashboard_label("/Users/test/work"));
    assert(!dashboard_label("Hello\nworld"));
    assert(!dashboard_label("averylonguninterruptedidentifier0123456"));
    assert(!dashboard_label("example@example.org"));
    assert(dashboard_label("Local dashboard"));
    NSString *base=[NSProcessInfo.processInfo.environment[@"TMPDIR"] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *file=[base stringByAppendingPathComponent:@"test.sqlite"];
    NSFileManager *fm=NSFileManager.defaultManager;
    assert([fm createDirectoryAtPath:base withIntermediateDirectories:NO attributes:nil error:nil]);
    const char *path=file.fileSystemRepresentation;
    assert(!dashboard_open(path)); assert(![fm fileExistsAtPath:file]);
    sqlite3 *db=NULL;
    assert(sqlite3_open(path,&db)==SQLITE_OK);
    assert(sqlite3_exec(db,"CREATE TABLE observations(i INTEGER)",NULL,NULL,NULL)==SQLITE_OK);
    sqlite3_close(db);
    db=dashboard_open(path);
    assert(db && sqlite3_db_readonly(db,"main")==1);
    assert(sqlite3_exec(db,"INSERT INTO observations VALUES (1)",NULL,NULL,NULL)==SQLITE_READONLY);
    sqlite3_close(db);
    assert([fm contentsOfDirectoryAtPath:base error:nil].count==1);
    NSString *link=[base stringByAppendingPathComponent:@"alias"];
    assert(!symlink(path,link.fileSystemRepresentation));
    assert(!dashboard_open(link.fileSystemRepresentation));
    assert([fm createFileAtPath:[file stringByAppendingString:@"-wal"] contents:nil attributes:nil]);
    assert(!dashboard_open(path)); assert(![fm fileExistsAtPath:[file stringByAppendingString:@"-shm"]]);
    assert([fm removeItemAtPath:base error:nil]);
    puts("label, missing-store, read-only, no sidecars, symlink and incomplete WAL checks passed");
    return 0;
}}
