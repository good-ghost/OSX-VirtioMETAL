// MTLCommandQueue·MTLCommandBuffer 구현 (WI-11.005, REQ-096).
//
// 인코더를 처음 만들 때 Vulkan 기록(VVMetalRecording)을 시작하고, commit 때 기록을 끝내 제출한다(WI-11.006).
// 기록된 명령이 없는 명령 버퍼는 Vulkan 명령 버퍼 없이 semaphore 신호만 제출한다. 기록은 완료 통지 뒤에 해제한다.
// 인코더: blit(WI-11.006). compute는 WI-11.007.
#import "VVMetalCounters.h"
#import "VVMetalCommandQueue.h"

#import "VVMetalBlitEncoder.h"
#import "VVMetalRenderEncoder.h"
#import "VVMetalComputeEncoder.h"
#import "VVMetalPolicy.h"
#import "VVMetalRecording.h"
#import "VVMetalStats.h"
#import "VVMetalTrace.h"

#include <mach/mach_time.h>

// Metal 문서의 기본값(newCommandQueue).
static const NSUInteger kDefaultMaxCommandBufferCount = 64;

static _Atomic long gLiveCommandBuffers;

long VVMetalLiveCommandBufferCount(void)
{
    return gLiveCommandBuffers;
}

static CFTimeInterval hostSeconds(void)
{
    static mach_timebase_info_data_t timebase;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        mach_timebase_info(&timebase);
    });
    return (CFTimeInterval)mach_absolute_time() * timebase.numer / timebase.denom / 1e9;
}

static NSError *commandBufferError(VkResult result)
{
    const MTLCommandBufferError code =
        result == VK_ERROR_DEVICE_LOST ? MTLCommandBufferErrorDeviceRemoved : MTLCommandBufferErrorInternal;
    NSString *description = [NSString stringWithFormat:@"Virtio GPU command buffer failed (Vulkan result %d)", result];
    return [NSError errorWithDomain:MTLCommandBufferErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey : description, @"VkResult" : @(result)}];
}

// 인코더 사용 오류(빠진 버퍼, 크기 초과, 지원하지 않는 명령 등)로 기록하지 못한 명령 버퍼의 오류(WI-11.007).
static NSError *encodingError(NSString *reason)
{
    NSString *description = [NSString stringWithFormat:@"Virtio GPU command buffer not submitted: %@", reason];
    return [NSError errorWithDomain:MTLCommandBufferErrorDomain
                               code:MTLCommandBufferErrorInvalidResource
                           userInfo:@{NSLocalizedDescriptionKey : description}];
}

// logs가 돌려줄 빈 로그 모음(셰이더 로그 기능은 없음).
@interface VVMetalEmptyLogs : NSObject <MTLLogContainer>
@end

@implementation VVMetalEmptyLogs
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
                                  objects:(id __unsafe_unretained _Nullable[_Nonnull])buffer
                                    count:(NSUInteger)len
{
    return 0;
}
@end

@interface VVMetalCommandQueue ()
- (void)commandBufferEnqueued:(VVMetalCommandBuffer *)commandBuffer;
- (void)commandBufferCommitted:(VVMetalCommandBuffer *)commandBuffer;
// 이벤트를 기다리느라 제출을 미뤘던 명령 버퍼의 마지막 조각까지 제출했다(WI-29.009).
- (void)commandBufferResumed:(VVMetalCommandBuffer *)commandBuffer;
- (void)commandBufferFinished;
@property(nonatomic, readonly) dispatch_queue_t handlerQueue;
@property(nonatomic, readonly) VVMetalSubmitter *submitter;
@end

@interface VVMetalCommandBuffer ()
- (instancetype)initWithQueue:(VVMetalCommandQueue *)queue
                       device:(id<MTLDevice>)device
           retainedReferences:(BOOL)retainedReferences
                 errorOptions:(MTLCommandBufferErrorOption)errorOptions;
- (BOOL)isCommitted;
// 모두 제출했으면 YES. 이벤트를 기다리느라 남은 조각이 있으면 NO이고, 다 제출한 뒤 큐의 commandBufferResumed:를 부른다.
- (BOOL)submit;
@end

// 명령 버퍼를 이벤트 명령에서 자른 조각(WI-29.009). recording을 제출한 뒤 이벤트 하나를 처리한다.
@interface VVMetalEventStep : NSObject
@property(nonatomic, nullable) VVMetalRecording *recording;  // 앞 이벤트 뒤에 기록한 명령이 없으면 nil
@property(nonatomic) BOOL wait;                              // NO면 신호
@property(nonatomic) id<MTLSharedEvent> event;
@property(nonatomic) uint64_t value;
@end

@implementation VVMetalEventStep
@end

// 신호와 되돌리기를 하는 직렬 큐. 앱의 처리기는 여기서 돌지 않으므로 막히지 않는다.
static dispatch_queue_t eventQueue(void)
{
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("VirtioMetal.events", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL,
                                                                                                    QOS_CLASS_USER_INITIATED, 0));
    });
    return queue;
}

static MTLSharedEventListener *eventListener(void)
{
    static MTLSharedEventListener *listener;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        listener = [[MTLSharedEventListener alloc] initWithDispatchQueue:eventQueue()];
    });
    return listener;
}

@interface VVMetalCommandBuffer () <VVMetalEncoderOwner>
@end

#pragma mark - VVMetalCommandBuffer

