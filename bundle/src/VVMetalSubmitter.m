// Vulkan 큐 제출과 완료 추적 (WI-11.005).
//
// 완료 스레드는 가장 오래된 제출의 semaphore 값을 제한 시간 단위로 기다린다. 기다리는 동안 새 제출이 와도 값은 더 크므로
// 순서가 바뀌지 않는다. Venus의 fence 왕복은 중앙값 0.09 ms, 최악 약 12 ms다(docs/VULKAN.md §5).
#import "VVMetalSubmitter.h"

#import "VVMetalPolicy.h"
#import "VVMetalStats.h"

#include <stdlib.h>

// 완료 스레드가 한 번에 기다리는 시간. 종료 요청을 이 간격 안에 알아챈다.
static const uint64_t kWaitSliceNanoseconds = 100ull * 1000 * 1000;

@interface VVMetalPendingSubmission : NSObject
@property(nonatomic) uint64_t value;
@property(nonatomic) uint64_t submittedAt;  // 측정(WI-19.003·WI-26.003). 측정이 꺼져 있으면 0
@property(nonatomic, copy) VVMetalCompletion completion;
@end

@implementation VVMetalPendingSubmission
@end

@implementation VVMetalSubmitter {
    VVMetalVulkan *_vulkan;
    VkSemaphore _timeline;
    uint64_t _lastSubmittedValue;
    NSMutableArray<VVMetalPendingSubmission *> *_pending;
    NSCondition *_condition;  // _pending, _lastSubmittedValue, _deviceLost, _stopping과 VkQueue 제출을 보호한다
    BOOL _deviceLost;
    BOOL _stopping;
    NSThread *_thread;
    PFN_vkQueueSubmit _queueSubmit;
    PFN_vkWaitSemaphores _waitSemaphores;
    PFN_vkGetSemaphoreCounterValue _getCounterValue;
    PFN_vkDestroySemaphore _destroySemaphore;
#ifdef VV_DEBUG
    long _injectLostAfter;  // 시험용: 이 수만큼 완료한 뒤 장치 손실을 흉내 낸다(0이면 끔)
    long _completedCount;
#endif
    uint64_t _lastCompletionAt;  // 측정(WI-19.003·WI-26.003, 완료 스레드에서만 씀)
}

+ (instancetype)submitterWithVulkan:(VVMetalVulkan *)vulkan
{
    VVMetalSubmitter *submitter = [[VVMetalSubmitter alloc] initWithVulkan:vulkan];
    if (submitter == nil) {
        return nil;
    }
    [submitter->_thread start];
    return submitter;
}

- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _vulkan = vulkan;
    _pending = [NSMutableArray array];
    _condition = [[NSCondition alloc] init];
    PFN_vkCreateSemaphore createSemaphore = (PFN_vkCreateSemaphore)[vulkan deviceProcAddr:"vkCreateSemaphore"];
    _destroySemaphore = (PFN_vkDestroySemaphore)[vulkan deviceProcAddr:"vkDestroySemaphore"];
    _queueSubmit = (PFN_vkQueueSubmit)[vulkan deviceProcAddr:"vkQueueSubmit"];
    _waitSemaphores = (PFN_vkWaitSemaphores)[vulkan deviceProcAddr:"vkWaitSemaphores"];
    _getCounterValue = (PFN_vkGetSemaphoreCounterValue)[vulkan deviceProcAddr:"vkGetSemaphoreCounterValue"];
    if (createSemaphore == NULL || _destroySemaphore == NULL || _queueSubmit == NULL || _waitSemaphores == NULL ||
        _getCounterValue == NULL) {
        os_log_error(VVMetalLog(), "submitter: Vulkan functions missing");
        return nil;
    }
    const VkSemaphoreTypeCreateInfo typeInfo = {
        .sType = VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
        .semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE,
        .initialValue = 0,
    };
    const VkSemaphoreCreateInfo info = {.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &typeInfo};
    const VkResult result = createSemaphore(vulkan.device, &info, NULL, &_timeline);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "submitter: vkCreateSemaphore %d", result);
        return nil;
    }
#ifdef VV_DEBUG
    const char *inject = getenv("VVMETAL_TEST_DEVICE_LOST_AFTER");
    _injectLostAfter = inject != NULL ? strtol(inject, NULL, 10) : 0;
#endif
    // 스레드는 self를 강하게 잡는다. -shutdown이 스레드를 끝내야 둘 다 해제된다.
    _thread = [[NSThread alloc] initWithTarget:self selector:@selector(completionLoop) object:nil];
    _thread.name = @"VirtioMetal.completion";
    _thread.qualityOfService = NSQualityOfServiceUserInitiated;
    return self;
}

- (VVMetalVulkan *)vulkan
{
    return _vulkan;
}

- (BOOL)deviceLost
{
    [_condition lock];
    const BOOL lost = _deviceLost;
    [_condition unlock];
    return lost;
}

