# NDBus Virtual Mic Shared Memory ABI v2

The Remote Mac's `NDBusCore` process (producer) writes incoming microphone PCM into a POSIX shared memory ring buffer, and `NDBusMic.driver` (consumer) reads it inside CoreAudio's driver host to expose a virtual input device. The memory layout is fixed for ABI v2; incompatible layout changes must increment `version`.

- **C reference header**: `Sources/CNDBusAtomics/include/ndbus_atomics.h` (`NDBusShmHeader` with `_Static_assert` layout verification). Both Swift and the C HAL driver use the same header and C11 acquire/release atomics (`ndb_atomic_load_*`, `ndb_atomic_store_*`).
- **Swift binding**: `Sources/NDBusCore/SharedMemoryRingBuffer.swift` (`SharedMemoryRingBuffer.Layout`).
- **ABI v2**: Adds `formatGeneration` (offset 24) and `formatStartFrame` (offset 32), and stores `sampleRateBits` atomically inside a seqlock. Consumers must require `version == 2`. The POSIX name is `/ndbus.mic.v1`.

## Name & Permissions

- **POSIX shared memory name**: `/ndbus.mic.v1`
- **Permissions**: Created with `shm_open(O_CREAT | O_RDWR, 0666)` because the consumer executes under `_coreaudiod` and must update `readFrameIndex`.
- On macOS, `fchmod` on a POSIX shared memory descriptor fails with `EINVAL`, so the creation mode is controlled via `umask(0)` around `shm_open` and verified immediately with `fstat`.
- **Size limits**: 1–8 channels, `capacityFrames` must be a power of two ≤ 2²²; byte calculations check for overflow.
- **Security trade-off**: Mode `0666` allows other local processes on the same Mac to access the region. The driver caches validated `channels` and `capacityFrames` at map time to prevent memory corruption, while audio confidentiality assumes a trusted personal Mac (see `SECURITY.md`).

## Memory Layout (Little-Endian, 512-byte Header)

| Offset | Size | Field | Type | Writer |
|---:|---:|---|---|---|
| 0 | 4 | `magic` | `UInt32` atomic `0x4E444253` ("NDBS") | Producer (release store last) |
| 4 | 4 | `version` | `UInt32` (`2`) | Producer |
| 8 | 8 | `sampleRateBits` | `UInt64` atomic (`Float64` bit pattern) | Producer (inside seqlock) |
| 16 | 4 | `channels` | `UInt32` (`2`) | Producer |
| 20 | 4 | `capacityFrames` | `UInt32`, power of two (default `16384`) | Producer |
| 24 | 4 | `formatGeneration` | `UInt32` atomic seqlock (odd = updating, +2 per switch) | Producer |
| 28 | 4 | reserved | `0` | — |
| 32 | 8 | `formatStartFrame` | `UInt64` atomic, first frame of current format | Producer (inside seqlock) |
| 40 | 88 | reserved | `0` | — |
| 128 | 8 | `writeFrameIndex` | `UInt64` atomic | Producer only (isolated 128 B cache line) |
| 136 | 120 | reserved | `0` | — |
| 256 | 8 | `readFrameIndex` | `UInt64` atomic | Consumer only (isolated 128 B cache line) |
| 264 | 120 | reserved | `0` | — |
| 384 | 4 | `isActive` | `UInt32` atomic (`1` = streaming) | Producer |
| 388 | 4 | reserved | `0` | — |
| 392 | 8 | `heartbeatMs` | `UInt64` atomic (`CLOCK_UPTIME_RAW` ms) | Producer |
| 400 | 112 | reserved | `0` | — |
| 512 | `capacityFrames × channels × 4` | `pcm` | Interleaved `Float32` | Producer |

- Total size = `512 + capacityFrames × channels × 4` bytes (`131,584` bytes for default 16,384 stereo frames).
- Producer index, consumer index, and state fields sit at 128-byte boundaries (`128`, `256`, `384`) to eliminate false sharing on Apple Silicon (128-byte cache line) and Intel (64-byte cache line).
- `heartbeatMs` uses `clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000` so both processes share the same monotonic clock.

## Lock-Free SPSC & Format Seqlock Rules

- Both `writeFrameIndex` and `readFrameIndex` are monotonically increasing 64-bit frame counters. Ring index is `index & (capacityFrames - 1)`.
- Format updates and stream discontinuities use `ndb_shm_publish_format` (producer) and `ndb_shm_read_format` / `ndb_shm_consumer_read` (consumer):
  1. Odd `formatGeneration` returns `NDB_SHM_READ_UPDATING` (silence, non-blocking).
  2. Generation change advances `readFrameIndex` forward to `formatStartFrame` and returns `NDB_SHM_READ_FORMAT_CHANGED` with silence until the consumer reconfigures its sample rate and passes the new generation.
  3. Post-copy generation verification guarantees samples from two sample rates are never mixed in a single IO callback.
- If a producer crashes mid-update (odd generation), the next producer republishes a clean even generation on startup.
- If `isActive == 0` or `heartbeatMs` is older than 500 ms, the consumer outputs silence after a 2 ms cosine fade-out.
