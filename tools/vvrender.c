// Venus 사용자 공간 인터페이스 시험 도구 (WI-7.007, NFR-014).
// 사용법: vvrender <명령>
//   info            장치 정보와 capset
//   basic [횟수]    컨텍스트·blob·제출·대기를 반복 (기본 10)
//   bounds          경계값·잘못된 인자가 모두 거절되는지
//   speed           매핑한 메모리의 쓰기·읽기 속도
//   limits          연결·blob·창 상한
//   fork            fork한 자식이 매핑을 물려받는지 (V-04)
//   fuzz [횟수] [시드]   스레드 4개가 무작위 호출 (기본 10000)
//   kill [횟수]     작업 중인 자식을 무작위 시점에 kill -9 (기본 50)
//   survive         reset을 기다리며 계속 작업하고, 끊기면 다시 연결되는지 본다. 다른 터미널에서 vvctl reset 실행
//   garbage         해석할 수 없는 명령을 보낸다. 호스트가 그 컨텍스트만 버리고 다른 컨텍스트는 동작하는지 본다
//   timeout         아직 끝나지 않은 fence를 기다리며 시간 초과와 kill -9를 확인 (T-13)
//   dead            작업 프로세스를 끝내고 fence와 CPU ring(0)이 어떻게 되는지 잰다 (WI-8.002)
//   hold            매핑하고 제출한 채 멈춘다. 다른 터미널에서 kill -9로 끝내 회수되는지 본다
// 종료 코드: 0 = 통과, 1 = 실패, 2 = 사용법 오류, 3 = 서비스가 없거나 열 수 없음
#include <IOKit/IOKitLib.h>
#include <emmintrin.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <smmintrin.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "vv/RenderApi.h"

enum { kVenusCapset = 4, kPage = 4096, kTestBytes = 1024 * 1024 };

static int gFailures = 0;
static int gChecks = 0;

static void check(int condition, const char *what, IOReturn ret)
{
    ++gChecks;
    if (!condition) {
        ++gFailures;
        printf("FAIL %s (0x%x)\n", what, ret);
    }
}

static IOReturn openService(io_connect_t *connection)
{
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kVVRenderServiceClass));
    if (service == IO_OBJECT_NULL) {
        return kIOReturnNotFound;
    }
    const IOReturn ret = IOServiceOpen(service, mach_task_self(), kVVRenderConnectionType, connection);
    IOObjectRelease(service);
    return ret;
}

static IOReturn scalars(io_connect_t c, uint32_t selector, const uint64_t *in, uint32_t inCount, uint64_t *out,
                        uint32_t outCount)
{
    return IOConnectCallScalarMethod(c, selector, in, inCount, out, outCount != 0 ? &outCount : NULL);
}

static IOReturn openContext(io_connect_t c)
{
    const uint64_t in[] = {kVenusCapset};
    return scalars(c, kVVRenderOpenContext, in, 1, NULL, 0);
}

static IOReturn allocBlob(io_connect_t c, uint64_t flags, uint64_t size, uint64_t id, uint64_t *handle)
{
    const uint64_t in[] = {kVVRenderBlobHost3d, flags, size, id};
    uint64_t out[2] = {0};
    const IOReturn ret = scalars(c, kVVRenderAllocBlob, in, 4, out, 2);
    *handle = out[0];
    return ret;
}

static IOReturn mapBlob(io_connect_t c, uint64_t handle, uint64_t out[3])
{
    const uint64_t in[] = {handle};
    return scalars(c, kVVRenderMapBlob, in, 1, out, 3);
}

static IOReturn freeBlob(io_connect_t c, uint64_t handle)
{
    const uint64_t in[] = {handle};
    return scalars(c, kVVRenderFreeBlob, in, 1, NULL, 0);
}

static IOReturn submit(io_connect_t c, uint64_t ring, const void *data, size_t bytes, uint64_t *sequence)
{
    uint32_t outCount = 1;
    return IOConnectCallMethod(c, kVVRenderSubmit, &ring, 1, data, bytes, sequence, &outCount, NULL, NULL);
}

static IOReturn waitFence(io_connect_t c, uint64_t ring, uint64_t sequence, uint64_t ms)
{
    const uint64_t in[] = {ring, sequence, ms};
    return scalars(c, kVVRenderWait, in, 3, NULL, 0);
}

static IOReturn queryDevice(io_connect_t c, VVRenderDeviceInfo *info)
{
    size_t size = sizeof(*info);
    return IOConnectCallStructMethod(c, kVVRenderQueryDevice, NULL, 0, info, &size);
}

static double seconds(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC_RAW, &t);
    return (double)t.tv_sec + (double)t.tv_nsec / 1e9;
}

