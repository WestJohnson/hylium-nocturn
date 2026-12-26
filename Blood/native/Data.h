#import <Foundation/Foundation.h>
#import "../../.build/Engine.h"
#import "Store.h"

typedef int64_t I;
mode_t dashboard_kind(NSString *file);
@interface Metadata : NSObject {
@public dashboard_Record record;
    NSString *identity, *parentID, *agent, *task, *project, *model;
}
@end
@interface Snapshot : NSObject {
@public NSArray<Metadata *> *items;
    NSDictionary<NSString *, NSNumber *> *indices;
    NSArray<NSString *> *bots, *projects;
    NSData *records, *meters;
    I hermes, codex, warnings;
    time_t midnight;
}
@end
@interface Reader : NSObject
- (Snapshot *)load:(NSString *)home at:(time_t)now force:(BOOL)force;
@end
