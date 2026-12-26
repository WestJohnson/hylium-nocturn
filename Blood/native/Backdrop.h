#import <AppKit/AppKit.h>

// 0 Nocturne, 1 Aurora, 2 Nebula, 3 Moonlight. Unknown themes use Nocturne.
NSString *themeName(NSInteger theme);
NSColor *themeInk(NSInteger theme, NSInteger index);

// Pass the full flipped view bounds, not the dirty rect, to anchor the artwork.
void drawBackdrop(NSInteger theme, NSRect bounds);
// Header decorations stay between the current title and its controls.
void drawBoardBackdrop(NSInteger theme, NSRect bounds, NSInteger tab, BOOL namedBot);