static int runInfo(io_connect_t c)
{
    VVRenderDeviceInfo info;
    IOReturn ret = queryDevice(c, &info);
    if (ret != kIOReturnSuccess) {
        printf("query failed 0x%x\n", ret);
        return 1;
    }
    printf("api=%u capset=%u/%u bytes=%u rings=%u submit=%u blobs=%u pending=%u wait=%u page=%u window=%llu map=%llu\n",
           info.apiVersion, info.capsetId, info.capsetVersion, info.capsetBytes, info.ringCount, info.maxSubmitBytes,
           info.maxBlobs, info.maxPending, info.maxWaitMs, info.pageBytes, info.windowBytes, info.maxMappedBytes);
    const uint64_t in[] = {info.capsetId, info.capsetVersion};
    uint32_t words[256] = {0};
    size_t size = sizeof(words);
    ret = IOConnectCallMethod(c, kVVRenderReadCapset, in, 2, NULL, 0, NULL, NULL, words, &size);
    printf("capset ret=0x%x bytes=%zu wire=%u vk-xml=%u blob-id-0=%u wait-syncs=%u timelines=%u\n", ret, size, words[0],
           words[1], words[4], words[37], words[38]);
    return ret == kIOReturnSuccess && size == info.capsetBytes ? 0 : 1;
}

static int runBasic(long count)
{
    for (long i = 0; i < count && gFailures == 0; ++i) {
        io_connect_t c = IO_OBJECT_NULL;
        IOReturn ret = openService(&c);
        check(ret == kIOReturnSuccess, "open", ret);
        if (ret != kIOReturnSuccess) {
            break;
        }
        ret = openContext(c);
        check(ret == kIOReturnSuccess, "context", ret);
        uint64_t handle = 0;
        uint64_t map[3] = {0};
        ret = allocBlob(c, kVVRenderBlobMappable, kTestBytes, 0, &handle);
        check(ret == kIOReturnSuccess, "alloc", ret);
        ret = mapBlob(c, handle, map);
        check(ret == kIOReturnSuccess && map[1] == kTestBytes, "map", ret);
        if (ret == kIOReturnSuccess) {
            volatile uint32_t *memory = (volatile uint32_t *)map[0];
            const uint32_t words = kTestBytes / sizeof(uint32_t);
            for (uint32_t w = 0; w < words; ++w) {
                memory[w] = w * 2654435761u + (uint32_t)i;
            }
            _mm_mfence();
            uint32_t wrong = 0;
            for (uint32_t w = 0; w < words; ++w) {
                wrong += memory[w] != w * 2654435761u + (uint32_t)i;
            }
            check(wrong == 0, "content", (IOReturn)wrong);
        }
        uint64_t sequence = 0;
        for (int s = 0; s < 8; ++s) {
            ret = submit(c, 0, NULL, 0, &sequence);
            check(ret == kIOReturnSuccess, "submit", ret);
        }
        ret = waitFence(c, 0, sequence, 1000);
        check(ret == kIOReturnSuccess, "wait", ret);
        if (i % 2 == 0) {  // 절반은 놓지 않고 닫아 회수되는지 본다
            ret = freeBlob(c, handle);
            check(ret == kIOReturnSuccess, "free", ret);
        }
        IOServiceClose(c);
    }
    return 0;
}