@implementation VVMetalCommandBuffer {
    VVMetalCommandQueue *_queue;
    id<MTLDevice> _device;
    BOOL _retainedReferences;
    MTLCommandBufferErrorOption _errorOptions;
    NSString *_label;
    NSCondition *_condition;  // 아래 상태를 보호한다
    MTLCommandBufferStatus _status;
    NSError *_error;
    BOOL _committed;
    BOOL _finished;  // 큐의 남은 수 계산에 한 번만 반영하기 위한 표시
    NSMutableArray<MTLCommandBufferHandler> *_scheduledHandlers;
    NSMutableArray<MTLCommandBufferHandler> *_completedHandlers;
    CFTimeInterval _scheduledTime;
    CFTimeInterval _completedTime;
    VVMetalRecording *_recording;  // 인코더가 처음 생길 때 만든다. 완료 통지 뒤 해제
    BOOL _encoding;                // 끝나지 않은 인코더가 있음
    VkResult _recordResult;        // 기록을 끝낼 때의 결과. 실패하면 제출하지 않고 오류로 끝낸다
    NSString *_encoderFailure;     // 인코더의 첫 사용 오류. 있으면 제출하지 않고 오류로 끝낸다(WI-11.007)
    NSMutableArray<VVMetalEventStep *> *_steps;  // 이벤트 명령으로 자른 앞 조각들. 없으면 nil(WI-29.009)
    dispatch_group_t _stepsDone;                 // 조각들의 되돌리기와 신호가 끝났는지
    // MTLCommandBufferSPI(WI-15.001, WindowServer의 Metal 합성기용). 받은 값을 저장했다가 돌려준다. 처음 값은 실험 값.
    BOOL _profilingEnabled;
    BOOL _sharedIndirectionTable;
    NSMutableDictionary *_userDictionary;
    unsigned long long _protectionOptions;  // 받아만 둔다(WI-21.002)
}

- (instancetype)initWithQueue:(VVMetalCommandQueue *)queue
                       device:(id<MTLDevice>)device
           retainedReferences:(BOOL)retainedReferences
                 errorOptions:(MTLCommandBufferErrorOption)errorOptions
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _queue = queue;
    _device = device;
    _retainedReferences = retainedReferences;
    _errorOptions = errorOptions;
    _condition = [[NSCondition alloc] init];
    _status = MTLCommandBufferStatusNotEnqueued;
    _scheduledHandlers = [NSMutableArray array];
    _completedHandlers = [NSMutableArray array];
    gLiveCommandBuffers++;
    return self;
}

// 커밋하지 않고 버린 명령 버퍼도 큐의 남은 수를 돌려준다.
- (void)dealloc
{
    if (!_finished) {
        gLiveCommandBuffers--;
        [_queue commandBufferFinished];
    }
}

- (BOOL)isCommitted
{
    [_condition lock];
    const BOOL committed = _committed;
    [_condition unlock];
    return committed;
}

#pragma mark 생명주기

- (void)enqueue
{
    [_condition lock];
    if (_status != MTLCommandBufferStatusNotEnqueued) {
        [_condition unlock];
        return;
    }
    _status = MTLCommandBufferStatusEnqueued;
    [_condition unlock];
    [_queue commandBufferEnqueued:self];
}

- (void)commit
{
    const uint64_t commitStarted = VVMetalMeasureNow();
    [_condition lock];
    if (_committed) {
        [_condition unlock];
        os_log_error(VVMetalLog(), "command buffer: commit called twice");
        return;
    }
    const BOOL needsEnqueue = _status == MTLCommandBufferStatusNotEnqueued;
    if (_encoding) {
        // Metal에서는 사용 오류(endEncoding 없이 commit)다. 기록은 그대로 끝낸다.
        os_log_error(VVMetalLog(), "command buffer: commit with an encoder not ended");
        _encoding = NO;
    }
    if (_recording != nil) {
        const VkResult result = [_recording finish];
        _recordResult = _recordResult == VK_SUCCESS ? result : _recordResult;  // 앞 조각의 실패를 덮지 않는다
    }
    _committed = YES;
    if (needsEnqueue) {
        _status = MTLCommandBufferStatusEnqueued;
    }
    _status = MTLCommandBufferStatusCommitted;
    [_condition unlock];
    if (needsEnqueue) {
        [_queue commandBufferEnqueued:self];
    }
    [_queue commandBufferCommitted:self];
    if (commitStarted != 0) {
        VVMetalMeasureAdd(VVMetalMeasureCommit, VVMetalMeasureNow() - commitStarted, 0);
    }
}

// 이벤트 하나를 처리한다. 신호는 값을 올리기만 한다(MTLSharedEvent의 값은 줄지 않는다).
static void signalEvent(VVMetalEventStep *step)
{
    if (step.event.signaledValue < step.value) {
        step.event.signaledValue = step.value;
    }
}

