// vn_renderer_vvideo.c의 동기화·제출·메모리 로직 시험 (WI-8.002). 커널 호출을 흉내 내므로 kext나 GPU가 필요 없다.
// 실행: mesa/test.sh (빌드한 Mesa 객체와 함께 링크한다)
#include <IOKit/IOKitLib.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <time.h>
#include <unistd.h>

static kern_return_t mockCall(mach_port_t, uint32_t, const uint64_t *, uint32_t, const void *, size_t, uint64_t *,
                              uint32_t *, void *, size_t *);
static io_service_t mockGetService(mach_port_t, CFDictionaryRef);
static kern_return_t mockOpen(io_service_t, task_port_t, uint32_t, io_connect_t *);
static kern_return_t mockClose(io_connect_t);
static kern_return_t mockRelease(io_object_t);
static CFMutableDictionaryRef mockMatching(const char *);
#define IOConnectCallMethod mockCall
#define IOServiceGetMatchingService mockGetService
#define IOServiceMatching mockMatching
#define IOServiceOpen mockOpen
#define IOServiceClose mockClose
#define IOObjectRelease mockRelease
#include "vn_renderer_vvideo.c"

static atomic_int gChecks, gFailures;
#define CHECK(condition)                                                        \
    do {                                                                        \
        ++gChecks;                                                              \
        if (!(condition)) {                                                     \
            ++gFailures;                                                        \
            printf("FAIL %s:%d %s\n", __func__, __LINE__, #condition);          \
        }                                                                       \
    } while (0)

enum { kMaxSubmits = 100000, kForever = INT32_MAX };

// 흉내 낸 장치의 상태. 제출마다 완료 시각을 정해 두고, wait는 실제로 그때까지 잔다.
static struct {
    pthread_mutex_t mutex;
    bool noService, oldHost, shortCapset, lost, failAlloc, failMap;
    int apiVersion;
    int delayMs[VVIDEO_MAX_RINGS];  // 그 ring의 제출이 끝나는 데 걸리는 시간
    int busyCount;                  // 이 횟수만큼 제출을 Busy로 돌려준다
    uint64_t issued[VVIDEO_MAX_RINGS];
    int64_t doneAt[4][kMaxSubmits + 1];
    uint32_t allocs, frees, maps, opens, closes, submits;
    uint64_t lastSize, lastFlags, lastId;
    size_t lastBytes;
    char memory[64][65536];
} gMock = {.mutex = PTHREAD_MUTEX_INITIALIZER};

static int64_t nowNs(void)
{
    return (int64_t)clock_gettime_nsec_np(CLOCK_MONOTONIC);
}

static void resetMock(void)
{
    const pthread_mutex_t mutex = gMock.mutex;
    memset(&gMock, 0, sizeof(gMock));
    gMock.mutex = mutex;
    gMock.apiVersion = kVVRenderApiVersion;
}

static CFMutableDictionaryRef mockMatching(const char *name)
{
    (void)name;
    return NULL;
}
static io_service_t mockGetService(mach_port_t port, CFDictionaryRef matching)
{
    (void)port, (void)matching;
    return gMock.noService ? IO_OBJECT_NULL : 1;
}
static kern_return_t mockOpen(io_service_t service, task_port_t task, uint32_t type, io_connect_t *connection)
{
    (void)service, (void)task, (void)type;
    ++gMock.opens;
    *connection = 7;
    return kIOReturnSuccess;
}
static kern_return_t mockClose(io_connect_t connection)
{
    (void)connection;
    ++gMock.closes;
    return kIOReturnSuccess;
}
static kern_return_t mockRelease(io_object_t object)
{
    (void)object;
    return kIOReturnSuccess;
}

static kern_return_t mockWait(uint64_t ring, uint64_t seqno, uint64_t ms)
{
    const int64_t end = nowNs() + (int64_t)ms * 1000000;
    for (;;) {
        pthread_mutex_lock(&gMock.mutex);
        const bool lost = gMock.lost;
        const bool valid = ring < 4 && seqno != 0 && seqno <= gMock.issued[ring];
        const int64_t done = valid ? gMock.doneAt[ring][seqno] : 0;
        pthread_mutex_unlock(&gMock.mutex);
        if (!valid) {
            return kIOReturnBadArgument;
        }
        const int64_t now = nowNs();
        if (now >= done) {
            return kIOReturnSuccess;
        }
        if (lost) {
            return kIOReturnAborted;
        }
        if (now >= end) {
            return kIOReturnTimeout;
        }
        usleep(500);
    }
}

static kern_return_t mockCall(mach_port_t connection, uint32_t selector, const uint64_t *in, uint32_t inCount,
                              const void *data, size_t bytes, uint64_t *out, uint32_t *outCount, void *structOut,
                              size_t *structBytes)
{
    (void)connection, (void)outCount, (void)data, (void)inCount;
    if (selector == kVVRenderWait) {
        return mockWait(in[0], in[1], in[2]);
    }
    kern_return_t ret = kIOReturnSuccess;
    pthread_mutex_lock(&gMock.mutex);
    switch (selector) {
    case kVVRenderQueryDevice: {
        const VVRenderDeviceInfo info = {.apiVersion = (uint32_t)gMock.apiVersion, .capsetId = 4, .capsetBytes = 160,
                                         .ringCount = 64, .maxSubmitBytes = 65536, .pageBytes = 4096};
        memcpy(structOut, &info, sizeof(info));
        *structBytes = sizeof(info);
        break;
    }
    case kVVRenderReadCapset: {
        struct virgl_renderer_capset_venus capset = {.wire_format_version = 1, .supports_blob_id_0 = 1,
                                                     .allow_vk_wait_syncs = !gMock.oldHost,
                                                     .supports_multiple_timelines = 1};
        const size_t size = gMock.shortCapset ? 20 : MIN2(sizeof(capset), *structBytes);
        memcpy(structOut, &capset, size);
        *structBytes = size;
        break;
    }
    case kVVRenderOpenContext:
        break;
    case kVVRenderAllocBlob:
        gMock.lastFlags = in[1];
        gMock.lastSize = in[2];
        gMock.lastId = in[3];
        if (gMock.failAlloc) {
            ret = kIOReturnNoResources;
            break;
        }
        ++gMock.allocs;
        out[0] = gMock.allocs;
        out[1] = 1000 + gMock.allocs;
        break;
    case kVVRenderMapBlob:
        if (gMock.failMap) {
            ret = kIOReturnNoSpace;
            break;
        }
        ++gMock.maps;
        out[0] = (uint64_t)(uintptr_t)gMock.memory[in[0] % 64];
        out[1] = gMock.lastSize;
        out[2] = kVVRenderCacheWriteCombine;
        break;
    case kVVRenderFreeBlob:
        ++gMock.frees;
        break;
    case kVVRenderSubmit:
        if (gMock.lost) {
            ret = kIOReturnAborted;
        } else if (gMock.busyCount > 0) {
            --gMock.busyCount;
            ret = kIOReturnBusy;
        } else {
            const uint64_t seqno = ++gMock.issued[in[0]];
            gMock.doneAt[in[0]][seqno] =
                gMock.delayMs[in[0]] == kForever ? INT64_MAX : nowNs() + (int64_t)gMock.delayMs[in[0]] * 1000000;
            gMock.lastBytes = bytes;
            ++gMock.submits;
            out[0] = seqno;
        }
        break;
    default:
        ret = kIOReturnUnsupported;
    }
    pthread_mutex_unlock(&gMock.mutex);
    return ret;
}

static struct vn_renderer *gRenderer;

static VkResult createRenderer(void)
{
    gRenderer = NULL;
    return vn_renderer_create_vvideo(NULL, vk_default_allocator(), &gRenderer);
}

static void startTest(void)
{
    resetMock();
    CHECK(createRenderer() == VK_SUCCESS);
}

static void finishTest(void)
{
    gRenderer->ops.destroy(gRenderer, vk_default_allocator());
    CHECK(gMock.closes == gMock.opens);
}

static struct vn_renderer_sync *newSync(uint64_t value)
{
    struct vn_renderer_sync *sync = NULL;
    CHECK(gRenderer->sync_ops.create(gRenderer, value, &sync) == VK_SUCCESS);
    return sync;
}

static void freeSync(struct vn_renderer_sync *sync)
{
    gRenderer->sync_ops.destroy(gRenderer, sync);
}

static VkResult submitOne(uint32_t ring, struct vn_renderer_sync *sync, uint64_t value)
{
    const struct vn_renderer_submit_batch batch = {
        .ring_idx = ring, .syncs = &sync, .sync_values = &value, .sync_count = sync != NULL ? 1 : 0};
    return gRenderer->ops.submit(gRenderer, &batch);
}

static VkResult waitMany(bool any, uint64_t ms, struct vn_renderer_sync **syncs, uint64_t *values, uint32_t count)
{
    const struct vn_renderer_wait wait = {.wait_any = any, .timeout = ms == UINT64_MAX ? ms : ms * 1000000,
                                          .syncs = syncs, .sync_values = values, .sync_count = count};
    return gRenderer->ops.wait(gRenderer, &wait);
}

static VkResult waitOne(struct vn_renderer_sync *sync, uint64_t value, uint64_t ms)
{
    return waitMany(false, ms, &sync, &value, 1);
}

static uint64_t readSync(struct vn_renderer_sync *sync)
{
    uint64_t value = UINT64_MAX;
    CHECK(gRenderer->sync_ops.read(gRenderer, sync, &value) == VK_SUCCESS);
    return value;
}

static double elapsedMs(int64_t start)
{
    return (double)(nowNs() - start) / 1e6;
}

static void testInit(void)
{
    resetMock();
    gMock.noService = true;
    CHECK(createRenderer() == VK_ERROR_INITIALIZATION_FAILED && gMock.opens == 0);
    resetMock();
    gMock.apiVersion = 99;
    CHECK(createRenderer() == VK_ERROR_INITIALIZATION_FAILED && gMock.closes == 1);
    resetMock();
    gMock.oldHost = true;
    CHECK(createRenderer() == VK_ERROR_INITIALIZATION_FAILED && gMock.closes == 1);
    resetMock();
    gMock.shortCapset = true;
    CHECK(createRenderer() == VK_ERROR_INITIALIZATION_FAILED);
    startTest();
    CHECK(gRenderer->info.max_timeline_count == 64 && gRenderer->info.no_host_cached);
    CHECK(gRenderer->info.no_external_memory && !gRenderer->info.has_external_sync && gRenderer->info.has_timeline_sync);
    finishTest();
}

static void testSubmitAndWait(void)
{
    startTest();
    gMock.delayMs[1] = 30;
    struct vn_renderer_sync *sync = newSync(0);
    CHECK(readSync(sync) == 0);
    CHECK(submitOne(1, sync, 1) == VK_SUCCESS);
    CHECK(readSync(sync) == 0);
    CHECK(waitOne(sync, 1, 0) == VK_TIMEOUT);
    int64_t start = nowNs();
    CHECK(waitOne(sync, 1, 5) == VK_TIMEOUT);
    CHECK(elapsedMs(start) < 25);
    CHECK(waitOne(sync, 1, UINT64_MAX) == VK_SUCCESS);
    CHECK(readSync(sync) == 1);
    CHECK(waitOne(sync, 1, 0) == VK_SUCCESS);
    CHECK(gRenderer->sync_ops.reset(gRenderer, sync) == VK_SUCCESS && readSync(sync) == 0);
    CHECK(submitOne(1, sync, 1) == VK_SUCCESS && waitOne(sync, 1, 1000) == VK_SUCCESS);
    // 처음부터 신호된 sync
    struct vn_renderer_sync *signaled = newSync(1);
    CHECK(waitOne(signaled, 1, 0) == VK_SUCCESS);
    CHECK(waitMany(false, 0, NULL, NULL, 0) == VK_SUCCESS);
    freeSync(signaled);
    freeSync(sync);
    finishTest();
}

static void testTimeline(void)
{
    startTest();
    struct vn_renderer_sync *sync = newSync(5);
    gMock.delayMs[1] = 10;
    CHECK(submitOne(1, sync, 10) == VK_SUCCESS);
    gMock.delayMs[1] = kForever;
    CHECK(submitOne(1, sync, 20) == VK_SUCCESS);
    CHECK(waitOne(sync, 7, 1000) == VK_SUCCESS);  // 10이 되면 7도 지난 것이다
    CHECK(readSync(sync) == 10);
    CHECK(waitOne(sync, 11, 20) == VK_TIMEOUT);
    CHECK(gRenderer->sync_ops.write(gRenderer, sync, 30) == VK_SUCCESS && readSync(sync) == 30);
    CHECK(waitOne(sync, 20, 0) == VK_SUCCESS);
    // 값은 뒤로 가지 않는다
    CHECK(gRenderer->sync_ops.write(gRenderer, sync, 3) == VK_SUCCESS && readSync(sync) == 30);
    freeSync(sync);
    finishTest();
}

static void testWaitAll(void)
{
    startTest();
    struct vn_renderer_sync *syncs[3] = {newSync(0), newSync(0), newSync(0)};
    uint64_t values[3] = {1, 1, 1};
    for (uint32_t i = 0; i < 3; ++i) {
        gMock.delayMs[i + 1] = 10 * (3 - (int)i);
        CHECK(submitOne(i + 1, syncs[i], 1) == VK_SUCCESS);
    }
    CHECK(waitMany(false, 2, syncs, values, 3) == VK_TIMEOUT);
    CHECK(waitMany(false, 1000, syncs, values, 3) == VK_SUCCESS);
    for (uint32_t i = 0; i < 3; ++i) {
        CHECK(readSync(syncs[i]) == 1);
        freeSync(syncs[i]);
    }
    finishTest();
}

static void testWaitAny(void)
{
    startTest();
    struct vn_renderer_sync *syncs[2] = {newSync(0), newSync(0)};
    uint64_t values[2] = {1, 1};
    gMock.delayMs[1] = kForever;
    gMock.delayMs[2] = 30;
    CHECK(submitOne(1, syncs[0], 1) == VK_SUCCESS && submitOne(2, syncs[1], 1) == VK_SUCCESS);
    CHECK(waitMany(true, 0, syncs, values, 2) == VK_TIMEOUT);
    const int64_t start = nowNs();
    CHECK(waitMany(true, 1000, syncs, values, 2) == VK_SUCCESS);
    CHECK(elapsedMs(start) < 100);
    CHECK(readSync(syncs[0]) == 0 && readSync(syncs[1]) == 1);
    // 시간이 0이어도 끝난 것을 놓치지 않는다
    struct vn_renderer_sync *late[2] = {newSync(0), newSync(0)};
    gMock.delayMs[2] = 0;
    CHECK(submitOne(1, late[0], 1) == VK_SUCCESS && submitOne(2, late[1], 1) == VK_SUCCESS);
    CHECK(waitMany(true, 0, late, values, 2) == VK_SUCCESS);
    for (uint32_t i = 0; i < 2; ++i) {
        freeSync(syncs[i]);
        freeSync(late[i]);
    }
    finishTest();
}

struct Delayed {
    struct vn_renderer_sync *sync;
    bool write;
};

static void *signalLater(void *argument)
{
    const struct Delayed *delayed = argument;
    usleep(30000);
    if (delayed->write) {
        gRenderer->sync_ops.write(gRenderer, delayed->sync, 1);
    } else {
        submitOne(2, delayed->sync, 1);
    }
    return NULL;
}

static void testWaitBeforeSignal(void)
{
    startTest();
    for (int write = 0; write < 2; ++write) {
        struct vn_renderer_sync *sync = newSync(0);
        struct Delayed delayed = {sync, write != 0};
        pthread_t thread;
        pthread_create(&thread, NULL, signalLater, &delayed);
        const int64_t start = nowNs();
        CHECK(waitOne(sync, 1, 2000) == VK_SUCCESS);
        CHECK(elapsedMs(start) > 20 && elapsedMs(start) < 100);
        pthread_join(thread, NULL);
        freeSync(sync);
    }
    // 장치에 걸린 sync를 기다리는 동안 다른 sync가 CPU에서 신호돼도 곧 알아챈다
    struct vn_renderer_sync *syncs[2] = {newSync(0), newSync(0)};
    uint64_t values[2] = {1, 1};
    gMock.delayMs[1] = kForever;
    CHECK(submitOne(1, syncs[0], 1) == VK_SUCCESS);
    struct Delayed delayed = {syncs[1], true};
    pthread_t thread;
    pthread_create(&thread, NULL, signalLater, &delayed);
    const int64_t start = nowNs();
    CHECK(waitMany(true, 2000, syncs, values, 2) == VK_SUCCESS);
    CHECK(elapsedMs(start) < 80);
    pthread_join(thread, NULL);
    CHECK(waitOne(syncs[0], 1, 20) == VK_TIMEOUT);
    freeSync(syncs[0]);
    freeSync(syncs[1]);
    finishTest();
}

static void testBusyAndLimits(void)
{
    startTest();
    gMock.busyCount = 5;
    CHECK(submitOne(0, NULL, 0) == VK_SUCCESS && gMock.busyCount == 0);
    static const char big[65536 + 4];
    struct vn_renderer_submit_batch batch = {.cs_data = big, .cs_size = 65536};
    CHECK(gRenderer->ops.submit(gRenderer, &batch) == VK_SUCCESS && gMock.lastBytes == 65536);
    batch.cs_size = sizeof(big);
    CHECK(gRenderer->ops.submit(gRenderer, &batch) == VK_ERROR_DEVICE_LOST);
    finishTest();
    startTest();
    CHECK(submitOne(64, NULL, 0) == VK_ERROR_DEVICE_LOST);
    finishTest();
}

static void *loseLater(void *argument)
{
    (void)argument;
    usleep(30000);
    pthread_mutex_lock(&gMock.mutex);
    gMock.lost = true;
    pthread_mutex_unlock(&gMock.mutex);
    return NULL;
}

static void testDeviceLost(void)
{
    startTest();
    gMock.delayMs[1] = kForever;
    struct vn_renderer_sync *sync = newSync(0);
    CHECK(submitOne(1, sync, 1) == VK_SUCCESS);
    pthread_t thread;
    pthread_create(&thread, NULL, loseLater, NULL);
    const int64_t start = nowNs();
    CHECK(waitOne(sync, 1, UINT64_MAX) == VK_ERROR_DEVICE_LOST);
    CHECK(elapsedMs(start) < 200);
    pthread_join(thread, NULL);
    uint64_t value = 0;
    CHECK(gRenderer->sync_ops.read(gRenderer, sync, &value) == VK_ERROR_DEVICE_LOST);
    CHECK(submitOne(1, sync, 2) == VK_ERROR_DEVICE_LOST);
    freeSync(sync);
    finishTest();
}

static void testWorkerProbe(void)
{
    // 오래 걸렸지만 작업 프로세스가 살아 있으면 성공이다
    startTest();
    gMock.delayMs[1] = VVIDEO_SUSPICIOUS_FENCE_MS + 100;
    struct vn_renderer_sync *sync = newSync(0);
    CHECK(submitOne(1, sync, 1) == VK_SUCCESS);
    CHECK(waitOne(sync, 1, UINT64_MAX) == VK_SUCCESS && gMock.issued[0] == 1);
    freeSync(sync);
    // 빨리 끝났으면 묻지 않는다
    sync = newSync(0);
    gMock.delayMs[1] = 5;
    CHECK(submitOne(1, sync, 1) == VK_SUCCESS && waitOne(sync, 1, UINT64_MAX) == VK_SUCCESS && gMock.issued[0] == 1);
    freeSync(sync);
    finishTest();
    // 프로세스가 죽으면 fence는 성공으로 돌아오지만 CPU ring은 대답하지 않는다
    startTest();
    gMock.delayMs[1] = VVIDEO_SUSPICIOUS_FENCE_MS + 100;
    gMock.delayMs[0] = kForever;
    sync = newSync(0);
    CHECK(submitOne(1, sync, 1) == VK_SUCCESS);
    const int64_t start = nowNs();
    CHECK(waitOne(sync, 1, UINT64_MAX) == VK_ERROR_DEVICE_LOST);
    CHECK(elapsedMs(start) < VVIDEO_SUSPICIOUS_FENCE_MS + VVIDEO_PROBE_MS + 1000);
    freeSync(sync);
    finishTest();
}

static void testMemory(void)
{
    startTest();
    struct vn_renderer_shmem *shmem = vn_renderer_shmem_create(gRenderer, 5000);
    CHECK(shmem != NULL && shmem->mmap_size == 8192 && gMock.lastId == 0 && gMock.lastFlags == kVVRenderBlobMappable);
    void *pointer = shmem->mmap_ptr;
    vn_renderer_shmem_unref(gRenderer, shmem);
    CHECK(gMock.frees == 0);  // 해제가 느리므로 보관해 두고 다시 쓴다 (T-12)
    shmem = vn_renderer_shmem_create(gRenderer, 8192);
    CHECK(shmem != NULL && shmem->mmap_ptr == pointer && gMock.allocs == 1);
    vn_renderer_shmem_unref(gRenderer, shmem);
    gMock.failMap = true;
    CHECK(vn_renderer_shmem_create(gRenderer, 16384) == NULL && gMock.frees == 1);
    gMock.failMap = false;
    gMock.failAlloc = true;
    CHECK(vn_renderer_shmem_create(gRenderer, 16384) == NULL);
    gMock.failAlloc = false;

    struct vn_renderer_bo *bo = NULL;
    CHECK(vn_renderer_bo_create_from_device_memory(gRenderer, NULL, 100, 42, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT, 0,
                                                   &bo) == VK_SUCCESS);
    CHECK(gMock.lastSize == 4096 && gMock.lastId == 42 && gMock.lastFlags == kVVRenderBlobMappable);
    const uint32_t maps = gMock.maps;
    CHECK(vn_renderer_bo_map(gRenderer, bo, (void *)4096) == NULL && gMock.maps == maps);
    gMock.failMap = true;
    CHECK(vn_renderer_bo_map(gRenderer, bo, NULL) == NULL);
    gMock.failMap = false;
    pointer = vn_renderer_bo_map(gRenderer, bo, NULL);
    CHECK(pointer != NULL && vn_renderer_bo_map(gRenderer, bo, NULL) == pointer && gMock.maps == maps + 1);
    CHECK(vn_renderer_bo_export_dma_buf(gRenderer, bo) == -1 && vn_renderer_bo_export_sync_file(gRenderer, bo) == -1);
    vn_renderer_bo_ref(gRenderer, bo);
    CHECK(!vn_renderer_bo_unref(gRenderer, bo) && vn_renderer_bo_unref(gRenderer, bo));

    // 장치 전용 메모리는 매핑하지 않는다. 앞서 보낼 명령이 있으면 먼저 제출한다
    struct vn_renderer_submit_batch batch = {.ring_idx = 0};
    const uint32_t submits = gMock.submits;
    CHECK(vn_renderer_bo_create_from_device_memory(gRenderer, &batch, 4096, 43, 0, 0, &bo) == VK_SUCCESS);
    CHECK(gMock.submits == submits + 1 && gMock.lastFlags == 0 && vn_renderer_bo_map(gRenderer, bo, NULL) == NULL);
    vn_renderer_bo_unref(gRenderer, bo);
    finishTest();
    CHECK(gMock.frees == gMock.allocs);
}

enum { kThreads = 8, kRounds = 400 };

static void *stress(void *argument)
{
    const uint32_t ring = 1 + (uint32_t)(uintptr_t)argument % 3;
    struct vn_renderer_sync *sync = newSync(0);
    for (uint64_t i = 1; i <= kRounds; ++i) {
        CHECK(submitOne(ring, sync, i) == VK_SUCCESS);
        if (i % 7 == 0) {
            CHECK(waitOne(sync, i, 5000) == VK_SUCCESS);
        } else if (i % 3 == 0) {
            CHECK(readSync(sync) <= i);
        }
    }
    CHECK(waitOne(sync, kRounds, 5000) == VK_SUCCESS && readSync(sync) == kRounds);
    freeSync(sync);
    return NULL;
}

static void testThreads(void)
{
    startTest();
    gMock.delayMs[1] = gMock.delayMs[2] = gMock.delayMs[3] = 1;
    pthread_t threads[kThreads];
    for (uintptr_t i = 0; i < kThreads; ++i) {
        pthread_create(&threads[i], NULL, stress, (void *)i);
    }
    for (uintptr_t i = 0; i < kThreads; ++i) {
        pthread_join(threads[i], NULL);
    }
    // 느린 환경에서는 생존 확인(ring 0 제출)이 더해질 수 있으므로 ring 1~3만 센다
    CHECK(gMock.issued[1] + gMock.issued[2] + gMock.issued[3] == kThreads * kRounds);
    finishTest();
}

int main(void)
{
    testInit();
    testSubmitAndWait();
    testTimeline();
    testWaitAll();
    testWaitAny();
    testWaitBeforeSignal();
    testBusyAndLimits();
    testDeviceLost();
    testWorkerProbe();
    testMemory();
    testThreads();
    printf("vvideo_test: checks=%d failures=%d\n", gChecks, gFailures);
    return gFailures != 0;
}
