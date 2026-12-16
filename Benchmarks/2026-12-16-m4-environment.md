# Dataset capacity and system conditions on an M4

16 December 2026

## What changed

ErgoMetal checks the largest required dataset pair before a benchmark tunes
or builds. In mining, it checks the actual job height as soon as the job is
available. The fallback for automatic prebuilding is still one buffer. A
forced configuration that exceeds the reported limits now stops with a
diagnostic instead of waiting for another pool template.

The miner also records system conditions at about one-second intervals.
Benchmarks keep separate baselines for the session and the search window.
The A/B driver preserves both windows for each measured run. It derives
search duty from the ratio of effective to active throughput, avoiding the
loss of fractional seconds when subtracting ISO timestamps.

## Real pool

Two sequential sessions connected to 2Miners via certificate-validated
Stratum TLS. Both ran on the same 32 GiB Apple M4 with macOS 27.3 (26C62),
on external power. Each used the peak profile, prebuild off, autotuning off,
1,048,576 nonces per batch, search and build pipeline depths of two, threadgroup
sizes of 128 and 256 respectively, no donation and five-second event reporting.
The initial jobs were at heights 1,939,684 and 1,939,686. Each dataset contained
238,614,390 elements occupying 7,635,660,480 bytes.

| Session | Elapsed s | Cold build s | Active MH/s | Effective MH/s | Accepted / submitted | Peak SoC °C |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 21 November public executable | 238.96 | 101.35 | 14.972 | 8.605 | 0 / 0 | 72.19 |
| 16 December Release candidate | 360.58 | 73.97 | 14.930 | 11.856 | 1 / 1 | 70.19 |

Both sessions completed two cold builds, reused a cached dataset and interrupted
one build. Both ended cleanly with zero protocol errors, reconnects, rejected
shares and stale shares. Expected share counts were 0.118 and 0.245. The
accepted share confirms that the candidate submitted valid work. Share counts
this small cannot measure comparative performance.

The candidate recorded 362 system samples. All observed pressure levels were
normal, with 447,938,560 bytes of swap used at the start, peak and end.
The compressor occupied 2,665,594,880 bytes initially and 2,630,483,968 bytes
at the end. The power source stayed on AC with Low Power Mode off. The older
binary did not collect these fields. System-wide readings cannot establish
the residency of either Metal buffer or rule out brief spikes between samples.

The active rates differed by about 0.28%. Pool work changed at different times,
so cold builds occupied very different fractions of the sessions. These runs
provide integration evidence only. They do not establish a speedup or a
regression. The GPU kernels, consensus rules and tuning defaults are unchanged.

### Signed archive smoke check

The exact signed executable from the accepted ZIP also ran for 135 seconds
on 2Miners with automatic prebuilding. The pool advanced from height 1,939,692
to 1,939,693. The miner completed the remaining 9.64 seconds of prefetch work
and activated that dataset. It reported no protocol errors, reconnects or
submitted shares and stopped cleanly. A separate small Metal smoke check
briefly overlapped this session, so it is excluded from throughput comparisons.

## Controlled comparison

The same candidate ran a two-round ABBA comparison on a full consensus table
with the standard search kernel. Each measured search window followed its own
cold build. There was no excluded warmup.

```sh
HEIGHT=1939684 DURATION=30 START_TEMPERATURE_CELSIUS=50 GATE_TIMEOUT_SECONDS=300 \
  Scripts/benchmark-ab.zsh /tmp/ergo-december 2 \
  'single:--prebuild off' 'overlap:--prebuild on'
```

| Order | Prebuild | Start °C | Peak °C | Active MH/s | Effective MH/s | Search peak pressure | Search swap delta, bytes |
| ---: | --- | ---: | ---: | ---: | ---: | --- | ---: |
| 1 | off | 49.40 | 64.44 | 14.812 | 6.975 | normal | 0 |
| 2 | on | 49.72 | 72.51 | 2.983 | 1.395 | normal | 0 |
| 3 | on | 49.32 | 74.83 | 2.701 | 1.262 | normal | 0 |
| 4 | off | 49.40 | 65.47 | 15.005 | 7.065 | normal | 0 |

All four temperature gates passed. Each search window had 32 readings,
including boundary samples. All four sessions recorded normal peak pressure,
AC power, Low Power Mode off and unchanged swap usage. The median active
rates were 14.908 MH/s with one buffer and 2.842 MH/s with prebuilding.

Both prebuild runs ended with the second build still in progress. That
work competed with Search throughout the window and reduced the search
batch limit to 65,536. With prebuilding off the limit was 1,048,576.
These figures describe two workloads on one machine. They do not isolate
memory latency, show a paging event or predict the net effect of promoting
a prefetched dataset on a later job. Two observations per mode cannot
estimate cross-machine variance reliably.

## Rejecting an impossible pair

At the deliberately selected future height 2,406,400 each buffer would take
12,437,661,600 bytes. The two buffers plus 10% headroom require 27,362,855,520
bytes, above this device's recommended working set of 26,800,603,136 bytes.
A single buffer fits. The following local command ran once per executable,
with separate statistics files and the same options.

```sh
ergometal benchmark --duration 1 --autotune off --prebuild on --profile peak \
  --height 2406400 --stats-file rejection.jsonl --api-bind 127.0.0.1:0 --json
```

The November executable took 54.785 seconds from launch to exit, including
54.584 seconds building the first dataset. The candidate returned the same
capacity error in 0.038 seconds before starting a session. Both exited with
code 2. The useful change is the removal of an entire unnecessary build.
Exact launch times depend on the machine and cache state.

Separate checks verified that an oversized single buffer and a simulated
height sequence that would eventually exceed capacity both failed before
writing a tuning cache. A local Stratum peer supplied the same future height
to the mining command. Forced prebuilding produced an error and one final
event. Automatic mode emitted `dataset_prefetch_disabled` and was stopped
immediately after fallback. This local peer did not contribute pool shares.

## Evidence

The [selected measurements](2026-12-16-m4-environment.json) include executable
and log hashes, final pool counters and individual benchmark conditions.
The candidate was an optimized standalone build made from the source later
committed as [f4a3bdb](https://github.com/giffeler/ergometal/tree/f4a3bdba3efbeabfe73c9142e25ecf8357ef77e5).
The signed distribution has its own executable hash. Original histories
remain local. No wallet address, login or worker identifier is included in
the published measurements.