// first번 조각부터 제출한다. 신호는 그 조각의 GPU 작업이 끝나면 올리므로 다음 조각을 바로 제출해도 되지만, 대기는 값이 오를 때까지
// 다음 조각을 제출하지 않는다. VkQueue가 장치에 하나뿐이라 Vulkan semaphore로 기다리게 하면 신호를 보낼 다른 MTLCommandQueue의
// 작업까지 막힌다. 그래서 CPU에서 기다리고 이 큐의 제출만 미룬다.
- (BOOL)submitStepsFrom:(NSUInteger)first
{
    dispatch_group_t done = _stepsDone;
    for (NSUInteger i = first; i < _steps.count; i++) {
        VVMetalEventStep *step = _steps[i];
        if (step.recording != nil || !step.wait) {
            dispatch_group_enter(done);
            [_queue.submitter submit:step.recording != nil ? step.recording.commandBuffer : VK_NULL_HANDLE
                          completion:^(VkResult result) {
                              dispatch_async(eventQueue(), ^{
                                  if (result == VK_SUCCESS) {
                                      [step.recording completeSurfaceDownloads];
                                  }
                                  step.recording = nil;
                                  if (!step.wait) {
                                      signalEvent(step);  // 장치를 잃었어도 기다리는 쪽이 멈추지 않게 올린다. 오류는 명령 버퍼가 알린다
                                  }
                                  dispatch_group_leave(done);
                              });
                          }];
        }
        if (step.wait && step.event.signaledValue < step.value) {
            [step.event notifyListener:eventListener()
                               atValue:step.value
                                 block:^(id<MTLSharedEvent> event, uint64_t value) {
                                     (void)event;
                                     (void)value;
                                     if ([self submitStepsFrom:i + 1]) {
                                         [self->_queue commandBufferResumed:self];
                                     }
                                 }];
            return NO;
        }
    }
    [self submitLast];
    return YES;
}

// 큐가 순서대로 부른다(앞의 버퍼가 모두 커밋됐을 때). 처리기는 큐의 직렬 큐에서 부르므로 scheduled가 completed보다 먼저다.
- (BOOL)submit
{
    VVMetalCommandBuffer *buffer = self;  // 완료까지 명령 버퍼를 살려 둔다
    dispatch_queue_t handlerQueue = _queue.handlerQueue;
    // scheduled 알림을 먼저 직렬 큐에 넣는다. 제출 뒤에 넣으면 빠르게 끝난 완료 알림이 먼저 들어갈 수 있다.
    dispatch_async(handlerQueue, ^{
        [buffer markScheduled];
    });
    if (_encoderFailure != nil) {
        os_log_error(VVMetalLog(), "command buffer: encoding failed (%{public}@), not submitted", _encoderFailure);
        VVMetalCount(VVMetalCounterCommandBufferErrors);
        [self signalWithoutSubmitting];
        dispatch_async(handlerQueue, ^{
            [buffer finishWithResult:VK_ERROR_UNKNOWN];
        });
        return YES;
    }
    if (_recordResult != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "command buffer: vkEndCommandBuffer %d, not submitted", _recordResult);
        VVMetalCount(VVMetalCounterCommandBufferErrors);
        const VkResult failed = _recordResult;
        [self signalWithoutSubmitting];
        dispatch_async(handlerQueue, ^{
            [buffer finishWithResult:failed];
        });
        return YES;
    }
    if (_steps != nil) {
        return [self submitStepsFrom:0];
    }
    [self submitLast];
    return YES;
}

// 제출하지 못한 명령 버퍼의 신호를 올린다. 올리지 않으면 이 이벤트를 기다리는 다른 명령 버퍼나 앱이 끝나지 않는다.
- (void)signalWithoutSubmitting
{
    NSArray<VVMetalEventStep *> *steps = _steps;
    if (steps == nil) {
        return;
    }
    dispatch_group_async(_stepsDone, eventQueue(), ^{
        for (VVMetalEventStep *step in steps) {
            step.recording = nil;
            if (!step.wait) {
                signalEvent(step);
            }
        }
    });
}

// 마지막 조각(이벤트가 없으면 전체)을 제출한다. 완료되면 명령 버퍼가 끝난다.
- (void)submitLast
{
    VVMetalCommandBuffer *buffer = self;  // 완료까지 명령 버퍼를 살려 둔다
    dispatch_queue_t handlerQueue = _queue.handlerQueue;
    [_queue.submitter submit:_recording != nil ? _recording.commandBuffer : VK_NULL_HANDLE
                  completion:^(VkResult result) {
                      const uint64_t notified = VVMetalMeasureNow();
                      dispatch_async(handlerQueue, ^{
                          [buffer finishWithResult:result];
                          if (notified != 0) {
                              VVMetalMeasureAdd(VVMetalMeasureDeliver, VVMetalMeasureNow() - notified, 0);
                          }
                      });
                  }];
}

- (void)markScheduled
{
    [_condition lock];
    if (_status == MTLCommandBufferStatusCommitted) {
        _status = MTLCommandBufferStatusScheduled;
        _scheduledTime = hostSeconds();
    }
    NSArray<MTLCommandBufferHandler> *handlers = [_scheduledHandlers copy];
    [_scheduledHandlers removeAllObjects];
    [_condition broadcast];
    [_condition unlock];
    for (MTLCommandBufferHandler handler in handlers) {
        handler(self);
    }
}

