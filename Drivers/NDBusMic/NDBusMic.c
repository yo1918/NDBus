#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <math.h>
#include <os/lock.h>
#include <os/log.h>
#include <sched.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "ndbus_atomics.h"

enum { deviceID = 2, streamID = 3, channels = 2, stampPeriod = 512, rateCount = 5,
       mappingRetryMs = 250, actionTimeoutMs = 1250 };
static const Float64 rates[rateCount] = {44100, 48000, 88200, 96000, 192000};
#define DEVICE_UID CFSTR("com.ndbus.mic.device")
#define UNUSED __attribute__((unused))

typedef struct {
    NDBusShmHeader *header;
    size_t bytes;
    uint32_t channels, capacity;
    uint64_t serial;
} Mapping;

static AudioServerPlugInDriverInterface interface;
static AudioServerPlugInDriverInterface *driver = &interface;
static _Atomic(AudioServerPlugInHostRef) host;
static os_unfair_lock lifecycleLock = OS_UNFAIR_LOCK_INIT;
static dispatch_queue_t controlQueue;
static dispatch_source_t timer;
static mach_timebase_info_data_t timebase;
static _Atomic UInt32 references, clients, manualRate, producerRate;
static _Atomic UInt32 nominalRate = 48000;
static _Atomic UInt32 streamActive = 1;
static _Atomic UInt64 clockAnchor, clockSeed, pendingAction;
static _Atomic(Mapping *) mapping;
static _Atomic UInt32 mappingReaders;

// 관리 큐만 매핑을 교체하고, 진행 중인 IO가 모두 끝난 뒤 이전 매핑을 해제한다.
static Mapping *retired;
static uint64_t mappingSerial;
static uint32_t requestSerial;
static uint64_t retryMappingAfter, retryAfter, actionDeadline;
static uint32_t pendingManualRate;

static bool supportsRate(Float64 rate) {
    for (size_t i = 0; i < rateCount; ++i) if (rates[i] == rate) return true;
    return false;
}

static uint64_t milliseconds(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000000;
}

static bool stale(const NDBusShmHeader *header, uint64_t limit) {
    uint64_t beat = ndb_atomic_load_u64(&header->heartbeatMs);
    uint64_t now = milliseconds();
    return now > beat && now - beat > limit;
}

static void closeMapping(Mapping *entry) {
    if (!entry) return;
    munmap(entry->header, entry->bytes);
    free(entry);
}

