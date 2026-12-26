#import <Foundation/Foundation.h>
#include <stdio.h>

// One JSON request on stdin, settings JSON on stdout. {} reads;
// {"expected":settings,"desired":settings} writes if expected is still current.
// 0 success, 1 storage or output failure, 2 invalid request, 3 stale expected.
// Failures leave stdout empty and print one fixed line on stderr.
int nocturnPreferences(void);

// The same bridge over explicit storage and streams, for isolated tests.
int nocturnPreferencesUsing(NSUserDefaults *store, int input, FILE *output, FILE *errors);