- (void)finishWithResult:(VkResult)result
{
    // 쓴 IOSurface 텍스처를 CPU 메모리로 되돌린 뒤에 완료 상태로 바꾼다(상태·처리기를 본 쪽이 결과를 보게, WI-15.003).
    // 커밋 뒤에는 _recording을 이 직렬 큐에서만 바꾸므로 잠금 없이 읽는다. 잠금 밖에서 해 IOSurface 잠금과 겹치지 않는다.
    if (_stepsDone != nil) {
        dispatch_group_wait(_stepsDone, DISPATCH_TIME_FOREVER);  // 앞 조각의 되돌리기가 먼저다. 이벤트 큐는 앱이 막지 못한다
    }
    if (result == VK_SUCCESS) {
        [_recording completeSurfaceDownloads];
    }
    [_condition lock];
    _completedTime = hostSeconds();
    if (_scheduledTime == 0) {
        _scheduledTime = _completedTime;
    }
    if (result == VK_SUCCESS) {
        _status = MTLCommandBufferStatusCompleted;
    } else {
        _status = MTLCommandBufferStatusError;
        _error = _encoderFailure != nil ? encodingError(_encoderFailure) : commandBufferError(result);
    }
    NSArray<MTLCommandBufferHandler> *handlers = [_completedHandlers copy];
    [_completedHandlers removeAllObjects];
    const BOOL wasFinished = _finished;
    _finished = YES;
    // GPU가 기록을 다 썼으므로 풀과 붙잡아 둔 자원을 놓는다(REQ-102).
    _recording = nil;
    [_condition unlock];
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "command buffer failed: %{public}@", _error.localizedDescription);
    }
    for (MTLCommandBufferHandler handler in handlers) {
        handler(self);
    }
    // 처리기를 부른 뒤에 기다리는 쪽을 깨운다(waitUntilCompleted 뒤에는 처리기가 끝나 있다).
    [_condition lock];
    [_condition broadcast];
    [_condition unlock];
    if (!wasFinished) {
        gLiveCommandBuffers--;
        [_queue commandBufferFinished];
    }
}

- (void)addScheduledHandler:(MTLCommandBufferHandler)block
{
    [_condition lock];
    const BOOL accepted = !_committed;
    if (accepted) {
        [_scheduledHandlers addObject:[block copy]];
    }
    [_condition unlock];
    if (!accepted) {
        os_log_error(VVMetalLog(), "command buffer: addScheduledHandler after commit is ignored");
    }
}

- (void)addCompletedHandler:(MTLCommandBufferHandler)block
{
    [_condition lock];
    const BOOL accepted = !_committed;
    if (accepted) {
        [_completedHandlers addObject:[block copy]];
    }
    [_condition unlock];
    if (!accepted) {
        os_log_error(VVMetalLog(), "command buffer: addCompletedHandler after commit is ignored");
    }
}

// 커밋하지 않은 버퍼를 기다리면 영원히 끝나지 않으므로 바로 돌아간다(Metal은 이 경우를 사용 오류로 본다).
- (void)waitUntilScheduled
{
    [_condition lock];
    if (_committed) {
        while (_status != MTLCommandBufferStatusScheduled && _status != MTLCommandBufferStatusCompleted &&
               _status != MTLCommandBufferStatusError) {
            [_condition wait];
        }
    }
    [_condition unlock];
}

- (void)waitUntilCompleted
{
    [_condition lock];
    if (_committed) {
        while (!_finished) {
            [_condition wait];
        }
    }
    [_condition unlock];
}

- (MTLCommandBufferStatus)status
{
    [_condition lock];
    const MTLCommandBufferStatus status = _status;
    [_condition unlock];
    return status;
}

- (nullable NSError *)error
{
    [_condition lock];
    NSError *error = _error;
    [_condition unlock];
    return error;
}

- (MTLCommandBufferErrorOption)errorOptions
{
    return _errorOptions;
}

- (id<MTLLogContainer>)logs
{
    return [[VVMetalEmptyLogs alloc] init];
}

// GPU 시각 대신 CPU가 관찰한 시각(초)이다. Venus는 GPU 타임스탬프를 큐 단위로 주지 않는다.
- (CFTimeInterval)GPUStartTime
{
    [_condition lock];
    const CFTimeInterval value = _scheduledTime;
    [_condition unlock];
    return value;
}

- (CFTimeInterval)GPUEndTime
{
    [_condition lock];
    const CFTimeInterval value = _completedTime;
    [_condition unlock];
    return value;
}

- (CFTimeInterval)kernelStartTime
{
    return self.GPUStartTime;
}

- (CFTimeInterval)kernelEndTime
{
    return self.GPUEndTime;
}

#pragma mark 속성

- (id<MTLDevice>)device
{
    return _device;
}

- (id<MTLCommandQueue>)commandQueue
{
    return _queue;
}

// 검증 레이어가 묻는다(WI-29.011): 드라이버 통계를 모으는지
- (BOOL)isStatEnabled
{
    return NO;
}

- (BOOL)retainedReferences
{
    return _retainedReferences;
}

- (NSString *)label
{
    [_condition lock];
    NSString *label = _label;
    [_condition unlock];
    return label;
}

- (void)setLabel:(NSString *)label
{
    [_condition lock];
    _label = [label copy];
    [_condition unlock];
}

#pragma mark 인코더

// 인코더 하나를 시작한다. 커밋한 뒤이거나 앞 인코더가 끝나지 않았으면 nil이다(Metal 사용 오류).
- (nullable VVMetalRecording *)recordingForNewEncoder
{
    [_condition lock];
    VVMetalRecording *recording = nil;
    if (_committed) {
        os_log_error(VVMetalLog(), "command buffer: encoder requested after commit");
    } else if (_encoding) {
        os_log_error(VVMetalLog(), "command buffer: encoder requested before the previous endEncoding");
    } else {
        if (_recording == nil) {
            _recording = [VVMetalRecording recordingWithVulkan:_queue.submitter.vulkan];
        }
        recording = _recording;
        _encoding = recording != nil;
    }
    [_condition unlock];
    return recording;
}

- (void)encoderEnded
{
    [_condition lock];
    _encoding = NO;
    [_condition unlock];
}

- (void)encoderFailed:(NSString *)reason
{
    [_condition lock];
    if (_encoderFailure == nil) {
        _encoderFailure = [reason copy];
    }
    [_condition unlock];
}