static Mapping *openMapping(void) {
    int fd = shm_open(NDB_SHM_NAME, O_RDWR, 0);
    if (fd < 0) {
        static bool loggedDenied;
        if (!loggedDenied && (errno == EACCES || errno == EPERM)) {
            os_log_error(OS_LOG_DEFAULT, "NDBus Mic: shared memory open denied (errno %{public}d)", errno);
            loggedDenied = true;
        }
        return NULL;
    }
    struct stat st;
    size_t maxBytes = NDB_SHM_HEADER_BYTES + ((size_t)1 << 22) * channels * sizeof(float);
    // Darwin의 fstat은 POSIX 공유 메모리 크기를 페이지 단위로 올려서 보고한다.
    size_t page = (size_t)getpagesize();
    maxBytes = (maxBytes + page - 1) / page * page;
    if (fstat(fd, &st) != 0 || st.st_size < NDB_SHM_HEADER_BYTES || (uint64_t)st.st_size > maxBytes) {
        close(fd);
        return NULL;
    }
    size_t bytes = (size_t)st.st_size;
    NDBusShmHeader *header = mmap(NULL, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close(fd);
    if (header == MAP_FAILED) return NULL;
    uint32_t magic = ndb_atomic_load_u32(&header->magic);
    // 다른 프로세스가 헤더를 바꿀 수 있으므로 한 번만 읽어 검증하고, 이후 IO는 이 값만 쓴다.
    uint32_t mappedChannels = ndb_atomic_load_u32(&header->channels);
    uint32_t capacity = ndb_atomic_load_u32(&header->capacityFrames);
    if (magic != NDB_SHM_MAGIC || ndb_atomic_load_u32(&header->version) != NDB_SHM_VERSION ||
        mappedChannels != channels || !capacity || (capacity & (capacity - 1)) || capacity > (1u << 22) ||
        bytes < NDB_SHM_HEADER_BYTES + (size_t)capacity * mappedChannels * sizeof(float) ||
        ndb_atomic_load_u32(&header->isActive) != 1 || stale(header, 500)) {
        munmap(header, bytes);
        return NULL;
    }
    Mapping *entry = malloc(sizeof(*entry));
    if (!entry) {
        munmap(header, bytes);
        return NULL;
    }
    *entry = (Mapping){header, bytes, mappedChannels, capacity, ++mappingSerial};
    return entry;
}

static void serviceControl(void *context UNUSED) {
    uint64_t now = milliseconds();
    if (retired && atomic_load(&mappingReaders) == 0) {
        closeMapping(retired);
        retired = NULL;
    }

    Mapping *current = atomic_load(&mapping);
    if (ndb_atomic_load_u32(&clients) == 0) {
        if (!retired) retired = atomic_exchange(&mapping, NULL);
        current = NULL;
        retryMappingAfter = 0;
    } else if (!retired && now >= retryMappingAfter &&
               (!current || ndb_atomic_load_u32(&current->header->isActive) != 1 || stale(current->header, 1000))) {
        retryMappingAfter = now + mappingRetryMs;
        Mapping *next = openMapping();
        if (next) {
            retired = atomic_exchange(&mapping, next);
            current = next;
        }
    }

    UInt64 pending = ndb_atomic_load_u64(&pendingAction);
    if (pending) {
        if (pending == UINT64_MAX || now < actionDeadline ||
            !atomic_compare_exchange_strong(&pendingAction, &pending, 0)) return;
        UInt32 empty = 0;
        if (pendingManualRate) atomic_compare_exchange_strong(&manualRate, &empty, pendingManualRate);
    }
    if (now < retryAfter) return;
    UInt32 rate = atomic_exchange(&manualRate, 0);
    pendingManualRate = rate;
    if (!rate && ndb_atomic_load_u32(&producerRate) && current &&
        ndb_atomic_load_u32(&current->header->isActive) == 1 && !stale(current->header, 500)) {
        Float64 desired;
        uint64_t start;
        uint32_t generation;
        // 요청이 큐에 있는 사이 생산자가 레이트를 다시 바꿀 수 있다.
        if (ndb_shm_read_format(current->header, &desired, &start, &generation) && supportsRate(desired))
            rate = (UInt32)desired;
    }
    if (!rate || rate == ndb_atomic_load_u32(&nominalRate)) return;
    UInt64 action = ((UInt64)++requestSerial << 32) | rate;
    actionDeadline = now + actionTimeoutMs;
    ndb_atomic_store_u64(&pendingAction, action);
    retryAfter = now + 100;
    AudioServerPlugInHostRef currentHost = atomic_load(&host);
    if (currentHost->RequestDeviceConfigurationChange(currentHost, deviceID, action, NULL) != noErr)
        atomic_compare_exchange_strong(&pendingAction, &action, 0);
}

static HRESULT query(void *self, REFIID uuid, LPVOID *result) {
    if (!result) return E_POINTER;
    *result = NULL;
    if (self != &driver) return E_NOINTERFACE;
    CFUUIDBytes driverUUID = CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID);
    CFUUIDBytes unknownUUID = CFUUIDGetUUIDBytes(IUnknownUUID);
    if (memcmp(&uuid, &driverUUID, sizeof(uuid)) && memcmp(&uuid, &unknownUUID, sizeof(uuid)))
        return E_NOINTERFACE;
    ndb_atomic_add_u32(&references, 1);
    *result = &driver;
    return S_OK;
}

static ULONG retain(void *self) {
    return self == &driver ? ndb_atomic_add_u32(&references, 1) : 0;
}

static void stopControl(void *context UNUSED) {
    Mapping *current = atomic_exchange(&mapping, NULL);
    while (atomic_load(&mappingReaders) != 0) sched_yield();
    closeMapping(current);
    closeMapping(retired);
    retired = NULL;
    atomic_store(&host, NULL);
    ndb_atomic_store_u64(&pendingAction, 0);
    ndb_atomic_store_u32(&manualRate, 0);
    ndb_atomic_store_u32(&producerRate, 0);
    retryAfter = retryMappingAfter = 0;
}