static int runBounds(io_connect_t c)
{
    uint64_t handle = 0;
    uint64_t map[3] = {0};
    uint64_t sequence = 0;
    uint64_t out[4] = {0};
    IOReturn ret;

    // 컨텍스트를 열기 전
    ret = allocBlob(c, 1, kPage, 0, &handle);
    check(ret == kIOReturnNotOpen, "alloc before context", ret);
    ret = mapBlob(c, 1, map);
    check(ret == kIOReturnNotOpen, "map before context", ret);
    ret = freeBlob(c, 1);
    check(ret == kIOReturnNotOpen, "free before context", ret);
    ret = submit(c, 0, NULL, 0, &sequence);
    check(ret == kIOReturnNotOpen, "submit before context", ret);
    ret = waitFence(c, 0, 1, 0);
    check(ret == kIOReturnNotOpen, "wait before context", ret);
    const uint64_t wrongCapset[] = {1};
    ret = scalars(c, kVVRenderOpenContext, wrongCapset, 1, NULL, 0);
    check(ret == kIOReturnBadArgument, "capset 1", ret);
    const uint64_t wideCapset[] = {(1ull << 32) | kVenusCapset};
    ret = scalars(c, kVVRenderOpenContext, wideCapset, 1, NULL, 0);
    check(ret == kIOReturnBadArgument, "capset wide", ret);
    ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    ret = openContext(c);
    check(ret == kIOReturnExclusiveAccess, "context twice", ret);

    // 호출 번호와 인자 수
    ret = scalars(c, kVVRenderSelectorCount, NULL, 0, NULL, 0);
    check(ret != kIOReturnSuccess, "selector", ret);
    ret = scalars(c, UINT32_MAX, NULL, 0, NULL, 0);
    check(ret != kIOReturnSuccess, "selector max", ret);
    for (uint32_t selector = 0; selector < kVVRenderSelectorCount; ++selector) {
        const uint64_t many[16] = {0};
        ret = scalars(c, selector, many, 16, out, 4);
        check(ret == kIOReturnBadArgument, "argument count", ret);
    }
    size_t small = 8;
    ret = IOConnectCallStructMethod(c, kVVRenderQueryDevice, NULL, 0, out, &small);
    check(ret == kIOReturnBadArgument,
          "query size", ret);
    const uint64_t capset[] = {kVenusCapset, 0};
    small = 8;
    ret = IOConnectCallMethod(c, kVVRenderReadCapset, capset, 2, NULL, 0, NULL, NULL, out, &small);
    check(ret !=
              kIOReturnSuccess,
          "capset small buffer", ret);

    // blob
    const uint64_t badSizes[] = {0, 1, kPage - 1, kPage + 1, 1ull << 37, UINT64_MAX, UINT64_MAX - kPage + 1, 1ull << 63};
    for (size_t i = 0; i < sizeof(badSizes) / sizeof(badSizes[0]); ++i) {
        ret = allocBlob(c, 1, badSizes[i], 0, &handle);
        check(ret == kIOReturnBadArgument, "blob size", ret);
    }
    const uint64_t badFlags[] = {4, 0x80, UINT32_MAX, 1ull << 32, UINT64_MAX};
    for (size_t i = 0; i < sizeof(badFlags) / sizeof(badFlags[0]); ++i) {
        ret = allocBlob(c, badFlags[i], kPage, 0, &handle);
        check(ret == kIOReturnBadArgument, "blob flags", ret);
    }
    for (uint64_t kind = 0; kind < 5; ++kind) {
        const uint64_t in[] = {kind, 1, kPage, 0};
        if (kind != kVVRenderBlobHost3d) {
            ret = scalars(c, kVVRenderAllocBlob, in, 4, out, 2);
            check(ret == kIOReturnBadArgument, "blob kind", ret);
        }
    }
    const uint64_t badHandles[] = {0, 2, 0xFFFF, 0x10000, UINT32_MAX, 1ull << 32, UINT64_MAX};
    ret = allocBlob(c, 1, kPage, 0, &handle);
    check(ret == kIOReturnSuccess, "alloc", ret);
    for (size_t i = 0; i < sizeof(badHandles) / sizeof(badHandles[0]); ++i) {
        if (badHandles[i] == handle) {
            continue;
        }
        ret = mapBlob(c, badHandles[i], map);
        check(ret == kIOReturnBadArgument, "map handle", ret);
        ret = freeBlob(c, badHandles[i]);
        check(ret == kIOReturnBadArgument, "free handle", ret);
    }
    ret = mapBlob(c, handle, map);
    check(ret == kIOReturnSuccess, "map", ret);
    ret = mapBlob(c, handle, map);
    check(ret == kIOReturnBusy, "map twice", ret);
    ret = freeBlob(c, handle);
    check(ret == kIOReturnSuccess, "free", ret);
    ret = freeBlob(c, handle);
    check(ret == kIOReturnBadArgument, "free twice", ret);
    ret = mapBlob(c, handle, map);
    check(ret == kIOReturnBadArgument, "map freed", ret);

    // 제출과 대기
    static uint8_t large[128 * 1024];
    const uint64_t badRings[] = {64, 65, UINT32_MAX, 1ull << 32, UINT64_MAX};
    for (size_t i = 0; i < sizeof(badRings) / sizeof(badRings[0]); ++i) {
        ret = submit(c, badRings[i], NULL, 0, &sequence);
        check(ret == kIOReturnBadArgument, "submit ring", ret);
        ret = waitFence(c, badRings[i], 1, 0);
        check(ret == kIOReturnBadArgument, "wait ring", ret);
    }
    const size_t badBytes[] = {1, 2, 3, 5, 4095, 4097, 65535, 65540, sizeof(large)};
    for (size_t i = 0; i < sizeof(badBytes) / sizeof(badBytes[0]); ++i) {
        ret = submit(c, 0, large, badBytes[i], &sequence);
        check(ret == kIOReturnBadArgument, "submit size", ret);
    }
    ret = waitFence(c, 0, 0, 0);
    check(ret == kIOReturnBadArgument, "wait 0", ret);
    ret = waitFence(c, 0, 1, 0);
    check(ret == kIOReturnBadArgument, "wait future", ret);
    ret = waitFence(c, 0, UINT64_MAX, 0);
    check(ret == kIOReturnBadArgument, "wait max", ret);
    ret = submit(c, 0, NULL, 0, &sequence);
    check(ret == kIOReturnSuccess && sequence == 1, "submit", ret);
    ret = waitFence(c, 0, sequence, UINT64_MAX);
    check(ret == kIOReturnSuccess, "wait clamp", ret);
    ret = waitFence(c, 0, sequence + 1, 1000);
    check(ret == kIOReturnBadArgument, "wait beyond", ret);

    // 다른 연결의 핸들과 순번은 통하지 않는다
    io_connect_t other = IO_OBJECT_NULL;
    ret = openService(&other);
    check(ret == kIOReturnSuccess, "second open", ret);
    ret = openContext(other);
    check(ret == kIOReturnSuccess, "second context", ret);
    ret = allocBlob(c, 1, kPage, 0, &handle);
    check(ret == kIOReturnSuccess, "alloc", ret);
    ret = mapBlob(other, handle, map);
    check(ret == kIOReturnBadArgument, "other map", ret);
    ret = freeBlob(other, handle);
    check(ret == kIOReturnBadArgument, "other free", ret);
    ret = waitFence(other, 0, 1, 0);
    check(ret == kIOReturnBadArgument, "other wait", ret);
    IOServiceClose(other);
    ret = freeBlob(c, handle);
    check(ret == kIOReturnSuccess, "free", ret);
    // 쓰지 않는 IOKit 기능
    mach_vm_address_t address = 0;
    mach_vm_size_t size = 0;
    ret = IOConnectMapMemory64(c, 0, mach_task_self(), &address, &size, kIOMapAnywhere);
    check(ret != kIOReturnSuccess,
          "map memory", ret);
    return 0;
}

