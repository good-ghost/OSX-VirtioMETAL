// vkbackend: 번들 파일을 직접 불러 Vulkan 백엔드(VVMetalVulkan)를 만들고 해제하기를 반복한다 (WI-11.003).
// /Library/GPUBundles에 설치하지 않고 빌드 결과(build/VirtioMetal.bundle)로 시험할 수 있다. Metal 장치는 만들지 않는다.
// 사용: vkbackend <VirtioMetal.bundle 경로> [반복 횟수]   (기본 1회)
// 출력: 회차별 성공 여부, 첫 회의 물리 장치 이름과 한계값, 전체 소요 시간. 커널 쪽 자원 수는 tests/metal/p10-state.sh로 전후를 비교한다.
// 종료 코드: 0 = 모든 회차 성공, 1 = 실패 회차 있음, 2 = 사용법 오류·번들 로드 실패.
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>

#import "../../bundle/src/VVMetalVulkan.h"

static const long kMaxIterations = 1000;

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2 || argc > 3) {
            fprintf(stderr, "사용: vkbackend <VirtioMetal.bundle 경로> [반복 횟수]\n");
            return 2;
        }
        const long iterations = argc == 3 ? strtol(argv[2], NULL, 10) : 1;
        if (iterations < 1 || iterations > kMaxIterations) {
            fprintf(stderr, "반복 횟수는 1~%ld입니다\n", kMaxIterations);
            return 2;
        }
        NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])];
        NSError *error = nil;
        if (bundle == nil || ![bundle loadAndReturnError:&error]) {
            fprintf(stderr, "번들 로드 실패: %s\n", error.localizedDescription.UTF8String);
            return 2;
        }
        Class backendClass = NSClassFromString(@"VVMetalVulkan");
        if (backendClass == Nil) {
            fprintf(stderr, "VVMetalVulkan 클래스가 없습니다\n");
            return 2;
        }
        long failures = 0;
        const NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        for (long i = 0; i < iterations; i++) {
            @autoreleasepool {
                VVMetalVulkan *backend = [backendClass backendForBundle:bundle];
                if (backend == nil) {
                    failures++;
                    printf("iteration %ld: failed\n", i);
                    continue;
                }
                if (i == 0) {
                    const VVMetalVulkanLimits l = backend.limits;
                    printf("device=\"%s\" queueFamily=%u\n", backend.physicalDeviceName.UTF8String, backend.queueFamilyIndex);
                    printf("limits threads=%u (%ux%ux%u) threadgroupMemory=%u computeBuffers=%u constantAlign=%u "
                           "maxBufferLength=%llu deviceLocal=%llu hostVisibleOnly=%llu\n",
                           l.maxTotalThreadsPerThreadgroup, l.maxThreadsPerThreadgroup[0], l.maxThreadsPerThreadgroup[1],
                           l.maxThreadsPerThreadgroup[2], l.maxThreadgroupMemory, l.maxComputeBuffers,
                           l.minConstantBufferAlignment, l.maxBufferLength, l.deviceLocalMemorySize,
                           l.hostVisibleOnlyMemorySize);
                }
            }
        }
        printf("iterations=%ld failures=%ld seconds=%.2f\n", iterations, failures,
               NSProcessInfo.processInfo.systemUptime - start);
        return failures == 0 ? 0 : 1;
    }
}