static ULONG release(void *self) {
    if (self != &driver) return 0;
    os_unfair_lock_lock(&lifecycleLock);
    UInt32 count = ndb_atomic_load_u32(&references);
    while (count && !atomic_compare_exchange_weak(&references, &count, count - 1)) {}
    if (count == 1 && timer) {
        dispatch_source_cancel(timer);
        dispatch_sync_f(controlQueue, NULL, stopControl);
        dispatch_release(timer);
        dispatch_release(controlQueue);
        timer = NULL;
        controlQueue = NULL;
    }
    os_unfair_lock_unlock(&lifecycleLock);
    return count ? count - 1 : 0;
}

static OSStatus initialize(AudioServerPlugInDriverRef self, AudioServerPlugInHostRef inHost) {
    if (self != &driver) return kAudioHardwareBadObjectError;
    if (!inHost || !inHost->RequestDeviceConfigurationChange) return kAudioHardwareIllegalOperationError;
    os_unfair_lock_lock(&lifecycleLock);
    if (timer || !ndb_atomic_load_u32(&references)) {
        OSStatus result = atomic_load(&host) == inHost ? noErr : kAudioHardwareIllegalOperationError;
        os_unfair_lock_unlock(&lifecycleLock);
        return result;
    }
    mach_timebase_info(&timebase);
    atomic_store(&host, inHost);
    controlQueue = dispatch_queue_create("com.ndbus.mic.control", DISPATCH_QUEUE_SERIAL);
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, controlQueue);
    dispatch_source_set_event_handler_f(timer, serviceControl);
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 20 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
    dispatch_resume(timer);
    os_unfair_lock_unlock(&lifecycleLock);
    return noErr;
}

static OSStatus createDevice(AudioServerPlugInDriverRef self UNUSED, CFDictionaryRef description UNUSED,
                             const AudioServerPlugInClientInfo *client UNUSED, AudioObjectID *outID UNUSED) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus destroyDevice(AudioServerPlugInDriverRef self UNUSED, AudioObjectID object UNUSED) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus checkDevice(AudioServerPlugInDriverRef self, AudioObjectID object) {
    return self == &driver && object == deviceID ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus deviceClient(AudioServerPlugInDriverRef self, AudioObjectID object,
                             const AudioServerPlugInClientInfo *client UNUSED) {
    return checkDevice(self, object);
}

static void resetClock(void) {
    ndb_atomic_store_u64(&clockAnchor, mach_absolute_time());
    ndb_atomic_add_u64(&clockSeed, 1);
}

static OSStatus performChange(AudioServerPlugInDriverRef self, AudioObjectID object,
                              UInt64 action, void *info UNUSED) {
    if (checkDevice(self, object)) return kAudioHardwareBadObjectError;
    UInt32 rate = (UInt32)action;
    // 완료 콜백을 선점한 뒤에는 타임아웃이나 Abort가 이 요청을 지울 수 없다.
    if (!action || !supportsRate(rate) || !atomic_compare_exchange_strong(&pendingAction, &action, UINT64_MAX))
        return kAudioHardwareIllegalOperationError;
    ndb_atomic_store_u32(&nominalRate, rate);
    resetClock();
    ndb_atomic_store_u64(&pendingAction, 0);
    return noErr;
}

static OSStatus abortChange(AudioServerPlugInDriverRef self, AudioObjectID object,
                            UInt64 action, void *info UNUSED) {
    if (checkDevice(self, object)) return kAudioHardwareBadObjectError;
    atomic_compare_exchange_strong(&pendingAction, &action, 0);
    return noErr;
}

static AudioStreamBasicDescription streamFormat(Float64 rate) {
    return (AudioStreamBasicDescription){
        .mSampleRate = rate, .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
        .mBytesPerPacket = channels * sizeof(Float32), .mFramesPerPacket = 1,
        .mBytesPerFrame = channels * sizeof(Float32), .mChannelsPerFrame = channels,
        .mBitsPerChannel = 32
    };
}

static OSStatus copyProperty(void *out, UInt32 available, UInt32 *size,
                             const void *values, UInt32 itemSize, UInt32 count, bool list) {
    if (out) {
        if (list && count > available / itemSize) count = available / itemSize;
        if (available < itemSize * count) return kAudioHardwareBadPropertySizeError;
        if (count) memcpy(out, values, itemSize * count);
    }
    *size = itemSize * count;
    return noErr;
}

// 같은 표에서 속성 존재 여부, 데이터 크기, 값을 돌려준다.
#define VALUE(type, ...) do { \
    type value = (__VA_ARGS__); \
    return copyProperty(out, available, size, &value, sizeof(value), 1, false); \
} while (0)
#define LIST(type, values, count) return copyProperty(out, available, size, values, sizeof(type), count, true)

