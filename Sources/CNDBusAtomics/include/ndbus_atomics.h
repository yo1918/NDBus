// NDBus 원자 연산 + 가상 마이크 공유 메모리 ABI v2 (C11).
// Swift(NDBusCore)와 C HAL 드라이버(NDBusMic)가 이 헤더 하나를 같이 써서
// 같은 레이아웃·같은 원자 접근(acquire/release)을 보장합니다.
#ifndef NDBUS_ATOMICS_H
#define NDBUS_ATOMICS_H

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "64-bit atomics must be lock-free");
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "32-bit atomics must be lock-free");

// ---- 원자 접근: p는 자연 정렬(8/4바이트)된 메모리여야 합니다.
static inline uint64_t ndb_atomic_load_u64(const void *p) {
    return atomic_load_explicit((const _Atomic uint64_t *)p, memory_order_acquire);
}
static inline void ndb_atomic_store_u64(void *p, uint64_t value) {
    atomic_store_explicit((_Atomic uint64_t *)p, value, memory_order_release);
}
static inline uint32_t ndb_atomic_load_u32(const void *p) {
    return atomic_load_explicit((const _Atomic uint32_t *)p, memory_order_acquire);
}
static inline void ndb_atomic_store_u32(void *p, uint32_t value) {
    atomic_store_explicit((_Atomic uint32_t *)p, value, memory_order_release);
}
static inline uint64_t ndb_atomic_add_u64(void *p, uint64_t delta) {
    return atomic_fetch_add_explicit((_Atomic uint64_t *)p, delta, memory_order_acq_rel) + delta;
}
static inline uint32_t ndb_atomic_add_u32(void *p, uint32_t delta) {
    return atomic_fetch_add_explicit((_Atomic uint32_t *)p, delta, memory_order_acq_rel) + delta;
}

// ---- 공유 메모리 ABI v2 (SharedMemoryABI.md)
#define NDB_SHM_NAME         "/ndbus.mic.v1"
#define NDB_SHM_MAGIC        0x4E444253u /* "NDBS" */
#define NDB_SHM_VERSION      2u /* v2: 형식 seqlock(formatGeneration·formatStartFrame) 필수 */
#define NDB_SHM_HEADER_BYTES 512u

typedef struct NDBusShmHeader {
    _Atomic uint32_t magic;              /*   0 생산자가 마지막에 release */
    uint32_t version;                    /*   4 */
    _Atomic uint64_t sampleRateBits;     /*   8 Float64 비트 패턴, seqlock 안에서만 바뀜 */
    uint32_t channels;                   /*  16 */
    uint32_t capacityFrames;             /*  20 2의 거듭제곱 */
    _Atomic uint32_t formatGeneration;   /*  24 seqlock: 홀수 = 갱신 중, 짝수 = 안정(전환마다 +2) */
    uint32_t reserved0;                  /*  28 */
    _Atomic uint64_t formatStartFrame;   /*  32 현재 형식의 첫 프레임 위치 */
    uint8_t  reserved1[88];              /*  40 */
    _Atomic uint64_t writeFrameIndex;    /* 128 생산자만 */
    uint8_t  reserved2[120];
    _Atomic uint64_t readFrameIndex;     /* 256 소비자만 */
    uint8_t  reserved3[120];
    _Atomic uint32_t isActive;           /* 384 생산자 */
    uint32_t reserved4;                  /* 388 */
    _Atomic uint64_t heartbeatMs;        /* 392 CLOCK_UPTIME_RAW ms */
    uint8_t  reserved5[112];
    float    pcm[];                      /* 512 interleaved Float32 */
} NDBusShmHeader;

