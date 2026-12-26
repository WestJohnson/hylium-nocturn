#pragma once
#import "Data.h"
// Contiguous i64s for the Blood canvas; money is micro-USD, -1 absent, -2 overflow.
typedef struct {
    I captured,usage,daily,weekly,monthly,limit,remaining,reset,stores,warnings,scanned,invalid;
} KeyUsage;
typedef struct {
    I provider,rows,tokens,input,output,calls,estimate,actual,included,last,known,estimates,actuals,callRows;
} ProviderUsage;
_Static_assert(sizeof(KeyUsage)==12*sizeof(I) && sizeof(ProviderUsage)==14*sizeof(I),"provider layout");
NSData *readKeyUsage(NSString *home,I now);
NSData *readProviders(NSString *home,I now);
NSString *providerName(I index);