static OSStatus property(AudioObjectID object, const AudioObjectPropertyAddress *address,
                         UInt32 qualifierSize, const void *qualifier, UInt32 available,
                         UInt32 *size, void *out) {
    if (object != kAudioObjectPlugInObject && object != deviceID && object != streamID)
        return kAudioHardwareBadObjectError;
    if (!address || !size) return kAudioHardwareIllegalOperationError;
    UInt32 selector = address->mSelector;
    UInt32 scope = address->mScope;
    bool input = scope == kAudioObjectPropertyScopeInput;
    bool output = scope == kAudioObjectPropertyScopeOutput;
    if (scope != kAudioObjectPropertyScopeGlobal && !(object == deviceID && (input || output)))
        return kAudioHardwareUnknownPropertyError;

    switch (selector) {
    case kAudioObjectPropertyBaseClass: VALUE(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass:
        VALUE(AudioClassID, object == deviceID ? kAudioDeviceClassID :
                            object == streamID ? kAudioStreamClassID : kAudioPlugInClassID);
    case kAudioObjectPropertyOwner:
        VALUE(AudioObjectID, object == streamID ? deviceID :
                             object == deviceID ? kAudioObjectPlugInObject : kAudioObjectUnknown);
    case kAudioObjectPropertyManufacturer: VALUE(CFStringRef, CFSTR("NDBus"));
    case kAudioObjectPropertyName:
        VALUE(CFStringRef, object == streamID ? CFSTR("NDBus Mic Input") :
                           object == deviceID ? CFSTR("NDBus Mic") : CFSTR("NDBus"));
    case kAudioObjectPropertyOwnedObjects: {
        AudioObjectID child = object == deviceID ? streamID : deviceID;
        LIST(AudioObjectID, &child, object != streamID && !output ? 1 : 0);
    }
    }

    if (object == kAudioObjectPlugInObject) {
        switch (selector) {
        case kAudioPlugInPropertyBundleID: VALUE(CFStringRef, CFSTR("com.ndbus.driver.NDBusMic"));
        case kAudioPlugInPropertyDeviceList: {
            AudioObjectID id = deviceID;
            LIST(AudioObjectID, &id, 1);
        }
        case kAudioPlugInPropertyBoxList:
        case kAudioPlugInPropertyClockDeviceList: LIST(AudioObjectID, NULL, 0);
        case kAudioPlugInPropertyTranslateUIDToDevice:
            if (out && (!qualifier || qualifierSize != sizeof(CFStringRef)))
                return kAudioHardwareBadPropertySizeError;
            VALUE(AudioObjectID, out && *(const CFStringRef *)qualifier &&
                  CFEqual(*(const CFStringRef *)qualifier, DEVICE_UID) ? deviceID : kAudioObjectUnknown);
        }
    } else if (object == deviceID) {
        switch (selector) {
        case kAudioDevicePropertyDeviceUID: VALUE(CFStringRef, DEVICE_UID);
        case kAudioDevicePropertyModelUID: VALUE(CFStringRef, CFSTR("com.ndbus.mic.model"));
        case kAudioDevicePropertyTransportType: VALUE(UInt32, kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyDeviceIsAlive: VALUE(UInt32, 1);
        case kAudioDevicePropertyDeviceIsRunning: VALUE(UInt32, ndb_atomic_load_u32(&clients) != 0);
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: VALUE(UInt32, input);
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyIsHidden: VALUE(UInt32, 0);
        case kAudioDevicePropertyZeroTimeStampPeriod: VALUE(UInt32, stampPeriod);
        case kAudioDevicePropertyStreams: {
            AudioObjectID id = streamID;
            LIST(AudioObjectID, &id, output ? 0 : 1);
        }
        case kAudioObjectPropertyControlList: LIST(AudioObjectID, NULL, 0);
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            UInt32 pair[] = {1, 2};
            if (output) return kAudioHardwareUnknownPropertyError;
            return copyProperty(out, available, size, pair, sizeof(pair), 1, false);
        }
        case kAudioDevicePropertyNominalSampleRate: VALUE(Float64, ndb_atomic_load_u32(&nominalRate));
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            AudioValueRange ranges[rateCount];
            for (size_t i = 0; i < rateCount; ++i) ranges[i] = (AudioValueRange){rates[i], rates[i]};
            LIST(AudioValueRange, ranges, rateCount);
        }
        }
    } else {
        switch (selector) {
        case kAudioStreamPropertyDirection:
        case kAudioStreamPropertyStartingChannel: VALUE(UInt32, 1);
        case kAudioStreamPropertyLatency: VALUE(UInt32, 0);
        case kAudioStreamPropertyIsActive: VALUE(UInt32, ndb_atomic_load_u32(&streamActive));
        case kAudioStreamPropertyTerminalType: VALUE(UInt32, kAudioStreamTerminalTypeMicrophone);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat:
            VALUE(AudioStreamBasicDescription, streamFormat(ndb_atomic_load_u32(&nominalRate)));
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: {
            AudioStreamRangedDescription formats[rateCount];
            for (size_t i = 0; i < rateCount; ++i)
                formats[i] = (AudioStreamRangedDescription){streamFormat(rates[i]), {rates[i], rates[i]}};
            LIST(AudioStreamRangedDescription, formats, rateCount);
        }
        }
    }
    return kAudioHardwareUnknownPropertyError;
}
#undef VALUE
#undef LIST

