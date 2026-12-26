#import <Foundation/Foundation.h>

BOOL watchValidAlias(NSString *alias);

// Synchronous, for a worker thread. Failures return nil and a public message.
NSData *watchFetch(NSString *alias, NSString *scriptPath, NSString **issue);