- (nullable id<MTLBlitCommandEncoder>)blitCommandEncoder
{
    VVMetalRecording *recording = [self recordingForNewEncoder];
    return recording != nil ? [VVMetalBlitEncoder encoderWithOwner:self recording:recording device:_device] : nil;
}

// pass descriptor의 샘플 버퍼(카운터, WI-32.002): 인코더 시작·끝에 시각을 쓴다. Metal의 첨부 수는 4다.
static const NSUInteger kPassSampleBufferAttachments = 4;

- (nullable id<MTLBlitCommandEncoder>)blitCommandEncoderWithDescriptor:(MTLBlitPassDescriptor *)descriptor
{
    VVMetalBlitEncoder *encoder = (VVMetalBlitEncoder *)[self blitCommandEncoder];
    VVMetalPassCounters *counters = [VVMetalPassCounters countersFromAttachments:descriptor.sampleBufferAttachments
                                                                           count:kPassSampleBufferAttachments
                                                                     startOfPass:@"startOfEncoderSampleIndex"
                                                                       endOfPass:@"endOfEncoderSampleIndex"
                                                                   otherStartKey:nil
                                                                     otherEndKey:nil];
    if (encoder != nil && counters != nil) {
        [encoder vvBeginPassCounters:counters];
    }
    return encoder;
}

- (nullable id<MTLComputeCommandEncoder>)computeCommandEncoderWithDispatchType:(MTLDispatchType)dispatchType
{
    VVMetalRecording *recording = [self recordingForNewEncoder];
    return recording != nil ? [VVMetalComputeEncoder encoderWithOwner:self recording:recording device:_device dispatchType:dispatchType]
                            : nil;
}

- (nullable id<MTLComputeCommandEncoder>)computeCommandEncoder
{
    return [self computeCommandEncoderWithDispatchType:MTLDispatchTypeSerial];
}

- (nullable id<MTLComputeCommandEncoder>)computeCommandEncoderWithDescriptor:(MTLComputePassDescriptor *)descriptor
{
    VVMetalComputeEncoder *encoder = (VVMetalComputeEncoder *)[self computeCommandEncoderWithDispatchType:descriptor.dispatchType];
    VVMetalPassCounters *counters = [VVMetalPassCounters countersFromAttachments:descriptor.sampleBufferAttachments
                                                                           count:kPassSampleBufferAttachments
                                                                     startOfPass:@"startOfEncoderSampleIndex"
                                                                       endOfPass:@"endOfEncoderSampleIndex"
                                                                   otherStartKey:nil
                                                                     otherEndKey:nil];
    if (encoder != nil && counters != nil) {
        [encoder vvBeginPassCounters:counters];
    }
    return encoder;
}

// 렌더 패스(WI-15.006). 장치에 동적 렌더링이 없거나 패스 서술자가 맞지 않으면 nil.
- (nullable id<MTLRenderCommandEncoder>)renderCommandEncoderWithDescriptor:(MTLRenderPassDescriptor *)descriptor
{
    if (!_queue.submitter.vulkan.features.rendering) {
        os_log_error(VVMetalLog(), "command buffer: render encoder needs Vulkan 1.3 dynamic rendering");
        return nil;
    }
    VVMetalRecording *recording = [self recordingForNewEncoder];
    if (recording == nil) {
        return nil;
    }
    VVMetalRenderEncoder *encoder = [VVMetalRenderEncoder encoderWithOwner:self recording:recording device:_device descriptor:descriptor];
    if (encoder == nil) {
        [self encoderEnded];  // 만들지 못한 인코더: 다음 인코더를 받을 수 있게 한다
        return nil;
    }
    VVMetalPassCounters *counters = [VVMetalPassCounters countersFromAttachments:descriptor.sampleBufferAttachments
                                                                           count:kPassSampleBufferAttachments
                                                                     startOfPass:@"startOfVertexSampleIndex"
                                                                       endOfPass:@"endOfVertexSampleIndex"
                                                                   otherStartKey:@"startOfFragmentSampleIndex"
                                                                     otherEndKey:@"endOfFragmentSampleIndex"];
    if (counters != nil) {
        [encoder vvSetPassCounters:counters];
    }
    return encoder;
}

- (nullable id<MTLParallelRenderCommandEncoder>)parallelRenderCommandEncoderWithDescriptor:
    (MTLRenderPassDescriptor *)descriptor
{
    VVMetalRecording *recording = _queue.submitter.vulkan.features.rendering ? [self recordingForNewEncoder] : nil;
    if (recording == nil) {
        return nil;
    }
    VVMetalParallelRenderEncoder *encoder = [VVMetalParallelRenderEncoder encoderWithOwner:self recording:recording device:_device
                                                                                descriptor:descriptor];
    if (encoder == nil) {
        [self encoderEnded];
    }
    return encoder;
}

- (nullable id<MTLResourceStateCommandEncoder>)resourceStateCommandEncoder
{
    return nil;
}

- (nullable id<MTLResourceStateCommandEncoder>)resourceStateCommandEncoderWithDescriptor:
    (MTLResourceStatePassDescriptor *)descriptor
{
    return nil;
}

- (nullable id<MTLAccelerationStructureCommandEncoder>)accelerationStructureCommandEncoder
{
    return nil;
}

// SDK는 이 선택자의 반환을 nonnull로 선언하지만, 가속 구조는 지원하지 않으므로 nil을 돌려준다.
- (id<MTLAccelerationStructureCommandEncoder>)accelerationStructureCommandEncoderWithDescriptor:
    (MTLAccelerationStructurePassDescriptor *)descriptor
{
    return (id<MTLAccelerationStructureCommandEncoder> _Nonnull)nil;
}

