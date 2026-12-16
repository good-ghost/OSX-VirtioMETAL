// MTLComputeCommandEncoder 구현 (WI-11.007, REQ-099).
//
// dispatch 하나마다: 파이프라인의 threadgroup 크기·메모리 길이에 맞는 VkPipeline을 고르고, descriptor set 0의 binding n에
// [[buffer(n)]]으로 묶은 버퍼(offset 포함)를 쓴 뒤 vkCmdDispatch를 기록한다(METAL-DESIGN §5.3). 명령 사이 장벽은
// VVMetalRecording이 넣는다. dispatchType이 concurrent여도 명령 사이에 장벽을 넣으므로 serial과 같게 동작한다.
#import "VVMetalFunctionTable.h"
#import "VVMetalIndirectCommandBuffer.h"
#import "VVMetalCounters.h"
#import "VVMetalComputeEncoder.h"

#import "VVMetalResourceHeap.h"

#import "VVMetalComputePipeline.h"
#import "VVMetalGridSplit.h"
#import "VVMetalPolicy.h"
#import "VVMetalState.h"
#import "VVMetalTexture.h"
#import "VVMetalTrace.h"
#import "VVMetalUploadPool.h"

// 프로토콜 메서드는 Metal이 정한 서명을 그대로 따라야 해서, 쓰지 않는 인자가 많다.
#pragma clang diagnostic ignored "-Wunused-parameter"

// descriptor pool 하나에 담을 set 수. 다 쓰면 새 pool을 만든다.
static const uint32_t kSetsPerDescriptorPool = 64;
// compute 텍스처·샘플러 번호의 수(Metal 한도, 렌더 인코더와 같음, WI-20.007)
enum { kMaxComputeTextures = 128, kMaxComputeSamplers = 16 };
// 세트 하나가 평균으로 쓰는 이미지·샘플러 descriptor 수(pool 크기). 모자라면 새 pool을 만든다.
static const uint32_t kImagesPerSet = 8;
// threadgroup 메모리 길이의 단위(Metal: setThreadgroupMemoryLength의 길이는 16의 배수).
static const NSUInteger kThreadgroupMemoryGranularity = 16;
static const NSUInteger kWordBytes = 4;
// setBytes 데이터의 정렬 하한(Metal 상수 버퍼의 float4 정렬). 장치의 storage buffer offset 정렬이 더 크면 그것을 쓴다.
static const NSUInteger kMinUploadAlignment = 16;

#pragma mark - descriptor set 할당

// 인코더 하나가 쓰는 descriptor pool들. 기록이 GPU 완료까지 붙잡고, 해제될 때 pool을 지운다(set도 함께 해제된다).
@interface VVMetalDescriptorArena : NSObject
- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan;
- (VkDescriptorSet)allocateWithLayout:(VkDescriptorSetLayout)layout;
@end

@implementation VVMetalDescriptorArena {
    VVMetalVulkan *_vulkan;
    NSMutableArray<NSNumber *> *_pools;  // VkDescriptorPool
    PFN_vkCreateDescriptorPool _createPool;
    PFN_vkDestroyDescriptorPool _destroyPool;
    PFN_vkAllocateDescriptorSets _allocateSets;
}

- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _vulkan = vulkan;
    _pools = [NSMutableArray array];
    _createPool = (PFN_vkCreateDescriptorPool)[vulkan deviceProcAddr:"vkCreateDescriptorPool"];
    _destroyPool = (PFN_vkDestroyDescriptorPool)[vulkan deviceProcAddr:"vkDestroyDescriptorPool"];
    _allocateSets = (PFN_vkAllocateDescriptorSets)[vulkan deviceProcAddr:"vkAllocateDescriptorSets"];
    return self;
}

- (BOOL)addPool
{
    if (_vulkan.deviceLost) {
        os_log_error(VVMetalLog(), "compute: device lost");
        return NO;
    }
    const VkDescriptorPoolSize sizes[] = {
        {VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, kSetsPerDescriptorPool * VVMetalArgumentSlotCount},
        {VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, kSetsPerDescriptorPool * kImagesPerSet},
        {VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, kSetsPerDescriptorPool * kImagesPerSet},
        {VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER, kSetsPerDescriptorPool * 2},
        {VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER, kSetsPerDescriptorPool * 2},
        {VK_DESCRIPTOR_TYPE_SAMPLER, kSetsPerDescriptorPool * kImagesPerSet},
    };
    const VkDescriptorPoolCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = kSetsPerDescriptorPool,
        .poolSizeCount = sizeof sizes / sizeof sizes[0],
        .pPoolSizes = sizes,
    };
    VkDescriptorPool pool = VK_NULL_HANDLE;
    const VkResult result = _createPool(_vulkan.device, &info, NULL, &pool);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "compute: vkCreateDescriptorPool %d", result);
        return NO;
    }
    [_pools addObject:@((uint64_t)pool)];
    return YES;
}

