#pragma once
#import "Limits.h"

// Asks the installed Codex CLI for the account's plan limits. Starts no model turn or login.
// Order: 5h, weekly. A window that is missing or malformed is {-1, 0, 0}.
// Returns YES when at least one window was read, stamped captured = now.
// Blocks for up to 10 seconds, so call it off the main thread. Never logs or caches.
BOOL read_codex_plan(NSString *home, int64_t now, LimitSample out[2]);
