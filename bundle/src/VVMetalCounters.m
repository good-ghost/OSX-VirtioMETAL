// 카운터(타임스탬프 샘플) (WI-32.002, REQ-139, METAL-DESIGN §10.8, MA-165). 설명은 VVMetalCounters.h.
#import "VVMetalCounters.h"

#import <os/lock.h>
#import <os/log.h>

#import "VVMetalPolicy.h"
#import "VVMetalRecording.h"

// MTLCounterResultTimestamp 하나의 크기. Metal 헤더의 구조체가 uint64_t 하나다.
static const VkDeviceSize kTimestampResultSize = sizeof(MTLCounterResultTimestamp);
// 한 샘플 버퍼의 상한. Metal 문서는 32KiB 결과(4096개)를 예로 들지만 상한을 정하지 않아, query pool이 지나치게 커지지
// 않게 넉넉한 값으로 막는다.
static const NSUInteger kMaxSampleCount = 1u << 16;

@interface VVMetalCounter : NSObject <MTLCounter>
@end

@implementation VVMetalCounter
- (NSString *)name
{
    return MTLCommonCounterTimestamp;
}
@end

@interface VVMetalCounterSet : NSObject <MTLCounterSet>
@end

@implementation VVMetalCounterSet {
    NSArray<id<MTLCounter>> *_counters;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        _counters = @[ [[VVMetalCounter alloc] init] ];
    }
    return self;
}

- (NSString *)name
{
    return MTLCommonCounterSetTimestamp;
}

- (NSArray<id<MTLCounter>> *)counters
{
    return _counters;
}
@end

static VVMetalCounterSet *sharedTimestampSet(void)
{
    static VVMetalCounterSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        set = [[VVMetalCounterSet alloc] init];
    });
    return set;
}

NSArray<id<MTLCounterSet>> *VVMetalCounterSets(VVMetalVulkan *vulkan)
{
    return vulkan.features.timestamps ? @[ sharedTimestampSet() ] : @[];
}

BOOL VVMetalCounterSamplingSupported(VVMetalVulkan *vulkan, MTLCounterSamplingPoint point)
{
    if (!vulkan.features.timestamps) {
        return NO;
    }
    switch (point) {
    case MTLCounterSamplingPointAtStageBoundary:
    case MTLCounterSamplingPointAtDrawBoundary:
    case MTLCounterSamplingPointAtDispatchBoundary:
    case MTLCounterSamplingPointAtBlitBoundary:
        return YES;
    case MTLCounterSamplingPointAtTileDispatchBoundary:
        return NO;
    }
    return NO;
}

static NSError *sampleBufferError(MTLCounterSampleBufferError code, NSString *reason)
{
    return [NSError errorWithDomain:MTLCounterErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : reason}];
}

@implementation VVMetalCounterSampleBuffer {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    NSString *_label;
    NSUInteger _sampleCount;
    MTLStorageMode _storageMode;
    VkQueryPool _pool;
    // 한 번이라도 쓰기를 기록한 자리(GPU 쪽 해석이 쓴 자리만 복사하도록). 여러 스레드의 인코더가 기록할 수 있다.
    os_unfair_lock _lock;
    NSMutableIndexSet *_written;
}