- (VkDescriptorSet)allocateWithLayout:(VkDescriptorSetLayout)layout
{
    if (_createPool == NULL || _destroyPool == NULL || _allocateSets == NULL) {
        os_log_error(VVMetalLog(), "compute: Vulkan descriptor functions missing");
        return VK_NULL_HANDLE;
    }
    // 마지막 pool에서 먼저 받고, 모자라면 새 pool에서 한 번 더 받는다.
    for (int attempt = 0; attempt < 2; attempt++) {
        if (_pools.count == 0 || attempt == 1) {
            if (![self addPool]) {
                return VK_NULL_HANDLE;
            }
        }
        const VkDescriptorSetAllocateInfo info = {
            .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = (VkDescriptorPool)_pools.lastObject.unsignedLongLongValue,
            .descriptorSetCount = 1,
            .pSetLayouts = &layout,
        };
        VkDescriptorSet set = VK_NULL_HANDLE;
        const VkResult result = _allocateSets(_vulkan.device, &info, &set);
        if (result == VK_SUCCESS) {
            return set;
        }
        if (result != VK_ERROR_OUT_OF_POOL_MEMORY && result != VK_ERROR_FRAGMENTED_POOL) {
            os_log_error(VVMetalLog(), "compute: vkAllocateDescriptorSets %d", result);
            return VK_NULL_HANDLE;
        }
    }
    os_log_error(VVMetalLog(), "compute: descriptor pool exhausted");
    return VK_NULL_HANDLE;
}

- (void)dealloc
{
    if (_vulkan.deviceLost) {
        return;  // 장치 손실 뒤에는 Vulkan을 부르지 않는다(VVMetalVulkan.deviceLost)
    }
    for (NSNumber *pool in _pools) {
        _destroyPool(_vulkan.device, (VkDescriptorPool)pool.unsignedLongLongValue, NULL);
    }
}

@end

#pragma mark - 인코더

@implementation VVMetalComputeEncoder {
    VVMetalPassCounters *_passCounters;  // 패스 설명자의 샘플 자리(WI-32.002)
    id<VVMetalEncoderOwner> _owner;
    VVMetalRecording *_recording;
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    MTLDispatchType _dispatchType;
    NSString *_label;
    BOOL _ended;
    VVMetalComputePipeline *_pipeline;
    VVMetalBuffer *_buffers[VVMetalArgumentSlotCount];
    NSUInteger _offsets[VVMetalArgumentSlotCount];
    NSUInteger _threadgroupLengths[VVMetalArgumentSlotCount];
    VVMetalTexture *_textures[kMaxComputeTextures];       // WI-20.007
    VVMetalSamplerState *_samplers[kMaxComputeSamplers];  // WI-20.007
    VVMetalDescriptorArena *_arena;   // 처음 dispatch 때 만든다
    VVMetalUploadChunk *_uploadChunk;  // setBytes가 처음 불릴 때 빌린다
    PFN_vkUpdateDescriptorSets _updateDescriptorSets;
    PFN_vkCmdBindPipeline _bindPipeline;
    PFN_vkCmdBindDescriptorSets _bindDescriptorSets;
    PFN_vkCmdDispatch _dispatch;
}

+ (instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                       recording:(VVMetalRecording *)recording
                          device:(id<MTLDevice>)device
                    dispatchType:(MTLDispatchType)dispatchType
{
    return [[VVMetalComputeEncoder alloc] initWithOwner:owner recording:recording device:device dispatchType:dispatchType];
}

- (instancetype)initWithOwner:(id<VVMetalEncoderOwner>)owner
                    recording:(VVMetalRecording *)recording
                       device:(id<MTLDevice>)device
                 dispatchType:(MTLDispatchType)dispatchType
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _owner = owner;
    _recording = recording;
    _device = device;
    _vulkan = [(id<VVMetalDeviceInternal>)device vvVulkan];
    _dispatchType = dispatchType;
    _updateDescriptorSets = (PFN_vkUpdateDescriptorSets)[recording deviceProcAddr:"vkUpdateDescriptorSets"];
    _bindPipeline = (PFN_vkCmdBindPipeline)[recording deviceProcAddr:"vkCmdBindPipeline"];
    _bindDescriptorSets = (PFN_vkCmdBindDescriptorSets)[recording deviceProcAddr:"vkCmdBindDescriptorSets"];
    _dispatch = (PFN_vkCmdDispatch)[recording deviceProcAddr:"vkCmdDispatch"];
    return self;
}

// endEncoding 없이 버려진 인코더도 명령 버퍼가 다음 인코더를 만들 수 있게 한다.
- (void)dealloc
{
    if (!_ended) {
        [_owner encoderEnded];
    }
}

// 사용 오류: 로그를 남기고 명령 버퍼를 오류로 끝내게 한다.
- (void)fail:(NSString *)reason
{
    os_log_error(VVMetalLog(), "compute: %{public}@", reason);
    [_owner encoderFailed:reason];
}

- (BOOL)canRecord:(const char *)command
{
    if (_ended) {
        os_log_error(VVMetalLog(), "compute: %{public}s after endEncoding is ignored", command);
        return NO;
    }
    return YES;
}

