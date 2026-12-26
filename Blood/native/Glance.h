#pragma once
#import <AppKit/AppKit.h>

@interface GlanceView : NSView
+ (NSSize)preferredSize;
@property(nonatomic) NSInteger theme;
@property(copy) void (^route)(NSInteger tag);
// Flipped view coordinates. Returns -1 outside the card.
- (NSInteger)tagAtPoint:(NSPoint)point;
// nil means loading, empty means unavailable. The caller supplies the snapshot clock.
- (void)updateAccount:(NSData *)account key:(NSData *)key hermes:(int64_t)tokens
                  now:(int64_t)now paused:(BOOL)paused;
@end
