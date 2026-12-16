# MetalErgoMiner

MetalErgoMiner is an independent, research-oriented Autolykos v2 miner for Apple Silicon. It is a native macOS command-line Xcode project whose executable is named `ergometal`.

Autolykos v2 is a memory-hard k-sum construction.

## Status and safety

This is experimental mining software, not financial advice. It can sustain high GPU and unified-memory load, increase power use, and reduce foreground graphics performance. The default `efficiency` profile uses responsive batches and pauses in serious or critical thermal state. The miner records the public macOS thermal state and, when available, best-effort unprivileged Apple Silicon SoC die temperatures. These readings are identified by their source and are not presented as a model-specific GPU sensor.

Only a public payout address is required. Private keys and wallet seed phrases are never accepted. Pool passwords can be supplied through `ERGOMETAL_POOL_PASSWORD`; URLs, addresses, and passwords are excluded from metrics and event data.

## Build

Requirements: Xcode 27.0 with Swift 6.4, macOS 26.5 or later, and an Apple Silicon Mac. The project uses Swift 6 language mode with complete strict-concurrency checking. Builds target arm64 only; Intel Macs and universal builds are not supported.

Current mainnet datasets require substantial unified memory. Mining uses one height-specific dataset; the default `--prebuild auto` strategy keeps it active while building the next height in a second buffer. Before building, ErgoMetal checks Metal's per-buffer limit and adds the larger of 512 MiB or 10% of the combined dataset size to the required working set. If only one buffer fits, mining with `--prebuild auto` disables prebuilding for the session. An impossible single buffer or a forced pair that exceeds those limits stops the command with an error. Benchmarks check the largest planned pair before autotuning. A successful capacity check cannot guarantee that memory pressure will stay low.

If Xcode reports a missing Metal compiler, install Apple's matching component once with `xcodebuild -downloadComponent MetalToolchain`.

```sh
xcodegen generate
xcodebuild -project MetalErgoMiner.xcodeproj -scheme MetalErgoMiner \
  -configuration Release -derivedDataPath DerivedData \
  -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project MetalErgoMiner.xcodeproj -scheme MetalErgoMiner \
  -configuration Debug -derivedDataPath /tmp/ergometal-tests \
  -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO test
```

The canonical release executable is `DerivedData/Build/Products/Release/ergometal`.
It statically links `MetalErgoCore` and embeds the compiled Metal library, so no
sibling framework or `.metallib` is required at runtime. macOS system libraries
and Metal remain operating-system dependencies. Use `-derivedDataPath DerivedData` for ordinary local Release builds and
`/tmp` for disposable test products. The packaging script uses its own temporary
build directory, keeping release verification separate from test products. From
Xcode, select the `MetalErgoMiner` scheme and set one of these argument sets:

```sh
ergometal devices
ergometal replay --fixture Fixtures/autolykos-v2-small.json
ergometal tune --profile all
ergometal benchmark --duration 60 --height 614399
ergometal mine --pool stratum+tls://POOL:PORT --wallet ERGO_ADDRESS --worker m4 --prebuild auto
```

`benchmark` uses the consensus table size unless `--table-size` is explicitly supplied for a small diagnostic run. `mine` has no default pool and supports Miningcore-compatible Ergo Stratum v1 over TCP or certificate-validated TLS.
Every Stratum socket enables TCP keepalive after 30 seconds of inactivity, with
three probes at 10-second intervals. This detects silently broken pool paths
without relying on a pool-specific application-level ping method.

Three M4 production observations against `erg.2miners.com` on 4–5 September
2026 recorded 12 clean remote closes exactly 1,800 seconds after the most recent
accepted share or connection, even though new jobs had continued to arrive.
Every reconnect and authorization completed within one or two seconds, with no
rejected or stale shares. This observed pool-side share-idle policy is distinct
from TCP keepalive: keepalive detects a silently dead path but does not prevent
a server from intentionally closing a live connection.