- (BOOL)validSlot:(NSUInteger)index command:(const char *)command
{
    if (index >= VVMetalArgumentSlotCount) {
        [self fail:[NSString stringWithFormat:@"%s index %lu is out of range (0..%d)", command, (unsigned long)index,
                                              VVMetalArgumentSlotCount - 1]];
        return NO;
    }
    return YES;
}

#pragma mark 상태 (REQ-099)

- (void)setComputePipelineState:(id<MTLComputePipelineState>)state
{
    if (![self canRecord:"setComputePipelineState"]) {
        return;
    }
    if (![(id)state isKindOfClass:[VVMetalComputePipeline class]] || state.device != _device) {
        [self fail:@"setComputePipelineState with a pipeline from another device"];
        return;
    }
    _pipeline = (VVMetalComputePipeline *)state;
}

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (![self canRecord:"setBuffer"] || ![self validSlot:index command:"setBuffer"]) {
        return;
    }
    if (buffer != nil && ![(id)buffer isKindOfClass:[VVMetalBuffer class]]) {
        [self fail:@"setBuffer with a buffer from another device"];
        return;
    }
    _buffers[index] = (VVMetalBuffer *)buffer;
    _offsets[index] = offset;
}

- (void)setBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (![self canRecord:"setBufferOffset"] || ![self validSlot:index command:"setBufferOffset"]) {
        return;
    }
    _offsets[index] = offset;
}

- (void)setBuffers:(const id<MTLBuffer> _Nullable[_Nonnull])buffers
           offsets:(const NSUInteger[_Nonnull])offsets
         withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

// Metal의 setBytes는 데이터를 명령 버퍼에 복사한다. 장치의 업로드 풀에서 빌린 Shared 버퍼에 복사해 같은 효과를 낸다.
- (void)setBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (![self canRecord:"setBytes"] || ![self validSlot:index command:"setBytes"]) {
        return;
    }
    if (_vulkan.deviceLost) {
        return;  // dispatch도 기록하지 않으므로 업로드 버퍼를 만들지 않는다
    }
    if (bytes == NULL || length == 0 || length > VVMetalMaxSetBytesLength) {
        [self fail:[NSString stringWithFormat:@"setBytes length %lu is not in 1..%d", (unsigned long)length,
                                              VVMetalMaxSetBytesLength]];
        return;
    }
    const NSUInteger alignment = MAX(kMinUploadAlignment, (NSUInteger)_vulkan.limits.minStorageBufferOffsetAlignment);
    NSUInteger offset = _uploadChunk != nil ? [_uploadChunk copyBytes:bytes length:length alignment:alignment] : NSNotFound;
    if (offset == NSNotFound) {
        _uploadChunk = [(id<VVMetalDeviceInternal>)_device vvUploadChunk];
        if (_uploadChunk == nil) {
            [self fail:@"setBytes: no upload buffer"];
            return;
        }
        [_recording retainObject:_uploadChunk];
        offset = [_uploadChunk copyBytes:bytes length:length alignment:alignment];
    }
    _buffers[index] = _uploadChunk.buffer;
    _offsets[index] = offset;
}

- (void)setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    if (![self canRecord:"setThreadgroupMemoryLength"] || ![self validSlot:index command:"setThreadgroupMemoryLength"]) {
        return;
    }
    if (length % kThreadgroupMemoryGranularity != 0) {
        [self fail:[NSString stringWithFormat:@"threadgroup memory length %lu is not a multiple of %lu", (unsigned long)length,
                                              (unsigned long)kThreadgroupMemoryGranularity]];
        return;
    }
    _threadgroupLengths[index] = length;
}

#pragma mark dispatch (REQ-099)