static Boolean hasProperty(AudioServerPlugInDriverRef self, AudioObjectID object, pid_t pid UNUSED,
                           const AudioObjectPropertyAddress *address) {
    UInt32 size;
    return self == &driver && property(object, address, 0, NULL, 0, &size, NULL) == noErr;
}

static OSStatus isSettable(AudioServerPlugInDriverRef self, AudioObjectID object, pid_t pid UNUSED,
                           const AudioObjectPropertyAddress *address, Boolean *settable) {
    if (self != &driver) return kAudioHardwareBadObjectError;
    UInt32 size;
    OSStatus status = property(object, address, 0, NULL, 0, &size, NULL);
    if (status) return status;
    UInt32 selector = address->mSelector;
    *settable = (object == deviceID && selector == kAudioDevicePropertyNominalSampleRate) ||
                (object == streamID && (selector == kAudioStreamPropertyVirtualFormat ||
                 selector == kAudioStreamPropertyPhysicalFormat || selector == kAudioStreamPropertyIsActive));
    return noErr;
}

static OSStatus getSize(AudioServerPlugInDriverRef self, AudioObjectID object, pid_t pid UNUSED,
                        const AudioObjectPropertyAddress *address, UInt32 qualifierSize,
                        const void *qualifier, UInt32 *size) {
    if (self != &driver) return kAudioHardwareBadObjectError;
    return property(object, address, qualifierSize, qualifier, 0, size, NULL);
}

static OSStatus getData(AudioServerPlugInDriverRef self, AudioObjectID object, pid_t pid UNUSED,
                        const AudioObjectPropertyAddress *address, UInt32 qualifierSize,
                        const void *qualifier, UInt32 available, UInt32 *size, void *out) {
    if (self != &driver) return kAudioHardwareBadObjectError;
    return property(object, address, qualifierSize, qualifier, available, size, out);
}