static int runSpeed(io_connect_t c)
{
    uint64_t handle = 0;
    uint64_t map[3] = {0};
    IOReturn ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    ret = allocBlob(c, kVVRenderBlobMappable, kTestBytes, 0, &handle);
    check(ret == kIOReturnSuccess, "alloc", ret);
    ret = mapBlob(c, handle, map);
    check(ret == kIOReturnSuccess, "map", ret);
    if (gFailures != 0) {
        return 1;
    }
    uint8_t *local = NULL;
    if (posix_memalign((void **)&local, 64, kTestBytes) != 0) {
        return 1;
    }
    memset(local, 0x5a, kTestBytes);
    volatile uint32_t *words = (volatile uint32_t *)map[0];
    double t = seconds();
    for (uint32_t w = 0; w < kTestBytes / 4; ++w) {
        words[w] = w;
    }
    _mm_sfence();
    const double wordWrite = seconds() - t;
    t = seconds();
    memcpy((void *)map[0], local, kTestBytes);
    _mm_sfence();
    const double copyWrite = seconds() - t;
    t = seconds();
    uint32_t sum = 0;
    for (uint32_t w = 0; w < kTestBytes / 4; ++w) {
        sum += words[w];
    }
    const double wordRead = seconds() - t;
    t = seconds();
    memcpy(local, (void *)map[0], kTestBytes);
    const double copyRead = seconds() - t;
    t = seconds();
    for (size_t i = 0; i < kTestBytes; i += 16) {
        _mm_store_si128((__m128i *)(local + i), _mm_stream_load_si128((__m128i *)(map[0] + i)));
    }
    const double streamRead = seconds() - t;
    printf("cache=%llu us-per-MiB word-write=%.0f memcpy-write=%.0f word-read=%.0f memcpy-read=%.0f stream-read=%.0f "
           "(sum %u)\n",
           map[2], wordWrite * 1e6, copyWrite * 1e6, wordRead * 1e6, copyRead * 1e6, streamRead * 1e6, sum);
    free(local);
    return 0;
}

static int runLimits(io_connect_t c)
{
    VVRenderDeviceInfo info;
    IOReturn ret = queryDevice(c, &info);
    check(ret == kIOReturnSuccess, "query", ret);
    ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    // 창의 몫: 한 번에 넘는 크기, 나눠서 넘는 크기
    uint64_t handle = 0;
    uint64_t map[3] = {0};
    ret = allocBlob(c, 1, info.maxMappedBytes + kPage, 0, &handle);
    check(ret == kIOReturnSuccess, "big alloc", ret);
    ret = mapBlob(c, handle, map);
    check(ret == kIOReturnNoSpace, "big map", ret);
    ret = freeBlob(c, handle);
    check(ret == kIOReturnSuccess, "big free", ret);
    const uint64_t part = info.maxMappedBytes / 4;
    uint64_t parts[5] = {0};
    for (int i = 0; i < 5; ++i) {
        ret = allocBlob(c, 1, part, 0, &parts[i]);
        check(ret == kIOReturnSuccess, "part alloc", ret);
        ret = mapBlob(c, parts[i], map);
        check(ret == (i < 4 ? kIOReturnSuccess : kIOReturnNoSpace), "part map", ret);
    }
    for (int i = 0; i < 5; ++i) {
        ret = freeBlob(c, parts[i]);
        check(ret == kIOReturnSuccess, "part free", ret);
    }
    // blob 수
    uint32_t made = 0;
    while (made < info.maxBlobs + 8 && (ret = allocBlob(c, kVVRenderBlobMappable, kPage, 0, &handle)) == kIOReturnSuccess) {
        ++made;
    }
    check(made == info.maxBlobs && ret == kIOReturnNoResources, "blob count", ret);
    // 연결 수
    io_connect_t extra[64];
    int opened = 0;
    for (; opened < 64; ++opened) {
        if (openService(&extra[opened]) != kIOReturnSuccess) {
            break;
        }
        if ((ret = openContext(extra[opened])) != kIOReturnSuccess) {
            IOServiceClose(extra[opened]);
            break;
        }
    }
    printf("contexts=%d (with this one %d) blobs=%u\n", opened, opened + 1, made);
    check(opened + 1 == 16 && ret == kIOReturnNoResources, "context count", ret);
    while (opened > 0) {
        IOServiceClose(extra[--opened]);
    }
    return 0;
}