// 기록할 수 있는지 확인하고, 그렇지 않으면 이유를 돌려준다.
- (NSString *)problemForThreadgroups:(MTLSize)groups threadsPerThreadgroup:(MTLSize)threads words:(uint32_t *)words
{
    if (_pipeline == nil) {
        return @"dispatch without a compute pipeline state";
    }
    if (_updateDescriptorSets == NULL || _bindPipeline == NULL || _bindDescriptorSets == NULL || _dispatch == NULL) {
        return @"Vulkan dispatch functions missing";
    }
    const VVMetalVulkanLimits limits = _vulkan.limits;
    const NSUInteger total = threads.width * threads.height * threads.depth;
    if (threads.width == 0 || threads.height == 0 || threads.depth == 0 || total > _pipeline.maxTotalThreadsPerThreadgroup ||
        threads.width > limits.maxThreadsPerThreadgroup[0] || threads.height > limits.maxThreadsPerThreadgroup[1] ||
        threads.depth > limits.maxThreadsPerThreadgroup[2]) {
        return [NSString stringWithFormat:@"threadsPerThreadgroup %lux%lux%lu is not allowed (max total %lu)",
                                          (unsigned long)threads.width, (unsigned long)threads.height, (unsigned long)threads.depth,
                                          (unsigned long)_pipeline.maxTotalThreadsPerThreadgroup];
    }
    if (groups.width > limits.maxThreadgroupsPerGrid[0] || groups.height > limits.maxThreadgroupsPerGrid[1] ||
        groups.depth > limits.maxThreadgroupsPerGrid[2]) {
        return [NSString stringWithFormat:@"threadgroupsPerGrid %lux%lux%lu exceeds the device limit", (unsigned long)groups.width,
                                          (unsigned long)groups.height, (unsigned long)groups.depth];
    }
    NSUInteger threadgroupBytes = 0;
    for (uint32_t slot = 0; slot < VVMetalArgumentSlotCount; slot++) {
        words[slot] = 0;
        if ((_pipeline.threadgroupMask & (1u << slot)) != 0) {
            if (_threadgroupLengths[slot] == 0) {
                return [NSString stringWithFormat:@"threadgroup memory %u has no length", slot];
            }
            threadgroupBytes += _threadgroupLengths[slot];
            words[slot] = (uint32_t)(_threadgroupLengths[slot] / kWordBytes);
        }
    }
    if (threadgroupBytes > limits.maxThreadgroupMemory) {
        return [NSString stringWithFormat:@"threadgroup memory %lu bytes exceeds %u", (unsigned long)threadgroupBytes,
                                          limits.maxThreadgroupMemory];
    }
    for (uint32_t slot = 0; slot < VVMetalArgumentSlotCount; slot++) {
        if ((_pipeline.bufferMask & (1u << slot)) == 0) {
            continue;
        }
        if (_buffers[slot] == nil && [_pipeline substituteForBuffer:slot] != nil) {
            continue;  // 비워 둘 수 있는 인자(WI-29.010b)
        }
        if (_buffers[slot] == nil) {
            return [NSString stringWithFormat:@"buffer %u is not set", slot];
        }
        if (_offsets[slot] >= _buffers[slot].length) {
            return [NSString stringWithFormat:@"buffer %u offset %lu is outside the buffer (%lu bytes)", slot,
                                              (unsigned long)_offsets[slot], (unsigned long)_buffers[slot].length];
        }
        if (_offsets[slot] % limits.minStorageBufferOffsetAlignment != 0) {
            return [NSString stringWithFormat:@"buffer %u offset %lu is not a multiple of %u", slot, (unsigned long)_offsets[slot],
                                              limits.minStorageBufferOffsetAlignment];
        }
    }
    return nil;
}

- (void)dispatchThreadgroups:(MTLSize)threadgroupsPerGrid threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
{
    [self dispatchThreadgroups:threadgroupsPerGrid threadsPerThreadgroup:threadsPerThreadgroup threads:NULL indirect:nil offset:0];
}

// threadgroup 수를 GPU가 버퍼에서 읽는다(WI-29.009). MTLDispatchThreadgroupsIndirectArguments와 VkDispatchIndirectCommand는 같은 배치다.
- (void)dispatchThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)indirectBuffer
                          indirectBufferOffset:(NSUInteger)indirectBufferOffset
                         threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
{
    static const NSUInteger kIndirectAlignment = 4;
    _Static_assert(sizeof(MTLDispatchThreadgroupsIndirectArguments) == sizeof(VkDispatchIndirectCommand), "indirect dispatch layout");
    if (![(id)indirectBuffer isKindOfClass:[VVMetalBuffer class]] || indirectBufferOffset % kIndirectAlignment != 0 ||
        indirectBufferOffset > indirectBuffer.length ||
        sizeof(VkDispatchIndirectCommand) > indirectBuffer.length - indirectBufferOffset) {
        [self fail:[NSString stringWithFormat:@"indirect dispatch buffer missing, unaligned or out of range (offset %lu)",
                                              (unsigned long)indirectBufferOffset]];
        return;
    }
    // 수는 알 수 없으므로 1로 두고 threadgroup 크기만 확인한다
    [self dispatchThreadgroups:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:threadsPerThreadgroup threads:NULL
                      indirect:(VVMetalBuffer *)indirectBuffer offset:indirectBufferOffset];
}

