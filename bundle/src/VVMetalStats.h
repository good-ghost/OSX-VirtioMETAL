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

// 장치를 처음 만든 뒤 부른다. 주기 요약과 종료 요약을 한 번만 설정한다.
void VVMetalStatsStart(void);

// 지금 값을 요약 한 줄로 로그에 남긴다(reason: periodic, device-released, exit 등).
void VVMetalStatsLog(const char *reason);

#ifdef VV_DEBUG
// 잔상·끊김 조사용 측정(WI-19.003, debug 번들만). 요약 줄 뒤에 "timing" 줄로 남는다. 시간은 ns.
typedef NS_ENUM(NSUInteger, VVMetalMeasure) {
    VVMetalMeasureSurfaceUpload,    // IOSurface → 임시 버퍼 CPU 복사(인코딩 때, 잠금 포함)
    VVMetalMeasureSurfaceDownload,  // 임시 버퍼 → IOSurface CPU 복사(완료 때, 잠금 포함)
    VVMetalMeasureGPU,              // vkQueueSubmit → 완료 통지
    VVMetalMeasureCompletionGap,    // 앞 완료 통지와의 간격
    VVMetalMeasureUserMemoryCopy,   // NoCopy 흉내: 사용자 메모리 → 버퍼 복사(WI-20.003)
    VVMetalMeasureCount,
};
uint64_t VVMetalMeasureNow(void);
void VVMetalMeasureAdd(VVMetalMeasure measure, uint64_t nanoseconds, uint64_t bytes);
// IOSurface 연결의 debug 횟수(WI-19.003·WI-20.001).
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
    VVMetalSurfaceEventCount,
};
void VVMetalCountSurfaceEvent(VVMetalSurfaceEvent event);
#endif

// 같은 프로세스 안에서 값을 읽는다(시험용). 키는 로그 줄의 이름과 같다.
NSDictionary<NSString *, NSNumber *> *VVMetalCopyStatistics(void);

NS_ASSUME_NONNULL_END
