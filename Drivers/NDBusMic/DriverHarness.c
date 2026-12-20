#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <unistd.h>

#include "ndbus_atomics.h"

static AudioServerPlugInDriverRef driver;
static AudioObjectID device, stream;
static void *library;
static _Atomic UInt64 requested;

static OSStatus request(AudioServerPlugInHostRef host __attribute__((unused)), AudioObjectID id,
                        UInt64 action, void *info __attribute__((unused))) {
    if (id != device) return kAudioHardwareBadObjectError;
    ndb_atomic_store_u64(&requested, action);
    return noErr;
}

static const AudioServerPlugInHostInterface host = { .RequestDeviceConfigurationChange = request };

static OSStatus readProperty(AudioObjectID id, UInt32 selector, UInt32 scope, UInt32 size, void *data) {
    AudioObjectPropertyAddress address = {selector, scope, kAudioObjectPropertyElementMain};
    UInt32 written = 0;
    OSStatus status = (*driver)->GetPropertyData(driver, id, 0, &address, 0, NULL, size, &written, data);
    return status ? status : written == size ? noErr : kAudioHardwareBadPropertySizeError;
}

void ndb_test_close(void) {
    if (driver) (*driver)->Release(driver);
    driver = NULL;
    if (library) dlclose(library);
    library = NULL;
}

int32_t ndb_test_open(const char *binary) {
    library = dlopen(binary, RTLD_NOW | RTLD_LOCAL);
    if (!library) return -1;
    void *(*factory)(CFAllocatorRef, CFUUIDRef) = dlsym(library, "NDBusMicFactory");
    if (!factory || factory(NULL, IUnknownUUID)) return -2;
    driver = factory(NULL, kAudioServerPlugInTypeUUID);
    if (!driver) return -3;

    void *queried = NULL;
    if ((*driver)->QueryInterface(driver, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &queried)
        || queried != driver) return -4;
    (*driver)->Release(queried);

    OSStatus status = (*driver)->Initialize(driver, &host);
    if (status) return status;
    status = readProperty(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList,
                          kAudioObjectPropertyScopeGlobal, sizeof(device), &device);
    if (status) return status;
    return readProperty(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, sizeof(stream), &stream);
}

// 선택된 가상 마이크의 실제 이름/UID/모델 UID를 검사해 설정값과 번들을 함께 확인한다.
int32_t ndb_test_properties(double *rateList) {
    UInt32 selectors[] = {kAudioObjectPropertyName, kAudioObjectPropertyManufacturer,
                          kAudioDevicePropertyDeviceUID, kAudioDevicePropertyModelUID};
    CFStringRef expected[] = {CFSTR("NDBus Mic"), CFSTR("NDBus"),
                              CFSTR("com.ndbus.mic.device"), CFSTR("com.ndbus.mic.model")};
    for (int i = 0; i < 4; ++i) {
        CFStringRef value;
        if (readProperty(device, selectors[i], kAudioObjectPropertyScopeGlobal, sizeof(value), &value) ||
            !CFEqual(value, expected[i])) return -10 - i;
    }

    AudioValueRange ranges[5];
    OSStatus status = readProperty(device, kAudioDevicePropertyAvailableNominalSampleRates,
                                   kAudioObjectPropertyScopeGlobal, sizeof(ranges), ranges);
    if (status) return status;
    for (int i = 0; i < 5; ++i) {
        if (ranges[i].mMinimum != ranges[i].mMaximum) return -14;
        rateList[i] = ranges[i].mMinimum;
    }

    AudioStreamBasicDescription format;
    status = readProperty(stream, kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal,
                          sizeof(format), &format);
    if (status) return status;
    if (format.mFormatID != kAudioFormatLinearPCM || format.mFormatFlags != kAudioFormatFlagsNativeFloatPacked ||
        format.mChannelsPerFrame != 2 || format.mBitsPerChannel != 32 || format.mBytesPerFrame != 8) return -15;
    status = readProperty(device, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, 0, &format);
    if (status) return status;

    Boolean yes = false, inPlace = false;
    status = (*driver)->WillDoIOOperation(driver, device, 1, kAudioServerPlugInIOOperationReadInput, &yes, &inPlace);
    return status ? status : yes && inPlace ? noErr : -16;
}

int32_t ndb_test_start(void) { return (*driver)->StartIO(driver, device, 1); }
int32_t ndb_test_stop(void) { return (*driver)->StopIO(driver, device, 1); }

double ndb_test_rate(void) {
    Float64 rate = 0;
    readProperty(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, sizeof(rate), &rate);
    return rate;
}

int32_t ndb_test_set_rate(double rate) {
    AudioObjectPropertyAddress address = {
        kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
    };
    return (*driver)->SetPropertyData(driver, device, 0, &address, 0, NULL, sizeof(rate), &rate);
}

uint32_t ndb_test_pending_rate(void) { return (uint32_t)ndb_atomic_load_u64(&requested); }

int32_t ndb_test_apply_rate(void) {
    UInt64 action = atomic_exchange(&requested, 0);
    return (*driver)->PerformDeviceConfigurationChange(driver, device, action, NULL);
}

int32_t ndb_test_stamp(double *sample, uint64_t *time, uint64_t *seed) {
    UInt64 tick, epoch;
    OSStatus status = (*driver)->GetZeroTimeStamp(driver, device, 1, sample, &tick, &epoch);
    *time = tick;
    *seed = epoch;
    return status;
}

