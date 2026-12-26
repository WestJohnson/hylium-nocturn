#import <Foundation/Foundation.h>
// 14 local daily totals (oldest first), then today's input, cached subset,
// output, standard API equivalent (microUSD), and last scan (Unix seconds).
// Missing days and unknown values are -1, not zero.
void read_daily(NSString *home, int64_t now, int64_t out[19]);
// The last read on this thread omitted data (e.g. a guard or incomplete write).
BOOL daily_partial(void);
