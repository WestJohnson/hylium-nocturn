#import <Foundation/Foundation.h>
#import "Data.h"
@class Board;
NSString *agentSource(NSString *key);

@interface Remote : NSObject {
@public NSString *alias, *issue;
    NSArray<NSDictionary *> *agents;
    I captured, warnings, attempted, failures;
    BOOL fetching;
}
- (BOOL)accept:(NSData *)data now:(I)now;
- (BOOL)fresh:(I)now;
@end
@interface Fleet : NSObject {
@public NSMutableArray<Remote *> *hosts;
    Remote *local; // Never part of the SSH list.
    NSArray<NSDictionary *> *display;
    Remote *selection;
    NSString *sourceFilter;
    NSUInteger working, offline, reporting;
    NSData *metrics;
}
- (instancetype)initWithBoard:(Board *)board;
- (void)restore;
- (void)poll:(BOOL)force;
- (void)scanLocal:(BOOL)force;
- (void)prepare;
- (NSString *)field:(I)row key:(I)key;
- (void)handle:(I)event value:(I)value anchor:(NSRect)rect;
@end