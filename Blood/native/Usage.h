#pragma once
#import <Foundation/Foundation.h>
// Packed account ABI: four (used basis points, captured, reset) triples,
// 19 daily counters, coverage flag, two independent provider states.
enum { DailyStart=12, Partial=31, PlanStatus=32, AccountLength=34 };
enum { NotRequested, Fetching, Failed, Reported };
BOOL fetchPlan(NSInteger provider, NSString *home, time_t now, int64_t out[6]);