_Static_assert(offsetof(NDBusShmHeader, version) == 4, "ABI");
_Static_assert(offsetof(NDBusShmHeader, sampleRateBits) == 8, "ABI");
_Static_assert(offsetof(NDBusShmHeader, channels) == 16, "ABI");
_Static_assert(offsetof(NDBusShmHeader, capacityFrames) == 20, "ABI");
_Static_assert(offsetof(NDBusShmHeader, formatGeneration) == 24, "ABI");
_Static_assert(offsetof(NDBusShmHeader, formatStartFrame) == 32, "ABI");
_Static_assert(offsetof(NDBusShmHeader, writeFrameIndex) == 128, "ABI");
_Static_assert(offsetof(NDBusShmHeader, readFrameIndex) == 256, "ABI");
_Static_assert(offsetof(NDBusShmHeader, isActive) == 384, "ABI");
_Static_assert(offsetof(NDBusShmHeader, heartbeatMs) == 392, "ABI");
_Static_assert(offsetof(NDBusShmHeader, pcm) == NDB_SHM_HEADER_BYTES, "ABI");

// ---- 형식 seqlock (생산자·소비자 모두 이 두 함수만 씀)
// 생산자: 샘플레이트와 그 레이트의 첫 프레임 위치를 한 묶음으로 공개합니다.
static inline void ndb_shm_publish_format(void *base, double sampleRate, uint64_t startFrame) {
    NDBusShmHeader *h = (NDBusShmHeader *)base;
    uint32_t g = atomic_load_explicit(&h->formatGeneration, memory_order_relaxed);
    atomic_store_explicit(&h->formatGeneration, g | 1u, memory_order_relaxed); /* 홀수: 갱신 중 */
    atomic_thread_fence(memory_order_release);
    union { double d; uint64_t u; } bits = { .d = sampleRate };
    atomic_store_explicit(&h->sampleRateBits, bits.u, memory_order_relaxed);
    atomic_store_explicit(&h->formatStartFrame, startFrame, memory_order_relaxed);
    atomic_store_explicit(&h->formatGeneration, (g | 1u) + 1u, memory_order_release); /* 짝수: 안정 */
}

// 소비자: 일관된 한 묶음을 읽으면 1, 갱신 중이거나 읽는 사이 바뀌었으면 0(이번 주기는 무음).
static inline int ndb_shm_read_format(const void *base, double *sampleRate, uint64_t *startFrame, uint32_t *generation) {
    const NDBusShmHeader *h = (const NDBusShmHeader *)base;
    uint32_t g1 = atomic_load_explicit(&h->formatGeneration, memory_order_acquire);
    if (g1 & 1u) return 0;
    union { double d; uint64_t u; } bits = { .u = atomic_load_explicit(&h->sampleRateBits, memory_order_relaxed) };
    uint64_t start = atomic_load_explicit(&h->formatStartFrame, memory_order_relaxed);
    atomic_thread_fence(memory_order_acquire);
    uint32_t g2 = atomic_load_explicit(&h->formatGeneration, memory_order_relaxed);
    if (g1 != g2) return 0;
    *sampleRate = bits.d;
    *startFrame = start;
    *generation = g1;
    return 1;
}

// ---- 소비자 한 IO 주기 읽기 (드라이버와 Swift가 같은 함수를 씀)
enum {
    NDB_SHM_READ_UPDATING = -1,       /* 생산자가 형식을 갱신 중: 이번 주기 무음 */
    NDB_SHM_READ_FORMAT_CHANGED = -2  /* 세대가 바뀜(레이트 변경 또는 스트림 경계): 무음, 장치를 *newSampleRate로 맞춘 뒤 activeGeneration = *newGeneration */
};