#pragma mark 지원하지 않는 기능 (M7 범위 밖)

// 지금까지의 기록을 조각으로 잘라 두고 이벤트 명령을 붙인다(WI-29.009, METAL-DESIGN §3.2).
- (void)encodeEvent:(id<MTLEvent>)event value:(uint64_t)value wait:(BOOL)wait
{
    // 이 장치의 newEvent·newSharedEvent는 모두 MTLSharedEvent를 준다(상위 구현, MA-135). 값을 읽고 쓸 수 없는 객체는 다룰 수 없다.
    if (![event conformsToProtocol:@protocol(MTLSharedEvent)]) {
        [self encoderFailed:@"event from another device"];
        return;
    }
    [_condition lock];
    if (_committed || _encoding) {
        [_condition unlock];
        os_log_error(VVMetalLog(), "command buffer: event command %{public}s is ignored", _committed ? "after commit" : "inside an encoder");
        return;
    }
    if (_steps == nil) {
        _steps = [NSMutableArray array];
        _stepsDone = dispatch_group_create();
    }
    VVMetalEventStep *step = [[VVMetalEventStep alloc] init];
    step.recording = _recording;
    step.wait = wait;
    step.event = (id<MTLSharedEvent>)event;
    step.value = value;
    if (_recording != nil) {
        const VkResult result = [_recording finish];
        _recordResult = _recordResult == VK_SUCCESS ? result : _recordResult;
        _recording = nil;
    }
    [_steps addObject:step];
    [_condition unlock];
}

- (void)encodeSignalEvent:(id<MTLEvent>)event value:(uint64_t)value
{
    [self encodeEvent:event value:value wait:NO];
}

- (void)encodeWaitForEvent:(id<MTLEvent>)event value:(uint64_t)value
{
    [self encodeEvent:event value:value wait:YES];
}

// drawable의 IOSurface는 완료 처리 때 GPU 결과가 되돌려지므로(METAL-DESIGN §10.4) 완료 뒤에 표시를 요청한다(WI-15.006).
- (void)presentDrawable:(id<MTLDrawable>)drawable
{
    if (drawable == nil) {
        return;
    }
    [self addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
        if (buffer.status == MTLCommandBufferStatusCompleted) {
            [drawable present];
        }
    }];
}

- (void)presentDrawable:(id<MTLDrawable>)drawable atTime:(CFTimeInterval)presentationTime
{
    [self presentDrawable:drawable];
}

- (void)presentDrawable:(id<MTLDrawable>)drawable afterMinimumDuration:(CFTimeInterval)duration
{
    [self presentDrawable:drawable];
}

#pragma mark - MTLCommandBufferSPI 선택 메서드 (WI-15.007, WindowServer가 부름)

// 제출하고 예약될 때까지 기다린다. 반환값의 뜻은 공개되지 않았다(실험 값: 늘 성공).
- (BOOL)commitAndWaitUntilSubmitted
{
    [self commit];
    [self waitUntilScheduled];
    return YES;
}

// 보호(암호화 등) 옵션은 지원하지 않는다. 설정은 받아 두고 돌려주지만 동작에는 쓰지 않는다(WI-21.002: CARenderer가
// 명령 버퍼마다 setProtectionOptions:를 부른다).
- (unsigned long long)protectionOptions
{
    return _protectionOptions;
}

- (void)setProtectionOptions:(unsigned long long)options
{
    _protectionOptions = options;
}

#pragma mark - MTLCommandBufferSPI (WI-15.001)

// 기한은 지키지 않는다(Venus에 해당 개념이 없음). 보통 제출과 같다.
- (void)commitWithDeadline:(unsigned long long)deadline
{
    (void)deadline;
    [self commit];
}

- (BOOL)commitAndWaitUntilSubmittedWithDeadline:(unsigned long long)deadline
{
    (void)deadline;
    [self commit];
    [self waitUntilScheduled];
    return YES;
}

- (id)deadlineProfile
{
    return nil;
}

- (void)presentDrawable:(id<MTLDrawable>)drawable options:(id)options
{
    (void)options;
    [self presentDrawable:drawable];
}

- (void)encodeSignalEvent:(id<MTLEvent>)event value:(uint64_t)value agentMask:(unsigned long long)agentMask
{
    (void)agentMask;
    [self encodeSignalEvent:event value:value];
}

// 아래는 동작을 모르는 표시·정리 요청이라 아무 일도 하지 않는다(관찰 기록에는 남는다).
- (void)encodeConditionalAbortEvent:(id)event
{
}

- (void)encodeDashboardTagForResourceGroup:(id)group
{
}

- (void)encodeDashboardFinalizeForResourceGroup:(id)group
                                      dashboard:(unsigned long long)dashboard
                                          value:(unsigned long long)value
                                       forIndex:(unsigned long long)index
{
}

- (void)encodeDashboardFinalizeForResourceGroup:(id)group
                                      dashboard:(unsigned long long)dashboard
                                         values:(const unsigned long long *)values
                                        indices:(const unsigned long long *)indices
                                          count:(unsigned long long)count
{
}

- (void)addPurgedHeap:(id)heap
{
}

- (void)addPurgedResource:(id)resource
{
}

- (void)setResponsibleTaskIDs:(const unsigned int *)taskIDs count:(unsigned int)count
{
}

- (void)setLogs:(id)logs
{
}