- (void)submit:(nullable VkCommandBuffer)commandBuffer completion:(VVMetalCompletion)completion
{
    [_condition lock];
    if (_deviceLost || _stopping) {
        [_condition unlock];
        VVMetalCount(VVMetalCounterCommandBufferErrors);
        completion(VK_ERROR_DEVICE_LOST);
        return;
    }
    const uint64_t value = _lastSubmittedValue + 1;
    const VkTimelineSemaphoreSubmitInfo timelineInfo = {
        .sType = VK_STRUCTURE_TYPE_TIMELINE_SEMAPHORE_SUBMIT_INFO,
        .signalSemaphoreValueCount = 1,
        .pSignalSemaphoreValues = &value,
    };
    const VkSubmitInfo submitInfo = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .pNext = &timelineInfo,
        .commandBufferCount = commandBuffer != VK_NULL_HANDLE ? 1 : 0,
        .pCommandBuffers = &commandBuffer,
        .signalSemaphoreCount = 1,
        .pSignalSemaphores = &_timeline,
    };
    const uint64_t submitStarted = VVMetalMeasureNow();
    if (submitStarted != 0) {
        VVMetalMeasureAdd(VVMetalMeasureDepth, (uint64_t)_pending.count * 1000000ull, 0);
    }
    const VkResult result = _queueSubmit(_vulkan.queue, 1, &submitInfo, VK_NULL_HANDLE);
    if (submitStarted != 0) {
        VVMetalMeasureAdd(VVMetalMeasureSubmit, VVMetalMeasureNow() - submitStarted, 0);
    }
    if (result != VK_SUCCESS) {
        if (result == VK_ERROR_DEVICE_LOST) {
            _deviceLost = YES;
            [_vulkan markDeviceLost];
        }
        [_condition unlock];
        os_log_error(VVMetalLog(), "submit: vkQueueSubmit %d", result);
        VVMetalCount(VVMetalCounterCommandBufferErrors);
        completion(result);
        return;
    }
    VVMetalCount(VVMetalCounterCommandBuffersSubmitted);
    _lastSubmittedValue = value;
    VVMetalPendingSubmission *pending = [[VVMetalPendingSubmission alloc] init];
    pending.value = value;
    pending.completion = completion;
    pending.submittedAt = VVMetalMeasureNow();
    [_pending addObject:pending];
    [_condition signal];
    [_condition unlock];
}

// 앞에서부터 끝난 제출을 꺼낸다. lostResult가 VK_SUCCESS가 아니면 남은 제출을 모두 그 결과로 꺼낸다.
- (NSArray<VVMetalPendingSubmission *> *)takeFinishedUpTo:(uint64_t)completedValue
{
    NSMutableArray<VVMetalPendingSubmission *> *finished = [NSMutableArray array];
    while (_pending.count > 0 && _pending[0].value <= completedValue) {
        [finished addObject:_pending[0]];
        [_pending removeObjectAtIndex:0];
    }
    return finished;
}

- (void)completionLoop
{
    const VkDevice device = _vulkan.device;
    for (;;) {
        [_condition lock];
        while (_pending.count == 0 && !_stopping) {
            [_condition wait];
        }
        if (_pending.count == 0 && _stopping) {
            [_condition unlock];
            return;
        }
        const uint64_t target = _pending[0].value;
        [_condition unlock];

        const VkSemaphoreWaitInfo waitInfo = {
            .sType = VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO,
            .semaphoreCount = 1,
            .pSemaphores = &_timeline,
            .pValues = &target,
        };
        VkResult result = _waitSemaphores(device, &waitInfo, kWaitSliceNanoseconds);
        if (result == VK_TIMEOUT) {
            continue;  // 종료 요청과 새 제출을 확인하고 다시 기다린다
        }
        uint64_t completedValue = 0;
        if (result == VK_SUCCESS) {
            result = _getCounterValue(device, _timeline, &completedValue);
        }
#ifdef VV_DEBUG
        if (result == VK_SUCCESS && _injectLostAfter > 0 && _completedCount >= _injectLostAfter) {
            os_log_error(VVMetalLog(), "submitter: test device loss after %ld completions", _completedCount);
            result = VK_ERROR_DEVICE_LOST;
        }
#endif
        NSArray<VVMetalPendingSubmission *> *finished;
        [_condition lock];
        if (result == VK_SUCCESS) {
            finished = [self takeFinishedUpTo:completedValue];
        } else {
            // 장치 손실 등: 남은 제출은 끝나지 않으므로 모두 실패로 알린다.
            _deviceLost = YES;
            [_vulkan markDeviceLost];
            finished = [self takeFinishedUpTo:UINT64_MAX];
        }
        [_condition unlock];
        if (result != VK_SUCCESS) {
            os_log_error(VVMetalLog(), "completion: wait failed %d, %lu submissions failed", result,
                         (unsigned long)finished.count);
        }
        for (VVMetalPendingSubmission *submission in finished) {
            VVMetalCount(result == VK_SUCCESS ? VVMetalCounterCommandBuffersCompleted : VVMetalCounterCommandBufferErrors);
            const uint64_t now = VVMetalMeasureNow();
            if (now != 0 && submission.submittedAt != 0) {
                VVMetalMeasureAdd(VVMetalMeasureGPU, now - submission.submittedAt, 0);
                const uint64_t began = MAX(submission.submittedAt, _lastCompletionAt);
                VVMetalMeasureAdd(VVMetalMeasureService, now - began, 0);
                if (_lastCompletionAt != 0) {
                    VVMetalMeasureAdd(VVMetalMeasureCompletionGap, now - _lastCompletionAt, 0);
                }
                _lastCompletionAt = now;
            }
            submission.completion(result);
#ifdef VV_DEBUG
            _completedCount++;
#endif
        }
    }
}

- (void)shutdown
{
    [_condition lock];
    _stopping = YES;
    [_condition broadcast];
    [_condition unlock];
    // 남은 제출이 끝날 때까지 기다리지 않는다. 완료 스레드가 남은 것을 끝내고 스스로 멈춘다.
}

- (void)dealloc
{
    if (_timeline != VK_NULL_HANDLE && !_vulkan.deviceLost) {
        _destroySemaphore(_vulkan.device, _timeline, NULL);
    }
}

@end