static int runFork(io_connect_t c)
{
    uint64_t handle = 0;
    uint64_t map[3] = {0};
    uint64_t sequence = 0;
    IOReturn ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    ret = allocBlob(c, 1, kPage, 0, &handle);
    check(ret == kIOReturnSuccess, "alloc", ret);
    ret = mapBlob(c, handle, map);
    check(ret == kIOReturnSuccess, "map", ret);
    if (gFailures != 0) {
        return 1;
    }
    *(volatile uint32_t *)map[0] = 0x12345678;
    _mm_mfence();
    fflush(stdout);
    const pid_t child = fork();
    if (child == 0) {
        // 물려받았으면 값이 보이고, 아니면 SIGSEGV로 끝난다
        const uint32_t value = *(volatile uint32_t *)map[0];
        _exit(value == 0x12345678 ? 10 : 11);
    }
    int status = 0;
    waitpid(child, &status, 0);
    if (WIFSIGNALED(status)) {
        printf("child: signal %d (mapping not inherited)\n", WTERMSIG(status));
    } else {
        printf("child: exit %d (mapping inherited)\n", WEXITSTATUS(status));
    }
    check(WIFSIGNALED(status), "fork inherits mapping", (IOReturn)status);
    check(*(volatile uint32_t *)map[0] == 0x12345678, "parent mapping", 0);
    ret = submit(c, 0, NULL, 0, &sequence);
    check(ret == kIOReturnSuccess, "submit after fork", ret);
    ret = waitFence(c, 0, sequence, 1000);
    check(ret == kIOReturnSuccess, "wait after fork", ret);
    return 0;
}

static int runHold(io_connect_t c)
{
    uint64_t sequence = 0;
    IOReturn ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    for (int i = 0; i < 8; ++i) {
        uint64_t handle = 0;
        uint64_t map[3] = {0};
        ret = allocBlob(c, 1, kTestBytes, 0, &handle);
        check(ret == kIOReturnSuccess, "alloc", ret);
        ret = mapBlob(c, handle, map);
        check(ret == kIOReturnSuccess, "map", ret);
    }
    for (int i = 0; i < 8; ++i) {
        ret = submit(c, 0, NULL, 0, &sequence);
        check(ret == kIOReturnSuccess, "submit", ret);
    }
    printf("holding pid=%d failures=%d\n", getpid(), gFailures);
    fflush(stdout);
    for (;;) {
        pause();
    }
}

// 무작위 입력. 장치가 해석할 명령 본문은 보내지 않는다(비어 있거나 크기가 잘못된 제출만).
typedef struct FuzzArgs {
    io_connect_t connection;
    uint32_t seed;
    long count;
    unsigned long accepted;
} FuzzArgs;

static uint32_t nextRandom(uint32_t *state)
{
    *state ^= *state << 13;
    *state ^= *state >> 17;
    *state ^= *state << 5;
    return *state;
}

static uint64_t randomScalar(uint32_t *state, const uint64_t *recent)
{
    switch (nextRandom(state) % 8) {
    case 0: return 0;
    case 1: return nextRandom(state) % 8;
    case 2: return (uint64_t)nextRandom(state) << 32 | nextRandom(state);
    case 3: return UINT64_MAX - nextRandom(state) % 4096;
    case 4: return (uint64_t)kPage * (nextRandom(state) % 64);
    case 5: return 1ull << (nextRandom(state) % 64);
    default: return recent[nextRandom(state) % 16];  // 유효했던 값을 섞어 깊은 경로까지 들어가게 한다
    }
}