static OSStatus setData(AudioServerPlugInDriverRef self, AudioObjectID object, pid_t pid,
                        const AudioObjectPropertyAddress *address, UInt32 qualifierSize UNUSED,
                        const void *qualifier UNUSED, UInt32 size, const void *data) {
    Boolean settable;
    OSStatus status = isSettable(self, object, pid, address, &settable);
    if (status) return status;
    if (!settable || !data) return kAudioHardwareIllegalOperationError;
    Float64 rate;
    if (address->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (size != sizeof(rate)) return kAudioHardwareBadPropertySizeError;
        memcpy(&rate, data, size);
    } else if (address->mSelector == kAudioStreamPropertyIsActive) {
        UInt32 active;
        if (size != sizeof(active)) return kAudioHardwareBadPropertySizeError;
        memcpy(&active, data, size);
        AudioServerPlugInHostRef currentHost = atomic_load(&host);
        if (atomic_exchange(&streamActive, active != 0) != (active != 0) && currentHost && currentHost->PropertiesChanged)
            currentHost->PropertiesChanged(currentHost, streamID, 1, address);
        return noErr;
    } else {
        AudioStreamBasicDescription format;
        if (size != sizeof(format)) return kAudioHardwareBadPropertySizeError;
        memcpy(&format, data, size);
        rate = format.mSampleRate;
        AudioStreamBasicDescription expected = streamFormat(rate);
        if (format.mFormatID != expected.mFormatID || format.mFormatFlags != expected.mFormatFlags ||
            format.mChannelsPerFrame != expected.mChannelsPerFrame || format.mBitsPerChannel != expected.mBitsPerChannel ||
            format.mBytesPerFrame != expected.mBytesPerFrame || format.mBytesPerPacket != expected.mBytesPerPacket ||
            format.mFramesPerPacket != expected.mFramesPerPacket) return kAudioDeviceUnsupportedFormatError;
    }
    if (!supportsRate(rate)) return kAudioDeviceUnsupportedFormatError;
    ndb_atomic_store_u32(&manualRate, (UInt32)rate);
    return noErr;
}

// ReadInput은 장치의 단일 입력 스트림에서 PCM을 한 번 읽는다. 이 상태는 해당 IO 스레드가 소유한다.
static uint64_t ioSerial, ioSeed;
static uint32_t activeGeneration = UINT32_MAX;
static uint32_t fadeIn, fadeOut = UINT32_MAX;
static bool priming;
static float onset[channels], tail[channels];

// 새 입력 세션은 무음에서 시작한다. 이전 세션의 마지막 샘플이 첫 IO에서 감쇠하며 새어 나오지 않게 한다.
static void resetIO(void) {
    ioSerial = ioSeed = 0;
    activeGeneration = UINT32_MAX;
    fadeIn = 0;
    fadeOut = UINT32_MAX;
    priming = true;
    memset(onset, 0, sizeof(onset));
    memset(tail, 0, sizeof(tail));
}

static OSStatus startIO(AudioServerPlugInDriverRef self, AudioObjectID object, UInt32 client UNUSED) {
    if (checkDevice(self, object)) return kAudioHardwareBadObjectError;
    if (ndb_atomic_add_u32(&clients, 1) == 1) {
        resetIO();
        resetClock();
    }
    return noErr;
}

static OSStatus stopIO(AudioServerPlugInDriverRef self, AudioObjectID object, UInt32 client UNUSED) {
    if (checkDevice(self, object)) return kAudioHardwareBadObjectError;
    UInt32 count = ndb_atomic_load_u32(&clients);
    while (count && !atomic_compare_exchange_weak(&clients, &count, count - 1)) {}
    return count ? noErr : kAudioHardwareIllegalOperationError;
}

static OSStatus zeroTime(AudioServerPlugInDriverRef self, AudioObjectID object, UInt32 client UNUSED,
                         Float64 *sampleTime, UInt64 *hostTime, UInt64 *seed) {
    if (checkDevice(self, object)) return kAudioHardwareBadObjectError;
    *seed = ndb_atomic_load_u64(&clockSeed);
    UInt64 anchor = ndb_atomic_load_u64(&clockAnchor);
    UInt64 now = mach_absolute_time();
    double ticksPerPeriod = (1e9 * timebase.denom * stampPeriod) /
                            (timebase.numer * (double)ndb_atomic_load_u32(&nominalRate));
    UInt64 periods = now > anchor ? (UInt64)((now - anchor) / ticksPerPeriod) : 0;
    *sampleTime = (Float64)periods * stampPeriod;
    *hostTime = anchor + (UInt64)(periods * ticksPerPeriod);
    return noErr;
}

