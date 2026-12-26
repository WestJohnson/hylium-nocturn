#import <Foundation/Foundation.h>
#import "../../.build/Engine.h"
#undef NDEBUG
#include <assert.h>

int64_t hylium_price(NSString *model, int64_t input, int64_t cached, int64_t output);

// Prices of 100K uncached input, 100K cached input and 100K output, each in microdollars.
static void rates(NSString *m, int64_t input, int64_t cached, int64_t output) {
    assert(hylium_price(m, 100000, 0, 0) == input);
    assert(hylium_price(m, 100000, 100000, 0) == cached);
    assert(hylium_price(m, 0, 0, 100000) == output);
}
// The tier starts strictly above 272,000 input tokens and covers the whole request.
static void tier(NSString *m, int64_t shortPrice, int64_t longPrice) {
    assert(hylium_price(m, 272000, 172000, 10000) == shortPrice);
    assert(hylium_price(m, 272001, 172001, 10000) == longPrice);
}

int main(void) { @autoreleasepool {
    blood_thread_enter();
    rates(@"gpt-6.3-astra", 800000, 40000, 4000000);
    rates(@"gpt-6.2-astra", 800000, 40000, 4000000);
    rates(@"gpt-6.2-sol", 200000, 10000, 1000000);
    rates(@"gpt-6.1-sol", 200000, 10000, 1000000);
    rates(@"gpt-6.1-terra", 100000, 5000, 500000);
    rates(@"gpt-6-astra", 1000000, 100000, 5000000);
    rates(@"gpt-6-sol", 200000, 20000, 1000000);
    rates(@"gpt-6-luna", 10000, 1000, 50000);
    rates(@"gpt-5.6-sol", 500000, 50000, 3000000);
    rates(@"gpt-5.6-terra", 200000, 20000, 1200000);
    rates(@"gpt-5.6-luna", 20000, 2000, 120000);
    rates(@"gpt-5.5", 500000, 50000, 3000000);
    rates(@"gpt-5.4", 250000, 25000, 1500000);
    rates(@"gpt-5.4-mini", 75000, 7500, 450000);
    for (NSString *m in @[@"gpt-5.3-codex", @"gpt-5.2-codex", @"gpt-5.2"]) rates(m, 175000, 17500, 1400000);
    for (NSString *m in @[@"gpt-5.1", @"gpt-5.1-codex", @"gpt-5.1-codex-max", @"gpt-5-codex"]) rates(m, 125000, 12500, 1000000);
    for (NSString *m in @[@"gpt-5.1-codex-mini", @"gpt-5-mini"]) rates(m, 25000, 2500, 200000);
    rates(@"codex-mini-latest", 150000, 37500, 600000);

    // 100K uncached, 172K cached, 10K output on each side of the threshold.
    tier(@"gpt-6.3-astra", 1268800, 2337601);
    tier(@"gpt-6.2-sol", 317200, 584400);
    tier(@"gpt-6.1-sol", 317200, 584400);
    tier(@"gpt-5.4", 443000, 811001);
    tier(@"gpt-5.3-codex", 345100, 345100); // no long rate published

    assert(hylium_price(@"gpt-6.3-astra", 100, 80, 10) == 592);
    assert(hylium_price(@"gpt-6.3-astra", 0, 0, 0) == 0);
    for (NSString *m in @[@"", @"gpt-5.3-codex-spark", @"gpt-6.3-astra-x", @"GPT-6.3-Astra", @"gpt-6.3"])
        assert(hylium_price(m, 100, 0, 10) == -1);
    NSString *none = nil;
    assert(hylium_price(none, 100, 0, 10) == -1);
    assert(hylium_price(@"gpt-6.3-astra", 10, 11, 0) == -1);
    assert(hylium_price(@"gpt-6.3-astra", -1, 0, 0) == -1);
    assert(hylium_price(@"gpt-6.3-astra", 10, -1, 0) == -1);
    assert(hylium_price(@"gpt-6.3-astra", 10, 0, -1) == -1);
    blood_thread_leave();
    puts("24 tariffs linked to Blood: ok");
} }