static void *fuzzThread(void *argument)
{
    FuzzArgs *args = argument;
    uint32_t state = args->seed;
    uint64_t recent[16] = {1, 2, 4, kPage, 1, 0};
    static const uint8_t zeros[8192];
    for (long i = 0; i < args->count; ++i) {
        const uint32_t selector = nextRandom(&state) % (kVVRenderSelectorCount + 2);
        uint64_t in[16];
        uint64_t out[16] = {0};
        uint8_t structOut[4096];
        static const uint32_t expectedIn[] = {0, 2, 1, 4, 1, 1, 1, 3};
        static const uint32_t expectedOut[] = {0, 0, 0, 2, 3, 0, 1, 0};
        const int shaped = selector < kVVRenderSelectorCount && nextRandom(&state) % 8 != 0;
        uint32_t inCount = shaped ? expectedIn[selector] : nextRandom(&state) % 17;
        uint32_t outCount = shaped ? expectedOut[selector] : nextRandom(&state) % 17;
        for (uint32_t s = 0; s < inCount; ++s) {
            in[s] = randomScalar(&state, recent);
        }
        if (shaped && selector == kVVRenderAllocBlob && nextRandom(&state) % 2 == 0) {
            in[0] = kVVRenderBlobHost3d;
            in[1] = kVVRenderBlobMappable;
            in[2] = kPage * (1 + nextRandom(&state) % 16);
            in[3] = 0;
        }
        if (shaped && (selector == kVVRenderSubmit || selector == kVVRenderWait) && in[0] < 64) {
            in[0] = 0;  // 큐가 묶이지 않은 ring에 제출하면 호스트가 그 컨텍스트를 끝내 버린다(timeout 시험에서 따로 본다)
        }
        if (shaped && selector == kVVRenderWait) {
            in[2] = nextRandom(&state) % 20;
        }
        size_t structIn = 0;
        if (selector == kVVRenderSubmit && nextRandom(&state) % 2 == 0) {
            structIn = 1 + 4 * (nextRandom(&state) % 2000);  // 4의 배수가 아니라 항상 거절된다
        } else if (!shaped) {
            structIn = nextRandom(&state) % sizeof(zeros) | 1;
        }
        size_t structOutSize = selector == kVVRenderQueryDevice && shaped ? sizeof(VVRenderDeviceInfo)
                               : selector == kVVRenderReadCapset          ? nextRandom(&state) % sizeof(structOut)
                               : shaped                                   ? 0
                                                                          : nextRandom(&state) % sizeof(structOut);
        const IOReturn ret = IOConnectCallMethod(args->connection, selector, in, inCount, structIn != 0 ? zeros : NULL,
                                                 structIn, out, &outCount, structOutSize != 0 ? structOut : NULL,
                                                 &structOutSize);
        if (ret == kIOReturnSuccess) {
            ++args->accepted;
            for (uint32_t o = 0; o < outCount; ++o) {
                recent[nextRandom(&state) % 16] = out[o];
            }
        }
    }
    return NULL;
}

static int runFuzz(io_connect_t c, long count, uint32_t seed)
{
    enum { kThreads = 4 };
    pthread_t threads[kThreads];
    FuzzArgs args[kThreads];
    printf("seed=%u\n", seed);
    fflush(stdout);
    const IOReturn opened = openContext(c);
    check(opened == kIOReturnSuccess, "context", opened);
    for (int i = 0; i < kThreads; ++i) {
        args[i] = (FuzzArgs){c, (seed + 1) * 2654435761u + (uint32_t)i * 40503u + 1, count / kThreads, 0};
        pthread_create(&threads[i], NULL, fuzzThread, &args[i]);
    }
    unsigned long accepted = 0;
    for (int i = 0; i < kThreads; ++i) {
        pthread_join(threads[i], NULL);
        accepted += args[i].accepted;
    }
    // 무작위 호출 뒤에도 새 연결은 정상이어야 한다
    runBasic(2);
    printf("calls=%ld accepted=%lu\n", count / kThreads * kThreads, accepted);
    return 0;
}

static int runKill(long count)
{
    for (long i = 0; i < count; ++i) {
        fflush(stdout);
        const pid_t child = fork();
        if (child == 0) {
            runBasic(1000000);
            _exit(gFailures != 0 ? 1 : 0);
        }
        usleep((useconds_t)(1000 + (unsigned)rand() % 200000));
        kill(child, SIGKILL);
        int status = 0;
        waitpid(child, &status, 0);
        check(WIFSIGNALED(status) && WTERMSIG(status) == SIGKILL, "child state", (IOReturn)status);
    }
    sleep(1);
    runBasic(2);
    return 0;
}

static sigjmp_buf gFault;

static void onFault(int signalNumber)
{
    siglongjmp(gFault, signalNumber);
}