// dst에 frames × channels Float32를 채웁니다. 돌려주는 값: 읽은 프레임 수(0 이상, 모자란 뒤쪽은 0) 또는 위 음수 코드(전부 0).
// - activeGeneration: 소비자 장치가 지금 따르는 세대. 다르면 readFrameIndex를 경계까지(앞으로만) 옮기고 FORMAT_CHANGED.
//   새 세대 PCM은 소비자가 새 레이트를 적용하고 그 세대를 넘긴 다음 호출부터만 읽힙니다.
// - 복사가 끝난 뒤 세대를 다시 확인해, 복사 도중 형식이 바뀌었으면 그 블록을 통째로 무음으로 내고 읽기 인덱스를 옮기지 않습니다.
//   두 레이트 샘플이 한 블록에 섞여 나오지 않습니다.
// - 실시간 안전: 반복 대기 없음(seqlock 확인은 한 번씩), 할당·락 없음.
static inline int ndb_shm_consumer_read(void *base, float *dst, uint32_t frames, uint32_t activeGeneration,
                                        double *newSampleRate, uint32_t *newGeneration) {
    NDBusShmHeader *h = (NDBusShmHeader *)base;
    const uint32_t channels = h->channels;
    const uint64_t capacity = h->capacityFrames;
    const uint64_t total = (uint64_t)frames * channels;
    double rate; uint64_t start; uint32_t g1;
    uint64_t i;
    if (!ndb_shm_read_format(base, &rate, &start, &g1)) {
        for (i = 0; i < total; i++) dst[i] = 0;
        return NDB_SHM_READ_UPDATING;
    }
    uint64_t r = atomic_load_explicit(&h->readFrameIndex, memory_order_relaxed);
    if (g1 != activeGeneration) {
        if ((int64_t)(start - r) > 0) atomic_store_explicit(&h->readFrameIndex, start, memory_order_release);
        *newSampleRate = rate;
        *newGeneration = g1;
        for (i = 0; i < total; i++) dst[i] = 0;
        return NDB_SHM_READ_FORMAT_CHANGED;
    }
    uint64_t w = atomic_load_explicit(&h->writeFrameIndex, memory_order_acquire);
    uint64_t available = w - r;
    uint64_t n = available < frames ? available : frames;
    for (uint64_t f = 0; f < n; f++) {
        const float *src = h->pcm + ((r + f) & (capacity - 1)) * channels;
        for (uint32_t c = 0; c < channels; c++) dst[f * channels + c] = src[c];
    }
    atomic_thread_fence(memory_order_acquire); /* 복사한 PCM 읽기가 세대 재확인보다 앞서도록 */
    double rate2; uint64_t start2; uint32_t g2;
    int stable = ndb_shm_read_format(base, &rate2, &start2, &g2);
    if (!stable || g2 != g1) {
        for (i = 0; i < total; i++) dst[i] = 0;
        if (!stable) return NDB_SHM_READ_UPDATING; /* 읽기 인덱스는 그대로: 다음 호출이 새 세대를 처리 */
        /* 새 세대의 경계까지 건너뜀(앞으로만). 그대로 두면 다음 호출이 옛 세대 프레임을 새 레이트로 읽게 됨. */
        if ((int64_t)(start2 - r) > 0) atomic_store_explicit(&h->readFrameIndex, start2, memory_order_release);
        *newSampleRate = rate2;
        *newGeneration = g2;
        return NDB_SHM_READ_FORMAT_CHANGED;
    }
    atomic_store_explicit(&h->readFrameIndex, r + n, memory_order_release);
    for (i = n * channels; i < total; i++) dst[i] = 0;
    return (int)n;
}

// Swift 테스트가 레이아웃 상수를 C 컴파일러 값과 맞춰 보는 데 씁니다.
size_t ndb_shm_offset_of(int field);
enum {
    NDB_SHM_FIELD_MAGIC = 0, NDB_SHM_FIELD_VERSION, NDB_SHM_FIELD_SAMPLE_RATE, NDB_SHM_FIELD_CHANNELS,
    NDB_SHM_FIELD_CAPACITY, NDB_SHM_FIELD_FORMAT_GENERATION, NDB_SHM_FIELD_FORMAT_START_FRAME,
    NDB_SHM_FIELD_WRITE_INDEX, NDB_SHM_FIELD_READ_INDEX, NDB_SHM_FIELD_IS_ACTIVE, NDB_SHM_FIELD_HEARTBEAT,
    NDB_SHM_FIELD_PCM
};

#endif
