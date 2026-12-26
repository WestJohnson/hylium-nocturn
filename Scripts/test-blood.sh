#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
export TMPDIR="$PWD/.build"
(cd Blood && blood check && blood lint && blood test && blood build dashboard --emit staticlib --emit-header ../.build/Engine.h -o ../.build/Engine.a)
flags=(-O2 -Wall -Wextra -Werror -iquote Blood/native)
for adapter in Hermes Codex; do
    clang "${flags[@]}" "Blood/native/$adapter.c" "Blood/tests/${adapter}Fixture.c" -lsqlite3 -o ".build/$adapter-fixture"
    ".build/$adapter-fixture"
done
clang "${flags[@]}" -fobjc-arc Blood/native/Guard.m Blood/tests/Privacy.m -framework Foundation -lsqlite3 -o .build/privacy
.build/privacy
clang -O2 -Wall -Wextra -Werror -iquote Blood/native -fobjc-arc Blood/native/{Guard.m,Data.m,Hermes.c,Codex.c} Blood/tests/Cache.m -framework Foundation -lsqlite3 -o .build/cache-test
.build/cache-test
clang "${flags[@]}" -fobjc-arc Blood/native/Tariff.m Blood/tests/Tariff.m .build/Engine.a -framework Foundation -Wl,-dead_strip -o .build/Tariff-test
.build/Tariff-test
for binding in Daily Limits CodexPlan; do
    clang "${flags[@]}" -fobjc-arc "Blood/native/$binding.m" "Blood/tests/$binding.m" -I"${ZSTD_PREFIX:-/opt/homebrew}/include" "${ZSTD_PREFIX:-/opt/homebrew}/lib/libzstd.a" -framework Foundation -o ".build/$binding-test"
    TMPDIR="$PWD/.build" ".build/$binding-test"
done
clang "${flags[@]}" -fobjc-arc Blood/native/{Providers,Guard}.m Blood/tests/Providers.m -lsqlite3 -framework Foundation -o .build/provider-test
.build/provider-test
clang "${flags[@]}" -fobjc-arc Blood/native/{Remote,Guard}.m Blood/tests/Remote.m -lsqlite3 -framework Foundation -o .build/remote-test
.build/remote-test
clang "${flags[@]}" -fobjc-arc -DWATCH_TEST Blood/native/WatchTransport.m Blood/tests/WatchTransport.m -framework Foundation -o .build/transport-test
.build/transport-test
clang "${flags[@]}" -fobjc-arc Blood/native/Discovery.m Blood/tests/Discovery.m -framework Foundation -o .build/discovery-test
.build/discovery-test
clang "${flags[@]}" -fobjc-arc Blood/native/{AgentPrefs,Guard,WatchTransport}.m Blood/tests/AgentPrefs.m -framework Foundation -lsqlite3 -o .build/agent-pref-test
.build/agent-pref-test
python3 -B Watchers/test_editor_config.py
python3 -B Watchers/test_pulse.py
python3 -B Watchers/test_nocturn.py
python3 -B Watchers/test_integrations.py
python3 -B Watchers/test_hylium.py
python3 -B Watchers/test_hooks.py
node --test Watchers/test_hylium.cjs
python3 -B Watchers/test_collect.py
python3 -B Watchers/test_bridge.py
python3 -B Watchers/test_openrouter_sync.py
python3 -B Watchers/test_provider_bridge.py