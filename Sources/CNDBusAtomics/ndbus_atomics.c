#include "ndbus_atomics.h"

size_t ndb_shm_offset_of(int field) {
    switch (field) {
    case NDB_SHM_FIELD_MAGIC: return offsetof(NDBusShmHeader, magic);
    case NDB_SHM_FIELD_VERSION: return offsetof(NDBusShmHeader, version);
    case NDB_SHM_FIELD_SAMPLE_RATE: return offsetof(NDBusShmHeader, sampleRateBits);
    case NDB_SHM_FIELD_CHANNELS: return offsetof(NDBusShmHeader, channels);
    case NDB_SHM_FIELD_CAPACITY: return offsetof(NDBusShmHeader, capacityFrames);
    case NDB_SHM_FIELD_FORMAT_GENERATION: return offsetof(NDBusShmHeader, formatGeneration);
    case NDB_SHM_FIELD_FORMAT_START_FRAME: return offsetof(NDBusShmHeader, formatStartFrame);
    case NDB_SHM_FIELD_WRITE_INDEX: return offsetof(NDBusShmHeader, writeFrameIndex);
    case NDB_SHM_FIELD_READ_INDEX: return offsetof(NDBusShmHeader, readFrameIndex);
    case NDB_SHM_FIELD_IS_ACTIVE: return offsetof(NDBusShmHeader, isActive);
    case NDB_SHM_FIELD_HEARTBEAT: return offsetof(NDBusShmHeader, heartbeatMs);
    case NDB_SHM_FIELD_PCM: return offsetof(NDBusShmHeader, pcm);
    default: return (size_t)-1;
    }
}