## Adaptive GPU configuration

`mine` and `benchmark` classify the selected GPU by device name, Metal architecture name, highest GPU family known to the installed SDK, pipeline limits, SIMD widths, and OS build. This deliberately does not invent a Metal family for hardware newer than the SDK: an M6 is identified by its device and architecture names, starts from the M1-safe configuration, and receives its own cache entry. `efficiency` and `peak` are tuned and cached independently.

On a cache miss, the default `--autotune auto` performs a staged preflight for at most 120 seconds. It measures Search and Dataset threadgroups, normal and prebuild batches, cold and prefetch chunks, and Search and Dataset pipeline depths. Candidate changes use thermally guarded ABBA comparisons, remain consensus-checked, and are adopted only at a median improvement of at least 2%. A budget expiry retains only completed comparisons; a thermal or consensus failure falls back safely. `ergometal tune --profile efficiency|peak|all` refreshes entries explicitly. `--autotune-budget 30...600` changes the limit and `--autotune-cache PATH` selects another cache file.

Dataset threadgroup candidates are 32, 64, 128, and 256, filtered by the GPU's
SIMD width and pipeline limit. Search candidates remain 64, 128, and 256. Each
candidate also sets the pipeline descriptor's maximum threadgroup size. The
bounded startup probe uses 4,194,304 Dataset elements; use the full-table
campaign below to check sustained production build performance. The candidate
policy is identified as autotuning algorithm version 2; the executable SHA-256
keeps the new binary's cache entries separate from those of earlier releases.

The default cache is `~/Library/Caches/dev.ergometal/autotune-v1.json`. Its key includes the schema and tuning algorithm versions, executable SHA-256, OS build, GPU fingerprint, profile, workload, and normalized overrides. Writes are locked, atomic, and mode `0600`; an absent or corrupt cache never prevents mining. Resolution order is explicit CLI value, matching cache entry, fresh tuning result, then the M1-safe fallback. Use `--autotune off` to prohibit both cache access and tuning. For a fully reproducible benchmark, also specify `--threadgroup-size`, `--dataset-threadgroup-size`, `--batch-nonces`, `--prebuild-batch-nonces`, `--build-chunk-elements`, `--prefetch-chunk-elements`, `--search-pipeline-depth`, and `--build-pipeline-depth`.

Cache entries are also checked against numeric ranges, SIMD widths, and device
pipeline limits. Invalid execution values are treated as a cache miss. The
tuning budget and thermal checks interrupt Dataset builds between chunks;
already submitted GPU work is drained before tuning returns.

### M4 Peak real-pool observation

Three real-pool runs of the same notarized M4 executable compared the default
prebuild strategy with single-buffer operation. Two `--prebuild off` runs
totalled 11 h 57 min at 15.405 MH/s active and 11.612 MH/s effective, versus
10.714 MH/s effective for one 2 h 51 min `--prebuild auto` run. The observed
effective advantage for `off` was 8.39%. Daytime and overnight `off` results
differed by only 0.63% effective and 0.25% active hashrate, with nominal thermal
state throughout.

The pool supplied 29.86–31.80 distinct heights per hour during the `off` runs
and 34.40 during the `auto` run, so this is a production observation rather
than an order-balanced A/B result. For the tested M4, `peak` profile, executable,
and pool, `--prebuild off` is the current evidence-backed choice when maximum
effective throughput is the priority. `auto` remains the general default until
the result is reproduced with balanced height cadence and on other Apple GPU
generations and profiles. See
[M4 real-pool prebuild observation](Benchmarks/2026-09-05-m4-real-pool-prebuild.md)
for the complete counters, limitations, and log hashes.

## Standalone distribution

The **16 December 2026** public preview checks dataset capacity before
building and reports memory pressure, swap usage and power conditions.
All 105 tests passed in Debug and Release with Xcode 27.3 and Swift 6.4.4.
See the [M4 pool and benchmark results](Benchmarks/2026-12-16-m4-environment.md).