static int runSurvive(void)
{
    signal(SIGSEGV, onFault);
    signal(SIGBUS, onFault);
    io_connect_t c = IO_OBJECT_NULL;
    IOReturn ret = openService(&c);
    check(ret == kIOReturnSuccess, "open", ret);
    ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    uint64_t handle = 0;
    uint64_t map[3] = {0};
    ret = allocBlob(c, kVVRenderBlobMappable, kTestBytes, 0, &handle);
    check(ret == kIOReturnSuccess, "alloc", ret);
    ret = mapBlob(c, handle, map);
    check(ret == kIOReturnSuccess, "map", ret);
    if (gFailures != 0) {
        return 1;
    }
    printf("ready pid=%d: run 'vvctl reset 1' or 'vvctl reset 2' within 60 s\n", getpid());
    fflush(stdout);
    const double started = seconds();
    volatile unsigned long rounds = 0;
    const int fault = sigsetjmp(gFault, 1);
    if (fault == 0) {
        while (seconds() - started < 60) {
            volatile uint32_t *memory = (volatile uint32_t *)map[0];
            for (uint32_t w = 0; w < 1024; ++w) {
                memory[w] = w;
            }
            uint64_t sequence = 0;
            ret = submit(c, 0, NULL, 0, &sequence);
            if (ret != kIOReturnSuccess) {
                break;
            }
            // 외부 reset은 드라이버가 알아채기까지 몇 초 걸린다. 그동안은 시간 초과가 정상이다.
            for (int tries = 0; tries < 8; ++tries) {
                ret = waitFence(c, 0, sequence, 1000);
                if (ret != kIOReturnTimeout) {
                    break;
                }
            }
            if (ret != kIOReturnSuccess) {
                break;
            }
            ++rounds;
        }
        printf("stopped after %lu rounds: ret=0x%x\n", rounds, ret);
        check(ret == kIOReturnAborted || ret == kIOReturnNotReady, "lost context reported", ret);
    } else {
        printf("stopped after %lu rounds: signal %d (mapping revoked)\n", rounds, fault);
    }
    // 잃은 컨텍스트의 호출은 모두 오류여야 하고, 닫고 나면 새 연결이 동작해야 한다
    uint64_t ignored = 0;
    sleep(4);
    ret = submit(c, 0, NULL, 0, &ignored);
    check(ret == kIOReturnAborted, "submit on lost context", ret);
    ret = allocBlob(c, kVVRenderBlobMappable, kPage, 0, &ignored);
    check(ret == kIOReturnAborted, "alloc on lost context", ret);
    ret = mapBlob(c, handle, map);
    check(ret != kIOReturnSuccess, "map on lost context", ret);
    ret = freeBlob(c, handle);
    check(ret == kIOReturnSuccess, "free on lost context", ret);
    IOServiceClose(c);
    runBasic(3);
    return 0;
}

static int runGarbage(io_connect_t c)
{
    uint32_t words[256];
    uint64_t sequence = 0;
    for (uint32_t i = 0; i < 256; ++i) {
        words[i] = 0xdeadbeefu + i;
    }
    IOReturn ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    ret = submit(c, 0, words, sizeof(words), &sequence);
    printf("submit ret=0x%x\n", ret);
    const IOReturn waited = waitFence(c, 0, sequence, 1000);
    printf("wait ret=0x%x (0 = fence signaled, 0x%x = timeout)\n", waited, kIOReturnTimeout);
    runBasic(3);
    return 0;
}

static int runTimeout(io_connect_t c)
{
    // 큐가 묶이지 않은 ring 1에 제출하면 virglrenderer의 작업 프로세스가 끝나고, 프록시는 10 ms 확인을 100번 한 뒤
    // (약 1초) fence를 성공으로 돌려준다. 따라서 그 전에 시간 초과와 강제 종료를 확인해야 한다.
    uint64_t sequence = 0;
    IOReturn ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    ret = submit(c, 1, NULL, 0, &sequence);
    check(ret == kIOReturnSuccess, "submit", ret);
    const double started = seconds();
    ret = waitFence(c, 1, sequence, 500);
    const double waited = seconds() - started;
    printf("wait 500 ms: ret=0x%x after %.0f ms\n", ret, waited * 1000);
    check(ret == kIOReturnTimeout && waited > 0.4 && waited < 2.0, "wait times out", ret);
    fflush(stdout);
    int ready[2] = {-1, -1};
    if (pipe(ready) != 0) {
        check(0, "pipe", kIOReturnError);
        return 1;
    }
    const pid_t child = fork();
    if (child == 0) {
        io_connect_t own = IO_OBJECT_NULL;
        uint64_t pending = 0;
        if (openService(&own) != kIOReturnSuccess || openContext(own) != kIOReturnSuccess ||
            submit(own, 1, NULL, 0, &pending) != kIOReturnSuccess) {
            _exit(1);
        }
        // 아직 끝나지 않았음을 확인한 뒤에만 부모에게 알린다. 끝난 fence면 대기 중 종료를 시험한 것이 아니다.
        if (waitFence(own, 1, pending, 100) != kIOReturnTimeout || write(ready[1], "r", 1) != 1) {
            _exit(2);
        }
        for (;;) {
            waitFence(own, 1, pending, 1000);
        }
    }
    close(ready[1]);
    char byte = 0;
    const ssize_t got = read(ready[0], &byte, 1);
    close(ready[0]);
    check(got == 1, "child is waiting on a pending fence", kIOReturnError);
    usleep(100000);  // 자식이 1000 ms 대기에 들어가 있을 시간. fence가 풀리는 약 1초보다 짧아야 한다
    const double killed = seconds();
    kill(child, SIGKILL);
    int status = 0;
    waitpid(child, &status, 0);
    const double ended = seconds() - killed;
    printf("kill -9 while waiting: ended after %.0f ms\n", ended * 1000);
    // 컨텍스트를 닫으며 남은 제출을 최대 3초 기다린다
    check(WIFSIGNALED(status) && ended < 10.0, "killed while waiting", (IOReturn)status);
    sleep(2);
    ret = waitFence(c, 1, sequence, 1000);
    printf("same fence 2 s later: ret=0x%x (0 = host released it)\n", ret);
    runBasic(2);
    return 0;
}