// threads는 나누어떨어지지 않는 격자의 스레드 수(dispatchThreads:, WI-29.010)이고 다른 경우는 NULL이다.
- (void)dispatchThreadgroups:(MTLSize)threadgroupsPerGrid
       threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
                     threads:(const uint32_t *_Nullable)threads
                    indirect:(nullable VVMetalBuffer *)indirect
                      offset:(NSUInteger)indirectOffset
{
    if (![self canRecord:"dispatchThreadgroups"]) {
        return;
    }
    // 장치 손실 뒤에는 기록하지 않는다. 명령 버퍼는 commit 때 MTLCommandBufferErrorDeviceRemoved로 끝난다.
    if (_vulkan.deviceLost) {
        os_log_error(VVMetalLog(), "compute: dispatch after device loss is not recorded");
        return;
    }
    uint32_t words[VVMetalArgumentSlotCount];
    NSString *problem = [self problemForThreadgroups:threadgroupsPerGrid threadsPerThreadgroup:threadsPerThreadgroup words:words];
    if (problem != nil) {
        [self fail:problem];
        return;
    }
    if (threadgroupsPerGrid.width == 0 || threadgroupsPerGrid.height == 0 || threadgroupsPerGrid.depth == 0) {
        return;  // 할 일이 없다
    }
    const uint32_t size[3] = {(uint32_t)threadsPerThreadgroup.width, (uint32_t)threadsPerThreadgroup.height,
                              (uint32_t)threadsPerThreadgroup.depth};
    VVGridPart parts[kVVGridMaxParts] = {
        {{0, 0, 0},
         {(uint32_t)threadgroupsPerGrid.width, (uint32_t)threadgroupsPerGrid.height, (uint32_t)threadgroupsPerGrid.depth},
         {size[0], size[1], size[2]}}};
    const uint32_t partCount = threads != NULL ? VVSplitGrid(threads, size, parts) : 1;
    VkPipeline pipelines[kVVGridMaxParts];
    for (uint32_t i = 0; i < partCount; i++) {
        pipelines[i] = [_pipeline pipelineForThreadgroupSize:parts[i].size nominalSize:size threadgroupWords:words];
        if (pipelines[i] == VK_NULL_HANDLE) {
            [self fail:@"no Vulkan pipeline for this threadgroup size"];
            return;
        }
    }
    if (_arena == nil) {
        _arena = [[VVMetalDescriptorArena alloc] initWithVulkan:_vulkan];
        [_recording retainObject:_arena];
    }
    const VkDescriptorSet set = [_arena allocateWithLayout:_pipeline.setLayout];
    if (set == VK_NULL_HANDLE) {
        [self fail:@"no descriptor set"];
        return;
    }
    VkDescriptorBufferInfo infos[VVMetalArgumentSlotCount];
    VkWriteDescriptorSet writes[VVMetalArgumentSlotCount];
    uint32_t writeCount = 0;
    for (uint32_t slot = 0; slot < VVMetalArgumentSlotCount; slot++) {
        if ((_pipeline.bufferMask & (1u << slot)) == 0) {
            continue;
        }
        VVMetalBuffer *buffer = _buffers[slot] ?: [_pipeline substituteForBuffer:slot];
        infos[writeCount] = (VkDescriptorBufferInfo){
            .buffer = buffer.vkBuffer, .offset = _buffers[slot] != nil ? _offsets[slot] : 0, .range = VK_WHOLE_SIZE};
        writes[writeCount] = (VkWriteDescriptorSet){
            .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = set,
            .dstBinding = slot,
            .descriptorCount = 1,
            .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
            .pBufferInfo = &infos[writeCount],
        };
        writeCount++;
        [_recording retainObject:buffer];
    }
    _updateDescriptorSets(_vulkan.device, writeCount, writes, 0, NULL);
#ifdef VV_DEBUG
    VVMetalTraceDraw([@"compute " stringByAppendingString:_pipeline.functionName ?: @"-"]);
#endif
    NSString *imageProblem = [self fillImageBindings:set];
    if (imageProblem != nil) {
        [self fail:imageProblem];
        return;
    }
    const VkCommandBuffer commandBuffer = _recording.commandBuffer;
    _bindDescriptorSets(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, _pipeline.pipelineLayout, 0, 1, &set, 0, NULL);
    if (_pipeline.usesResourceHeap) {
        const VkDescriptorSet heapSet = _vulkan.resourceHeap.descriptorSet;
        _bindDescriptorSets(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, _pipeline.pipelineLayout, VVMetalHeapDescriptorSet, 1, &heapSet, 0, NULL);
    }
    if (_pipeline.usesGridConstants) {
        VVMetalGridConstants constants = {{0}, {0}};
        for (uint32_t axis = 0; threads != NULL && axis < 3; axis++) {
            constants.threads[axis] = threads[axis];
            constants.threadgroups[axis] = (threads[axis] + size[axis] - 1) / size[axis];
        }
        ((PFN_vkCmdPushConstants)[_recording deviceProcAddr:"vkCmdPushConstants"])(
            commandBuffer, _pipeline.pipelineLayout, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof constants, &constants);
    }
    _bindPipeline(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, pipelines[0]);
    if (indirect != nil) {
        [_recording retainObject:indirect];
        ((PFN_vkCmdDispatchIndirect)[_recording deviceProcAddr:"vkCmdDispatchIndirect"])(commandBuffer, indirect.vkBuffer, indirectOffset);
    }
    // 조각들은 한 dispatch이므로 사이에 장벽을 넣지 않는다. 크기가 dispatch의 것과 같은 조각은 처음(위치 0)뿐이다.
    for (uint32_t i = 0; indirect == nil && i < partCount; i++) {
        const VVGridPart *part = &parts[i];
        if (i > 0) {
            _bindPipeline(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, pipelines[i]);
        }
        if (memcmp(part->size, size, sizeof size) == 0) {
            _dispatch(commandBuffer, part->groups[0], part->groups[1], part->groups[2]);
        } else {
            ((PFN_vkCmdDispatchBase)[_recording deviceProcAddr:"vkCmdDispatchBase"])(commandBuffer, part->base[0], part->base[1], part->base[2],
                                                                                    part->groups[0], part->groups[1], part->groups[2]);
        }
    }
    [_recording retainObject:_pipeline];
    [_recording barrierAfterCommand];
}

