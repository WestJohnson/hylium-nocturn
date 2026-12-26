#import "Fleet.h"

static BOOL number(id n) {
    return [n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n)!=CFBooleanGetTypeID() &&
           strchr("iIsSlLqQ",[n objCType][0]) && [n longLongValue]>=0;
}
static BOOL safe(id text) {
    if (![text isKindOfClass:NSString.class] || [text length]>96 || [text rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location!=NSNotFound ||
        [text rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\@="]].location!=NSNotFound) return NO;
    return dashboard_label([text UTF8String])!=NULL;
}
NSString *agentSource(NSString *key) {
    static NSDictionary *labels;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        labels=@{@"codex":@"Codex", @"hermes":@"Hermes", @"custom":@"Custom", @"node":@"Node.js",
                 @"openclaw":@"OpenClaw", @"claude":@"Claude Code", @"cursor":@"Cursor", @"python":@"Python",
                 @"crewai":@"CrewAI", @"langgraph":@"LangGraph", @"autogen":@"AutoGen"};
    });
    return [key isKindOfClass:NSString.class] ? labels[key] : nil;
}
@implementation Remote
- (BOOL)fresh:(I)now { return !issue && captured>0 && captured<=now+60 && captured>=now-90; }
- (BOOL)accept:(NSData *)data now:(I)now {
    if (!data.length || data.length>131072) return NO;
    NSDictionary *root=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:NSDictionary.class] || !number(root[@"v"]) || ![root[@"v"] isEqual:@1] ||
        !number(root[@"captured"]) || !number(root[@"warnings"])) return NO;
    I stamp=[root[@"captured"] longLongValue];
    if (stamp<=0 || stamp>now+60 || stamp<now-90 || stamp<captured) return NO;
    NSArray *items=root[@"agents"];
    if (![items isKindOfClass:NSArray.class] || items.count>128) return NO;
    NSMutableSet *ids=[NSMutableSet set];NSMutableArray *rows=[NSMutableArray array];
    NSArray *states=@[@"working",@"blocked",@"error",@"stale",@"idle",@"finished",@"unknown"];
    for (NSDictionary *row in items) {
        if (![row isKindOfClass:NSDictionary.class]) return NO;
        NSString *key=row[@"id"], *source=row[@"source"];
        if (![key isKindOfClass:NSString.class] || !key.length || key.length>128 || [ids containsObject:key] ||
            ![key canBeConvertedToEncoding:NSASCIIStringEncoding] || !agentSource(source)) return NO;
        [ids addObject:key];
        NSUInteger index=[states indexOfObject:row[@"status"]]; if (index==NSNotFound) return NO;
        NSMutableDictionary *accepted=[@{@"source":source,@"state":@(index+1)} mutableCopy];
        for (NSString *label in @[@"name",@"project",@"model",@"task"]) {
            if ([label isEqual:@"task"] && ![@[@"custom",@"node",@"python",@"crewai",@"langgraph",@"autogen"] containsObject:source]) continue;
            if (safe(row[label])) accepted[label]=row[label];
        }
        for (NSString *field in @[@"tokens",@"started",@"updated"]) {
            id value=row[field]; if (!value || value==NSNull.null) continue;
            if (!number(value)) return NO;
            if (![field isEqual:@"tokens"] && ([value longLongValue]>stamp+60 || ![value longLongValue])) continue;
            accepted[field]=value;
        }
        [rows addObject:accepted];
    }
    agents=rows;captured=stamp;warnings=[root[@"warnings"] longLongValue];issue=nil;failures=0;
    return YES;
}
@end