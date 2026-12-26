#import <Foundation/Foundation.h>

// Read-only local v1 snapshot. Pass an absolute, link-free home and Unix seconds.
FOUNDATION_EXPORT NSData *discoverAgents(NSString *home, int64_t now);
