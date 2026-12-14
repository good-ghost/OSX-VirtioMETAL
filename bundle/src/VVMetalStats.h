// 번들의 Metal 상태 카운터와 로그 요약 (WI-11.008, REQ-103).
//
// 카운터는 이 프로세스 하나의 값이다. 허용된 프로세스에서 장치를 처음 만들 때 요약 기록을 시작하고(VVMetalStatsStart),
// 값이 바뀌었으면 일정 간격마다, 그리고 장치 해제·프로세스 종료 때 os_log(category "stats")에 한 줄로 남긴다.
// scripts/metal-stats.sh가 이 줄을 프로세스별로 모아 커널 값과 함께 보여 준다. 허용되지 않은 프로세스에서는 아무것도 하지 않는다.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, VVMetalCounter) {
    VVMetalCounterDevicesCreated,
    VVMetalCounterDeviceFailures,
    VVMetalCounterBuffersCreated,
    VVMetalCounterBufferFailures,
    VVMetalCounterPipelinesCreated,  // WI-11.007에서 센다
    VVMetalCounterPipelineFailures,  // WI-11.007에서 센다
    VVMetalCounterCommandBuffersSubmitted,
    VVMetalCounterCommandBuffersCompleted,
    VVMetalCounterCommandBufferErrors,
    VVMetalCounterCount,
};

void VVMetalCount(VVMetalCounter counter);
uint64_t VVMetalCounterValue(VVMetalCounter counter);

// 장치를 처음 만든 뒤 부른다. 주기 요약과 종료 요약을 한 번만 설정한다.
void VVMetalStatsStart(void);

// 지금 값을 요약 한 줄로 로그에 남긴다(reason: periodic, device-released, exit 등).
void VVMetalStatsLog(const char *reason);

// 성능 측정(WI-19.003, WI-26.003부터 release에서도 켤 수 있음). 켜져 있을 때만 요약 줄 뒤에 "timing" 줄로 남는다. 시간은 ns.
// 켜는 법: 환경 변수 VVMETAL_MEASURE=1, 또는 문 파일 /private/var/tmp/vvmetal-measure(WindowServer처럼 환경 변수를 줄 수
// 없는 프로세스용, 재부팅 뒤에도 남음). 프로세스 시작 뒤 처음 물을 때 한 번 정한다. 꺼져 있으면 시각을 읽지 않고 세지 않는다.
BOOL VVMetalMeasuring(void);
typedef NS_ENUM(NSUInteger, VVMetalMeasure) {
    VVMetalMeasureSurfaceUpload,    // IOSurface → 임시 버퍼 CPU 복사(인코딩 때, 잠금 포함)
    VVMetalMeasureSurfaceDownload,  // 임시 버퍼 → IOSurface CPU 복사(완료 때, 잠금 포함)
    VVMetalMeasureGPU,              // vkQueueSubmit → 완료 통지
    VVMetalMeasureCompletionGap,    // 앞 완료 통지와의 간격
    VVMetalMeasureUserMemoryCopy,   // NoCopy 흉내: 사용자 메모리 → 버퍼 복사(WI-20.003)
    // 구간 나누기(WI-26.004)
    VVMetalMeasureCommit,   // -commit 호출 전체(vkEndCommandBuffer, 순서대로 제출까지)
    VVMetalMeasureSubmit,   // vkQueueSubmit 호출
    VVMetalMeasureService,  // 완료 - max(제출, 앞 완료): 앞 제출을 기다린 시간을 뺀 처리 시간
    VVMetalMeasureDeliver,  // 완료 통지 → 처리기 큐에서 완료 처리(되돌리기·처리기 포함)가 끝날 때까지
    VVMetalMeasureDepth,    // 제출할 때 완료를 기다리는 앞 제출 수. 값 1개를 1 ms로 넣어 같은 구간 분포를 쓴다
    VVMetalMeasureFreeBuffer,  // 버퍼 해제(매핑 해제·vkDestroyBuffer·vkFreeMemory). 바이트는 버퍼 길이
    VVMetalMeasureFreeImage,   // 이미지 해제(vkDestroyImage·vkFreeMemory)
    VVMetalMeasureCount,
};
// 측정이 꺼져 있으면 0을 돌려준다.
uint64_t VVMetalMeasureNow(void);
// 측정이 꺼져 있거나 started가 0이면 아무것도 하지 않는다.
void VVMetalMeasureAdd(VVMetalMeasure measure, uint64_t nanoseconds, uint64_t bytes);
// IOSurface 연결 횟수(WI-19.003·WI-20.001). 측정이 켜져 있을 때만 센다.
typedef NS_ENUM(NSUInteger, VVMetalSurfaceEvent) {
    // 같은 IOSurface의 앞 결과(쓰기 기록)가 아직 되돌려지지 않았는데 IOSurface 메모리에서 올림. 올린 내용에는 앞 결과가 없다.
    // WI-20.001 뒤에는 같은 IOSurface를 감싼 이미지가 따로 있을 때만 생긴다.
    VVMetalSurfaceStaleUpload,
    // 같은 이미지의 앞 결과가 남아 있어 올리지 않고 이미지를 그대로 씀(WI-20.001)
    VVMetalSurfaceSkippedUpload,
    // 새 IOSurface 텍스처가 이미 있는 이미지를 나눠 씀(WI-20.001)
    VVMetalSurfaceSharedImage,
    // 같은 IOSurface의 이미지가 있지만 맞지 않아 따로 만듦(WI-20.001)
    VVMetalSurfaceSeparateImage,
    // 버퍼 메모리 재사용(WI-26.004): 풀의 메모리로 버퍼를 만듦 / 해제한 버퍼의 메모리를 풀에 넣음
    VVMetalBufferMemoryReused,
    VVMetalBufferMemoryPooled,
    // IOSurface seed가 이미지와 맞춘 뒤 그대로라 올리기를 건너뜀(WI-26.005)
    VVMetalSurfaceUnchangedUpload,
    VVMetalSurfaceEventCount,
};
void VVMetalCountSurfaceEvent(VVMetalSurfaceEvent event);

// 같은 프로세스 안에서 값을 읽는다(시험용). 키는 로그 줄의 이름과 같다.
NSDictionary<NSString *, NSNumber *> *VVMetalCopyStatistics(void);

NS_ASSUME_NONNULL_END