+ (nullable instancetype)bufferWithDevice:(id<MTLDevice>)device
                                   vulkan:(VVMetalVulkan *)vulkan
                               descriptor:(MTLCounterSampleBufferDescriptor *)descriptor
                                    error:(NSError **)error
{
    NSString *reason = nil;
    if (!vulkan.features.timestamps) {
        reason = @"device has no timestamps";
    } else if (descriptor.counterSet != sharedTimestampSet()) {
        reason = @"counter set is not one of this device's sets";
    } else if (descriptor.sampleCount == 0 || descriptor.sampleCount > kMaxSampleCount) {
        reason = @"sample count out of range";
    } else if (descriptor.storageMode != MTLStorageModeShared && descriptor.storageMode != MTLStorageModePrivate) {
        reason = @"storage mode must be shared or private";
    }
    if (reason != nil) {
        os_log_error(VVMetalLog(), "counter sample buffer: %{public}@", reason);
        if (error != NULL) {
            *error = sampleBufferError(MTLCounterSampleBufferErrorInvalid, reason);
        }
        return nil;
    }
    VVMetalCounterSampleBuffer *buffer = [[VVMetalCounterSampleBuffer alloc] initPrivate];
    buffer->_device = device;
    buffer->_vulkan = vulkan;
    buffer->_label = [descriptor.label copy] ?: @"";
    buffer->_sampleCount = descriptor.sampleCount;
    buffer->_storageMode = descriptor.storageMode;
    buffer->_lock = OS_UNFAIR_LOCK_INIT;
    buffer->_written = [NSMutableIndexSet indexSet];
    if (![buffer createPool]) {
        if (error != NULL) {
            *error = sampleBufferError(MTLCounterSampleBufferErrorInternal, @"query pool not created");
        }
        return nil;
    }
    return buffer;
}

- (instancetype)initPrivate
{
    return [super init];
}

- (BOOL)createPool
{
    PFN_vkCreateQueryPool create = (PFN_vkCreateQueryPool)[_vulkan deviceProcAddr:"vkCreateQueryPool"];
    if (create == NULL) {
        return NO;
    }
    const VkQueryPoolCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = VK_QUERY_TYPE_TIMESTAMP, .queryCount = (uint32_t)_sampleCount};
    const VkResult result = create(_vulkan.device, &info, NULL, &_pool);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "counter sample buffer: vkCreateQueryPool %d", result);
        _pool = VK_NULL_HANDLE;
        return NO;
    }
    // 처음 쓰기 전의 초기화. 호스트 초기화가 없으면 쓸 때마다 명령 버퍼에서 초기화하므로 여기서는 건너뛴다.
    PFN_vkResetQueryPool reset = (PFN_vkResetQueryPool)[_vulkan deviceProcAddr:"vkResetQueryPool"];
    if (_vulkan.features.hostQueryReset && reset != NULL) {
        reset(_vulkan.device, _pool, 0, (uint32_t)_sampleCount);
    }
    return YES;
}

- (void)dealloc
{
    if (_pool != VK_NULL_HANDLE && !_vulkan.deviceLost) {
        ((PFN_vkDestroyQueryPool)[_vulkan deviceProcAddr:"vkDestroyQueryPool"])(_vulkan.device, _pool, NULL);
    }
}

- (id<MTLDevice>)device
{
    return _device;
}

- (NSString *)label
{
    return _label;
}

- (NSUInteger)sampleCount
{
    return _sampleCount;
}

- (VkQueryPool)pool
{
    return _pool;
}

- (void)markWritten:(NSUInteger)index
{
    os_unfair_lock_lock(&_lock);
    [_written addIndex:index];
    os_unfair_lock_unlock(&_lock);
}

- (NSIndexSet *)writtenInRange:(NSRange)range
{
    os_unfair_lock_lock(&_lock);
    NSMutableIndexSet *result = [_written mutableCopy];
    [result removeIndexesInRange:NSMakeRange(0, range.location)];
    if (NSMaxRange(range) < NSNotFound) {
        [result removeIndexesInRange:NSMakeRange(NSMaxRange(range), NSNotFound - NSMaxRange(range))];
    }
    os_unfair_lock_unlock(&_lock);
    return result;
}

