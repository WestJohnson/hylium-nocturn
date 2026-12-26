#import "Data.h"
#include <sys/stat.h>

mode_t dashboard_kind(NSString *file) {
    struct stat st;
    return lstat(file.fileSystemRepresentation, &st) == 0 ? st.st_mode & S_IFMT : (errno == ENOENT ? 0 : 1);
}
static NSString *str(const char *s) { return s ? [NSString stringWithUTF8String:s] : nil; }

sqlite3 *dashboard_open(const char *path) {
    NSString *file = str(path);
    if (!file.isAbsolutePath || dashboard_kind(file)!=S_IFREG || ![file.stringByResolvingSymlinksInPath isEqualToString:file]) return NULL;
    mode_t wal = dashboard_kind([file stringByAppendingString:@"-wal"]), shm = dashboard_kind([file stringByAppendingString:@"-shm"]);
    if (dashboard_kind([file stringByAppendingString:@"-journal"]) || (wal && (wal!=S_IFREG || shm!=S_IFREG)) || (shm && shm!=S_IFREG)) return NULL;
    NSString *uri = [[NSURL fileURLWithPath:file].absoluteString stringByAppendingString:wal ? @"?mode=ro" : @"?mode=ro&immutable=1"];
    sqlite3 *db = NULL;
    if (sqlite3_open_v2(uri.UTF8String, &db, SQLITE_OPEN_READONLY|SQLITE_OPEN_URI|SQLITE_OPEN_NOFOLLOW, NULL)!=SQLITE_OK ||
        sqlite3_db_readonly(db,"main")!=1 || sqlite3_busy_timeout(db,100)!=SQLITE_OK ||
        sqlite3_exec(db,"PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-256",NULL,NULL,NULL)!=SQLITE_OK) {
        sqlite3_close(db); return NULL;
    }
    return db;
}
const char *dashboard_label(const char *s) {
    if (!s || !*s || strnlen(s,385)>384) return NULL;
    static NSRegularExpression *unsafe;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        unsafe=[NSRegularExpression regularExpressionWithPattern:@"(?i)(?:https?://|/Users/|@|(?:password|secret|api[_ -]?key|token|bearer|auth)\\s*[:= ]|sk-|gh[pousr]_|AKIA|[a-z0-9_-]{32,}|[\\p{Cc}\\p{Cf}]|^\\s*$)" options:0 error:nil];
    });
    // Repeated short model and folder labels dominate scans. Only memoize
    // approved strings; compare every byte before bypassing the guard.
    static _Thread_local char approved[32][64];
    size_t n=strlen(s); unsigned slot=0;
    if (n<64) {
        for (size_t i=0;i<n;i++) slot=slot*33+(unsigned char)s[i];
        slot%=32;
        if (!strcmp(approved[slot],s)) return s;
    }
    NSString *value=str(s);
    if (!unsafe || !value.length || value.length>96 || [unsafe firstMatchInString:value options:0 range:NSMakeRange(0,value.length)]) return NULL;
    if (n<64) memcpy(approved[slot],s,n+1);
    return s;
}
