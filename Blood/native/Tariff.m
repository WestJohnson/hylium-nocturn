#import <Foundation/Foundation.h>
#import "../../.build/Engine.h"

// OpenAI Standard API text rates, checked 2026-12-25. Microdollars per million tokens.
// Current models: https://developers.openai.com/api/docs/pricing
// Retired Codex models: https://developers.openai.com/api/docs/models/<model>
// Cache writes, Fast, Batch, Flex and regional rates are not covered.
typedef struct { const char *model; int64_t input, cached, output; bool tiered; } Tariff;
static const Tariff tariffs[] = {
    {"gpt-6.3-astra",      8000000,  400000, 40000000, true},
    {"gpt-6.2-astra",      8000000,  400000, 40000000, true},
    {"gpt-6.2-sol",        2000000,  100000, 10000000, true},
    {"gpt-6.1-sol",        2000000,  100000, 10000000, true},
    {"gpt-6.1-terra",      1000000,   50000,  5000000, true},
    {"gpt-6-astra",       10000000, 1000000, 50000000, true},
    {"gpt-6-sol",          2000000,  200000, 10000000, true},
    {"gpt-6-luna",          100000,   10000,   500000, true},
    {"gpt-5.6-sol",        5000000,  500000, 30000000, true},
    {"gpt-5.6-terra",      2000000,  200000, 12000000, true},
    {"gpt-5.6-luna",        200000,   20000,  1200000, true},
    {"gpt-5.5",            5000000,  500000, 30000000, true},
    {"gpt-5.4",            2500000,  250000, 15000000, true},
    {"gpt-5.4-mini",        750000,   75000,  4500000, false},
    {"gpt-5.3-codex",      1750000,  175000, 14000000, false},
    {"gpt-5.2",            1750000,  175000, 14000000, false},
    {"gpt-5.2-codex",      1750000,  175000, 14000000, false},
    {"gpt-5.1",            1250000,  125000, 10000000, false},
    {"gpt-5.1-codex",      1250000,  125000, 10000000, false},
    {"gpt-5.1-codex-max",  1250000,  125000, 10000000, false},
    {"gpt-5.1-codex-mini",  250000,   25000,  2000000, false},
    {"gpt-5-codex",        1250000,  125000, 10000000, false},
    {"gpt-5-mini",          250000,   25000,  2000000, false},
    {"codex-mini-latest",  1500000,  375000,  6000000, false},
};

int64_t hylium_price(NSString *model, int64_t input, int64_t cached, int64_t output);

// One request, not a daily total: input includes cached, and the tier depends on request size.
// Returns microdollars, or -1 for an unlisted model or invalid counts. Names match exactly.
int64_t hylium_price(NSString *model, int64_t input, int64_t cached, int64_t output) {
    for (size_t i = 0; i < sizeof tariffs / sizeof *tariffs; i++) {
        Tariff t = tariffs[i];
        if (![model isEqualToString:@(t.model)]) continue;
        // Above 272K input tokens the whole request costs 2x input and cache, 1.5x output.
        if (t.tiered && input > 272000) { t.input *= 2; t.cached *= 2; t.output += t.output / 2; }
        return dashboard_price(input, cached, output, t.input, t.cached, t.output);
    }
    return -1;
}