[Notarized Apple Silicon ZIP](https://ios.gekko.de/apps/ergometal/download) ·
[SHA-256 checksum](https://ios.gekko.de/apps/ergometal/ergometal-macos-arm64-2026-12-16-notarized.zip.sha256) ·
[Release notes](Releases/2026-12-16.md).

The earlier Swift 6.4 implementation work is described below.
It uses Xcode 27 and Swift 6.4 to reduce allocation and copying in CPU
consensus checks and Metal argument preparation. Fixed-size `InlineArray`
storage, safe `RawSpan.load` byte reads and `borrow` accessors preserve the
existing consensus outputs and UInt256 JSON representation. GPU capture code
is compiled out of Release. All 96 Debug and 96 optimized Release tests passed.
See the [measured comparison](Benchmarks/2026-09-15-swift64.md) for CPU and GPU
results; a faster CPU verifier does not imply the same gain in mining hashrate.
The standalone executable has Developer ID signing, Hardened Runtime,
Apple notarization and no source debugging information.

`Scripts/package-release.zsh` builds the arm64 Release executable in a temporary
directory, strips local and debug symbols, signs it, verifies that it contains
the embedded Metal library, no `__DWARF` segment, no GPU capture class
dependencies, and no project-local dynamic dependencies, and runs an isolated Metal smoke benchmark.
The resulting ZIP contains exactly one root entry named `ergometal`; its SHA-256
file is written beside the ZIP rather than into it.
Release compilation disables Swift and Metal debug information; the separate
`Profile` configuration retains profiling information.

For a trusted-tester build with an ad-hoc signature:

```sh
Scripts/package-release.zsh ad-hoc 2026-08-23
```

For public distribution, first install a `Developer ID Application` certificate
and its private key in the login keychain. An `Apple Development` certificate is
not sufficient. Store notarization credentials under the fixed keychain profile
name `ergometal-notary`; omitting the password option keeps the app-specific
password out of shell history and prompts for it securely:

```sh
security find-identity -v -p codesigning
xcrun notarytool store-credentials ergometal-notary \
  --apple-id APPLE_ID --team-id TEAM_ID
Scripts/package-release.zsh notarized 2026-08-23
```

If more than one Developer ID identity is installed, select it with
`ERGOMETAL_DEVELOPER_ID_APPLICATION`. A different existing notary profile can be
selected with `ERGOMETAL_NOTARY_PROFILE`. The notarized mode enables Hardened
Runtime and a secure timestamp, waits for Apple's final `Accepted` status, and
requires Gatekeeper to recognize the online ticket before publishing the local
artifact. Because a raw command-line executable is not an app bundle, `spctl`
then identifies it as valid code rather than returning an app assessment.
Bare executables and ZIP archives cannot carry a stapled ticket, so Gatekeeper
retrieves this notarization ticket from Apple when the downloaded binary is
first assessed.

The generated archives are named
`Distribution/ergometal-macos-arm64-VERSION-ad-hoc.zip` and
`Distribution/ergometal-macos-arm64-VERSION-notarized.zip`. After unpacking,
run the only contained file directly:

```sh
./ergometal devices
```

Binary-only redistribution must also provide access to the matching GPLv3
source and license. The canonical source repository is
<https://github.com/giffeler/ergometal>; publish or name the exact matching tag
or commit alongside every distributed archive.

The repository's [release publication skill](.agents/skills/publish-ergometal-release/SKILL.md)
records the established EmDash MCP, `ssh gekko`, deployment, verification and
Git workflow for future authorized releases on ios.gekko.de.

## Optional donation

Donation mining is disabled by default. Nothing is donated unless `mine` is
started with an explicit positive integer `--donation PERCENT` value. `1`
means one percent of wall-clock time, not one percent of hashes or shares;
`--donation 0` is equivalent to omitting the option. Accepted values are
integers from `0` through `100`.

```sh
ergometal mine --pool stratum+tls://POOL:PORT --wallet ERGO_ADDRESS \
  --worker m4 --donation 1
```

Each 100-minute cycle starts with `100 - PERCENT` minutes for the user's pool
and ends with `PERCENT` minutes for the donation pool. A one-percent setting
therefore mines for the user for 99 minutes, then targets the donation pool for
one minute. Runs shorter than the initial user window may end without entering
a donation window. Scheduling never uses hashrate, nonce, difficulty, or share
counts, and missed donation time is never recovered later.

Donation is available only on mainnet; on testnet the option must be omitted,
including `--donation 0`. It uses the certificate-validated pool
`stratum+tls://erg.2miners.com:18888`, public payout address
`9emWVfBsLPbV6dvpugpjsjwKwETT7yBBfCyMefXbZDory7kDUVg`, worker `ergometal`, and
password `x`. The address is intentionally public; no private key or seed is
needed or accepted. If the donation connection does not provide an authorized
job within 15 seconds, disconnects, or reports a protocol error, the current
donation window is abandoned and mining returns to the user's pool. A new
donation attempt occurs only in the next scheduled donation window.

Pool connection setup and already queued Metal work can consume a small part
of a window. The configured percentage therefore describes scheduled
wall-clock allocation; `donation_search_seconds` and `donation_nonces` expose
the actual search work separately. Pool URLs, wallet addresses, and passwords
are not written to Prometheus or JSONL event fields.

For a replayable Metal GPU trace, build the non-distribution `Profile` configuration, enable capture and select either the dataset build or the first search batch. GPU capture code and its CLI options are compiled out of `Release`:

```sh
xcodebuild -project MetalErgoMiner.xcodeproj -scheme MetalErgoMiner \
  -configuration Profile -derivedDataPath /tmp/ergometal-profile \
  -destination 'platform=macOS,arch=arm64' CODE_SIGNING_ALLOWED=NO build
MTL_CAPTURE_ENABLED=1 /tmp/ergometal-profile/Build/Products/Profile/ergometal \
  benchmark --duration 10 --height 614400 \
  --gpu-trace search.gputrace --gpu-trace-phase search
```

The output can be large and the destination must not already exist. Open the `.gputrace` file in Xcode's Metal debugger for replay and counter profiling.

The non-distribution `Profile` configuration keeps Release optimization while recording Metal source information for profiling. `Scripts/inspect-search-air.zsh` builds that configuration and fails unless `searchNonces` and `gatherOnlyNonces` still call the same 32-iteration gather helper with the same two `uint4` device-load sites. Release keeps `MTL_ENABLE_DEBUG_INFO=NO`; machine ISA and per-instruction counter attribution remain a Shader Profiler replay step because they are generated for the active GPU rather than represented by portable AIR.

`benchmark --search-kernel gather-only` selects a non-consensus microbenchmark that retains the normal index seed, reciprocal-modulo index distribution, and 32 random dataset gathers per nonce but omits the final `searchSum` BLAKE2b compression. The default `--search-kernel search` remains the only search kernel used by mining and replay. Do not infer a scheduler or occupancy effect from this comparison until optimized AIR/ISA confirms identical dynamic load counts, address patterns, and loop shape. For Family 9 and newer, use Xcode's shader profiler to correlate instruction-level stalls with occupancy limiters, ALU-versus-memory limiters, bandwidth versus peak, and L1 eviction rate. No MLP kernel variant is selected merely because it has fewer instructions.

The miner builds datasets in cancellable chunks, discards stale work when the pool advances, and promotes a completed next-height dataset without rebuilding it. Between one and four build command buffers can be kept in flight to remove host submission gaps; cancellation stops further submissions and drains already queued chunks before releasing their resources. The default dataset kernel represents exact BLAKE2b 64-bit values as pairs of 32-bit words, which better matches Apple GPU integer hardware without changing consensus output. Dataset prefetch uses a separate Metal command queue so nonce search can continue while the inactive next-height buffer is built. Search-only BLAKE2b messages use a fixed-block scalar Metal path, while between one and four independent result-buffer sets keep the next GPU search queued during CPU verification and share handling.

An interrupted mining cold build retains at most one incomplete private buffer
after all submitted chunks have drained successfully. A subsequent job with the
same height and table size resumes at the first unbuilt element. Different
heights or sizes discard that buffer, and a new prefetch also replaces it before
allocating memory. GPU failures never produce a resumable buffer. Partial data
is unavailable to Search, and reconnection still invalidates the old pool job.
The solver API opts into this behavior with `preserveOnCancellation`; benchmark
and autotuning cancellation continue to discard their work.

`dataset_cold_builds_resumed_total` counts resumed attempts and
`dataset_cold_build_resumed_elements_total` sums the completed prefixes reused
by those attempts. Repeated interruptions can count the same prefix again.
Cancelled-attempt counters remain cumulative even when their work is later
reused. Cold-build totals count each attempt's work once; a completed Dataset's
build time includes its retained earlier attempts and excludes the reconnect
pause. Its activation time measures only the final call.

After two interrupted cold builds, catch-up mode deliberately prepares height + 1 so a run cannot remain permanently behind during a burst of short blocks. While prebuilding, search batches are kept short; afterwards, the selected profile's larger batch size is restored. M1-safe defaults are 2,097,152 elements per cold-build slice and 1,048,576 per prefetch slice; `--build-chunk-elements` and `--prefetch-chunk-elements` remain available for reproducible hardware-specific A/B tests. The fallback prebuild search cap is 65,536 nonces and can be overridden with `--prebuild-batch-nonces`. `--dataset-threadgroup-size`, `--dataset-kernel u32pair-inline-m|u32pair-scalar-m|u32pair|baseline`, and `--dataset-scheduling overlap|serialized` expose the build choices for controlled comparisons. `u32pair-inline-m` is the validated default: it derives the fixed Autolykos M words arithmetically and uses two aligned `uint4` stores per element. `u32pair-scalar-m` additionally exposes the repeated BLAKE2b state and message words as named scalars for controlled A/B measurement. `u32pair` retains the buffer-loaded implementation as an A/B reference, while `baseline` uses native 64-bit BLAKE2b arithmetic. Use `--prebuild off` to force single-buffer operation or `--prebuild on` to require enough memory for two buffers.

For balanced multi-run comparisons, the repository includes a campaign driver that uses rotating forward/reverse (ABBA) round pairs and preserves the raw snapshot and JSONL event history of every run:

```sh
DURATION=30 TABLE_SIZE=33554432 Scripts/benchmark-ab.zsh /tmp/ergometal-ab 3 \
  'overlap:--dataset-scheduling overlap' \
  'serialized:--dataset-scheduling serialized'
```

To compare the default arithmetically generated Autolykos M words against the retained buffer-loaded reference on full consensus tables:

```sh
DURATION=60 Scripts/benchmark-ab.zsh /tmp/ergometal-kernel-ab 3 \
  'neu:--dataset-kernel u32pair-inline-m' \
  'alt:--dataset-kernel u32pair'
```

The campaign driver always supplies `--autotune off` and all eight execution values, so cached or newly measured settings cannot contaminate an A/B run. Variant options replace same-named campaign defaults, so parameters such as `--threadgroup-size`, `--batch-nonces`, and `--build-chunk-elements` can be compared without duplicate-option failures. For example, this full-table campaign measures search occupancy across threadgroup sizes:

```sh
DURATION=60 Scripts/benchmark-ab.zsh /tmp/ergometal-occupancy-ab 3 \
  'tg64:--threadgroup-size 64' \
  'tg128:--threadgroup-size 128' \
  'tg256:--threadgroup-size 256'
```

Omit `TABLE_SIZE` for consensus-sized datasets. `BINARY` selects a non-canonical executable, `HEIGHT` defaults to 1,841,500, and `COOLDOWN_SECONDS` inserts an optional pause between runs. `WARMUP_RUNS` runs the first variant without including it in `results.jsonl`; `START_TEMPERATURE_CELSIUS` gates each run on the miner's own SoC telemetry, with `GATE_TIMEOUT_SECONDS` defaulting to 300 seconds. The generated `summary.json` reports minimum, median, and maximum values; performance changes should be judged from several thermally comparable runs rather than a single best result.

For the full-size cold-build threadgroup comparison, use a height representative
of the production log, disable prebuild, and leave `TABLE_SIZE` unset:

```sh
HEIGHT=1867794 DURATION=5 WARMUP_RUNS=1 START_TEMPERATURE_CELSIUS=50 \
Scripts/benchmark-ab.zsh /tmp/ergometal-build-threadgroups 4 \
  'tg256:--dataset-threadgroup-size 256 --prebuild off' \
  'tg32:--dataset-threadgroup-size 32 --prebuild off' \
  'tg64:--dataset-threadgroup-size 64 --prebuild off' \
  'tg128:--dataset-threadgroup-size 128 --prebuild off'
```

The duration controls the Search window after each complete build. Compare
Dataset wall/GPU time across paired rounds, and check that no temperature gate
timed out. This campaign does not write autotuning settings or contact a pool.
The [7 September M4 campaign](Benchmarks/2026-09-07-m4-build-threadgroups-and-resume.md)
found only a 0.212% paired gain for 32 threads and retained the 256-thread
fallback. Its full-table reconnect test reused 22 completed chunks.

`benchmark --height-interval SECONDS` simulates consecutive pool heights locally. It drains the old search pipeline, promotes the prefetched dataset, starts the following prefetch, and resumes search without contacting a pool. This is the preferred deterministic thermal and scheduler test:

```sh
ergometal benchmark --duration 1800 --height 1841500 --height-interval 120 \
  --table-size 216430305 --profile peak --prebuild on \
  --stats-file ergometal-cycle.jsonl
```

The same option can be enabled in an A/B campaign with `HEIGHT_INTERVAL=120`.

## Comparing Apple Silicon machines

Keep the height, table size, binary and execution settings fixed. The original
[search versus gather-only campaign](Benchmarks/2026-08-15-search-gather-ceiling-ab.md)
used height 1,841,500. Each dataset there occupies 6.45 GiB. With prebuilding,
the pair occupies 12.90 GiB and requires a recommended working set of at
least 14.19 GiB. The table grows with height. At height 1,939,684 the same
figures are 7.11, 14.22 and 15.64 GiB.

Use separate series for the two workloads. With prebuilding off, the 30-second
window measures Search after the initial build. With prebuilding on, building
the next dataset competes for GPU resources and limits the batch size while
the build is in progress. Compare each series with matching reports only.
Skip the second command if the pair exceeds the device's limits.

```sh
HEIGHT=1841500 DURATION=30 WARMUP_RUNS=1 START_TEMPERATURE_CELSIUS=50 \
  Scripts/benchmark-ab.zsh /tmp/ergo-single 4 \
  'search:--search-kernel search --prebuild off' \
  'gather:--search-kernel gather-only --prebuild off'

HEIGHT=1841500 DURATION=30 WARMUP_RUNS=1 START_TEMPERATURE_CELSIUS=50 \
  Scripts/benchmark-ab.zsh /tmp/ergo-overlap 4 \
  'search:--search-kernel search --prebuild on' \
  'gather:--search-kernel gather-only --prebuild on'
```

The driver writes one row per measured run in `environment.jsonl`, pairing
throughput with memory and power readings. It preserves missing readings as
unknown. Use `summary.json` for the range and median. The duty cycle uses
effective divided by active throughput, avoiding whole-second rounding in
the timestamps. Report interrupted runs and changes in power or memory
conditions alongside the results.

### Report template

```text
Mac model, chip, GPU cores, unified memory, Metal recommended working set
macOS build, Xcode version, source commit, executable SHA-256
Power source, macOS energy mode, any changes during the run
Height, table size, profile, prebuild setting, overrides, duration, rounds
Start and peak temperatures, gate timeouts or errors
Search active MH/s and gather-only million nonces/s, each min / median / max
Ratio of medians and range of paired ratios
Per run, peak pressure, swap start / end / peak, compressor start / end
Measurement window (session or search), summary.json SHA-256
```

## Observability

Long-running modes expose a read-only server on `127.0.0.1:4078` by default:

- `/v1/status` — versioned JSON session snapshot
- `/v1/devices` — Metal capability and memory limits
- `/metrics` — Prometheus text format
- `/healthz` — process and solver health

### Memory and power

Mining and benchmarks sample system conditions about once per second on a
separate queue, independently of the JSONL reporting interval. The
`environment` object in `/v1/status` and benchmark JSON covers the session.
`searchEnvironment` covers the benchmark window from immediately before
Search until queued searches drain. It excludes the first build and final
prefetch cancellation, and includes any simulated height changes. JSONL
samples and final events use `system_` and `search_system_` prefixes.

Each window keeps its first and latest readings, sample count, peak observed
pressure and swap usage, and flags for observed power source and Low Power
Mode changes. Check the full energy mode in System Settings. Low Power Mode
being off leaves Automatic and High Power indistinguishable. Memory pressure
uses the kernel's normal, warning and critical levels. Compressor bytes count
physical pages occupied by the compressor. Swap delta is the signed change
in space used. Missing readings are omitted and brief spikes can fall between
samples. These system-wide values cannot identify which buffer was paged or
prove GPU residency.

### Throughput and event history

The terminal shows current, active-average, and effective wall-clock hashrate together with search duty, prebuild progress, current/session-peak temperature, expected shares, and accepted-share luck. Status and metrics also expose dataset activation, source, and prebuild progress. The server refuses non-loopback binds. `--stats-file run.jsonl` adds append-only, ISO-8601 event history. During mining, a `statistics_sample` is written every 60 seconds even while a dataset is building; `--stats-interval SECONDS` changes that cadence. Each sample and the final `session_ended` record contain cumulative nonce, timing, dataset, connection, thermal, and share counters, so a long run can be evaluated directly from the JSONL file.

`hashrate` measures the latest group of 16 completed Search commands, or the
remaining 1–15 commands when a job, benchmark height, or run ends. The numerator
is all nonces completed by that group; the denominator is the union of those
same commands' **full** submission-to-completion intervals. Gaps with no command
in flight are excluded. Groups contain distinct commands, but their time
intervals can overlap; each rate is an independent measurement. Queue latency
is included, so short final groups and deeper pipelines can report lower rates
than the session's active average. A window with no positive measured duration
reports zero. This is a command-group rate, not a fixed wall-clock sampling
interval; `--stats-interval` only controls when snapshots are logged.

Cumulative `nonces` still counts every completed nonce once. `search_seconds`
adds only the previously unaccounted portion of the interval union across all
groups. `average_hashrate` is cumulative nonces divided by that active time;
`effective_hashrate` divides by the whole elapsed session, including dataset
builds and idle gaps. `search_duty_cycle` divides active time by elapsed session
time. Never divide a group's full nonce count by only its new contribution to
the cumulative union: a nearly covered final group can otherwise produce an
arbitrarily inflated current rate even while cumulative metrics stay correct.

The current rate becomes zero when the miner leaves `searching`, including
during a foreground dataset build, reconnect, or stop. Drained commands still
contribute their nonces, active time and expected shares, but cannot restore a
rate outside `searching`. A resumed search reports zero until its first new
measurement. Background prebuilding while Search continues retains the Search
measurement. These rules apply equally to terminal status, JSON and Prometheus.

The HTTP server accepts fragmented request headers, with an 8 KiB header limit
and a five-second request timeout. Independent log writers coordinate complete
JSONL appends to a shared file. On SIGINT or SIGTERM, the miner drains queued
Search work and flushes counters before writing one final `session_ended`.
Pending reconnects are invalidated when the mining recipient changes or the
user connection is authorized again. Pool share rejections retain their numeric
protocol code without logging the pool's free-form reply; other diagnostic
texts redact configured payout addresses, pool URLs, and custom passwords.

When donation is enabled, the terminal and `/v1/status` expose the configured
percentage and current recipient. Prometheus and JSONL additionally report the
scheduled donation-window time, actual donation search time, donation nonces,
attributed shares, pool switches, and failures. JSONL records
`donation_window_started`, `donation_window_ended`, and
`donation_window_failed` without including the donation wallet or pool URL.

Long-term fields include `search_duty_cycle`, total dataset activations and activation time, cold-build and prefetch completed/cancelled/failed counts, prefetch wait time, GPU build time, and explicitly discarded/wasted prefetch work. Command-level cumulative counters separately record build/search command counts, wall time, GPU time, and their non-GPU difference. Build wall time is the union of overlapping submission-to-completion intervals, so it remains comparable with summed GPU time and does not double-count queued commands at any selected depth. The summed search command fields deliberately retain the latency of every command and therefore measure concurrency at pipeline depths above one. The JSONL fields `gpu_search_command_wall_busy_seconds_total`, `gpu_search_command_gpu_busy_seconds_total`, and `gpu_search_command_non_gpu_busy_seconds_total` instead use unions of overlapping command intervals, making them wall-comparable quantities; matching `ergometal_*` counters are exposed through Prometheus. The campaign's `search_gpu_busy_ratio` is therefore bounded by one, while `search_gpu_concurrency` reports the average in-flight depth. The `search_pipeline_max_threads` and `build_pipeline_max_threads` fields expose Metal's pipeline-specific threadgroup limits as occupancy and register-pressure proxies. These fields make queueing, driver overhead, and pipeline occupancy limits visible without emitting one JSONL record per command buffer. Numeric thermal telemetry is stored as `soc_temperature_average_celsius`, `soc_temperature_maximum_celsius`, `soc_temperature_session_peak_celsius`, `soc_temperature_sensor_count`, and `temperature_source`; unsupported systems report `temperature_source=unavailable` without failing the run. Every received job records its full 256-bit pool target as `job_target_hex`. The cumulative `shares_expected` counter adds `nonces × target / 2^256` for each completed search batch; `share_luck_ratio` is accepted shares divided by that expectation. The initial `session_started` record captures all resolved execution values and their provenance, the tuning mode and cache key, GPU architecture/generation/family, OS build, and executable SHA-256. When launched from a Git worktree it also records the launch-time worktree revision and dirty state; the executable hash remains the authoritative binary identity. A history write failure is reported but never stops mining.

## Independent implementation and provenance

Production code in this repository was designed specifically for Metal and was not copied or translated from an existing CUDA/OpenCL miner. Consensus behavior is checked against:

- the Ergo `AutolykosPowScheme` reference specification;
- the published Autolykos/Ergo PoW paper;
- independently generated BLAKE2b and compact replay vectors committed under `Fixtures/`.

The focused test target covers consensus boundaries, byte order, UInt256 arithmetic, CPU/Metal agreement, metrics redaction, and JSONL validity. It deliberately avoids brittle performance assertions and does not contact public pools.

## License

GNU General Public License v3.0. See [LICENSE](LICENSE).
