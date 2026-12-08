// Vulkan 큐 제출과 완료 추적 (WI-11.005, REQ-096, METAL-DESIGN §3.3).
#import <Foundation/Foundation.h>

#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

// 제출 하나가 끝났을 때 부른다. result는 VK_SUCCESS 또는 실패 원인(VK_ERROR_DEVICE_LOST 등)이다.
typedef void (^VVMetalCompletion)(VkResult result);

// 장치 하나의 VkQueue에 제출하고 완료를 순서대로 알린다.
// - VkQueue는 외부 동기화가 필요하므로 모든 제출을 한 잠금 아래에서 한다(여러 MTLCommandQueue가 같은 VkQueue를 씀).
// - 제출마다 timeline semaphore 값을 하나씩 올려 신호하고, 완료 스레드 하나가 앞에서부터 기다려 완료를 부른다.
// - 장치 손실이 한 번 나면 이후 제출은 바로 VK_ERROR_DEVICE_LOST로 끝난다(REQ-096·102).
@interface VVMetalSubmitter : NSObject

+ (nullable instancetype)submitterWithVulkan:(VVMetalVulkan *)vulkan;

- (instancetype)init NS_UNAVAILABLE;

// commandBuffer를 제출하고 완료 때 completion을 완료 스레드에서 부른다. 제출이 실패하면 completion을 바로 부른다.
// commandBuffer가 VK_NULL_HANDLE이면 기록한 명령 없이 semaphore 신호만 제출한다.
- (void)submit:(nullable VkCommandBuffer)commandBuffer completion:(VVMetalCompletion)completion;

// 완료 스레드를 멈추고 남은 제출을 끝낸다. 장치가 사라질 때 부른다.
- (void)shutdown;

@property(nonatomic, readonly) BOOL deviceLost;
// 명령 버퍼가 Vulkan 기록을 만들 때 쓴다(WI-11.006).
@property(nonatomic, readonly) VVMetalVulkan *vulkan;

@end

NS_ASSUME_NONNULL_END
