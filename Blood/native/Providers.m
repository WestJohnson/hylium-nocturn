#import "Providers.h"
#include <sys/stat.h>
#include <fcntl.h>
#include <unistd.h>
#include <math.h>

// Only stable categories leave this reader, never a profile, endpoint or model identifier.
static NSString *const names[]={@"OpenRouter",@"OpenAI API",@"Codex",@"Claude",@"Anthropic API",@"xAI",@"Nous",@"Gemini",@"DeepSeek",@"Mistral",@"Groq",@"Ollama",@"Other",@"Unattributed"};
enum { N=sizeof(names)/sizeof(*names) };
NSString *providerName(I i) { return i>=0 && i<N ? names[i]:@"Unknown"; }
static int category(const char *p) {
    if (!p || !*p) return N-1;
    if (!strcasecmp(p,"openrouter") || !strcasecmp(p,"openrouter-api") || !strcasecmp(p,"openrouter.ai")) return 0;
    if (!strcasecmp(p,"openai-api") || !strcasecmp(p,"openai")) return 1;
    if (!strcasecmp(p,"openai-codex") || !strcasecmp(p,"codex")) return 2;
    if (!strncasecmp(p,"claude-",7) || !strcasecmp(p,"claude")) return 3;
    if (!strcasecmp(p,"anthropic") || !strcasecmp(p,"anthropic-api")) return 4;
    if (!strcasecmp(p,"xai-oauth") || !strcasecmp(p,"xai")) return 5;
    if (!strcasecmp(p,"nous-portal")) return 6;
    if (!strcasecmp(p,"google") || !strcasecmp(p,"google-gemini")) return 7;
    for(int i=6;i<N-2;i++) if (!strcasecmp(p,names[i].UTF8String)) return i;
    return N-2;
}
static BOOL whole(id x) {
    return [x isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)x)!=CFBooleanGetTypeID() &&
        strchr("isqlISQL",[x objCType][0]) && [x longLongValue]>=0;
}
static void snapshot(NSString *home,I now,KeyUsage *key) {
    // Never follow a symlink or open a pipe. The exporter writes a 0600 replacement.
    int fd=open(home.fileSystemRepresentation,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC);
    if (fd<0) { key->invalid=1;return; }
    for (NSString *part in @[@"Library",@"Application Support",@"Hylium",@"openrouter.json"]) {
        int next=openat(fd,part.UTF8String,O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC|O_RDONLY|([part hasSuffix:@".json"]?0:O_DIRECTORY));
        int problem=errno;close(fd);fd=next;
        if (fd<0) {key->invalid=problem!=ENOENT;return;}
    }
    key->invalid=1;
    struct stat st;char buf[8193];ssize_t len=-1;
    if (!fstat(fd,&st) && S_ISREG(st.st_mode) && st.st_uid==getuid() && !(st.st_mode&077) && st.st_nlink==1 && st.st_size>0 && st.st_size<=(off_t)sizeof(buf)-1)
        len=read(fd,buf,sizeof buf);
    close(fd);if (len<=0 || len!=st.st_size) return;
    NSDictionary *j=[NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buf length:len] options:0 error:nil];
    if (![j isKindOfClass:NSDictionary.class] || j.count!=9 || !whole(j[@"version"]) || [j[@"version"] longLongValue]!=1 || !whole(j[@"captured"])) return;
    I captured=[j[@"captured"] longLongValue];if (captured<1 || captured>now) return;
    NSArray *fields=@[@"usage",@"daily",@"weekly",@"monthly",@"limit",@"remaining"];
    I v[6];for (int i=0;i<6;i++) {
        id n=j[fields[i]];if (n!=NSNull.null && !whole(n)) return;
        v[i]=n==NSNull.null?-1:[n longLongValue];
    }
    if (v[4]>=0 && v[5]>v[4]) return;
    if (v[0]<0 && v[1]<0 && v[2]<0 && v[3]<0) return;
    id reset=j[@"reset"];if (!reset) return;
    NSUInteger r=[@[NSNull.null,@"daily",@"weekly",@"monthly"] indexOfObject:reset];if (r==NSNotFound) return;
    *key=(KeyUsage){captured,v[0],v[1],v[2],v[3],v[4],v[5],(I)r,0,0,now,0};
}
static I countAt(sqlite3_stmt *q,int i) {
    return sqlite3_column_type(q,i)==SQLITE_INTEGER && sqlite3_column_int64(q,i)>=0 ? sqlite3_column_int64(q,i):-1;
}
static I cost(sqlite3_stmt *q,int i) {
    int type=sqlite3_column_type(q,i);if (type!=SQLITE_FLOAT && type!=SQLITE_INTEGER) return -1;
    double n=sqlite3_column_double(q,i)*1e6;return n>=0 && n<0x1p63 ? llround(n):-1;
}
static void add(I *v,I n) {
    if (n<0 || *v==-2) return;
    if (*v<0) *v=0;
    *v=*v>INT64_MAX-n ? -2:*v+n;
}
static BOOL equals(sqlite3_stmt *q,int i,const char *word) {
    const char *s=(const char *)sqlite3_column_text(q,i);
    return s && (size_t)sqlite3_column_bytes(q,i)==strlen(word) && !strcmp(s,word);
}
static BOOL has(sqlite3 *db,const char *table,const char *col) {
    return sqlite3_table_column_metadata(db,"main",table,col,NULL,NULL,NULL,NULL,NULL)==SQLITE_OK;
}
static BOOL scan(sqlite3 *db,ProviderUsage *rows,BOOL models,BOOL split,I now) {
    const char *table=models?"session_model_usage":"sessions";
    const char *columns[]={"billing_provider","input_tokens","output_tokens","api_call_count","estimated_cost_usd","actual_cost_usd","cost_status","billing_mode",models?"last_seen":"last_activity_at"};
    NSMutableString *sql=[NSMutableString stringWithString:@"SELECT "];
    for (int i=0;i<9;i++) [sql appendFormat:@"%s%s",i?",":"",has(db,table,columns[i])?columns[i]:"NULL"];
    [sql appendFormat:@" FROM %s",table];
    if (models) [sql appendString:@" WHERE session_id IN (SELECT id FROM sessions)"];
    else if (split) [sql appendString:@" WHERE id NOT IN (SELECT session_id FROM session_model_usage WHERE session_id IS NOT NULL)"];
    sqlite3_stmt *q=NULL;
    if (sqlite3_prepare_v2(db,sql.UTF8String,-1,&q,NULL)!=SQLITE_OK) return NO;
    int step;
    while ((step=sqlite3_step(q))==SQLITE_ROW) {
        const char *p=(const char *)sqlite3_column_text(q,0);
        ProviderUsage *r=&rows[p && strlen(p)!=(size_t)sqlite3_column_bytes(q,0)?N-2:category(p)];
        I in=countAt(q,1),out=countAt(q,2),calls=countAt(q,3),actual=cost(q,5),estimate=cost(q,4);
        r->rows++;
        if (in>=0 && out>=0) {
            add(&r->input,in);add(&r->output,out);add(&r->tokens,in);add(&r->tokens,out);r->known++;
        }
        if (calls>=0) {add(&r->calls,calls);r->callRows++;}
        if (equals(q,6,"included") || equals(q,7,"subscription_included")) r->included++;
        // Model usage declares actual_cost_usd NOT NULL DEFAULT 0. That is
        // not evidence of a free call. Session fallback is nullable instead.
        if (actual>=0 && (!models || sqlite3_column_double(q,5)>0 || equals(q,6,"actual") || equals(q,6,"reported"))) {
            add(&r->actual,actual);r->actuals++;
        }
        if (estimate>=0 && equals(q,6,"estimated")) {add(&r->estimate,estimate);r->estimates++;}
        double seen=sqlite3_column_double(q,8);
        if (seen>r->last && seen<=now) r->last=(I)seen;
    }
    sqlite3_finalize(q);return step==SQLITE_DONE;
}
static void store(NSString *file,KeyUsage *key,ProviderUsage *rows) {
    if (!dashboard_kind(file)) return;
    sqlite3 *db=dashboard_open(file.fileSystemRepresentation);
    if (!db) {key->warnings++;return;}
    ProviderUsage next[N];memcpy(next,rows,sizeof next);
    BOOL ok=sqlite3_exec(db,"BEGIN",NULL,NULL,NULL)==SQLITE_OK && has(db,"sessions","id");
    BOOL split=ok && has(db,"session_model_usage","session_id") && has(db,"session_model_usage","billing_provider");
    if (split && !scan(db,next,YES,YES,key->scanned)) {memcpy(next,rows,sizeof next);split=NO;key->warnings++;}
    if (ok && scan(db,next,NO,split,key->scanned)) {memcpy(rows,next,sizeof next);key->stores++;}
    else key->warnings++;
    sqlite3_close(db);
}
static KeyUsage currentKey(NSString *home,I now) {
    KeyUsage key={0,-1,-1,-1,-1,-1,-1,0,0,0,now,0};
    snapshot(home,now,&key);
    return key;
}
// The status menu needs only the bounded key snapshot, never a provider SQL scan.
NSData *readKeyUsage(NSString *home,I now) {
    KeyUsage key=currentKey(home,now);
    return [NSData dataWithBytes:&key length:sizeof key];
}
NSData *readProviders(NSString *home,I now) {
    KeyUsage key=currentKey(home,now);
    ProviderUsage rows[N];
    for(int i=0;i<N;i++) rows[i]=(ProviderUsage){i,0,-1,-1,-1,-1,-1,-1,0,0,0,0,0,0};
    NSString *dir=[home stringByAppendingPathComponent:@".hermes"];
    if (dashboard_kind(dir)==S_IFDIR) {
        store([dir stringByAppendingPathComponent:@"state.db"],&key,rows);
        NSString *profiles=[dir stringByAppendingPathComponent:@"profiles"];
        if (dashboard_kind(profiles)==S_IFDIR) {
            NSArray *list=[NSFileManager.defaultManager contentsOfDirectoryAtPath:profiles error:nil];if (!list) key.warnings++;
            for (NSString *n in list) {
                NSString *path=[profiles stringByAppendingPathComponent:n];
                if (![n hasPrefix:@"."] && dashboard_kind(path)==S_IFDIR) store([path stringByAppendingPathComponent:@"state.db"],&key,rows);
            }
        }
    }
    NSMutableData *d=[NSMutableData dataWithBytes:&key length:sizeof key];
    [d appendBytes:rows length:sizeof *rows]; // OpenRouter stays visible even if there is no local attribution.
    for (int i=1;i<N;i++) {
        int top=i;
        for (int j=i+1;j<N;j++) if (rows[j].rows && (!rows[top].rows || rows[j].tokens>rows[top].tokens)) top=j;
        if (!rows[top].rows) break;
        [d appendBytes:&rows[top] length:sizeof *rows];rows[top]=rows[i];
    }
    return d;
}