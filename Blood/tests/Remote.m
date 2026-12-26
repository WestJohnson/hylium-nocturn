#import "Fleet.h"
#include <assert.h>
static NSData *encode(id value) {return [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];}
int main(int argc, char **argv) { @autoreleasepool {
    Remote *host=[Remote new];
    if (argc==3 && !strcmp(argv[2],"--kit")) {
        assert([host accept:[NSData dataWithContentsOfFile:@(argv[1])] now:time(NULL)]);
        assert(host->agents.count==8 && !host->warnings && [host fresh:time(NULL)]);
        assert([NSSet setWithArray:[host->agents valueForKey:@"source"]].count==8);
        puts("Collector → native reader: eight unique integrations, zero warnings");return 0;
    }
    if (argc==2) {
        assert([host accept:[NSData dataWithContentsOfFile:@(argv[1])] now:time(NULL)]);
        assert(host->agents.count==1 && !host->warnings && [host fresh:time(NULL)]);
        NSDictionary *a=host->agents.firstObject;
        assert([a[@"state"] isEqual:@1] && [a[@"tokens"] isEqual:@0]);
        assert([a[@"name"] isEqual:@"Pipeline"] && [a[@"task"] isEqual:@"Index catalog"]);
        printf("Collector → native reader: %lu agents, %lld warnings\n",host->agents.count,host->warnings);return 0;
    }
    NSMutableDictionary *row=[@{@"id":@"worker-01",@"source":@"custom",@"name":@"Jobs",@"task":@"Compile",@"status":@"working",@"tokens":@0,@"updated":@999,@"model":NSNull.null,@"project":@"/Users/test/private",@"command":@"must not pass"} mutableCopy];
    NSMutableDictionary *root=[@{@"v":@1,@"captured":@1000,@"agents":@[row],@"warnings":@0} mutableCopy];
    assert([host accept:encode(root) now:1000]);
    assert([host fresh:1090] && ![host fresh:1091]);
    assert(!host->agents[0][@"project"] && !host->agents[0][@"command"] && !host->agents[0][@"id"]);
    assert([host->agents[0][@"tokens"] isEqual:@0]);
    row[@"task"]=@"api_key: sensitive"; row[@"tokens"]=NSNull.null;
    assert([host accept:encode(root) now:1000] && !host->agents[0][@"task"] && !host->agents[0][@"tokens"]);
    row[@"task"]=@"Never use private text";row[@"source"]=@"codex";
    assert([host accept:encode(root) now:1000] && !host->agents[0][@"task"]);
    for (NSString *source in @[@"node",@"python",@"crewai",@"langgraph",@"autogen",@"openclaw",@"cursor",@"claude"]) {
        row[@"source"]=source;
        assert([host accept:encode(root) now:1000] && [host->agents[0][@"source"] isEqual:source]);
        BOOL automatic=[@[@"openclaw",@"cursor",@"claude"] containsObject:source];
        assert((host->agents[0][@"task"]==nil)==automatic);
    }
    row[@"source"]=@"other";assert(![host accept:encode(root) now:1000]);row[@"source"]=@"codex";
    for (id invalid in @[@YES,@-1,@1.25,@"9"]) {row[@"tokens"]=invalid;assert(![host accept:encode(root) now:1000]);}
    row[@"tokens"]=@1;root[@"agents"]=@[row,row];assert(![host accept:encode(root) now:1000]);
    root[@"agents"]=@[row];root[@"v"]=@YES;assert(![host accept:encode(root) now:1000]);
    root[@"v"]=@1;assert(![host accept:encode(root) now:1091] && ![host accept:encode(root) now:939]);
    assert(![host accept:[NSMutableData dataWithLength:131073] now:1000]);
    assert(![host accept:encode(@[]) now:1000] && ![host accept:nil now:1000]);
    host->issue=@"Unavailable"; assert(![host fresh:1000]);
    puts("remote: shape, bound, timestamps, duplicate, isolation, redaction and unknown/zero OK");
} }