static OSStatus willDo(AudioServerPlugInDriverRef self, AudioObjectID object, UInt32 client UNUSED,
                       UInt32 operation, Boolean *willDo, Boolean *inPlace) {
    if (checkDevice(self, object)) return kAudioHardwareBadObjectError;
    *willDo = operation == kAudioServerPlugInIOOperationReadInput;
    *inPlace = true;
    return noErr;
}

static OSStatus ioBoundary(AudioServerPlugInDriverRef self, AudioObjectID object, UInt32 client UNUSED,
                           UInt32 operation UNUSED, UInt32 frames UNUSED,
                           const AudioServerPlugInIOCycleInfo *cycle UNUSED) {
    return checkDevice(self, object);
}

static float fadeGain(uint32_t position, uint32_t length) {
    if (position >= length) return 1;
    return (float)(0.5 - 0.5 * cos(3.14159265358979323846 * position / length));
}

static void fade(float *pcm, uint32_t frames, uint32_t read, uint32_t length) {
    for (uint32_t i = 0; i < read && fadeIn < length; ++i) {
        float gain = fadeGain(++fadeIn, length);
        if (gain == 1) break;
        for (uint32_t c = 0; c < channels; ++c)
            pcm[(size_t)i * channels + c] = onset[c] * (1 - gain) + pcm[(size_t)i * channels + c] * gain;
    }
    if (read) {
        memcpy(tail, pcm + (size_t)(read - 1) * channels, sizeof(tail));
        fadeOut = 0;
    }
    if (read == frames) return;
    for (uint32_t i = read; i < frames && fadeOut < length; ++i) {
        float gain = 1 - fadeGain(++fadeOut, length);
        if (gain == 0) {
            fadeOut = UINT32_MAX;
            break;
        }
        for (uint32_t c = 0; c < channels; ++c)
            pcm[(size_t)i * channels + c] = tail[c] * gain;
    }
    memcpy(onset, pcm + (size_t)(frames - 1) * channels, sizeof(onset));
    fadeIn = 0;
}

static int readMapping(const Mapping *entry, float *pcm, uint32_t frames, uint32_t rate,
                       double *nextRate, uint32_t *nextGeneration) {
    NDBusShmHeader *header = entry->header;
    uint64_t start;
    if (!ndb_shm_read_format(header, nextRate, &start, nextGeneration)) return NDB_SHM_READ_UPDATING;
    uint64_t read = ndb_atomic_load_u64(&header->readFrameIndex);
    if (*nextGeneration == activeGeneration && *nextRate == rate) {
        uint64_t available = ndb_atomic_load_u64(&header->writeFrameIndex) - read;
        if (available > entry->capacity) available = entry->capacity;
        uint32_t target = frames < entry->capacity ? frames : entry->capacity;
        if (priming && available < target) return 0;
        uint32_t count = available < frames ? (uint32_t)available : frames;
        if (!count) return 0;
        uint32_t offset = (uint32_t)(read & (entry->capacity - 1));
        uint32_t first = entry->capacity - offset;
        if (first > count) first = count;
        size_t stride = entry->channels * sizeof(float);
        memcpy(pcm, header->pcm + (size_t)offset * entry->channels, first * stride);
        memcpy(pcm + (size_t)first * entry->channels, header->pcm, (count - first) * stride);

        // 복사 도중 형식이 바뀌면 그 블록 전체를 버린다.
        uint32_t previous = *nextGeneration;
        atomic_thread_fence(memory_order_acquire);
        if (!ndb_shm_read_format(header, nextRate, &start, nextGeneration)) return NDB_SHM_READ_UPDATING;
        if (*nextGeneration == previous && *nextRate == rate) {
            ndb_atomic_store_u64(&header->readFrameIndex, read + count);
            return (int)count;
        }
    }
    if ((int64_t)(start - read) > 0) ndb_atomic_store_u64(&header->readFrameIndex, start);
    return NDB_SHM_READ_FORMAT_CHANGED;
}