static int runDead(io_connect_t c)
{
    // 큐가 묶이지 않은 ring에 제출하면 호스트의 작업 프로세스가 끝난다(runTimeout 참고).
    // 백엔드는 그 뒤 CPU ring이 대답하지 않는 것으로 죽음을 알아낸다. 그 가정을 확인한다.
    enum { kAnswerMs = 3000 };
    uint64_t sequence = 0;
    IOReturn ret = openContext(c);
    check(ret == kIOReturnSuccess, "context", ret);
    ret = submit(c, 0, NULL, 0, &sequence);
    check(ret == kIOReturnSuccess, "cpu submit", ret);
    double started = seconds();
    ret = waitFence(c, 0, sequence, 1000);
    printf("cpu ring while alive: ret=0x%x after %.0f ms\n", ret, (seconds() - started) * 1000);
    check(ret == kIOReturnSuccess, "cpu ring answers", ret);
    ret = submit(c, 1, NULL, 0, &sequence);
    check(ret == kIOReturnSuccess, "submit", ret);
    started = seconds();
    do {
        ret = waitFence(c, 1, sequence, 100);
    } while (ret == kIOReturnTimeout && seconds() - started < 10);
    printf("ring 1 fence: ret=0x%x after %.0f ms\n", ret, (seconds() - started) * 1000);
    ret = submit(c, 0, NULL, 0, &sequence);
    printf("cpu submit after death: ret=0x%x\n", ret);
    if (ret == kIOReturnSuccess) {
        started = seconds();
        do {
            ret = waitFence(c, 0, sequence, 100);
        } while (ret == kIOReturnTimeout && (seconds() - started) * 1000 < kAnswerMs);
        printf("cpu ring after death: ret=0x%x after %.0f ms\n", ret, (seconds() - started) * 1000);
        check(ret == kIOReturnTimeout, "dead worker does not answer", ret);
    }
    runBasic(2);
    return 0;
}

int main(int argc, char **argv)
{
    const char *command = argc > 1 ? argv[1] : "";
    const long count = argc > 2 ? strtol(argv[2], NULL, 10) : 10;
    if (strcmp(command, "basic") == 0 && count > 0) {
        runBasic(count);
    } else if (strcmp(command, "kill") == 0) {
        runKill(argc > 2 ? count : 50);
    } else if (strcmp(command, "survive") == 0) {
        runSurvive();
    } else {
        io_connect_t c = IO_OBJECT_NULL;
        const IOReturn ret = openService(&c);
        if (ret != kIOReturnSuccess) {
            printf("open failed 0x%x%s\n", ret, ret == kIOReturnNotFound ? " (service not found)" : "");
            return 3;
        }
        if (strcmp(command, "info") == 0) {
            check(runInfo(c) == 0, "info", 0);
        } else if (strcmp(command, "bounds") == 0) {
            runBounds(c);
        } else if (strcmp(command, "speed") == 0) {
            runSpeed(c);
        } else if (strcmp(command, "limits") == 0) {
            runLimits(c);
        } else if (strcmp(command, "fork") == 0) {
            runFork(c);
        } else if (strcmp(command, "fuzz") == 0) {
            runFuzz(c, argc > 2 ? count : 10000, argc > 3 ? (uint32_t)strtoul(argv[3], NULL, 10) : (uint32_t)time(NULL));
        } else if (strcmp(command, "timeout") == 0) {
            runTimeout(c);
        } else if (strcmp(command, "dead") == 0) {
            runDead(c);
        } else if (strcmp(command, "garbage") == 0) {
            runGarbage(c);
        } else if (strcmp(command, "hold") == 0) {
            runHold(c);
        } else {
            fprintf(stderr, "usage: vvrender info|basic [count]|bounds|speed|limits|fork|fuzz [count] [seed]|kill [count]|survive|garbage|timeout|dead|hold\n");
            IOServiceClose(c);
            return 2;
        }
        IOServiceClose(c);
    }
    printf("%s: checks=%d failures=%d\n", command, gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