// CPU 쪽 해석. 아직 쓰이지 않은 자리는 MTLCounterErrorValue다. Private 저장은 CPU에서 읽을 수 없어 nil(Metal과 같음).
- (nullable NSData *)resolveCounterRange:(NSRange)range
{
    if (_storageMode == MTLStorageModePrivate || range.length == 0 || range.location >= _sampleCount ||
        range.length > _sampleCount - range.location || _vulkan.deviceLost) {
        return nil;
    }
    PFN_vkGetQueryPoolResults get = (PFN_vkGetQueryPoolResults)[_vulkan deviceProcAddr:"vkGetQueryPoolResults"];
    if (get == NULL) {
        return nil;
    }
    // 자리마다 [값, 가용] 두 개
    const size_t stride = 2 * sizeof(uint64_t);
    NSMutableData *raw = [NSMutableData dataWithLength:range.length * stride];
    const VkResult result = get(_vulkan.device, _pool, (uint32_t)range.location, (uint32_t)range.length, raw.length, raw.mutableBytes,
                                stride, VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WITH_AVAILABILITY_BIT);
    if (result != VK_SUCCESS && result != VK_NOT_READY) {
        os_log_error(VVMetalLog(), "counter sample buffer: vkGetQueryPoolResults %d", result);
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:range.length * kTimestampResultSize];
    const uint64_t *pairs = raw.bytes;
    MTLCounterResultTimestamp *out = data.mutableBytes;
    for (NSUInteger i = 0; i < range.length; i++) {
        out[i].timestamp = pairs[2 * i + 1] != 0 ? pairs[2 * i] : MTLCounterErrorValue;
    }
    return data;
}

@end

BOOL VVMetalCounterIndexValid(id<MTLCounterSampleBuffer> sampleBuffer, NSUInteger index)
{
    if (index == MTLCounterDontSample) {
        return YES;
    }
    return [(id)sampleBuffer isKindOfClass:[VVMetalCounterSampleBuffer class]] && index < sampleBuffer.sampleCount &&
           ((VVMetalCounterSampleBuffer *)sampleBuffer).pool != VK_NULL_HANDLE;
}

void VVMetalCounterRecordReset(VVMetalRecording *recording, VkCommandBuffer cb, id<MTLCounterSampleBuffer> sampleBuffer, NSUInteger index)
{
    if (index == MTLCounterDontSample || !VVMetalCounterIndexValid(sampleBuffer, index)) {
        return;
    }
    PFN_vkCmdResetQueryPool reset = (PFN_vkCmdResetQueryPool)[recording deviceProcAddr:"vkCmdResetQueryPool"];
    if (reset != NULL) {
        reset(cb, ((VVMetalCounterSampleBuffer *)sampleBuffer).pool, (uint32_t)index, 1);
    }
}

void VVMetalCounterRecordWrite(VVMetalRecording *recording, VkCommandBuffer cb, id<MTLCounterSampleBuffer> sampleBuffer,
                               NSUInteger index, VkPipelineStageFlagBits stage)
{
    if (index == MTLCounterDontSample || !VVMetalCounterIndexValid(sampleBuffer, index)) {
        return;
    }
    VVMetalCounterSampleBuffer *buffer = (VVMetalCounterSampleBuffer *)sampleBuffer;
    PFN_vkCmdWriteTimestamp write = (PFN_vkCmdWriteTimestamp)[recording deviceProcAddr:"vkCmdWriteTimestamp"];
    if (write == NULL) {
        return;
    }
    write(cb, stage, buffer.pool, (uint32_t)index);
    [buffer markWritten:index];
    [recording retainObject:buffer];
}

BOOL VVMetalCounterRecordResolve(VVMetalRecording *recording, VkCommandBuffer cb, id<MTLCounterSampleBuffer> sampleBuffer,
                                 NSRange range, VkBuffer destination, VkDeviceSize offset)
{
    if (![(id)sampleBuffer isKindOfClass:[VVMetalCounterSampleBuffer class]] || range.length == 0 ||
        range.location >= sampleBuffer.sampleCount || range.length > sampleBuffer.sampleCount - range.location ||
        (offset % sizeof(uint32_t)) != 0) {
        return NO;
    }
    VVMetalCounterSampleBuffer *buffer = (VVMetalCounterSampleBuffer *)sampleBuffer;
    PFN_vkCmdFillBuffer fill = (PFN_vkCmdFillBuffer)[recording deviceProcAddr:"vkCmdFillBuffer"];
    PFN_vkCmdCopyQueryPoolResults copy = (PFN_vkCmdCopyQueryPoolResults)[recording deviceProcAddr:"vkCmdCopyQueryPoolResults"];
    if (fill == NULL || copy == NULL) {
        return NO;
    }
    // 쓴 적 없는 자리는 오류 값(모든 비트 1). 쓴 자리는 앞 기록이 끝난 뒤 복사한다(대기 비트를 쓰지 않아, 아직 가용하지
    // 않은 자리는 오류 값으로 남고 GPU가 멈추지 않는다).
    fill(cb, destination, offset, range.length * kTimestampResultSize, 0xFFFFFFFFu);
    [recording barrierAfterCommand];
    [[buffer writtenInRange:range] enumerateRangesUsingBlock:^(NSRange run, __unused BOOL *stop) {
        copy(cb, buffer.pool, (uint32_t)run.location, (uint32_t)run.length, destination,
             offset + (run.location - range.location) * kTimestampResultSize, kTimestampResultSize, VK_QUERY_RESULT_64_BIT);
    }];
    [recording retainObject:buffer];
    [recording barrierAfterCommand];
    return YES;
}

