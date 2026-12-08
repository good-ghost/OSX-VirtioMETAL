// Metal 서비스(VVMetalAccelerator)에 무작위 type으로 IOServiceOpen을 반복한다 (WI-10.002, NFR-014·019).
// K2에서는 모든 요청이 거절돼야 한다. 연결이 열리면 실패로 보고 바로 닫는다.
// 사용: uc-fuzz [반복 수(기본 10000)] [시드(기본: 시각)]
// securityID는 호출한 태스크의 것이 쓰이므로 사용자 공간에서 바꿀 수 없다(이 시험의 한계).
#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

enum { kDefaultIterations = 10000 };
// 관찰된 type(0·4·5)과 경계값을 무작위 값과 섞는다.
static const uint32_t kEdgeTypes[] = {0, 1, 4, 5, 15, 16, 0x7fffffffu, 0x80000000u, 0xffffffffu};

static uint32_t nextType(unsigned *state)
{
    const unsigned pick = (unsigned)rand_r(state);
    if (pick % 4 == 0) {
        return kEdgeTypes[pick % (sizeof kEdgeTypes / sizeof kEdgeTypes[0])];
    }
    return ((uint32_t)rand_r(state) << 16) ^ (uint32_t)rand_r(state);
}

int main(int argc, char **argv)
{
    const long iterations = argc > 1 ? strtol(argv[1], NULL, 10) : kDefaultIterations;
    unsigned seed = argc > 2 ? (unsigned)strtoul(argv[2], NULL, 10) : (unsigned)time(NULL);
    if (iterations <= 0) {
        fprintf(stderr, "반복 수가 잘못됐습니다\n");
        return 2;
    }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("VVMetalAccelerator"));
    if (service == IO_OBJECT_NULL) {
        fprintf(stderr, "VVMetalAccelerator 서비스가 없습니다(vvideo_3d=1 vvideo_metal=1 필요)\n");
        return 2;
    }
    printf("seed=%u iterations=%ld\n", seed, iterations);
    struct timespec start, end;
    clock_gettime(CLOCK_MONOTONIC, &start);
    long refused = 0, opened = 0, otherErrors = 0;
    for (long i = 0; i < iterations; i++) {
        io_connect_t connection = IO_OBJECT_NULL;
        const uint32_t type = nextType(&seed);
        const kern_return_t kr = IOServiceOpen(service, mach_task_self(), type, &connection);
        if (kr == KERN_SUCCESS) {
            opened++;
            printf("열림(예상 밖): type=0x%x\n", type);
            IOServiceClose(connection);
        } else if (kr == kIOReturnUnsupported) {
            refused++;
        } else {
            otherErrors++;
            if (otherErrors <= 5) {
                printf("다른 오류: type=0x%x kr=0x%x\n", type, kr);
            }
        }
    }
    clock_gettime(CLOCK_MONOTONIC, &end);
    const double seconds = (double)(end.tv_sec - start.tv_sec) + (double)(end.tv_nsec - start.tv_nsec) / 1e9;
    printf("refused=%ld opened=%ld other-errors=%ld seconds=%.2f\n", refused, opened, otherErrors, seconds);
    IOObjectRelease(service);
    return opened == 0 ? 0 : 1;
}