static OSStatus doIO(AudioServerPlugInDriverRef self, AudioObjectID object, AudioObjectID stream,
                     UInt32 client UNUSED, UInt32 operation, UInt32 frames,
                     const AudioServerPlugInIOCycleInfo *cycle UNUSED, void *main, void *secondary UNUSED) {
    if (checkDevice(self, object) || stream != streamID) return kAudioHardwareBadObjectError;
    if (operation != kAudioServerPlugInIOOperationReadInput || frames == 0) return noErr;
    if (!main) return kAudioHardwareIllegalOperationError;

    UInt32 rate = ndb_atomic_load_u32(&nominalRate);
    UInt64 seed = ndb_atomic_load_u64(&clockSeed);
    size_t outputBytes = (size_t)frames * channels * sizeof(float);
    // ReadInput은 한 장치의 단일 소비자다. 호출이 겹치면 기다리지 않고 무음을 돌려준다.
    if (atomic_fetch_add(&mappingReaders, 1) != 0) {
        memset(main, 0, outputBytes);
        atomic_fetch_sub(&mappingReaders, 1);
        return noErr;
    }
    Mapping *current = atomic_load(&mapping);
    NDBusShmHeader *header = current ? current->header : NULL;
    uint64_t serial = current ? current->serial : 0;
    if (ioSerial != serial || ioSeed != seed) {
        ioSerial = serial;
        ioSeed = seed;
        activeGeneration = UINT32_MAX;
        priming = true;
    }

    uint32_t count = 0;
    uint32_t fadeLength = (rate + 250) / 500;
    if (header && ndb_atomic_load_u32(&streamActive) &&
        ndb_atomic_load_u32(&header->magic) == NDB_SHM_MAGIC &&
        ndb_atomic_load_u32(&header->isActive) == 1 && !stale(header, 500)) {
        double nextRate;
        uint32_t nextGeneration;
        // 짧은 IO가 이어져도 감쇠를 끝낸 뒤 다음 구간의 PCM을 읽는다.
        uint32_t requested = fadeOut && fadeOut < fadeLength ? 0 : frames;
        int read = readMapping(current, main, requested, rate, &nextRate, &nextGeneration);
        if (read >= 0) {
            ndb_atomic_store_u32(&producerRate, 0);
            count = (uint32_t)read;
        } else if (read == NDB_SHM_READ_FORMAT_CHANGED) {
            activeGeneration = nextRate == rate ? nextGeneration : UINT32_MAX;
            ndb_atomic_store_u32(&producerRate, nextRate != rate && supportsRate(nextRate) ? (UInt32)nextRate : 0);
        }
    } else {
        activeGeneration = UINT32_MAX;
        ndb_atomic_store_u32(&producerRate, 0);
    }
    size_t written = (size_t)count * channels * sizeof(float);
    memset((char *)main + written, 0, outputBytes - written);
    priming = count < frames;
    fade(main, frames, count, fadeLength);
    atomic_fetch_sub(&mappingReaders, 1);
    return noErr;
}

static AudioServerPlugInDriverInterface interface = {
    .QueryInterface = query, .AddRef = retain, .Release = release,
    .Initialize = initialize, .CreateDevice = createDevice, .DestroyDevice = destroyDevice,
    .AddDeviceClient = deviceClient, .RemoveDeviceClient = deviceClient,
    .PerformDeviceConfigurationChange = performChange, .AbortDeviceConfigurationChange = abortChange,
    .HasProperty = hasProperty, .IsPropertySettable = isSettable, .GetPropertyDataSize = getSize,
    .GetPropertyData = getData, .SetPropertyData = setData, .StartIO = startIO, .StopIO = stopIO,
    .GetZeroTimeStamp = zeroTime, .WillDoIOOperation = willDo,
    .BeginIOOperation = ioBoundary, .DoIOOperation = doIO, .EndIOOperation = ioBoundary
};

__attribute__((visibility("default")))
void *NDBusMicFactory(CFAllocatorRef allocator UNUSED, CFUUIDRef type) {
    if (!type || !CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    retain(&driver);
    return &driver;
}