@implementation VVMetalPassCounters {
    NSMutableArray<id<MTLCounterSampleBuffer>> *_buffers;
    NSMutableArray<NSNumber *> *_starts;
    NSMutableArray<NSNumber *> *_ends;
}

+ (nullable instancetype)countersFromAttachments:(id)attachments
                                           count:(NSUInteger)count
                                     startOfPass:(NSString *)startKey
                                       endOfPass:(NSString *)endKey
                                   otherStartKey:(nullable NSString *)otherStartKey
                                     otherEndKey:(nullable NSString *)otherEndKey
{
    VVMetalPassCounters *counters = [[VVMetalPassCounters alloc] init];
    counters->_buffers = [NSMutableArray array];
    counters->_starts = [NSMutableArray array];
    counters->_ends = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) {
        id attachment = [attachments objectAtIndexedSubscript:i];
        id<MTLCounterSampleBuffer> buffer = [attachment valueForKey:@"sampleBuffer"];
        if (buffer == nil) {
            continue;
        }
        // 렌더 패스는 정점·조각 두 쌍이 있다. 둘 다 패스 시작·끝에 쓰므로 각각 하나의 자리로 다룬다
        NSArray<NSString *> *startKeys = otherStartKey != nil ? @[ startKey, otherStartKey ] : @[ startKey ];
        NSArray<NSString *> *endKeys = otherEndKey != nil ? @[ endKey, otherEndKey ] : @[ endKey ];
        for (NSString *key in [startKeys arrayByAddingObjectsFromArray:endKeys]) {
            const NSUInteger index = [[attachment valueForKey:key] unsignedIntegerValue];
            if (!VVMetalCounterIndexValid(buffer, index)) {
                os_log_error(VVMetalLog(), "counter attachment %lu: %{public}@=%lu is not a valid sample index, ignored", (unsigned long)i,
                             key, (unsigned long)index);
                continue;
            }
            if (index == MTLCounterDontSample) {
                continue;
            }
            [counters->_buffers addObject:buffer];
            const BOOL start = [startKeys containsObject:key];
            [counters->_starts addObject:@(start ? index : MTLCounterDontSample)];
            [counters->_ends addObject:@(start ? MTLCounterDontSample : index)];
        }
    }
    return counters->_buffers.count > 0 ? counters : nil;
}

- (void)record:(NSArray<NSNumber *> *)indices in:(VVMetalRecording *)recording commandBuffer:(VkCommandBuffer)cb
         stage:(VkPipelineStageFlagBits)stage
{
    for (NSUInteger i = 0; i < _buffers.count; i++) {
        const NSUInteger index = indices[i].unsignedIntegerValue;
        if (index == MTLCounterDontSample) {
            continue;
        }
        VVMetalCounterRecordReset(recording, cb, _buffers[i], index);
        VVMetalCounterRecordWrite(recording, cb, _buffers[i], index, stage);
    }
}

- (void)recordStartIn:(VVMetalRecording *)recording commandBuffer:(VkCommandBuffer)cb
{
    [self record:_starts in:recording commandBuffer:cb stage:VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT];
}

- (void)recordEndIn:(VVMetalRecording *)recording commandBuffer:(VkCommandBuffer)cb
{
    [self record:_ends in:recording commandBuffer:cb stage:VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT];
}

@end
