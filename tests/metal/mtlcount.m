// mtlcount: 이 프로세스에서 Metal 장치 수와 VirtioMetal 번들 로드 여부를 출력한다 (WI-11.001, AC-15 준비).
// 장치가 있으면 기능 조회 결과를 장치마다 "  query" 줄로 덧붙인다(WI-11.002, REQ-093).
// 허용 여부(VVMETAL_ENABLE)는 실행하는 쪽이 환경 변수로 정한다. 출력은 한 줄이고 비교하기 쉽게 key=value로 쓴다.
// 종료 코드: 0 = 실행됨(장치 수와 무관), 2 = 사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>

// 번들 실행 파일 경로의 끝부분. 설치 위치(/Library/GPUBundles)와 무관하게 이름으로 찾는다.
static const char *const kBundleImageSuffix = "/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";

static const char *loadedBundleImage(void)
{
    const size_t suffixLength = strlen(kBundleImageSuffix);
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        size_t length = name != NULL ? strlen(name) : 0;
        if (length >= suffixLength && strcmp(name + length - suffixLength, kBundleImageSuffix) == 0) {
            return name;
        }
    }
    return NULL;
}

// 공개 SDK의 GPU family 전체(MTLDevice.h). 이름은 출력용이다.
static const struct {
    const char *name;
    MTLGPUFamily family;
} kFamilies[] = {
    {"Apple1", MTLGPUFamilyApple1}, {"Apple2", MTLGPUFamilyApple2}, {"Apple3", MTLGPUFamilyApple3},
    {"Apple4", MTLGPUFamilyApple4}, {"Apple5", MTLGPUFamilyApple5}, {"Apple6", MTLGPUFamilyApple6},
    {"Apple7", MTLGPUFamilyApple7}, {"Apple8", MTLGPUFamilyApple8}, {"Apple9", MTLGPUFamilyApple9},
    {"Mac2", MTLGPUFamilyMac2},     {"Common1", MTLGPUFamilyCommon1}, {"Common2", MTLGPUFamilyCommon2},
    {"Common3", MTLGPUFamilyCommon3}, {"Metal3", MTLGPUFamilyMetal3},
};

static void printDeviceQueries(id<MTLDevice> device)
{
    unsigned supported = 0;
    printf("  query registryID=0x%llx families=", device.registryID);
    for (size_t i = 0; i < sizeof kFamilies / sizeof kFamilies[0]; i++) {
        if ([device supportsFamily:kFamilies[i].family]) {
            printf("%s%s", supported++ > 0 ? "," : "", kFamilies[i].name);
        }
    }
    const MTLSize threads = device.maxThreadsPerThreadgroup;
    printf("%s lowPower=%d headless=%d removable=%d unifiedMemory=%d location=%lu maxBufferLength=%lu "
           "maxThreadgroupMemoryLength=%lu maxThreadsPerThreadgroup=%lux%lux%lu sampleCount1=%d sampleCount4=%d\n",
           supported == 0 ? "(none)" : "", device.lowPower, device.headless, device.removable, device.hasUnifiedMemory,
           (unsigned long)device.location, (unsigned long)device.maxBufferLength,
           (unsigned long)device.maxThreadgroupMemoryLength, (unsigned long)threads.width, (unsigned long)threads.height,
           (unsigned long)threads.depth, [device supportsTextureSampleCount:1], [device supportsTextureSampleCount:4]);
}

int main(int argc, char **argv)
{
    (void)argv;
    if (argc != 1) {
        fprintf(stderr, "사용: [VVMETAL_ENABLE=1] mtlcount\n");
        return 2;
    }
    @autoreleasepool {
        NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();
        const char *image = loadedBundleImage();
        const char *enable = getenv("VVMETAL_ENABLE");
        printf("enable=%s devices=%lu bundle=%s", enable != NULL ? enable : "(unset)", (unsigned long)devices.count,
               image != NULL ? image : "(not loaded)");
        for (id<MTLDevice> device in devices) {
            printf(" name=\"%s\"", device.name.UTF8String);
        }
        printf("\n");
        // REQ-093: 장치마다 기능 조회 결과를 한 줄로 쓴다(공개 MTLDevice API만 사용).
        for (id<MTLDevice> device in devices) {
            printDeviceQueries(device);
        }
    }
    return 0;
}