- (BOOL)isProfilingEnabled
{
    return _profilingEnabled;
}

- (void)setProfilingEnabled:(BOOL)enabled
{
    _profilingEnabled = enabled;
}

- (id)profilingResults
{
    return nil;
}

- (BOOL)sharedIndirectionTable
{
    return _sharedIndirectionTable;
}

- (void)setSharedIndirectionTable:(BOOL)shared
{
    _sharedIndirectionTable = shared;
}

- (NSMutableDictionary *)userDictionary
{
    @synchronized(self) {
        if (_userDictionary == nil) {
            _userDictionary = [NSMutableDictionary dictionary];
        }
        return _userDictionary;
    }
}

- (void)pushDebugGroup:(NSString *)string
{
}

- (void)popDebugGroup
{
}

- (void)useResidencySet:(id<MTLResidencySet>)residencySet API_AVAILABLE(macos(15.0))
{
}

- (void)useResidencySets:(const id<MTLResidencySet> _Nonnull[_Nonnull])residencySets count:(NSUInteger)count API_AVAILABLE(macos(15.0))
{
}

@end

#pragma mark - VVMetalCommandQueue

@implementation VVMetalCommandQueue {
    id<MTLDevice> _device;
    VVMetalSubmitter *_submitter;
    dispatch_queue_t _handlerQueue;
    dispatch_semaphore_t _available;  // maxCommandBufferCount 만큼의 자리
    NSLock *_orderLock;               // _enqueued와 제출 순서를 보호한다
    NSMutableArray<VVMetalCommandBuffer *> *_enqueued;
    VVMetalCommandBuffer *_waiting;  // 이벤트를 기다리느라 다 제출하지 못한 명령 버퍼. 있으면 뒤 버퍼를 제출하지 않는다(_orderLock)
    NSString *_label;
    NSUInteger _maxCommandBufferCount;
    // MTLCommandQueueSPI(WI-14.008 판단 실험, WindowServer의 Metal 합성기가 씀). 받은 값을 저장했다가 돌려준다.
    // 처음 값(0·NO, executionEnabled만 YES)은 근거 없는 실험 값이다(NFR-020 v3.3).
    dispatch_queue_t _completionQueue;  // 있으면 완료 처리기를 이 큐에서 돌린다
    dispatch_queue_t _submissionQueue;
    BOOL _executionEnabled;
    BOOL _profilingEnabled;
    BOOL _skipRender;
    uint64_t _gpuPriority;
    uint64_t _backgroundGPUPriority;
    int _backgroundTrackingPID;
}

+ (instancetype)queueWithDevice:(id<MTLDevice>)device
                      submitter:(VVMetalSubmitter *)submitter
          maxCommandBufferCount:(NSUInteger)maxCommandBufferCount
{
    return [[VVMetalCommandQueue alloc] initWithDevice:device
                                             submitter:submitter
                                 maxCommandBufferCount:maxCommandBufferCount];
}

- (instancetype)initWithDevice:(id<MTLDevice>)device
                     submitter:(VVMetalSubmitter *)submitter
         maxCommandBufferCount:(NSUInteger)maxCommandBufferCount
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _submitter = submitter;
    _handlerQueue = dispatch_queue_create("VirtioMetal.commandQueue.handlers", DISPATCH_QUEUE_SERIAL);
    const NSUInteger slots = maxCommandBufferCount > 0 ? maxCommandBufferCount : kDefaultMaxCommandBufferCount;
    _maxCommandBufferCount = slots;
    _executionEnabled = YES;
    _available = dispatch_semaphore_create((long)slots);
    _orderLock = [[NSLock alloc] init];
    _enqueued = [NSMutableArray array];
#ifdef VV_DEBUG
    VVMetalTraceTimeline([NSString stringWithFormat:@"queue created %p slots=%lu", self, (unsigned long)slots]);  // WI-23.001
#endif
    return self;
}

#ifdef VV_DEBUG
// WI-23.001: 합성기가 큐를 버리는지(화면 합성이 멈출 때) 보려고 해제를 남긴다.
- (void)dealloc
{
    VVMetalTraceTimeline([NSString stringWithFormat:@"queue released %p label=%@", self, _label ?: @"-"]);
}
#endif

- (dispatch_queue_t)handlerQueue
{
    @synchronized(self) {
        return _completionQueue != nil ? _completionQueue : _handlerQueue;
    }
}

#pragma mark - MTLCommandQueueSPI (WI-14.008)

- (void)setCompletionQueue:(dispatch_queue_t)queue
{
    @synchronized(self) {
        _completionQueue = queue;
    }
}

- (dispatch_queue_t)completionQueue
{
    @synchronized(self) {
        return _completionQueue;
    }
}

- (void)setSubmissionQueue:(dispatch_queue_t)queue
{
    @synchronized(self) {
        _submissionQueue = queue;
    }
}

- (id)commitQueue
{
    return nil;
}

- (BOOL)commitSynchronously
{
    return NO;
}

- (BOOL)commitsWithQoS
{
    return NO;
}

- (unsigned long long)qosLevel
{
    return 0;
}

- (BOOL)disableCrossQueueHazardTracking
{
    return NO;
}

- (BOOL)isOpenGLQueue
{
    return NO;
}

- (BOOL)executionEnabled
{
    return _executionEnabled;
}

- (void)setExecutionEnabled:(BOOL)enabled
{
    _executionEnabled = enabled;
}

- (BOOL)isProfilingEnabled
{
    return _profilingEnabled;
}