// 텍스처·샘플러 descriptor를 채운다(WI-20.007). IOSurface·버퍼 텍스처는 여기서 올리기를 기록하므로 dispatch보다 앞선다.
// 빠진 것이 있으면 이유(명령 버퍼는 오류, 렌더 인코더와 같은 사용 오류 처리).
- (NSString *)fillImageBindings:(VkDescriptorSet)set
{
    NSUInteger count = 0;
    const VVMetalShaderBinding *bindings = [_pipeline imageBindingsWithCount:&count];
    if (count == 0) {
        return nil;
    }
    VkDescriptorImageInfo infos[count];
    VkBufferView texelViews[count];
    VkWriteDescriptorSet writes[count];
    for (NSUInteger i = 0; i < count; i++) {
        const VVMetalShaderBinding b = bindings[i];
        writes[i] = (VkWriteDescriptorSet){
            .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = set, .dstBinding = b.binding, .descriptorCount = 1,
            .pImageInfo = &infos[i]};
        if (b.kind == VVAIR2SPV_BINDING_SAMPLER) {
            VVMetalSamplerState *sampler = b.index < kMaxComputeSamplers ? _samplers[b.index] : nil;
            if (sampler == nil) {
                return [NSString stringWithFormat:@"sampler %u is not set", b.index];
            }
            if (b.needsNormalizedCoordinates && sampler.usesPixelCoordinates) {
                return [NSString stringWithFormat:@"sampler %u uses pixel coordinates with a non-constant texel offset", b.index];
            }
            [_recording retainObject:sampler];
            infos[i] = (VkDescriptorImageInfo){sampler.sampler, VK_NULL_HANDLE, VK_IMAGE_LAYOUT_UNDEFINED};
            writes[i].descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER;
            continue;
        }
        const BOOL storage = b.kind == VVAIR2SPV_BINDING_STORAGE_IMAGE;
        VVMetalTexture *texture = b.index < kMaxComputeTextures ? _textures[b.index] : nil;
        if (texture == nil) {
            return [NSString stringWithFormat:@"texture %u is not set", b.index];
        }
        if (![texture useInRecording:_recording write:storage]) {
            return [NSString stringWithFormat:@"texture %u upload failed", b.index];
        }
        NSString *mismatch = [texture mismatchWithBinding:b];
        if (mismatch != nil) {
            return [NSString stringWithFormat:@"texture %u %@", b.index, mismatch];
        }
        if (b.texelBuffer) {
            texelViews[i] = texture.texelBufferView;
            if (texelViews[i] == VK_NULL_HANDLE) {
                return [NSString stringWithFormat:@"texture %u has no texel buffer view", b.index];
            }
            writes[i].pImageInfo = NULL;
            writes[i].pTexelBufferView = &texelViews[i];
            writes[i].descriptorType = storage ? VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER : VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER;
            continue;
        }
        const VkImageView view = storage ? texture.storageView : texture.sampledView;
        if (view == VK_NULL_HANDLE) {
            return [NSString stringWithFormat:@"texture %u has no %s view", b.index, storage ? "storage" : "sampled"];
        }
        infos[i] = (VkDescriptorImageInfo){VK_NULL_HANDLE, view, VK_IMAGE_LAYOUT_GENERAL};
        writes[i].descriptorType = storage ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
    }
    _updateDescriptorSets(_vulkan.device, (uint32_t)count, writes, 0, NULL);
    return nil;
}

// 격자가 threadgroup 크기로 나누어떨어지지 않으면 안쪽과 가장자리를 크기가 다른 조각으로 나눠 실행한다(WI-29.010, VVMetalGridSplit.h).
- (void)dispatchThreads:(MTLSize)threadsPerGrid threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
{
    if (![self canRecord:"dispatchThreads"]) {
        return;
    }
    if (threadsPerThreadgroup.width == 0 || threadsPerThreadgroup.height == 0 || threadsPerThreadgroup.depth == 0) {
        [self fail:@"dispatchThreads with an empty threadgroup"];
        return;
    }
    if (threadsPerGrid.width > UINT32_MAX || threadsPerGrid.height > UINT32_MAX || threadsPerGrid.depth > UINT32_MAX) {
        [self fail:@"dispatchThreads grid is too large"];
        return;
    }
    const uint32_t threads[3] = {(uint32_t)threadsPerGrid.width, (uint32_t)threadsPerGrid.height, (uint32_t)threadsPerGrid.depth};
    const MTLSize groups = MTLSizeMake(threadsPerGrid.width / threadsPerThreadgroup.width, threadsPerGrid.height / threadsPerThreadgroup.height,
                                       threadsPerGrid.depth / threadsPerThreadgroup.depth);
    const MTLSize rest = MTLSizeMake(threadsPerGrid.width % threadsPerThreadgroup.width, threadsPerGrid.height % threadsPerThreadgroup.height,
                                     threadsPerGrid.depth % threadsPerThreadgroup.depth);
    const BOOL uneven = rest.width != 0 || rest.height != 0 || rest.depth != 0;
    [self dispatchThreadgroups:MTLSizeMake(groups.width + (rest.width != 0), groups.height + (rest.height != 0), groups.depth + (rest.depth != 0))
         threadsPerThreadgroup:threadsPerThreadgroup
                       threads:uneven ? threads : NULL
                      indirect:nil
                        offset:0];
}

