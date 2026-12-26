#import "Providers.h"
#include <sys/stat.h>
#include <unistd.h>
#include <assert.h>
static void save(NSString *file, NSDictionary *json) {
    assert([[NSJSONSerialization dataWithJSONObject:json options:0 error:nil] writeToFile:file atomically:YES]);
    assert(!chmod(file.fileSystemRepresentation,0600));
}
static KeyUsage key(NSString *home) {
    NSData *d=readProviders(home,10000), *quick=readKeyUsage(home,10000);
    assert(quick.length==sizeof(KeyUsage) && !memcmp(d.bytes,quick.bytes,offsetof(KeyUsage,stores)));
    assert(((const KeyUsage *)d.bytes)->invalid==((const KeyUsage *)quick.bytes)->invalid);
    return *(const KeyUsage *)d.bytes;
}
int main(int argc,const char **argv) { @autoreleasepool {
    if (argc==2) {
        NSData *wire=readProviders(@(argv[1]),1700000001);
        KeyUsage k=*(const KeyUsage *)wire.bytes;
        assert(!k.invalid && k.captured==1700000000 && k.usage==1234568 && k.daily==0 && k.weekly==-1);
        assert(k.monthly==1 && k.remaining==0 && k.limit==-1 && k.reset==2 && k.stores==0);
        puts("OpenRouter exporter → native reader OK");return 0;
    }
    NSFileManager *fm=NSFileManager.defaultManager;
    NSString *home=[NSProcessInfo.processInfo.environment[@"TMPDIR"] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSString *dir=[home stringByAppendingPathComponent:@"Library/Application Support/Hylium"];
    NSString *file=[dir stringByAppendingPathComponent:@"openrouter.json"];
    assert([fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]);
    assert(key(home).usage==-1 && !key(home).invalid);
    NSMutableDictionary *j=[@{@"version":@1,@"captured":@500,@"usage":@1050000,@"daily":@0,@"weekly":NSNull.null,@"monthly":@100,@"limit":@5000000,@"remaining":@3950000,@"reset":@"monthly"} mutableCopy];
    save(file,j);KeyUsage a=key(home);
    assert(a.captured==500 && a.weekly==-1 && !a.daily && a.usage==1050000 && a.reset==3 && a.remaining==3950000);
    for (id bad in @[@YES,@-1,@1.5,@"0",@5000001]) { j[@"remaining"]=bad;save(file,j);assert(key(home).invalid && key(home).usage==-1); }
    j[@"remaining"]=NSNull.null;j[@"captured"]=@10001;save(file,j);assert(key(home).invalid);
    j[@"captured"]=@10000;save(file,j);assert(key(home).remaining==-1 && !key(home).invalid);
    assert(chmod(file.fileSystemRepresentation,0644)==0 && key(home).invalid);
    NSString *dst=[file stringByAppendingString:@".orig"]; assert([fm moveItemAtPath:file toPath:dst error:nil]);
    save(dst,j);assert(!symlink(dst.fileSystemRepresentation,file.fileSystemRepresentation));assert(key(home).invalid);
    NSString *root=[home stringByAppendingPathComponent:@".hermes"];
    assert([fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil]);
    sqlite3 *db=NULL;assert(!sqlite3_open([root stringByAppendingPathComponent:@"state.db"].fileSystemRepresentation,&db));
    assert(!sqlite3_exec(db,"CREATE TABLE sessions(id,billing_provider,input_tokens,output_tokens,api_call_count,actual_cost_usd);"
        "INSERT INTO sessions VALUES(1,'openrouter',900,900,80,30),(2,'openrouter',2,0,0,0),(3,'private-user',NULL,3,NULL,NULL);",NULL,NULL,NULL));
    NSData *data=readProviders(home,10000); const ProviderUsage *r=(const void *)((const KeyUsage *)data.bytes+1);
    assert(r[0].tokens==1802 && r[0].actual==30000000 && r[1].tokens==-1 && [providerName(r[1].provider) isEqual:@"Other"]);
    assert(!sqlite3_exec(db,"CREATE TABLE session_model_usage(session_id,billing_provider,input_tokens,output_tokens,api_call_count,estimated_cost_usd,actual_cost_usd,cost_status,billing_mode,last_seen);"
        "INSERT INTO session_model_usage VALUES(1,'OpenRouter',10,5,2,0.1234567,NULL,'estimated',NULL,100),(1,'openai-api',12,0,1,9,0,'included','subscription_included',199),"
        "(1,'openrouter',NULL,4,NULL,5,-1,'unknown',NULL,NULL),(1,'xai',9223372036854775807,1,1,NULL,NULL,NULL,NULL,NULL);",NULL,NULL,NULL));
    sqlite3_close(db); data=readProviders(home,10000);a=*(const KeyUsage *)data.bytes;r=(const void *)((const KeyUsage *)data.bytes+1);
    assert(a.stores==1 && data.length==sizeof(a)+4*sizeof(*r));
    assert(r[0].tokens==17 && r[0].rows==3 && r[0].known==2 && r[0].calls==2 && r[0].actual==0 && r[0].actuals==1 && r[0].estimate==123457 && r[0].last==100);
    assert(r[1].tokens==12 && r[1].included==1 && r[1].estimate==-1 && r[1].actual==-1);
    assert(r[2].tokens<0 && r[3].tokens<0);
    // A second profile may reuse an ID. Neither its totals nor its explicit zero
    // are replaced by the first profile's slices. Symlinked stores are rejected.
    NSString *other=[root stringByAppendingPathComponent:@"profiles/second"];
    assert([fm createDirectoryAtPath:other withIntermediateDirectories:YES attributes:nil error:nil]);
    assert(!sqlite3_open([other stringByAppendingPathComponent:@"state.db"].fileSystemRepresentation,&db));
    assert(!sqlite3_exec(db,"CREATE TABLE sessions(id);INSERT INTO sessions VALUES(1);"
        "CREATE TABLE session_model_usage(session_id,billing_provider,input_tokens,output_tokens,actual_cost_usd,cost_status);"
        "INSERT INTO session_model_usage VALUES (1,'openrouter',20,30,0,'actual'),(2,'openrouter',1000,2000,20,'actual');",NULL,NULL,NULL));
    sqlite3_close(db);
    NSString *link=[root stringByAppendingPathComponent:@"profiles/link"];
    assert([fm createDirectoryAtPath:link withIntermediateDirectories:YES attributes:nil error:nil]);
    assert(!symlink([other stringByAppendingPathComponent:@"state.db"].fileSystemRepresentation,[link stringByAppendingPathComponent:@"state.db"].fileSystemRepresentation));
    data=readProviders(home,10000);a=*(const KeyUsage *)data.bytes;r=(const void *)((const KeyUsage *)data.bytes+1);
    assert(a.stores==2 && a.warnings==1 && r[0].tokens==67 && r[0].actuals==2 && r[0].actual==0);
    assert([fm removeItemAtPath:home error:nil]);puts("provider fixture: ok");
} }