int32_t ndb_test_read(float *data, uint32_t frames) {
    AudioServerPlugInIOCycleInfo cycle = {0};
    return (*driver)->DoIOOperation(driver, device, stream, 1, kAudioServerPlugInIOOperationReadInput,
                                   frames, &cycle, data, NULL);
}

// 운영 중인 이름을 덮어쓰지 않도록 O_EXCL로 먼저 확보한다. 이후 Swift 생산자가 크기를 정한다.
int32_t ndb_test_reserve(void) {
    mode_t mask = umask(0);
    int fd = shm_open(NDB_SHM_NAME, O_CREAT | O_EXCL | O_RDWR, 0666);
    umask(mask);
    if (fd < 0) return -1;
    close(fd);
    return 0;
}

static NDBusShmHeader *openTestHeader(void) {
    int fd = shm_open(NDB_SHM_NAME, O_RDWR, 0);
    if (fd < 0) return MAP_FAILED;
    NDBusShmHeader *header = mmap(NULL, NDB_SHM_HEADER_BYTES, PROT_READ | PROT_WRITE,
                                       MAP_SHARED, fd, 0);
    close(fd);
    return header;
}

int32_t ndb_test_set_version(uint32_t version) {
    NDBusShmHeader *header = openTestHeader();
    if (header == MAP_FAILED) return -1;
    ndb_atomic_store_u32(&header->magic, 0);
    header->version = version;
    ndb_atomic_store_u32(&header->magic, NDB_SHM_MAGIC);
    return munmap(header, NDB_SHM_HEADER_BYTES);
}

// 매핑 뒤 헤더의 channels/capacityFrames를 계속 바꾸는 적대적 프로세스를 흉내 낸다.
static pthread_t fuzzThread;
static _Atomic int fuzzRunning;
static _Atomic int64_t fuzzFlips;
static NDBusShmHeader *fuzzHeader;
static uint32_t fuzzChannels, fuzzCapacity;

static void *fuzzMain(void *context __attribute__((unused))) {
    const uint32_t channelValues[] = {2, 8, 0, 1, 0xFFFFFFFFu};
    const uint32_t capacityValues[] = {fuzzCapacity, 1u << 22, 1, 0, 3, 0x80000000u};
    uint64_t n = 0x9E3779B97F4A7C15ull;
    while (atomic_load(&fuzzRunning)) {
        n ^= n << 13; n ^= n >> 7; n ^= n << 17;
        ndb_atomic_store_u32(&fuzzHeader->channels, channelValues[n % 5]);
        ndb_atomic_store_u32(&fuzzHeader->capacityFrames, capacityValues[(n >> 8) % 6]);
        atomic_fetch_add(&fuzzFlips, 1);
    }
    return NULL;
}

int32_t ndb_test_fuzz_start(void) {
    fuzzHeader = openTestHeader();
    if (fuzzHeader == MAP_FAILED) return -1;
    fuzzChannels = fuzzHeader->channels;
    fuzzCapacity = fuzzHeader->capacityFrames;
    atomic_store(&fuzzFlips, 0);
    atomic_store(&fuzzRunning, 1);
    if (pthread_create(&fuzzThread, NULL, fuzzMain, NULL) != 0) {
        munmap(fuzzHeader, NDB_SHM_HEADER_BYTES);
        return -2;
    }
    return 0;
}

// 헤더를 원래 값으로 되돌리고, 바꾼 횟수를 돌려준다.
int64_t ndb_test_fuzz_stop(void) {
    atomic_store(&fuzzRunning, 0);
    pthread_join(fuzzThread, NULL);
    ndb_atomic_store_u32(&fuzzHeader->channels, fuzzChannels);
    ndb_atomic_store_u32(&fuzzHeader->capacityFrames, fuzzCapacity);
    munmap(fuzzHeader, NDB_SHM_HEADER_BYTES);
    return atomic_load(&fuzzFlips);
}

uint64_t ndb_test_pending_action(void) { return ndb_atomic_load_u64(&requested); }

int32_t ndb_test_perform(uint64_t action) {
    return (*driver)->PerformDeviceConfigurationChange(driver, device, action, NULL);
}

// Initialize 재호출, 마지막 Release 뒤 정리·재시작, 0에서의 Release를 차례로 확인한다. 실패하면 단계 번호의 음수.
int32_t ndb_test_lifecycle(void) {
    static const AudioServerPlugInHostInterface other = { .RequestDeviceConfigurationChange = request };
    AudioObjectID found = 0;
    if ((*driver)->Initialize(driver, &host) != noErr) return -1;
    if ((*driver)->Initialize(driver, &other) == noErr) return -2;
    AudioServerPlugInHostRef missing = NULL;
    if ((*driver)->Initialize(driver, missing) == noErr) return -3;
    if ((*driver)->Release(driver) != 0) return -4;
    if ((*driver)->Release(driver) != 0) return -5;
    if ((*driver)->AddRef(driver) != 1) return -6;
    if ((*driver)->Initialize(driver, &host) != noErr) return -7;
    if (readProperty(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal,
                     sizeof(found), &found) || found != device) return -8;
    return 0;
}

int32_t ndb_test_begin_format_update(void) {
    NDBusShmHeader *header = openTestHeader();
    if (header == MAP_FAILED) return -1;
    ndb_atomic_add_u32(&header->formatGeneration, 1);
    return munmap(header, NDB_SHM_HEADER_BYTES);
}
