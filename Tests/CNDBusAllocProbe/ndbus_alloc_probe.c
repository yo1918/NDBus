#include "ndbus_alloc_probe.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

typedef void (*ndb_malloc_logger_t)(uint32_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uint32_t);

static _Atomic uintptr_t g_probe_thread = 0;
static _Atomic int64_t g_probe_count = 0;
static _Atomic uintptr_t g_prev_logger = 0;
static _Atomic uintptr_t g_logger_slot = 0;

static void ndb_alloc_probe_logger(
    uint32_t type,
    uintptr_t arg1,
    uintptr_t arg2,
    uintptr_t arg3,
    uintptr_t result,
    uint32_t num_hot_frames
) {
    if ((type & 2u) != 0u) {
        uintptr_t target = atomic_load_explicit(&g_probe_thread, memory_order_acquire);
        if (target != 0u && (uintptr_t)pthread_self() == target) {
            atomic_fetch_add_explicit(&g_probe_count, 1, memory_order_relaxed);
        }
    }
    ndb_malloc_logger_t prev = (ndb_malloc_logger_t)atomic_load_explicit(&g_prev_logger, memory_order_acquire);
    if (prev != NULL && prev != ndb_alloc_probe_logger) {
        prev(type, arg1, arg2, arg3, result, num_hot_frames);
    }
}

int ndb_alloc_probe_start(void) {
    void *symbol = dlsym(RTLD_DEFAULT, "malloc_logger");
    if (symbol == NULL) {
        return 0;
    }

    atomic_store_explicit(&g_probe_count, 0, memory_order_release);
    atomic_store_explicit(&g_probe_thread, (uintptr_t)pthread_self(), memory_order_release);
    atomic_store_explicit(&g_logger_slot, (uintptr_t)symbol, memory_order_release);

    _Atomic uintptr_t *slot = (_Atomic uintptr_t *)symbol;
    uintptr_t prev = atomic_load_explicit(slot, memory_order_acquire);
    for (;;) {
        atomic_store_explicit(&g_prev_logger, prev, memory_order_release);
        if (atomic_compare_exchange_weak_explicit(
                slot,
                &prev,
                (uintptr_t)ndb_alloc_probe_logger,
                memory_order_acq_rel,
                memory_order_acquire)) {
            break;
        }
    }
    return 1;
}

int64_t ndb_alloc_probe_stop(void) {
    uintptr_t slot_addr = atomic_exchange_explicit(&g_logger_slot, 0, memory_order_acq_rel);
    uintptr_t prev = atomic_load_explicit(&g_prev_logger, memory_order_acquire);
    if (slot_addr != 0u) {
        atomic_store_explicit((_Atomic uintptr_t *)slot_addr, prev, memory_order_release);
    }
    atomic_store_explicit(&g_prev_logger, 0, memory_order_release);
    atomic_store_explicit(&g_probe_thread, 0, memory_order_release);
    return atomic_load_explicit(&g_probe_count, memory_order_acquire);
}