- (MTLDispatchType)dispatchType
{
    return _dispatchType;
}

#pragma mark MTLCommandEncoder

- (void)endEncoding
{
    if (_ended) {
        return;
    }
    if (_passCounters != nil && _recording != nil) {
        [_passCounters recordEndIn:_recording commandBuffer:_recording.commandBuffer];
    }
    _ended = YES;
    // 기록은 명령 버퍼가 완료까지 쥔다. 인코더는 자동 해제 풀에 오래 남을 수 있으므로 여기서 놓아, GPU가 끝나면 기록이 쥔
    // 임시 버퍼가 바로 풀에 돌아오게 한다(WI-28.003, METAL-ANALYSIS MA-119). 이 뒤의 기록 메서드는 canRecord에서 막힌다.
    _recording = nil;
    [_owner encoderEnded];
}

// 검증 레이어가 묻는다(WI-29.011). 명령 버퍼가 인코더의 주인이고, 끝난 인코더는 nil이다(레이어가 이것으로 인코딩이 끝났는지 본다).
- (id<MTLCommandBuffer>)commandBuffer
{
    return _ended ? nil : (id<MTLCommandBuffer>)_owner;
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

- (void)insertDebugSignpost:(NSString *)string
{
}

- (void)pushDebugGroup:(NSString *)string
{
}

- (void)popDebugGroup
{
}

// 명령 사이와 명령 버퍼 사이에 항상 장벽을 넣으므로(VVMetalRecording) 추가 장벽·fence가 필요 없다.
- (void)memoryBarrierWithScope:(MTLBarrierScope)scope
{
}

- (void)memoryBarrierWithResources:(const id<MTLResource> _Nonnull[_Nonnull])resources count:(NSUInteger)count
{
}

- (void)updateFence:(id<MTLFence>)fence
{
}

- (void)waitForFence:(id<MTLFence>)fence
{
}

- (void)barrierAfterQueueStages:(MTLStages)afterQueueStages beforeStages:(MTLStages)beforeStages API_AVAILABLE(macos(26.0))
{
}

// 자원은 dispatch가 기록에 붙잡으므로 따로 알릴 필요가 없다(힙은 범위 밖).
// argument buffer로 쓰는 자원(WI-30.010): 완료까지 붙잡고, IOSurface·버퍼를 감싼 텍스처는 올리기·되돌리기를 연결한다.
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage
{
    if (![self canRecord:"useResource"] || resource == nil) {
        return;
    }
    if ([(id)resource isKindOfClass:[VVMetalTexture class]]) {
        if (![(VVMetalTexture *)resource useInRecording:_recording write:(usage & MTLResourceUsageWrite) != 0]) {
            [self fail:@"useResource: texture upload failed"];
        }
    } else {
        [_recording retainObject:resource];
    }
}

- (void)useResources:(const id<MTLResource> _Nonnull[_Nonnull])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useResource:resources[i] usage:usage];
    }
}

- (void)useHeap:(id<MTLHeap>)heap
{
    if ([self canRecord:"useHeap"] && heap != nil) {
        [_recording retainObject:heap];
    }
}

- (void)useHeaps:(const id<MTLHeap> _Nonnull[_Nonnull])heaps count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useHeap:heaps[i]];
    }
}

#pragma mark 지원하지 않는 명령 (M7 범위 밖)

- (void)unsupported:(const char *)command
{
    [self fail:[NSString stringWithFormat:@"%s is not supported", command]];
}

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self unsupported:"setBuffer:offset:attributeStride:atIndex"];
}

- (void)setBuffers:(const id<MTLBuffer> _Nullable[_Nonnull])buffers
           offsets:(const NSUInteger[_Nonnull])offsets
  attributeStrides:(const NSUInteger[_Nonnull])strides
         withRange:(NSRange)range
{
    [self unsupported:"setBuffers:offsets:attributeStrides:withRange"];
}

- (void)setBufferOffset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self unsupported:"setBufferOffset:attributeStride:atIndex"];
}

- (void)setBytes:(const void *)bytes length:(NSUInteger)length attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self unsupported:"setBytes:length:attributeStride:atIndex"];
}

// 함수 테이블(WI-32.004): 테이블의 칸 버퍼를 그 버퍼 번호에 묶는다(변환기는 테이블 인자를 읽기 버퍼로 다룬다).
- (void)setVisibleFunctionTable:(id<MTLVisibleFunctionTable>)visibleFunctionTable atBufferIndex:(NSUInteger)bufferIndex
{
    if (visibleFunctionTable != nil && ![(id)visibleFunctionTable isKindOfClass:[VVMetalVisibleFunctionTable class]]) {
        [self fail:@"setVisibleFunctionTable: not a function table of this device"];
        return;
    }
    [self setBuffer:((VVMetalVisibleFunctionTable *)visibleFunctionTable).vvBuffer offset:0 atIndex:bufferIndex];
}

- (void)setVisibleFunctionTables:(const id<MTLVisibleFunctionTable> _Nullable[_Nonnull])visibleFunctionTables
                 withBufferRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVisibleFunctionTable:visibleFunctionTables[i] atBufferIndex:range.location + i];
    }
}

