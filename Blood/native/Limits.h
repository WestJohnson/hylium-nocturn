#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>

// basis_points is 0..10000, or -1 when unknown. Times are epoch seconds, 0 when absent.
typedef struct { int64_t basis_points, captured, reset; } LimitSample;

// Claude Code control protocol, account-wide 5h and weekly only. No model prompt.
BOOL read_claude_plan(NSString *home, int64_t now, LimitSample out[2]);
