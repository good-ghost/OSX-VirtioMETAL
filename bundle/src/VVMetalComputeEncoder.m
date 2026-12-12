// MTLComputeCommandEncoder 구현 (WI-11.007, REQ-099).
//
// dispatch 하나마다: 파이프라인의 threadgroup 크기·메모리 길이에 맞는 VkPipeline을 고르고, descriptor set 0의 binding n에
// [[buffer(n)]]으로 묶은 버퍼(offset 포함)를 쓴 뒤 vkCmdDispatch를 기록한다(METAL-DESIGN §5.3). 명령 사이 장벽은
// VVMetalRecording이 넣는다. dispatchType이 concurrent여도 명령 사이에 장벽을 넣으므로 serial과 같게 동작한다.
#import "VVMetalComputeEncoder.h"

#import "VVMetalComputePipeline.h"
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
    VkPipeline pipeline = [_pipeline pipelineForThreadgroupSize:threadsPerThreadgroup threadgroupWords:words];
    if (pipeline == VK_NULL_HANDLE) {
        [self fail:@"no Vulkan pipeline for this threadgroup size"];
        return;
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
        infos[writeCount] = (VkDescriptorBufferInfo){.buffer = _buffers[slot].vkBuffer, .offset = _offsets[slot], .range = VK_WHOLE_SIZE};
        writes[writeCount] = (VkWriteDescriptorSet){
            .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = set,
            .dstBinding = slot,
            .descriptorCount = 1,
            .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
            .pBufferInfo = &infos[writeCount],
        };
        writeCount++;
        [_recording retainObject:_buffers[slot]];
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
    _bindPipeline(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
    _bindDescriptorSets(commandBuffer, VK_PIPELINE_BIND_POINT_COMPUTE, _pipeline.pipelineLayout, 0, 1, &set, 0, NULL);
    _dispatch(commandBuffer, (uint32_t)threadgroupsPerGrid.width, (uint32_t)threadgroupsPerGrid.height,
              (uint32_t)threadgroupsPerGrid.depth);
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

// 격자가 threadgroup 크기로 나누어떨어질 때만 지원한다. 나누어떨어지지 않는 격자(non-uniform threadgroup)는 마지막
// threadgroup의 스레드 수가 줄어야 하는데, 변환한 셰이더에는 그 정보를 줄 방법이 없다. 이 장치는 그 기능이 있는 GPU
// family를 지원한다고 답하지 않는다(supportsFamily: NO, METAL-DESIGN §3.2).
- (void)dispatchThreads:(MTLSize)threadsPerGrid threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
{
    if (![self canRecord:"dispatchThreads"]) {
        return;
    }
    if (threadsPerThreadgroup.width == 0 || threadsPerThreadgroup.height == 0 || threadsPerThreadgroup.depth == 0) {
        [self fail:@"dispatchThreads with an empty threadgroup"];
        return;
    }
    if (threadsPerGrid.width % threadsPerThreadgroup.width != 0 || threadsPerGrid.height % threadsPerThreadgroup.height != 0 ||
        threadsPerGrid.depth % threadsPerThreadgroup.depth != 0) {
        [self fail:[NSString stringWithFormat:@"dispatchThreads grid %lux%lux%lu is not a multiple of the threadgroup "
                                              @"(non-uniform threadgroups are not supported)",
                                              (unsigned long)threadsPerGrid.width, (unsigned long)threadsPerGrid.height,
                                              (unsigned long)threadsPerGrid.depth]];
        return;
    }
    [self dispatchThreadgroups:MTLSizeMake(threadsPerGrid.width / threadsPerThreadgroup.width,
                                           threadsPerGrid.height / threadsPerThreadgroup.height,
                                           threadsPerGrid.depth / threadsPerThreadgroup.depth)
         threadsPerThreadgroup:threadsPerThreadgroup];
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
    _ended = YES;
    // 기록은 명령 버퍼가 완료까지 쥔다. 인코더는 자동 해제 풀에 오래 남을 수 있으므로 여기서 놓아, GPU가 끝나면 기록이 쥔
    // 임시 버퍼가 바로 풀에 돌아오게 한다(WI-28.003, METAL-ANALYSIS MA-119). 이 뒤의 기록 메서드는 canRecord에서 막힌다.
    _recording = nil;
    [_owner encoderEnded];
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
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage
{
}

- (void)useResources:(const id<MTLResource> _Nonnull[_Nonnull])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
}

- (void)useHeap:(id<MTLHeap>)heap
{
}

- (void)useHeaps:(const id<MTLHeap> _Nonnull[_Nonnull])heaps count:(NSUInteger)count
{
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

- (void)setVisibleFunctionTable:(id<MTLVisibleFunctionTable>)visibleFunctionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self unsupported:"setVisibleFunctionTable"];
}

- (void)setVisibleFunctionTables:(const id<MTLVisibleFunctionTable> _Nullable[_Nonnull])visibleFunctionTables
                 withBufferRange:(NSRange)range
{
    [self unsupported:"setVisibleFunctionTables"];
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

- (void)dispatchThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)indirectBuffer
                          indirectBufferOffset:(NSUInteger)indirectBufferOffset
                         threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
{
    [self unsupported:"dispatchThreadgroupsWithIndirectBuffer"];
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandBuffer withRange:(NSRange)executionRange
{
    [self unsupported:"executeCommandsInBuffer:withRange"];
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandbuffer
                 indirectBuffer:(id<MTLBuffer>)indirectRangeBuffer
           indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    [self unsupported:"executeCommandsInBuffer:indirectBuffer"];
}

- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)sampleBuffer
                 atSampleIndex:(NSUInteger)sampleIndex
                   withBarrier:(BOOL)barrier
{
    [self unsupported:"sampleCountersInBuffer"];
}

@end