- (void)setIntersectionFunctionTable:(id<MTLIntersectionFunctionTable>)intersectionFunctionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self unsupported:"setIntersectionFunctionTable"];
}

- (void)setIntersectionFunctionTables:(const id<MTLIntersectionFunctionTable> _Nullable[_Nonnull])intersectionFunctionTables
                      withBufferRange:(NSRange)range
{
    [self unsupported:"setIntersectionFunctionTables"];
}

- (void)setAccelerationStructure:(id<MTLAccelerationStructure>)accelerationStructure atBufferIndex:(NSUInteger)bufferIndex
{
    [self unsupported:"setAccelerationStructure"];
}

#pragma mark 텍스처·샘플러 (WI-20.007)

- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    if (![self canRecord:"setTexture"]) {
        return;
    }
    if (index >= kMaxComputeTextures || (texture != nil && ![(id)texture isKindOfClass:[VVMetalTexture class]])) {
        [self fail:[NSString stringWithFormat:@"setTexture index %lu out of range or texture from another device", (unsigned long)index]];
        return;
    }
    _textures[index] = (VVMetalTexture *)texture;
}

- (void)setTextures:(const id<MTLTexture> _Nullable[_Nonnull])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTexture:textures[i] atIndex:range.location + i];
    }
}

- (void)setSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    if (![self canRecord:"setSamplerState"]) {
        return;
    }
    if (index >= kMaxComputeSamplers || (sampler != nil && ![(id)sampler isKindOfClass:[VVMetalSamplerState class]])) {
        [self fail:[NSString stringWithFormat:@"setSamplerState index %lu out of range or sampler from another device", (unsigned long)index]];
        return;
    }
    _samplers[index] = (VVMetalSamplerState *)sampler;
}

- (void)setSamplerStates:(const id<MTLSamplerState> _Nullable[_Nonnull])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setSamplerState:samplers[i] atIndex:range.location + i];
    }
}

// LOD 범위는 샘플러에 이미 정해져 있어 따로 적용하지 않는다(렌더 인코더와 같음).
- (void)setSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)lodMinClamp lodMaxClamp:(float)lodMaxClamp atIndex:(NSUInteger)index
{
    [self setSamplerState:sampler atIndex:index];
}

- (void)setSamplerStates:(const id<MTLSamplerState> _Nullable[_Nonnull])samplers
            lodMinClamps:(const float[_Nonnull])lodMinClamps
            lodMaxClamps:(const float[_Nonnull])lodMaxClamps
               withRange:(NSRange)range
{
    [self setSamplerStates:samplers withRange:range];
}

- (void)setImageblockWidth:(NSUInteger)width height:(NSUInteger)height
{
    [self unsupported:"setImageblockWidth"];
}

- (void)setStageInRegion:(MTLRegion)region
{
    [self unsupported:"setStageInRegion"];
}

- (void)setStageInRegionWithIndirectBuffer:(id<MTLBuffer>)indirectBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    [self unsupported:"setStageInRegionWithIndirectBuffer"];
}

// 간접 명령 버퍼(WI-32.003): CPU에서 채운 명령을 이 인코더의 메서드로 풀어 낸다.
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandBuffer withRange:(NSRange)executionRange
{
    if (![self canRecord:"executeCommandsInBuffer:withRange"]) {
        return;
    }
    if (![(id)indirectCommandBuffer isKindOfClass:[VVMetalIndirectCommandBuffer class]]) {
        [self fail:@"executeCommandsInBuffer: not an indirect command buffer of this device"];
        return;
    }
    NSString *problem = [(VVMetalIndirectCommandBuffer *)indirectCommandBuffer executeRange:executionRange onComputeEncoder:self];
    if (problem != nil) {
        [self fail:problem];
    }
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandbuffer
                 indirectBuffer:(id<MTLBuffer>)indirectRangeBuffer
           indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    [self unsupported:"executeCommandsInBuffer:indirectBuffer"];
}

// 카운터(WI-32.002): 앞 dispatch가 끝난 뒤의 시각을 쓴다. dispatch 사이 장벽은 늘 있으므로 withBarrier와 관계없이 같다.
- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)sampleBuffer
                 atSampleIndex:(NSUInteger)sampleIndex
                   withBarrier:(BOOL)barrier
{
    if (![self canRecord:"sampleCountersInBuffer"]) {
        return;
    }
    if (!VVMetalCounterIndexValid(sampleBuffer, sampleIndex)) {
        [self unsupported:"sampleCountersInBuffer with an invalid sample buffer or index"];
        return;
    }
    VVMetalCounterRecordReset(_recording, _recording.commandBuffer, sampleBuffer, sampleIndex);
    VVMetalCounterRecordWrite(_recording, _recording.commandBuffer, sampleBuffer, sampleIndex, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT);
}

- (void)vvBeginPassCounters:(VVMetalPassCounters *)counters
{
    _passCounters = counters;
    if ([self canRecord:"sampleBufferAttachments"]) {
        [counters recordStartIn:_recording commandBuffer:_recording.commandBuffer];
    }
}

@end