- (void)setProfilingEnabled:(BOOL)enabled
{
    _profilingEnabled = enabled;
}

- (BOOL)skipRender
{
    return _skipRender;
}

- (void)setSkipRender:(BOOL)skip
{
    _skipRender = skip;
}

- (unsigned long long)maxCommandBufferCount
{
    return _maxCommandBufferCount;
}

- (unsigned long long)getGPUPriority
{
    return _gpuPriority;
}

- (BOOL)setGPUPriority:(unsigned long long)priority
{
    _gpuPriority = priority;
    return YES;
}

- (BOOL)setGPUPriority:(unsigned long long)priority offset:(unsigned short)offset
{
    (void)offset;  // 오프셋의 뜻은 모른다(값만 받음)
    _gpuPriority = priority;
    return YES;
}

- (unsigned long long)getBackgroundGPUPriority
{
    return _backgroundGPUPriority;
}

- (BOOL)setBackgroundGPUPriority:(unsigned long long)priority
{
    _backgroundGPUPriority = priority;
    return YES;
}

- (BOOL)setBackgroundGPUPriority:(unsigned long long)priority offset:(unsigned short)offset
{
    (void)offset;  // 오프셋의 뜻은 모른다(값만 받음)
    _backgroundGPUPriority = priority;
    return YES;
}

- (int)backgroundTrackingPID
{
    return _backgroundTrackingPID;
}

- (void)setBackgroundTrackingPID:(int)pid
{
    _backgroundTrackingPID = pid;
}

// 큐는 제출 순서대로 처리하므로, 빈 명령 버퍼가 끝나면 그 앞에 제출한 것도 모두 끝난 것이다.
- (void)finish
{
    id<MTLCommandBuffer> marker = [self commandBuffer];
    [marker commit];
    [marker waitUntilCompleted];
}

- (VVMetalSubmitter *)submitter
{
    return _submitter;
}

// Metal과 같이, 끝나지 않은 명령 버퍼가 최대 수에 이르면 하나가 끝날 때까지 기다린다.
- (VVMetalCommandBuffer *)newBufferRetained:(BOOL)retained errorOptions:(MTLCommandBufferErrorOption)errorOptions
{
    dispatch_semaphore_wait(_available, DISPATCH_TIME_FOREVER);
    return [[VVMetalCommandBuffer alloc] initWithQueue:self
                                                device:_device
                                    retainedReferences:retained
                                          errorOptions:errorOptions];
}

- (void)commandBufferFinished
{
    dispatch_semaphore_signal(_available);
}

- (void)commandBufferEnqueued:(VVMetalCommandBuffer *)commandBuffer
{
    [_orderLock lock];
    [_enqueued addObject:commandBuffer];
    [_orderLock unlock];
}

// enqueue 순서를 지키기 위해, 맨 앞부터 커밋된 버퍼만 제출한다. 앞 버퍼가 커밋되지 않았으면 뒤 버퍼는 기다린다.
- (void)commandBufferCommitted:(VVMetalCommandBuffer *)commandBuffer
{
    [_orderLock lock];
    [self submitCommitted];
    [_orderLock unlock];
}

// _orderLock을 쥐고 부른다.
- (void)submitCommitted
{
    while (_waiting == nil && _enqueued.count > 0 && [_enqueued[0] isCommitted]) {
        VVMetalCommandBuffer *head = _enqueued[0];
        [_enqueued removeObjectAtIndex:0];
        _waiting = head;  // 기다리던 이벤트가 바로 올라 다른 스레드가 먼저 끝내도 순서가 맞게, 제출 전에 표시한다
        if ([head submit]) {
            _waiting = nil;
        }
    }
}

- (void)commandBufferResumed:(VVMetalCommandBuffer *)commandBuffer
{
    [_orderLock lock];  // 처음 submit이 잠금을 쥔 채 NO를 돌려준 뒤에야 들어온다
    if (_waiting == commandBuffer) {
        _waiting = nil;
        [self submitCommitted];
    }
    [_orderLock unlock];
}

#pragma mark MTLCommandQueue

- (nullable id<MTLCommandBuffer>)commandBuffer
{
    return [self newBufferRetained:YES errorOptions:MTLCommandBufferErrorOptionNone];
}

- (nullable id<MTLCommandBuffer>)commandBufferWithUnretainedReferences
{
    return [self newBufferRetained:NO errorOptions:MTLCommandBufferErrorOptionNone];
}

- (nullable id<MTLCommandBuffer>)commandBufferWithDescriptor:(MTLCommandBufferDescriptor *)descriptor
{
    return [self newBufferRetained:descriptor.retainedReferences errorOptions:descriptor.errorOptions];
}

- (id<MTLDevice>)device
{
    return _device;
}

- (NSString *)label
{
    return _label;
}

- (void)setLabel:(NSString *)label
{
    _label = [label copy];
}

- (void)insertDebugCaptureBoundary
{
}

- (void)addResidencySet:(id<MTLResidencySet>)residencySet API_AVAILABLE(macos(15.0))
{
}

- (void)addResidencySets:(const id<MTLResidencySet> _Nonnull[_Nonnull])residencySets count:(NSUInteger)count API_AVAILABLE(macos(15.0))
{
}

- (void)removeResidencySet:(id<MTLResidencySet>)residencySet API_AVAILABLE(macos(15.0))
{
}

- (void)removeResidencySets:(const id<MTLResidencySet> _Nonnull[_Nonnull])residencySets count:(NSUInteger)count API_AVAILABLE(macos(15.0))
{
}

@end
