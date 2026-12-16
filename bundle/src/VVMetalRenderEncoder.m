// MTLRenderCommandEncoder 구현 (WI-15.006, REQ-111).
//
// 대응(METAL-DESIGN §10.5):
// - 패스: 색·깊이·스텐실 첨부의 level·slice 하나를 뷰로 vkCmdBeginRendering(레이아웃 GENERAL), 불러오기·저장·지우기 그대로.
// - 뷰포트: 높이를 음수로(y = originY + height, height = -height) 두어 Metal 정규화 좌표(y 위쪽 +1)를 그대로 쓴다.
//   감기(MTLWinding)는 같은 값의 VkFrontFace로(음수 높이 뷰포트에서 방향이 Metal과 같아짐, MA-61).
// - 버퍼·텍스처·샘플러: 파이프라인의 단계별 binding(set 0 정점, set 1 조각)에 그리기마다 descriptor set을 채운다.
//   정점 서술자가 쓰는 버퍼 b는 정점 입력 binding b로도 묶는다.
#import "VVMetalIndirectCommandBuffer.h"
#import "VVMetalCounters.h"
#import "VVMetalRenderEncoder.h"

#import "VVMetalResourceHeap.h"

#import <IOSurface/IOSurfaceRef.h>

#import "VVMetalPolicy.h"
#import "VVMetalRenderPipeline.h"
#import "VVMetalState.h"
#import "VVMetalTexture.h"
#import "VVMetalTrace.h"
#import "VVMetalUploadPool.h"

// 프로토콜 메서드는 Metal이 정한 서명을 그대로 따라야 한다.
#pragma clang diagnostic ignored "-Wunused-parameter"

enum { kMaxBuffers = 31, kMaxTextures = 128, kMaxSamplers = 16 };
// descriptor pool 하나에 담을 set 수와 종류별 descriptor 수
static const uint32_t kSetsPerPool = 64;
static const NSUInteger kMinUploadAlignment = 16;

// 그리기의 descriptor set들을 담는 pool. 기록이 GPU 완료까지 붙잡고, 해제될 때 pool을 지운다.
@interface VVMetalRenderDescriptorArena : NSObject
- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan;
- (VkDescriptorSet)allocateWithLayout:(VkDescriptorSetLayout)layout;
@end

@implementation VVMetalRenderDescriptorArena {
    VVMetalVulkan *_vulkan;
    NSMutableArray<NSNumber *> *_pools;
}

- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self != nil) {
        _vulkan = vulkan;
        _pools = [NSMutableArray array];
    }
    return self;
}

- (BOOL)addPool
{
    const VkDescriptorPoolSize sizes[] = {
        {VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, kSetsPerPool * 8},
        {VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, kSetsPerPool * 8},
        {VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, kSetsPerPool * 2},
        {VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER, kSetsPerPool},
        {VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER, kSetsPerPool},
        {VK_DESCRIPTOR_TYPE_SAMPLER, kSetsPerPool * 8},
    };
    const VkDescriptorPoolCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .maxSets = kSetsPerPool,
        .poolSizeCount = sizeof sizes / sizeof sizes[0],
        .pPoolSizes = sizes,
    };
    VkDescriptorPool pool = VK_NULL_HANDLE;
    const VkResult result = ((PFN_vkCreateDescriptorPool)[_vulkan deviceProcAddr:"vkCreateDescriptorPool"])(_vulkan.device, &info, NULL, &pool);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "render: vkCreateDescriptorPool %d", result);
        return NO;
    }
    [_pools addObject:@((uint64_t)pool)];
    return YES;
}

- (VkDescriptorSet)allocateWithLayout:(VkDescriptorSetLayout)layout
{
    PFN_vkAllocateDescriptorSets allocate = (PFN_vkAllocateDescriptorSets)[_vulkan deviceProcAddr:"vkAllocateDescriptorSets"];
    for (int attempt = 0; attempt < 2; attempt++) {
        if ((_pools.count == 0 || attempt == 1) && ![self addPool]) {
            return VK_NULL_HANDLE;
        }
        const VkDescriptorSetAllocateInfo info = {
            .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = (VkDescriptorPool)_pools.lastObject.unsignedLongLongValue,
            .descriptorSetCount = 1,
            .pSetLayouts = &layout,
        };
        VkDescriptorSet set = VK_NULL_HANDLE;
        const VkResult result = allocate(_vulkan.device, &info, &set);
        if (result == VK_SUCCESS) {
            return set;
        }
        if (result != VK_ERROR_OUT_OF_POOL_MEMORY && result != VK_ERROR_FRAGMENTED_POOL) {
            os_log_error(VVMetalLog(), "render: vkAllocateDescriptorSets %d", result);
            return VK_NULL_HANDLE;
        }
    }
    return VK_NULL_HANDLE;
}

- (void)dealloc
{
    if (_vulkan.deviceLost) {
        return;
    }
    PFN_vkDestroyDescriptorPool destroy = (PFN_vkDestroyDescriptorPool)[_vulkan deviceProcAddr:"vkDestroyDescriptorPool"];
    for (NSNumber *pool in _pools) {
        destroy(_vulkan.device, (VkDescriptorPool)pool.unsignedLongLongValue, NULL);
    }
}

@end

typedef void (^VVRenderCommand)(VkCommandBuffer commandBuffer);

// Metal의 뷰포트·가위 최대 수(setViewports:count:). 장치 한도(maxViewports)를 넘으면 거절한다(WI-32.006).
enum { VVMetalMaxViewports = 16 };

// 그리기 하나에 거는 동적 상태(인코딩 때의 값을 담아 둔다)
typedef struct {
    VkViewport viewports[VVMetalMaxViewports];
    VkRect2D scissors[VVMetalMaxViewports];
    uint32_t viewportCount;  // 1 이상. 가위 수는 같게 맞춘다(Vulkan: 두 수가 같아야 함)
    VkCullModeFlags cullMode;
    VkFrontFace frontFace;
    BOOL depthTest;
    BOOL depthWrite;
    VkCompareOp depthCompare;
    BOOL stencilTest;
    VVMetalStencilFace front;
    VVMetalStencilFace back;
    uint32_t frontReference;
    uint32_t backReference;
    float blendConstants[4];
    float depthBias, depthBiasSlope, depthBiasClamp;
    VVMetalRasterMode raster;  // 파이프라인 변형을 고른다(WI-30.006)
} VVDynamicState;

// 인코더 하나의 가림 질의(WI-30.008). 질의 수는 인코딩이 끝나야 정해지므로 풀은 재생할 때 만든다. 기록이 완료까지 붙잡는다.
@interface VVMetalOcclusionQueries : NSObject
- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan;
@property(nonatomic, readonly) uint32_t count;
// 새 질의의 번호. 이미 쓴 자리면 -1.
- (int)addMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset;
- (BOOL)isLastMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset;
- (BOOL)resetIn:(VkCommandBuffer)cb;
- (void)begin:(uint32_t)query in:(VkCommandBuffer)cb;
- (void)end:(uint32_t)query in:(VkCommandBuffer)cb;
- (void)copyResultsTo:(VkBuffer)buffer in:(VkCommandBuffer)cb;
@end

@implementation VVMetalOcclusionQueries {
    VVMetalVulkan *_vulkan;
    VkQueryPool _pool;
    NSMutableArray<NSNumber *> *_offsets;
    NSMutableArray<NSNumber *> *_modes;
    PFN_vkCmdBeginQuery _begin;
    PFN_vkCmdEndQuery _end;
}

- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _vulkan = vulkan;
    _offsets = [NSMutableArray array];
    _modes = [NSMutableArray array];
    _begin = (PFN_vkCmdBeginQuery)[vulkan deviceProcAddr:"vkCmdBeginQuery"];
    _end = (PFN_vkCmdEndQuery)[vulkan deviceProcAddr:"vkCmdEndQuery"];
    return self;
}

- (void)dealloc
{
    if (_pool != VK_NULL_HANDLE && !_vulkan.deviceLost) {
        ((PFN_vkDestroyQueryPool)[_vulkan deviceProcAddr:"vkDestroyQueryPool"])(_vulkan.device, _pool, NULL);
    }
}

- (uint32_t)count
{
    return (uint32_t)_offsets.count;
}

- (int)addMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset
{
    if ([_offsets containsObject:@(offset)]) {
        return -1;
    }
    [_offsets addObject:@(offset)];
    [_modes addObject:@(mode)];
    return (int)_offsets.count - 1;
}

- (BOOL)isLastMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset
{
    return _offsets.lastObject.unsignedIntegerValue == offset && _modes.lastObject.unsignedIntegerValue == mode;
}

- (BOOL)resetIn:(VkCommandBuffer)cb
{
    const VkQueryPoolCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO, .queryType = VK_QUERY_TYPE_OCCLUSION, .queryCount = self.count};
    const VkResult result = ((PFN_vkCreateQueryPool)[_vulkan deviceProcAddr:"vkCreateQueryPool"])(_vulkan.device, &info, NULL, &_pool);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "render: vkCreateQueryPool %d", result);
        _pool = VK_NULL_HANDLE;
        return NO;
    }
    ((PFN_vkCmdResetQueryPool)[_vulkan deviceProcAddr:"vkCmdResetQueryPool"])(cb, _pool, 0, self.count);
    return YES;
}

- (void)begin:(uint32_t)query in:(VkCommandBuffer)cb
{
    // Boolean은 0인지 아닌지만 맞으면 되지만, Counting은 정확한 표본 수여야 한다
    const BOOL counting = _modes[query].unsignedIntegerValue == MTLVisibilityResultModeCounting;
    _begin(cb, _pool, query, counting && _vulkan.features.occlusionQueryPrecise ? VK_QUERY_CONTROL_PRECISE_BIT : 0);
}

- (void)end:(uint32_t)query in:(VkCommandBuffer)cb
{
    _end(cb, _pool, query);
}

- (void)copyResultsTo:(VkBuffer)buffer in:(VkCommandBuffer)cb
{
    PFN_vkCmdCopyQueryPoolResults copy = (PFN_vkCmdCopyQueryPoolResults)[_vulkan deviceProcAddr:"vkCmdCopyQueryPoolResults"];
    for (uint32_t i = 0; i < self.count; i++) {
        copy(cb, _pool, i, 1, buffer, _offsets[i].unsignedIntegerValue, sizeof(uint64_t), VK_QUERY_RESULT_64_BIT | VK_QUERY_RESULT_WAIT_BIT);
    }
}

@end

@implementation VVMetalRenderEncoder {
    // 카운터(WI-32.002): 패스 설명자의 시작·끝 샘플과, 패스 안에서 쓸 샘플 자리(패스 앞에서 초기화해야 한다)
    VVMetalPassCounters *_passCounters;
    NSMutableArray<id<MTLCounterSampleBuffer>> *_sampleBuffers;
    NSMutableArray<NSNumber *> *_sampleIndices;
    id<VVMetalEncoderOwner> _owner;
    VVMetalRecording *_recording;
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    NSString *_label;
    BOOL _ended;
    BOOL _failed;
    NSMutableArray<VVRenderCommand> *_commands;
    // 렌더 장벽(WI-21.003): 이 번호의 명령 앞에서 Vulkan 렌더링을 끊고 장벽을 넣은 뒤 Load로 다시 시작한다
    NSMutableIndexSet *_barriers;
    // 패스
    VVMetalTexture *_colorTextures[VVMetalMaxColorAttachments];
    VkRenderingAttachmentInfo _colorAttachments[VVMetalMaxColorAttachments];
    VkFormat _colorFormats[VVMetalMaxColorAttachments];
    uint32_t _colorCount;
    VVMetalTexture *_depthTexture;
    VVMetalTexture *_stencilTexture;
    VkRenderingAttachmentInfo _depthAttachment;
    VkRenderingAttachmentInfo _stencilAttachment;
    VkFormat _depthFormat;
    VkFormat _stencilFormat;
    VkRect2D _renderArea;
    uint32_t _layers;  // 층으로 그리기(renderTargetArrayLength, WI-32.006). 1이면 층 하나
    uint32_t _sampleCount;  // 첨부의 표본 수. 0은 첨부가 없고 정하지 않은 패스(WI-30.007)
    // 다중 표본을 해결해 담을 텍스처. 해결할지는 저장 동작이 정하고, 방법은 첨부마다 미리 정해 둔다
    NSMutableArray<VVMetalTexture *> *_resolveTextures;
    VkResolveModeFlagBits _colorResolveModes[VVMetalMaxColorAttachments];
    VkResolveModeFlagBits _depthResolveMode, _stencilResolveMode;
    // 상태
    VVMetalRenderPipeline *_pipeline;
    VVMetalRenderPipeline *_checkedPipeline;
    VVMetalBuffer *_buffers[VVMetalStageCount][kMaxBuffers];
    NSUInteger _offsets[VVMetalStageCount][kMaxBuffers];
    VVMetalTexture *_textures[VVMetalStageCount][kMaxTextures];
    VVMetalSamplerState *_samplers[VVMetalStageCount][kMaxSamplers];
    VVMetalDepthStencilState *_depthStencil;
    VVDynamicState _state;
    VVMetalUploadChunk *_uploadChunk;
    VVMetalRenderDescriptorArena *_arena;
    // 병렬 렌더 인코더의 하위 인코더(WI-30.008): 여러 스레드가 같은 기록을 쓰므로 기록을 잠그고, 명령은 부모가 재생한다
    VVMetalParallelRenderEncoder *_parent;
    // 가림 질의(WI-30.008)
    VVMetalBuffer *_visibilityBuffer;
    // 테셀레이션 계수 버퍼(setTessellationFactorBuffer, WI-32.006)
    VVMetalBuffer *_tessFactorBuffer;
    uint32_t _tessFactorOffset;
    uint32_t _tessFactorStride;
    VVMetalOcclusionQueries *_queries;
    NSMutableArray<VVMetalOcclusionQueries *> *_allQueries;  // 이 패스에서 재생할 질의(하위 인코더 것 포함)
    BOOL _queryActive;
}

- (void)keep:(id)object
{
    if (_parent == nil) {
        [_recording retainObject:object];
        return;
    }
    @synchronized(_recording) {
        [_recording retainObject:object];
    }
}

- (BOOL)use:(VVMetalTexture *)texture write:(BOOL)write
{
    if (_parent == nil) {
        return [texture useInRecording:_recording write:write];
    }
    @synchronized(_recording) {
        return [texture useInRecording:_recording write:write];
    }
}

+ (instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                       recording:(VVMetalRecording *)recording
                          device:(id<MTLDevice>)device
                      descriptor:(MTLRenderPassDescriptor *)descriptor
{
    VVMetalRenderEncoder *encoder = [[VVMetalRenderEncoder alloc] initWithOwner:owner recording:recording device:device];
#ifdef VV_DEBUG
    {
        MTLRenderPassColorAttachmentDescriptor *c = descriptor.colorAttachments[0];
        id<MTLTexture> t = c.texture;
        // 구간별로 센다(WI-22.001: 재질 구간에만 나오는 패스를 보려고). 지우기 색은 처음 볼 때만 사건으로 남긴다.
        VVMetalTraceDraw([NSString stringWithFormat:@"pass c0 format=%lu %lux%lu iosurface=%d buffer=%d load=%lu store=%lu",
                                                    (unsigned long)t.pixelFormat, (unsigned long)t.width, (unsigned long)t.height,
                                                    t.iosurface != NULL, t.buffer != nil, (unsigned long)c.loadAction,
                                                    (unsigned long)c.storeAction]);
        VVMetalTraceEvent([NSString stringWithFormat:@"pass clear %.2f,%.2f,%.2f,%.2f format=%lu", c.clearColor.red, c.clearColor.green,
                                                     c.clearColor.blue, c.clearColor.alpha, (unsigned long)t.pixelFormat]);
        // WI-23.001: IOSurface 대상 패스를 초마다 대상 크기·IOSurface ID별로 센다(화면 합성이 언제 멈추는지).
        if (t.iosurface != NULL) {
            VVMetalTraceTick([NSString stringWithFormat:@"pass %lux%lu sid=%u", (unsigned long)t.width, (unsigned long)t.height,
                                                        IOSurfaceGetID(t.iosurface)]);
        } else {
            VVMetalTraceTick(@"pass other");
        }
    }
#endif
    NSString *problem = [encoder setUpPass:descriptor];
    if (problem != nil) {
        os_log_error(VVMetalLog(), "render: pass not started: %{public}@", problem);
        encoder->_ended = YES;  // 명령 버퍼의 인코딩 상태를 건드리지 않게(만들지 못한 인코더)
        return nil;
    }
    return encoder;
}

- (instancetype)initWithOwner:(id<VVMetalEncoderOwner>)owner recording:(VVMetalRecording *)recording device:(id<MTLDevice>)device
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _owner = owner;
    _recording = recording;
    _device = device;
    _vulkan = [(id<VVMetalDeviceInternal>)device vvVulkan];
    _commands = [NSMutableArray array];
    _barriers = [NSMutableIndexSet indexSet];
    return self;
}

- (void)dealloc
{
    if (!_ended) {
        [_owner encoderEnded];
    }
}

static VkAttachmentLoadOp loadOp(MTLLoadAction action)
{
    return action == MTLLoadActionLoad ? VK_ATTACHMENT_LOAD_OP_LOAD
           : action == MTLLoadActionClear ? VK_ATTACHMENT_LOAD_OP_CLEAR
                                          : VK_ATTACHMENT_LOAD_OP_DONT_CARE;
}

// 첨부 하나의 뷰와 VkRenderingAttachmentInfo. 맞지 않으면 이유.
// resolve는 이 첨부를 해결할 때의 방법(NONE이면 해결할 수 없음).
- (NSString *)attachment:(MTLRenderPassAttachmentDescriptor *)a
                    kind:(const char *)kind
                 resolve:(VkResolveModeFlagBits)resolve
                 texture:(VVMetalTexture *__strong *)textureOut
                    info:(VkRenderingAttachmentInfo *)info
{
    *info = (VkRenderingAttachmentInfo){.sType = VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
    if (a.texture == nil) {
        return nil;
    }
    if (![(id)a.texture isKindOfClass:[VVMetalTexture class]]) {
        return [NSString stringWithFormat:@"%s attachment texture from another device", kind];
    }
    VVMetalTexture *texture = (VVMetalTexture *)a.texture;
    if (_sampleCount != 0 && _sampleCount != texture.sampleCount) {
        return [NSString stringWithFormat:@"%s attachment has %lu samples, other attachments %u", kind, (unsigned long)texture.sampleCount,
                                          _sampleCount];
    }
    _sampleCount = (uint32_t)texture.sampleCount;
    const VkImageView view = [texture attachmentViewForLevel:a.level slice:a.slice layers:_layers];
    if (view == VK_NULL_HANDLE) {
        return [NSString stringWithFormat:@"%s attachment level %lu slice %lu has no view", kind, (unsigned long)a.level,
                                          (unsigned long)a.slice];
    }
    *textureOut = texture;
    info->imageView = view;
    info->imageLayout = VK_IMAGE_LAYOUT_GENERAL;
    info->loadOp = loadOp(a.loadAction);
    const BOOL resolves = a.storeAction == MTLStoreActionMultisampleResolve || a.storeAction == MTLStoreActionStoreAndMultisampleResolve;
    info->storeOp = a.storeAction == MTLStoreActionDontCare || a.storeAction == MTLStoreActionMultisampleResolve
                        ? VK_ATTACHMENT_STORE_OP_DONT_CARE
                        : VK_ATTACHMENT_STORE_OP_STORE;
    if (a.resolveTexture != nil) {
        // 해결 대상은 표본 1개에 같은 형식이어야 한다. 저장 동작을 미룬 패스(Unknown)를 위해 뷰는 미리 만든다.
        VVMetalTexture *target = [(id)a.resolveTexture isKindOfClass:[VVMetalTexture class]] ? (VVMetalTexture *)a.resolveTexture : nil;
        const MTLSize from = [texture sizeOfLevel:a.level], to = [target sizeOfLevel:a.resolveLevel];
        const VkImageView resolveView = target != nil ? [target attachmentViewForLevel:a.resolveLevel slice:a.resolveSlice layers:_layers] : VK_NULL_HANDLE;
        if (texture.sampleCount == 1 || target.sampleCount != 1 || target.formatInfo.format != texture.formatInfo.format ||
            from.width != to.width || from.height != to.height || resolveView == VK_NULL_HANDLE || resolve == VK_RESOLVE_MODE_NONE) {
            return [NSString stringWithFormat:@"%s resolve texture does not match the attachment (samples %lu → %lu, format %d → %d)", kind,
                                              (unsigned long)texture.sampleCount, (unsigned long)target.sampleCount,
                                              texture.formatInfo.format, target.formatInfo.format];
        }
        info->resolveImageView = resolveView;
        info->resolveImageLayout = VK_IMAGE_LAYOUT_GENERAL;
        [_resolveTextures addObject:target];
    } else if (resolves) {
        return [NSString stringWithFormat:@"%s attachment resolves without a resolve texture", kind];
    }
    info->resolveMode = resolves ? resolve : VK_RESOLVE_MODE_NONE;
    const MTLSize size = [texture sizeOfLevel:a.level];
    _renderArea.extent.width = MIN(_renderArea.extent.width, (uint32_t)size.width);
    _renderArea.extent.height = MIN(_renderArea.extent.height, (uint32_t)size.height);
    return nil;
}

// 색: 실수·정규화는 평균, 정수는 평균이 없으므로 첫 표본(Vulkan 규칙)
- (VkResolveModeFlagBits)colorResolveModeFor:(id<MTLTexture>)texture
{
    if (![(id)texture isKindOfClass:[VVMetalTexture class]]) {
        return VK_RESOLVE_MODE_NONE;
    }
    return VVMetalFormatIntegerKind(((VVMetalTexture *)texture).formatInfo.format) != 0 ? VK_RESOLVE_MODE_SAMPLE_ZERO_BIT
                                                                                       : VK_RESOLVE_MODE_AVERAGE_BIT;
}

// 장치가 지원하지 않는 방법은 NONE으로 두어 해결하려 할 때 오류가 되게 한다
- (void)chooseDepthResolve:(MTLMultisampleDepthResolveFilter)depth stencil:(MTLMultisampleStencilResolveFilter)stencil
{
    const VVMetalVulkanFeatures f = _vulkan.features;
    _depthResolveMode = depth == MTLMultisampleDepthResolveFilterMin   ? VK_RESOLVE_MODE_MIN_BIT
                        : depth == MTLMultisampleDepthResolveFilterMax ? VK_RESOLVE_MODE_MAX_BIT
                                                                       : VK_RESOLVE_MODE_SAMPLE_ZERO_BIT;
    if ((f.depthResolveModes & _depthResolveMode) == 0) {
        _depthResolveMode = VK_RESOLVE_MODE_NONE;
    }
    // 깊이가 고른 표본을 따라가는 방법은 깊이가 첫 표본일 때만 같은 뜻이 된다
    const BOOL first = stencil == MTLMultisampleStencilResolveFilterSample0 || depth == MTLMultisampleDepthResolveFilterSample0;
    _stencilResolveMode = first && (f.stencilResolveModes & VK_RESOLVE_MODE_SAMPLE_ZERO_BIT) != 0 ? VK_RESOLVE_MODE_SAMPLE_ZERO_BIT
                                                                                                  : VK_RESOLVE_MODE_NONE;
}

- (NSString *)setUpPass:(MTLRenderPassDescriptor *)d
{
    if (d == nil) {
        return @"nil render pass descriptor";
    }
    _allQueries = [NSMutableArray array];
    // 층마다 그리기(WI-32.006): 첨부는 slice부터 이 수만큼의 층을 담은 뷰가 되고, 정점 함수가 [[render_target_array_index]]로 고른다
    _layers = d.renderTargetArrayLength > 1 ? (uint32_t)d.renderTargetArrayLength : 1;
    if (_layers > 1 && _layers > _vulkan.features.maxFramebufferLayers) {
        return [NSString stringWithFormat:@"renderTargetArrayLength %u exceeds the device limit", _layers];
    }
    if (d.visibilityResultBuffer != nil) {
        if (![(id)d.visibilityResultBuffer isKindOfClass:[VVMetalBuffer class]]) {
            return @"visibility result buffer from another device";
        }
        _visibilityBuffer = (VVMetalBuffer *)d.visibilityResultBuffer;
    }
    _renderArea = (VkRect2D){{0, 0}, {UINT32_MAX, UINT32_MAX}};
    _resolveTextures = [NSMutableArray array];
    for (uint32_t i = 0; i < VVMetalMaxColorAttachments; i++) {
        MTLRenderPassColorAttachmentDescriptor *color = d.colorAttachments[i];
        VVMetalTexture *texture = nil;
        _colorResolveModes[i] = [self colorResolveModeFor:color.texture];
        NSString *problem = [self attachment:color
                                          kind:"color"
                                       resolve:_colorResolveModes[i]
                                       texture:&texture
                                          info:&_colorAttachments[i]];
        if (problem != nil) {
            return problem;
        }
        _colorFormats[i] = VK_FORMAT_UNDEFINED;
        if (texture != nil) {
            if (texture.formatInfo.aspects != VK_IMAGE_ASPECT_COLOR_BIT) {
                return [NSString stringWithFormat:@"color attachment %u has a depth or stencil format", i];
            }
            _colorTextures[i] = texture;
            _colorFormats[i] = texture.formatInfo.format;
            const MTLClearColor c = color.clearColor;
            VkClearColorValue clear = {{(float)c.red, (float)c.green, (float)c.blue, (float)c.alpha}};
            const int integer = VVMetalFormatIntegerKind(_colorFormats[i]);  // 정수 형식은 정수로 지워야 한다(WI-30.007)
            if (integer == 1) {
                clear = (VkClearColorValue){.uint32 = {(uint32_t)c.red, (uint32_t)c.green, (uint32_t)c.blue, (uint32_t)c.alpha}};
            } else if (integer == 2) {
                clear = (VkClearColorValue){.int32 = {(int32_t)c.red, (int32_t)c.green, (int32_t)c.blue, (int32_t)c.alpha}};
            }
            _colorAttachments[i].clearValue.color = clear;
            _colorCount = i + 1;
        }
    }
    VVMetalTexture *depth = nil, *stencil = nil;
    [self chooseDepthResolve:d.depthAttachment.depthResolveFilter stencil:d.stencilAttachment.stencilResolveFilter];
    NSString *problem = [self attachment:d.depthAttachment kind:"depth" resolve:_depthResolveMode texture:&depth info:&_depthAttachment];
    if (problem == nil) {
        problem = [self attachment:d.stencilAttachment kind:"stencil" resolve:_stencilResolveMode texture:&stencil info:&_stencilAttachment];
    }
    if (problem != nil) {
        return problem;
    }
    _depthTexture = depth;
    _stencilTexture = stencil;
    _depthFormat = depth != nil ? depth.formatInfo.format : VK_FORMAT_UNDEFINED;
    _stencilFormat = stencil != nil ? stencil.formatInfo.format : VK_FORMAT_UNDEFINED;
    if (depth != nil && (depth.formatInfo.aspects & VK_IMAGE_ASPECT_DEPTH_BIT) == 0) {
        return @"depth attachment has no depth aspect";
    }
    if (stencil != nil && (stencil.formatInfo.aspects & VK_IMAGE_ASPECT_STENCIL_BIT) == 0) {
        return @"stencil attachment has no stencil aspect";
    }
    _depthAttachment.clearValue.depthStencil.depth = (float)d.depthAttachment.clearDepth;
    _stencilAttachment.clearValue.depthStencil.stencil = d.stencilAttachment.clearStencil;
    if (_renderArea.extent.width == UINT32_MAX) {
        // 첨부가 없는 패스: renderTargetWidth·Height
        if (d.renderTargetWidth == 0 || d.renderTargetHeight == 0) {
            return @"render pass without attachments or render target size";
        }
        _renderArea.extent = (VkExtent2D){(uint32_t)d.renderTargetWidth, (uint32_t)d.renderTargetHeight};
        _sampleCount = (uint32_t)d.defaultRasterSampleCount;
    }
    // Metal 기본 상태: 전체 뷰포트(깊이 0~1)·가위, 컬링 없음, 시계 방향이 앞면, 깊이·스텐실 시험 없음
    const float width = (float)_renderArea.extent.width, height = (float)_renderArea.extent.height;
    _state.viewports[0] = (VkViewport){0.0f, height, width, -height, 0.0f, 1.0f};
    _state.scissors[0] = _renderArea;
    _state.viewportCount = 1;
    _state.cullMode = VK_CULL_MODE_NONE;
    _state.frontFace = VK_FRONT_FACE_CLOCKWISE;
    _state.depthCompare = VK_COMPARE_OP_ALWAYS;
    _state.front = _state.back = (VVMetalStencilFace){.compareOp = VK_COMPARE_OP_ALWAYS, .readMask = 0xFFFFFFFFu, .writeMask = 0xFFFFFFFFu};
    return nil;
}

- (void)fail:(NSString *)reason
{
    os_log_error(VVMetalLog(), "render: %{public}@", reason);
    if (!_failed) {
        _failed = YES;
        [_owner encoderFailed:reason];
    }
}

- (BOOL)canRecord:(const char *)command
{
    if (_ended) {
        os_log_error(VVMetalLog(), "render: %{public}s after endEncoding is ignored", command);
        return NO;
    }
    return YES;
}

// 무시하면 결과가 틀린 채 성공으로 보이므로 명령 버퍼를 오류로 끝낸다(WI-29.009). WindowServer는 이 명령들을 부르지 않았다(MA-135).
- (void)failUnsupported:(const char *)command
{
    if ([self canRecord:command]) {
        [self fail:[NSString stringWithFormat:@"%s is not supported", command]];
    }
}

#pragma mark 상태

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)state
{
    if (![self canRecord:"setRenderPipelineState"]) {
        return;
    }
    if (![(id)state isKindOfClass:[VVMetalRenderPipeline class]] || state.device != _device) {
        [self fail:@"setRenderPipelineState with a pipeline from another device"];
        return;
    }
    _pipeline = (VVMetalRenderPipeline *)state;
}

// Metal의 originY는 위쪽 기준. 음수 높이 뷰포트로 y를 뒤집는다.
static VkViewport vulkanViewport(MTLViewport v)
{
    return (VkViewport){(float)v.originX, (float)(v.originY + v.height), (float)v.width, (float)-v.height, (float)v.znear, (float)v.zfar};
}

// 뷰포트 수가 바뀌면 가위도 같은 수로 맞춘다. 앱이 정하지 않은 가위는 렌더 영역 전체(Metal 기본값).
- (void)setViewportCount:(uint32_t)count
{
    for (uint32_t i = _state.viewportCount; i < count; i++) {
        _state.scissors[i] = _renderArea;
    }
    _state.viewportCount = count;
}

- (void)setViewport:(MTLViewport)v
{
    _state.viewports[0] = vulkanViewport(v);
    [self setViewportCount:1];
}

// 뷰포트 여러 개(WI-32.006): 장치의 multiViewport와 maxViewports 안에서. 정점 함수가 [[viewport_array_index]]로 고른다.
- (void)setViewports:(const MTLViewport[_Nonnull])viewports count:(NSUInteger)count
{
    if (count == 0) {
        return;
    }
    if (count > VVMetalMaxViewports || count > _vulkan.features.maxViewports) {
        [self failUnsupported:"setViewports with more viewports than the device supports"];
        return;
    }
    for (NSUInteger i = 0; i < count; i++) {
        _state.viewports[i] = vulkanViewport(viewports[i]);
    }
    [self setViewportCount:(uint32_t)count];
}

- (void)setScissorRect:(MTLScissorRect)rect
{
    _state.scissors[0] = (VkRect2D){{(int32_t)rect.x, (int32_t)rect.y}, {(uint32_t)rect.width, (uint32_t)rect.height}};
}

- (void)setScissorRects:(const MTLScissorRect[_Nonnull])scissorRects count:(NSUInteger)count
{
    if (count > VVMetalMaxViewports || count > _vulkan.features.maxViewports) {
        [self failUnsupported:"setScissorRects with more rects than the device supports"];
        return;
    }
    for (NSUInteger i = 0; i < count; i++) {
        _state.scissors[i] = (VkRect2D){{(int32_t)scissorRects[i].x, (int32_t)scissorRects[i].y},
                                        {(uint32_t)scissorRects[i].width, (uint32_t)scissorRects[i].height}};
    }
    // 가위가 뷰포트보다 많으면 남는 뷰포트는 첫 뷰포트와 같게 둔다(두 수가 같아야 한다)
    for (uint32_t i = _state.viewportCount; i < count; i++) {
        _state.viewports[i] = _state.viewports[0];
    }
    if (count > _state.viewportCount) {
        _state.viewportCount = (uint32_t)count;
    }
}

- (void)setCullMode:(MTLCullMode)cullMode
{
    // MTLCullMode none 0, front 1, back 2 = VkCullModeFlagBits NONE 0, FRONT 1, BACK 2
    _state.cullMode = (VkCullModeFlags)cullMode;
}

- (void)setFrontFacingWinding:(MTLWinding)winding
{
    _state.frontFace = winding == MTLWindingClockwise ? VK_FRONT_FACE_CLOCKWISE : VK_FRONT_FACE_COUNTER_CLOCKWISE;
}

- (void)setDepthStencilState:(id<MTLDepthStencilState>)state
{
    if (state != nil && ![(id)state isKindOfClass:[VVMetalDepthStencilState class]]) {
        [self fail:@"setDepthStencilState with a state from another device"];
        return;
    }
    _depthStencil = (VVMetalDepthStencilState *)state;
}

- (void)setStencilReferenceValue:(uint32_t)value
{
    _state.frontReference = _state.backReference = value;
}

- (void)setStencilFrontReferenceValue:(uint32_t)front backReferenceValue:(uint32_t)back
{
    _state.frontReference = front;
    _state.backReference = back;
}

- (void)setBlendColorRed:(float)red green:(float)green blue:(float)blue alpha:(float)alpha
{
    _state.blendConstants[0] = red;
    _state.blendConstants[1] = green;
    _state.blendConstants[2] = blue;
    _state.blendConstants[3] = alpha;
}

- (void)setTriangleFillMode:(MTLTriangleFillMode)fillMode
{
    if (fillMode != MTLTriangleFillModeFill && !_vulkan.features.fillModeNonSolid) {
        [self failUnsupported:"setTriangleFillMode lines"];
        return;
    }
    _state.raster.lines = fillMode == MTLTriangleFillModeLines;
}

- (void)setDepthBias:(float)depthBias slopeScale:(float)slopeScale clamp:(float)clamp
{
    if (clamp != 0.0f && !_vulkan.features.depthBiasClamp) {
        [self failUnsupported:"setDepthBias with a clamp"];
        return;
    }
    _state.depthBias = depthBias;
    _state.depthBiasSlope = slopeScale;
    _state.depthBiasClamp = clamp;
}

- (void)setDepthClipMode:(MTLDepthClipMode)depthClipMode
{
    if (depthClipMode != MTLDepthClipModeClip && !_vulkan.features.depthClamp) {
        [self failUnsupported:"setDepthClipMode clamp"];
        return;
    }
    _state.raster.depthClamp = depthClipMode == MTLDepthClipModeClamp;
}

- (void)setVisibilityResultMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset
{
    if (![self canRecord:"setVisibilityResultMode"] || _failed) {
        return;
    }
    if (_queryActive && mode != MTLVisibilityResultModeDisabled && [_queries isLastMode:mode offset:offset]) {
        return;  // 같은 자리에 이어서 센다
    }
    [self endVisibilityQuery];
    if (mode == MTLVisibilityResultModeDisabled) {
        return;
    }
    if (_visibilityBuffer == nil || offset % sizeof(uint64_t) != 0 || _visibilityBuffer.length < sizeof(uint64_t) ||
        offset > _visibilityBuffer.length - sizeof(uint64_t)) {
        [self fail:[NSString stringWithFormat:@"visibility result offset %lu does not fit the pass's result buffer (%lu)", (unsigned long)offset,
                                              (unsigned long)_visibilityBuffer.length]];
        return;
    }
    if (_queries == nil) {
        _queries = [[VVMetalOcclusionQueries alloc] initWithVulkan:_vulkan];
        [_allQueries addObject:_queries];
    }
    // 한 자리를 나눠서 다시 쓰면 Vulkan 질의 결과가 앞 값을 덮어쓰므로 조용히 틀리지 않게 오류로 알린다
    const int query = [_queries addMode:mode offset:offset];
    if (query < 0) {
        [self fail:[NSString stringWithFormat:@"visibility result offset %lu is used again in the same encoder", (unsigned long)offset]];
        return;
    }
    VVMetalOcclusionQueries *queries = _queries;
    [_commands addObject:^(VkCommandBuffer cb) {
        [queries begin:(uint32_t)query in:cb];
    }];
    _queryActive = YES;
}

- (void)endVisibilityQuery
{
    if (!_queryActive) {
        return;
    }
    _queryActive = NO;
    VVMetalOcclusionQueries *queries = _queries;
    const uint32_t query = queries.count - 1;
    [_commands addObject:^(VkCommandBuffer cb) {
        [queries end:query in:cb];
    }];
}

#pragma mark 병렬 렌더 인코더의 하위 인코더 (WI-30.008)

- (void)becomeChildOf:(VVMetalParallelRenderEncoder *)parent
{
    _parent = parent;
}

// 하위 인코더의 명령을 이 패스 뒤에 붙인다. 부모가 만든 순서대로 부른다.
- (void)absorb:(VVMetalRenderEncoder *)child
{
    const NSUInteger base = _commands.count;
    [child->_barriers enumerateIndexesUsingBlock:^(NSUInteger index, BOOL *stop) {
        if (base + index > 0) {
            [self->_barriers addIndex:base + index];
        }
    }];
    [_commands addObjectsFromArray:child->_commands];
    [_allQueries addObjectsFromArray:child->_allQueries];
    if (child->_sampleBuffers.count > 0) {
        if (_sampleBuffers == nil) {
            _sampleBuffers = [NSMutableArray array];
            _sampleIndices = [NSMutableArray array];
        }
        [_sampleBuffers addObjectsFromArray:child->_sampleBuffers];
        [_sampleIndices addObjectsFromArray:child->_sampleIndices];
    }
    [child->_commands removeAllObjects];
}

#pragma mark 버퍼·텍스처·샘플러

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index stage:(int)stage command:(const char *)command
{
    if (![self canRecord:command]) {
        return;
    }
    if (index >= kMaxBuffers) {
        [self fail:[NSString stringWithFormat:@"%s index %lu out of range", command, (unsigned long)index]];
        return;
    }
    if (buffer != nil && ![(id)buffer isKindOfClass:[VVMetalBuffer class]]) {
        [self fail:[NSString stringWithFormat:@"%s with a buffer from another device", command]];
        return;
    }
    _buffers[stage][index] = (VVMetalBuffer *)buffer;
    _offsets[stage][index] = offset;
}

- (void)setBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index stage:(int)stage command:(const char *)command
{
    if (![self canRecord:command] || _vulkan.deviceLost) {
        return;
    }
    if (bytes == NULL || length == 0 || length > VVMetalMaxSetBytesLength || index >= kMaxBuffers) {
        [self fail:[NSString stringWithFormat:@"%s length %lu or index %lu out of range", command, (unsigned long)length, (unsigned long)index]];
        return;
    }
    const NSUInteger alignment = MAX(kMinUploadAlignment, (NSUInteger)_vulkan.limits.minStorageBufferOffsetAlignment);
    NSUInteger offset = _uploadChunk != nil ? [_uploadChunk copyBytes:bytes length:length alignment:alignment] : NSNotFound;
    if (offset == NSNotFound) {
        _uploadChunk = [(id<VVMetalDeviceInternal>)_device vvUploadChunk];
        if (_uploadChunk == nil) {
            [self fail:[NSString stringWithFormat:@"%s: no upload buffer", command]];
            return;
        }
        [self keep:_uploadChunk];
        offset = [_uploadChunk copyBytes:bytes length:length alignment:alignment];
    }
    _buffers[stage][index] = _uploadChunk.buffer;
    _offsets[stage][index] = offset;
}

- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index stage:(int)stage command:(const char *)command
{
    if (![self canRecord:command]) {
        return;
    }
    if (index >= kMaxTextures || (texture != nil && ![(id)texture isKindOfClass:[VVMetalTexture class]])) {
        [self fail:[NSString stringWithFormat:@"%s index %lu out of range or texture from another device", command, (unsigned long)index]];
        return;
    }
    _textures[stage][index] = (VVMetalTexture *)texture;
}

- (void)setSampler:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index stage:(int)stage command:(const char *)command
{
    if (![self canRecord:command]) {
        return;
    }
    if (index >= kMaxSamplers || (sampler != nil && ![(id)sampler isKindOfClass:[VVMetalSamplerState class]])) {
        [self fail:[NSString stringWithFormat:@"%s index %lu out of range or sampler from another device", command, (unsigned long)index]];
        return;
    }
    _samplers[stage][index] = (VVMetalSamplerState *)sampler;
}

#ifdef VV_DEBUG
// 조사용(WI-26.001): 요청된 이름 조각(VVMetalTraceRequestedNames)이 든 파이프라인의 그리기마다, 묶인 조각 버퍼의 앞부분을
// float로, 조각 텍스처의 형식·크기를 남긴다. 처음 몇 번만 남긴다(로그 폭주 방지).
- (void)traceRequestedDraw:(const char *)command
{
    static const NSUInteger kMaxLoggedDraws = 16;
    // os_log 한 줄은 약 1 KB에서 잘리므로 버퍼마다 한 줄로, float 64개(256바이트)씩 나눠 남긴다
    static const NSUInteger kMaxLoggedBytes = 512;
    static const NSUInteger kBytesPerLine = 256;
    static NSUInteger logged;
    NSString *names = VVMetalTraceRequestedNames();
    if (names == nil || ![_pipeline.traceName containsString:names] || logged >= kMaxLoggedDraws) {
        return;
    }
    const NSUInteger draw = logged++;
    VVMetalTraceTimeline([NSString stringWithFormat:@"draw#%lu %s %@ @%ux%u", (unsigned long)draw, command, _pipeline.traceName,
                                                    _renderArea.extent.width, _renderArea.extent.height]);
    for (NSUInteger i = 0; i < kMaxBuffers; i++) {
        VVMetalBuffer *buffer = _buffers[VVMetalStageFragment][i];
        if (buffer == nil) {
            continue;
        }
        const uint8_t *base = buffer.contents;
        const NSUInteger offset = _offsets[VVMetalStageFragment][i];
        if (base == NULL || offset >= buffer.length) {
            VVMetalTraceTimeline([NSString stringWithFormat:@"draw#%lu fb%lu (no contents)", (unsigned long)draw, (unsigned long)i]);
            continue;
        }
        const NSUInteger length = MIN(buffer.length - offset, kMaxLoggedBytes);
        for (NSUInteger start = 0; start < length; start += kBytesPerLine) {
            NSMutableString *line = [NSMutableString stringWithFormat:@"draw#%lu fb%lu off=%lu +%lu:", (unsigned long)draw, (unsigned long)i,
                                                                      (unsigned long)offset, (unsigned long)start];
            for (NSUInteger j = start; j + 4 <= MIN(length, start + kBytesPerLine); j += 4) {
                float value;
                memcpy(&value, base + offset + j, sizeof value);
                [line appendFormat:@" %g", value];
            }
            VVMetalTraceTimeline(line);
        }
    }
    for (NSUInteger i = 0; i < kMaxTextures; i++) {
        VVMetalTexture *texture = _textures[VVMetalStageFragment][i];
        if (texture != nil) {
            VVMetalTraceTimeline([NSString stringWithFormat:@"draw#%lu ft%lu format=%lu %lux%lu usage=0x%lx iosurface=%d", (unsigned long)draw,
                                                            (unsigned long)i, (unsigned long)texture.pixelFormat,
                                                            (unsigned long)texture.width, (unsigned long)texture.height,
                                                            (unsigned long)texture.usage, texture.iosurface != NULL]);
        }
    }
}
#endif

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset atIndex:index stage:VVMetalStageVertex command:"setVertexBuffer"];
}

- (void)setFragmentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self setBuffer:buffer offset:offset atIndex:index stage:VVMetalStageFragment command:"setFragmentBuffer"];
}

- (void)setVertexBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index < kMaxBuffers) {
        _offsets[VVMetalStageVertex][index] = offset;
    }
}

- (void)setFragmentBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    if (index < kMaxBuffers) {
        _offsets[VVMetalStageFragment][index] = offset;
    }
}

- (void)setVertexBuffers:(const id<MTLBuffer> _Nullable[_Nonnull])buffers offsets:(const NSUInteger[_Nonnull])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVertexBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)setFragmentBuffers:(const id<MTLBuffer> _Nullable[_Nonnull])buffers offsets:(const NSUInteger[_Nonnull])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setFragmentBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)setVertexBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    [self setBytes:bytes length:length atIndex:index stage:VVMetalStageVertex command:"setVertexBytes"];
}

- (void)setFragmentBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    [self setBytes:bytes length:length atIndex:index stage:VVMetalStageFragment command:"setFragmentBytes"];
}

- (void)setVertexTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self setTexture:texture atIndex:index stage:VVMetalStageVertex command:"setVertexTexture"];
}

- (void)setFragmentTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self setTexture:texture atIndex:index stage:VVMetalStageFragment command:"setFragmentTexture"];
}

- (void)setVertexTextures:(const id<MTLTexture> _Nullable[_Nonnull])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVertexTexture:textures[i] atIndex:range.location + i];
    }
}

- (void)setFragmentTextures:(const id<MTLTexture> _Nullable[_Nonnull])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setFragmentTexture:textures[i] atIndex:range.location + i];
    }
}

- (void)setVertexSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self setSampler:sampler atIndex:index stage:VVMetalStageVertex command:"setVertexSamplerState"];
}

- (void)setFragmentSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self setSampler:sampler atIndex:index stage:VVMetalStageFragment command:"setFragmentSamplerState"];
}

- (void)setVertexSamplerStates:(const id<MTLSamplerState> _Nullable[_Nonnull])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setVertexSamplerState:samplers[i] atIndex:range.location + i];
    }
}

- (void)setFragmentSamplerStates:(const id<MTLSamplerState> _Nullable[_Nonnull])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setFragmentSamplerState:samplers[i] atIndex:range.location + i];
    }
}

// LOD 범위를 바꾸는 변형은 샘플러 자체의 범위를 쓴다(인코더가 바꾸는 범위는 아직 없음).
- (void)setVertexSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)lodMinClamp lodMaxClamp:(float)lodMaxClamp atIndex:(NSUInteger)index
{
    [self setVertexSamplerState:sampler atIndex:index];
}

- (void)setFragmentSamplerState:(id<MTLSamplerState>)sampler lodMinClamp:(float)lodMinClamp lodMaxClamp:(float)lodMaxClamp atIndex:(NSUInteger)index
{
    [self setFragmentSamplerState:sampler atIndex:index];
}

- (void)setVertexSamplerStates:(const id<MTLSamplerState> _Nullable[_Nonnull])samplers
                  lodMinClamps:(const float[_Nonnull])lodMinClamps
                  lodMaxClamps:(const float[_Nonnull])lodMaxClamps
                     withRange:(NSRange)range
{
    [self setVertexSamplerStates:samplers withRange:range];
}

- (void)setFragmentSamplerStates:(const id<MTLSamplerState> _Nullable[_Nonnull])samplers
                    lodMinClamps:(const float[_Nonnull])lodMinClamps
                    lodMaxClamps:(const float[_Nonnull])lodMaxClamps
                       withRange:(NSRange)range
{
    [self setFragmentSamplerStates:samplers withRange:range];
}

#pragma mark 그리기

// 단계 하나의 descriptor set을 채운다. 실패하면 이유.
- (NSString *)fillSet:(VkDescriptorSet)set stage:(int)stage
{
    NSUInteger count = 0;
    const VVMetalShaderBinding *bindings = [_pipeline bindingsForStage:stage count:&count];
    const BOOL tessellated = stage == VVMetalStageVertex && _pipeline.patchType != 0;
    VkDescriptorBufferInfo bufferInfos[count + 32];
    VkDescriptorImageInfo imageInfos[count > 0 ? count : 1];
    VkBufferView texelViews[count > 0 ? count : 1];
    VkWriteDescriptorSet writes[count + 32];
    const char *stageName = stage == VVMetalStageVertex ? "vertex" : "fragment";
    for (NSUInteger i = 0; i < count; i++) {
        const VVMetalShaderBinding b = bindings[i];
        writes[i] = (VkWriteDescriptorSet){
            .sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = set, .dstBinding = b.binding, .descriptorCount = 1};
        switch (b.kind) {
        case VVAIR2SPV_BINDING_BUFFER: {
            VVMetalBuffer *buffer = b.index < kMaxBuffers ? _buffers[stage][b.index] : nil;
            if (buffer == nil) {
                return [NSString stringWithFormat:@"%s buffer %u is not set", stageName, b.index];
            }
            [self keep:buffer];
            bufferInfos[i] = (VkDescriptorBufferInfo){buffer.vkBuffer, _offsets[stage][b.index], VK_WHOLE_SIZE};
            writes[i].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
            writes[i].pBufferInfo = &bufferInfos[i];
            break;
        }
        case VVAIR2SPV_BINDING_SAMPLED_IMAGE:
        case VVAIR2SPV_BINDING_STORAGE_IMAGE: {
            const BOOL storage = b.kind == VVAIR2SPV_BINDING_STORAGE_IMAGE;
            VVMetalTexture *texture = b.index < kMaxTextures ? _textures[stage][b.index] : nil;
            if (texture == nil) {
                return [NSString stringWithFormat:@"%s texture %u is not set", stageName, b.index];
            }
            // IOSurface 텍스처면 여기서 올리기를 기록한다(렌더 패스 기록보다 앞, METAL-DESIGN §10.4)
            if (![self use:texture write:storage]) {
                return [NSString stringWithFormat:@"%s texture %u upload failed", stageName, b.index];
            }
            NSString *mismatch = [texture mismatchWithBinding:b];
            if (mismatch != nil) {
                return [NSString stringWithFormat:@"%s texture %u %@", stageName, b.index, mismatch];
            }
            if (b.texelBuffer) {
                texelViews[i] = texture.texelBufferView;
                if (texelViews[i] == VK_NULL_HANDLE) {
                    return [NSString stringWithFormat:@"%s texture %u has no texel buffer view", stageName, b.index];
                }
                writes[i].descriptorType = storage ? VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER : VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER;
                writes[i].pTexelBufferView = &texelViews[i];
                break;
            }
            const VkImageView view = storage ? texture.storageView : texture.sampledView;
            if (view == VK_NULL_HANDLE) {
                return [NSString stringWithFormat:@"%s texture %u has no view", stageName, b.index];
            }
            imageInfos[i] = (VkDescriptorImageInfo){VK_NULL_HANDLE, view, VK_IMAGE_LAYOUT_GENERAL};
            writes[i].descriptorType = storage ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
            writes[i].pImageInfo = &imageInfos[i];
            break;
        }
        case VVAIR2SPV_BINDING_SAMPLER: {
            VVMetalSamplerState *sampler = b.index < kMaxSamplers ? _samplers[stage][b.index] : nil;
            if (sampler == nil) {
                return [NSString stringWithFormat:@"%s sampler %u is not set", stageName, b.index];
            }
            if (b.needsNormalizedCoordinates && sampler.usesPixelCoordinates) {
                return [NSString stringWithFormat:@"%s sampler %u uses pixel coordinates with a non-constant texel offset", stageName, b.index];
            }
            [self keep:sampler];
            imageInfos[i] = (VkDescriptorImageInfo){sampler.sampler, VK_NULL_HANDLE, VK_IMAGE_LAYOUT_UNDEFINED};
            writes[i].descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER;
            writes[i].pImageInfo = &imageInfos[i];
            break;
        }
        case VVAIR2SPV_BINDING_CONSTANT_SAMPLER:
            return @"internal: constexpr sampler in the binding list";  // immutable sampler라 목록에 넣지 않는다
        }
    }
    uint32_t writeCount = (uint32_t)count;
    if (tessellated) {
        // 통과 제어 셰이더의 계수 버퍼: 전체를 묶고 오프셋은 push constant로 준다(정렬 제한을 피함)
        if (_tessFactorBuffer == nil) {
            return @"tessellation factor buffer is not set";
        }
        [self keep:_tessFactorBuffer];
        uint32_t extraBindings[32];
        VkBuffer extraBuffers[32];
        VkDeviceSize extraOffsets[32];
        uint32_t extraCount = 0;
        extraBindings[extraCount] = VVAIR2SPV_TESS_FACTOR_BINDING;
        extraBuffers[extraCount] = _tessFactorBuffer.vkBuffer;
        extraOffsets[extraCount++] = 0;
        // 패치 속성 버퍼(제어 셰이더가 읽음). TES가 같은 번호를 [[buffer(n)]]로 쓰면 위에서 이미 썼다.
        for (uint32_t b = 0; b < kMaxBuffers; b++) {
            if ((_pipeline.patchBufferMask & (1u << b)) == 0) {
                continue;
            }
            BOOL written = NO;
            for (NSUInteger i = 0; i < count; i++) {
                written = written || (bindings[i].kind == VVAIR2SPV_BINDING_BUFFER && bindings[i].binding == b);
            }
            if (written) {
                continue;
            }
            VVMetalBuffer *buffer = _buffers[stage][b];
            if (buffer == nil) {
                return [NSString stringWithFormat:@"vertex buffer %u for per-patch attributes is not set", b];
            }
            [self keep:buffer];
            extraBindings[extraCount] = b;
            extraBuffers[extraCount] = buffer.vkBuffer;
            extraOffsets[extraCount++] = _offsets[stage][b];
        }
        for (uint32_t e = 0; e < extraCount; e++) {
            bufferInfos[writeCount] = (VkDescriptorBufferInfo){extraBuffers[e], extraOffsets[e], VK_WHOLE_SIZE};
            writes[writeCount] = (VkWriteDescriptorSet){.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                                                        .dstSet = set,
                                                        .dstBinding = extraBindings[e],
                                                        .descriptorCount = 1,
                                                        .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                                                        .pBufferInfo = &bufferInfos[writeCount]};
            writeCount++;
        }
    }
    if (writeCount > 0) {
        ((PFN_vkUpdateDescriptorSets)[_vulkan deviceProcAddr:"vkUpdateDescriptorSets"])(_vulkan.device, writeCount, writes, 0, NULL);
    }
    return nil;
}

static VkPrimitiveTopology topologyFor(MTLPrimitiveType type)
{
    // MTLPrimitiveType point 0, line 1, lineStrip 2, triangle 3, triangleStrip 4 = VkPrimitiveTopology 0~4
    return (VkPrimitiveTopology)type;
}

static VkPrimitiveTopology classOf(VkPrimitiveTopology topology)
{
    return topology == VK_PRIMITIVE_TOPOLOGY_POINT_LIST ? VK_PRIMITIVE_TOPOLOGY_POINT_LIST
           : topology <= VK_PRIMITIVE_TOPOLOGY_LINE_STRIP ? VK_PRIMITIVE_TOPOLOGY_LINE_LIST
                                                         : VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
}

// 그리기 하나의 준비(파이프라인·형식·descriptor·정점 버퍼)를 하고 명령 블록을 돌려준다. 실패하면 nil(명령 버퍼는 오류).
- (VVRenderCommand)prepareDrawWithType:(MTLPrimitiveType)type indexed:(BOOL)indexed command:(const char *)command
{
    if (![self canRecord:command] || _failed) {
        return nil;
    }
    if (_vulkan.deviceLost) {
        return nil;
    }
    if (_pipeline == nil) {
        [self fail:[NSString stringWithFormat:@"%s without a render pipeline", command]];
        return nil;
    }
    if (type > MTLPrimitiveTypeTriangleStrip) {
        [self fail:[NSString stringWithFormat:@"%s primitive type %lu", command, (unsigned long)type]];
        return nil;
    }
    if (_pipeline.patchType != 0) {
        [self fail:[NSString stringWithFormat:@"%s with a tessellation pipeline (use drawPatches)", command]];
        return nil;
    }
    const VkPrimitiveTopology topology = topologyFor(type);
    // 스트립의 색인 그리기는 Metal에서 늘 다시 시작(primitive restart)이 켜져 있다.
    const BOOL restart = indexed && (type == MTLPrimitiveTypeLineStrip || type == MTLPrimitiveTypeTriangleStrip);
    return [self prepareDrawWithTopology:topology restart:restart command:command];
}

// drawPatches의 준비(WI-32.006): 패치마다 정점 하나(PATCH_LIST), 통과 제어 셰이더에 계수 버퍼 오프셋·instanceStride를 준다.
- (VVRenderCommand)prepareDrawPatches:(const char *)command
                     patchIndexBuffer:(nullable id<MTLBuffer>)patchIndexBuffer
                        controlPoints:(NSUInteger)controlPoints
                            patchBase:(uint32_t)patchBase
{
    if (![self canRecord:command] || _failed || _vulkan.deviceLost) {
        return nil;
    }
    if (_pipeline == nil || _pipeline.patchType == 0) {
        [self fail:[NSString stringWithFormat:@"%s without a tessellation pipeline", command]];
        return nil;
    }
    if (patchIndexBuffer != nil) {
        [self failUnsupported:"drawPatches with a patch index buffer"];
        return nil;
    }
    // stage_in 제어점을 읽는 함수는 Vulkan 패치 정점 수가 함수의 제어점 수다. 그리기의 제어점 수가 같아야 한다.
    if (_pipeline.verticesPerPatch > 1 && controlPoints != _pipeline.patchControlPoints) {
        [self fail:[NSString stringWithFormat:@"%s with %lu control points, the function has %u", command, (unsigned long)controlPoints,
                                              _pipeline.patchControlPoints]];
        return nil;
    }
    VVRenderCommand prepare = [self prepareDrawWithTopology:VK_PRIMITIVE_TOPOLOGY_PATCH_LIST restart:NO command:command];
    if (prepare == nil) {
        return nil;
    }
    const uint32_t factorOffset = _tessFactorOffset, factorStride = _tessFactorStride;
    const VkPipelineLayout layout = _pipeline.pipelineLayout;
    VVMetalVulkan *vulkan = _vulkan;
    return ^(VkCommandBuffer cb) {
        prepare(cb);
        const uint32_t constants[3] = {factorOffset, factorStride, patchBase};
        ((PFN_vkCmdPushConstants)[vulkan deviceProcAddr:"vkCmdPushConstants"])(cb, layout, VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT, 0,
                                                                              sizeof constants, constants);
    };
}

- (VVRenderCommand)prepareDrawWithTopology:(VkPrimitiveTopology)topology restart:(BOOL)restart command:(const char *)command
{
    NSString *topologyProblem = nil;
    // 묶음을 지정하지 않은 파이프라인은 그리기 묶음의 변형을 쓴다(WI-19.002, MA-74의 선 그리기)
    const VkPipeline pipeline = [_pipeline pipelineForTopologyClass:topology == VK_PRIMITIVE_TOPOLOGY_PATCH_LIST ? topology : classOf(topology)
                                                             raster:_state.raster
                                                             reason:&topologyProblem];
    if (pipeline == VK_NULL_HANDLE) {
        [self fail:[NSString stringWithFormat:@"%s topology %d: %@", command, (int)topology, topologyProblem]];
        return nil;
    }
#ifdef VV_DEBUG
    // 대상 크기를 붙여 같은 파이프라인이 어느 표면에 그렸는지 나눈다(WI-22.001)
    VVMetalTraceDraw([NSString stringWithFormat:@"%@ @%ux%u", _pipeline.traceName, _renderArea.extent.width, _renderArea.extent.height]);
    [self traceRequestedDraw:command];
#endif
    if (_checkedPipeline != _pipeline) {
        NSString *mismatch = [_pipeline mismatchWithColorFormats:_colorFormats count:_colorCount depth:_depthFormat stencil:_stencilFormat];
        if (mismatch == nil && _pipeline.sampleCount != MAX(_sampleCount, 1u)) {
            mismatch = [NSString stringWithFormat:@"pipeline has %u samples, the pass %u", _pipeline.sampleCount, MAX(_sampleCount, 1u)];
        }
        if (mismatch != nil) {
            [self fail:mismatch];
            return nil;
        }
        _checkedPipeline = _pipeline;
    }
    if (_arena == nil) {
        _arena = [[VVMetalRenderDescriptorArena alloc] initWithVulkan:_vulkan];
        [self keep:_arena];
    }
    VkDescriptorSet sets[VVMetalStageCount];
    for (int stage = 0; stage < VVMetalStageCount; stage++) {
        sets[stage] = [_arena allocateWithLayout:[_pipeline setLayoutForStage:stage]];
        if (sets[stage] == VK_NULL_HANDLE) {
            [self fail:@"no descriptor set"];
            return nil;
        }
        NSString *problem = [self fillSet:sets[stage] stage:stage];
        if (problem != nil) {
            [self fail:[NSString stringWithFormat:@"%s: %@", command, problem]];
            return nil;
        }
    }
    VkBuffer vertexBuffers[VVMetalMaxVertexBuffers];
    VkDeviceSize vertexOffsets[VVMetalMaxVertexBuffers];
    uint32_t vertexBindings[VVMetalMaxVertexBuffers];
    uint32_t vertexCount = 0;
    for (uint32_t b = 0; b < VVMetalMaxVertexBuffers; b++) {
        if ((_pipeline.vertexBufferMask & (1u << b)) == 0) {
            continue;
        }
        VVMetalBuffer *buffer = _buffers[VVMetalStageVertex][b];
        if (buffer == nil) {
            [self fail:[NSString stringWithFormat:@"%s: vertex buffer %u for the vertex descriptor is not set", command, b]];
            return nil;
        }
        [self keep:buffer];
        vertexBuffers[vertexCount] = buffer.vkBuffer;
        vertexOffsets[vertexCount] = _offsets[VVMetalStageVertex][b];
        vertexBindings[vertexCount++] = b;
    }
    [self keep:_pipeline];
    VVDynamicState state = _state;
    VVMetalDepthStencilState *ds = _depthStencil;
    state.depthTest = ds != nil && ds.depthTestEnable && _depthFormat != VK_FORMAT_UNDEFINED;
    state.depthWrite = ds != nil && ds.depthWriteEnable && _depthFormat != VK_FORMAT_UNDEFINED;
    state.depthCompare = ds != nil ? ds.depthCompareOp : VK_COMPARE_OP_ALWAYS;
    state.stencilTest = ds != nil && ds.stencilTestEnable && _stencilFormat != VK_FORMAT_UNDEFINED;
    if (ds != nil) {
        state.front = ds.front;
        state.back = ds.back;
    }
    const VkPipelineLayout layout = _pipeline.pipelineLayout;
    VVMetalVulkan *vulkan = _vulkan;
    NSData *vertexData = [NSData dataWithBytes:vertexBuffers length:sizeof(VkBuffer) * vertexCount];
    NSData *offsetData = [NSData dataWithBytes:vertexOffsets length:sizeof(VkDeviceSize) * vertexCount];
    NSData *bindingData = [NSData dataWithBytes:vertexBindings length:sizeof(uint32_t) * vertexCount];
    const VkDescriptorSet vertexSet = sets[VVMetalStageVertex], fragmentSet = sets[VVMetalStageFragment];
    const VkDescriptorSet heapSet = _pipeline.usesResourceHeap ? _vulkan.resourceHeap.descriptorSet : VK_NULL_HANDLE;
    return ^(VkCommandBuffer cb) {
        const VkDescriptorSet boundSets[VVMetalStageCount] = {vertexSet, fragmentSet};
        ((PFN_vkCmdBindPipeline)[vulkan deviceProcAddr:"vkCmdBindPipeline"])(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
        ((PFN_vkCmdBindDescriptorSets)[vulkan deviceProcAddr:"vkCmdBindDescriptorSets"])(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, layout, 0,
                                                                                         VVMetalStageCount, boundSets, 0, NULL);
        if (heapSet != VK_NULL_HANDLE) {
            ((PFN_vkCmdBindDescriptorSets)[vulkan deviceProcAddr:"vkCmdBindDescriptorSets"])(
                cb, VK_PIPELINE_BIND_POINT_GRAPHICS, layout, VVMetalHeapDescriptorSet, 1, &heapSet, 0, NULL);
        }
        const VkBuffer *buffers = vertexData.bytes;
        const VkDeviceSize *offsets = offsetData.bytes;
        const uint32_t *bindings = bindingData.bytes;
        for (uint32_t i = 0; i < vertexCount; i++) {
            ((PFN_vkCmdBindVertexBuffers)[vulkan deviceProcAddr:"vkCmdBindVertexBuffers"])(cb, bindings[i], 1, &buffers[i], &offsets[i]);
        }
        ((PFN_vkCmdSetViewportWithCount)[vulkan deviceProcAddr:"vkCmdSetViewportWithCount"])(cb, state.viewportCount, state.viewports);
        ((PFN_vkCmdSetScissorWithCount)[vulkan deviceProcAddr:"vkCmdSetScissorWithCount"])(cb, state.viewportCount, state.scissors);
        ((PFN_vkCmdSetCullMode)[vulkan deviceProcAddr:"vkCmdSetCullMode"])(cb, state.cullMode);
        ((PFN_vkCmdSetFrontFace)[vulkan deviceProcAddr:"vkCmdSetFrontFace"])(cb, state.frontFace);
        ((PFN_vkCmdSetPrimitiveTopology)[vulkan deviceProcAddr:"vkCmdSetPrimitiveTopology"])(cb, topology);
        ((PFN_vkCmdSetPrimitiveRestartEnable)[vulkan deviceProcAddr:"vkCmdSetPrimitiveRestartEnable"])(cb, restart);
        ((PFN_vkCmdSetDepthTestEnable)[vulkan deviceProcAddr:"vkCmdSetDepthTestEnable"])(cb, state.depthTest);
        ((PFN_vkCmdSetDepthWriteEnable)[vulkan deviceProcAddr:"vkCmdSetDepthWriteEnable"])(cb, state.depthWrite);
        ((PFN_vkCmdSetDepthCompareOp)[vulkan deviceProcAddr:"vkCmdSetDepthCompareOp"])(cb, state.depthCompare);
        ((PFN_vkCmdSetStencilTestEnable)[vulkan deviceProcAddr:"vkCmdSetStencilTestEnable"])(cb, state.stencilTest);
        PFN_vkCmdSetStencilOp stencilOp = (PFN_vkCmdSetStencilOp)[vulkan deviceProcAddr:"vkCmdSetStencilOp"];
        PFN_vkCmdSetStencilCompareMask compareMask = (PFN_vkCmdSetStencilCompareMask)[vulkan deviceProcAddr:"vkCmdSetStencilCompareMask"];
        PFN_vkCmdSetStencilWriteMask writeMask = (PFN_vkCmdSetStencilWriteMask)[vulkan deviceProcAddr:"vkCmdSetStencilWriteMask"];
        PFN_vkCmdSetStencilReference reference = (PFN_vkCmdSetStencilReference)[vulkan deviceProcAddr:"vkCmdSetStencilReference"];
        const VVMetalStencilFace faces[2] = {state.front, state.back};
        const VkStencilFaceFlags flags[2] = {VK_STENCIL_FACE_FRONT_BIT, VK_STENCIL_FACE_BACK_BIT};
        const uint32_t references[2] = {state.frontReference, state.backReference};
        for (int f = 0; f < 2; f++) {
            stencilOp(cb, flags[f], faces[f].failOp, faces[f].passOp, faces[f].depthFailOp, faces[f].compareOp);
            compareMask(cb, flags[f], faces[f].readMask);
            writeMask(cb, flags[f], faces[f].writeMask);
            reference(cb, flags[f], references[f]);
        }
        ((PFN_vkCmdSetBlendConstants)[vulkan deviceProcAddr:"vkCmdSetBlendConstants"])(cb, state.blendConstants);
        ((PFN_vkCmdSetDepthBiasEnable)[vulkan deviceProcAddr:"vkCmdSetDepthBiasEnable"])(cb, state.depthBias != 0.0f ||
                                                                                                state.depthBiasSlope != 0.0f);
        ((PFN_vkCmdSetDepthBias)[vulkan deviceProcAddr:"vkCmdSetDepthBias"])(cb, state.depthBias, state.depthBiasClamp, state.depthBiasSlope);
    };
}

- (void)drawPrimitives:(MTLPrimitiveType)primitiveType
           vertexStart:(NSUInteger)vertexStart
           vertexCount:(NSUInteger)vertexCount
         instanceCount:(NSUInteger)instanceCount
          baseInstance:(NSUInteger)baseInstance
{
    VVRenderCommand prepare = [self prepareDrawWithType:primitiveType indexed:NO command:"drawPrimitives"];
    if (prepare == nil || vertexCount == 0 || instanceCount == 0) {
        return;
    }
    VVMetalVulkan *vulkan = _vulkan;
    [_commands addObject:^(VkCommandBuffer cb) {
        prepare(cb);
        ((PFN_vkCmdDraw)[vulkan deviceProcAddr:"vkCmdDraw"])(cb, (uint32_t)vertexCount, (uint32_t)instanceCount, (uint32_t)vertexStart,
                                                            (uint32_t)baseInstance);
    }];
}

- (void)drawPrimitives:(MTLPrimitiveType)primitiveType
           vertexStart:(NSUInteger)vertexStart
           vertexCount:(NSUInteger)vertexCount
         instanceCount:(NSUInteger)instanceCount
{
    [self drawPrimitives:primitiveType vertexStart:vertexStart vertexCount:vertexCount instanceCount:instanceCount baseInstance:0];
}

- (void)drawPrimitives:(MTLPrimitiveType)primitiveType vertexStart:(NSUInteger)vertexStart vertexCount:(NSUInteger)vertexCount
{
    [self drawPrimitives:primitiveType vertexStart:vertexStart vertexCount:vertexCount instanceCount:1 baseInstance:0];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)primitiveType
                   indexCount:(NSUInteger)indexCount
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indexBuffer
            indexBufferOffset:(NSUInteger)indexBufferOffset
                instanceCount:(NSUInteger)instanceCount
                   baseVertex:(NSInteger)baseVertex
                 baseInstance:(NSUInteger)baseInstance
{
    if (![(id)indexBuffer isKindOfClass:[VVMetalBuffer class]]) {
        [self fail:@"drawIndexedPrimitives with an index buffer from another device"];
        return;
    }
    VVRenderCommand prepare = [self prepareDrawWithType:primitiveType indexed:YES command:"drawIndexedPrimitives"];
    if (prepare == nil || indexCount == 0 || instanceCount == 0) {
        return;
    }
    VVMetalBuffer *buffer = (VVMetalBuffer *)indexBuffer;
    [self keep:buffer];
    const VkBuffer vkBuffer = buffer.vkBuffer;
    const VkIndexType type = indexType == MTLIndexTypeUInt16 ? VK_INDEX_TYPE_UINT16 : VK_INDEX_TYPE_UINT32;
    VVMetalVulkan *vulkan = _vulkan;
    [_commands addObject:^(VkCommandBuffer cb) {
        prepare(cb);
        ((PFN_vkCmdBindIndexBuffer)[vulkan deviceProcAddr:"vkCmdBindIndexBuffer"])(cb, vkBuffer, indexBufferOffset, type);
        ((PFN_vkCmdDrawIndexed)[vulkan deviceProcAddr:"vkCmdDrawIndexed"])(cb, (uint32_t)indexCount, (uint32_t)instanceCount, 0,
                                                                          (int32_t)baseVertex, (uint32_t)baseInstance);
    }];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)primitiveType
                   indexCount:(NSUInteger)indexCount
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indexBuffer
            indexBufferOffset:(NSUInteger)indexBufferOffset
                instanceCount:(NSUInteger)instanceCount
{
    [self drawIndexedPrimitives:primitiveType indexCount:indexCount indexType:indexType indexBuffer:indexBuffer
              indexBufferOffset:indexBufferOffset instanceCount:instanceCount baseVertex:0 baseInstance:0];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)primitiveType
                   indexCount:(NSUInteger)indexCount
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indexBuffer
            indexBufferOffset:(NSUInteger)indexBufferOffset
{
    [self drawIndexedPrimitives:primitiveType indexCount:indexCount indexType:indexType indexBuffer:indexBuffer
              indexBufferOffset:indexBufferOffset instanceCount:1 baseVertex:0 baseInstance:0];
}

#pragma mark 간접 그리기 (WI-29.009)

// 인자 구조체의 배치가 같다: MTLDrawPrimitivesIndirectArguments = VkDrawIndirectCommand,
// MTLDrawIndexedPrimitivesIndirectArguments = VkDrawIndexedIndirectCommand.
_Static_assert(sizeof(MTLDrawPrimitivesIndirectArguments) == sizeof(VkDrawIndirectCommand), "indirect draw layout");
_Static_assert(sizeof(MTLDrawIndexedPrimitivesIndirectArguments) == sizeof(VkDrawIndexedIndirectCommand), "indirect indexed draw layout");

// 쓸 수 있으면 버퍼를 기록에 붙잡아 돌려주고, 아니면 이유를 남기고 nil.
- (nullable VVMetalBuffer *)indirectBuffer:(id<MTLBuffer>)indirectBuffer offset:(NSUInteger)offset size:(NSUInteger)size command:(const char *)command
{
    static const NSUInteger kIndirectAlignment = 4;
    if (![(id)indirectBuffer isKindOfClass:[VVMetalBuffer class]] || offset % kIndirectAlignment != 0 ||
        offset > indirectBuffer.length || size > indirectBuffer.length - offset) {
        [self fail:[NSString stringWithFormat:@"%s: indirect buffer missing, unaligned or out of range (offset %lu)", command,
                                              (unsigned long)offset]];
        return nil;
    }
    if (!_vulkan.features.drawIndirectFirstInstance) {
        // baseInstance가 0이 아니면 정의되지 않는데, GPU가 채우는 값이라 미리 알 수 없다
        [self fail:[NSString stringWithFormat:@"%s needs drawIndirectFirstInstance", command]];
        return nil;
    }
    [self keep:(VVMetalBuffer *)indirectBuffer];
    return (VVMetalBuffer *)indirectBuffer;
}

- (void)drawPrimitives:(MTLPrimitiveType)primitiveType indirectBuffer:(id<MTLBuffer>)indirectBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    VVRenderCommand prepare = [self prepareDrawWithType:primitiveType indexed:NO command:"drawPrimitives:indirectBuffer"];
    VVMetalBuffer *arguments = prepare == nil ? nil
                                              : [self indirectBuffer:indirectBuffer offset:indirectBufferOffset
                                                                size:sizeof(VkDrawIndirectCommand) command:"drawPrimitives:indirectBuffer"];
    if (arguments == nil) {
        return;
    }
    const VkBuffer vkArguments = arguments.vkBuffer;
    VVMetalVulkan *vulkan = _vulkan;
    [_commands addObject:^(VkCommandBuffer cb) {
        prepare(cb);
        ((PFN_vkCmdDrawIndirect)[vulkan deviceProcAddr:"vkCmdDrawIndirect"])(cb, vkArguments, indirectBufferOffset, 1,
                                                                            sizeof(VkDrawIndirectCommand));
    }];
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)primitiveType
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indexBuffer
            indexBufferOffset:(NSUInteger)indexBufferOffset
               indirectBuffer:(id<MTLBuffer>)indirectBuffer
         indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    if (![(id)indexBuffer isKindOfClass:[VVMetalBuffer class]]) {
        [self fail:@"drawIndexedPrimitives:indirectBuffer with an index buffer from another device"];
        return;
    }
    VVRenderCommand prepare = [self prepareDrawWithType:primitiveType indexed:YES command:"drawIndexedPrimitives:indirectBuffer"];
    VVMetalBuffer *arguments = prepare == nil ? nil
                                              : [self indirectBuffer:indirectBuffer offset:indirectBufferOffset
                                                                size:sizeof(VkDrawIndexedIndirectCommand)
                                                             command:"drawIndexedPrimitives:indirectBuffer"];
    if (arguments == nil) {
        return;
    }
    VVMetalBuffer *indices = (VVMetalBuffer *)indexBuffer;
    [self keep:indices];
    const VkBuffer vkArguments = arguments.vkBuffer, vkIndices = indices.vkBuffer;
    const VkIndexType type = indexType == MTLIndexTypeUInt16 ? VK_INDEX_TYPE_UINT16 : VK_INDEX_TYPE_UINT32;
    VVMetalVulkan *vulkan = _vulkan;
    [_commands addObject:^(VkCommandBuffer cb) {
        prepare(cb);
        ((PFN_vkCmdBindIndexBuffer)[vulkan deviceProcAddr:"vkCmdBindIndexBuffer"])(cb, vkIndices, indexBufferOffset, type);
        ((PFN_vkCmdDrawIndexedIndirect)[vulkan deviceProcAddr:"vkCmdDrawIndexedIndirect"])(cb, vkArguments, indirectBufferOffset, 1,
                                                                                          sizeof(VkDrawIndexedIndirectCommand));
    }];
}

#pragma mark 렌더 장벽 (WI-21.003)

// Metal의 렌더 장벽은 앞 그리기의 쓰기(렌더 대상 포함)를 뒤 그리기가 읽을 수 있게 한다. QuartzCore는 렌더 대상을 텍스처로
// 묶어 읽는 셰이더 쪽 혼합 앞에서 memoryBarrierWithScope:를 부른다(MA-84). Vulkan 동적 렌더링 안에서는 그 순서를 지킬
// 수 없으므로 장벽 자리에서 렌더링을 끊는다. 장벽은 다음 그리기 앞의 표시로만 남긴다(그리기가 없으면 할 일이 없다).
- (void)recordBarrier:(const char *)command
{
    if (![self canRecord:command]) {
        return;
    }
    if (_queryActive) {
        // Vulkan 질의는 시작한 렌더링 안에서 끝나야 하는데 장벽은 렌더링을 나눈다
        [self fail:@"render barrier while counting visible samples"];
        return;
    }
    if (_commands.count > 0 || _parent != nil) {  // 하위 인코더의 첫 장벽은 앞 하위 인코더의 그리기와 나눈다
        [_barriers addIndex:_commands.count];
    }
}

// 장벽마다: 렌더링 끝 → 첨부 쓰기를 조각 셰이더·첨부 읽기 앞에 두는 메모리 장벽 → 모든 첨부를 Load로 렌더링 다시 시작.
// 끊는 앞 구간은 저장 동작이 DontCare여도 저장한다(다음 구간이 불러와야 하므로). 상태는 그리기마다 다시 설정한다.
- (void)replayWithBarriers:(VkCommandBuffer)cb
                      info:(VkRenderingInfo)info
                     begin:(PFN_vkCmdBeginRendering)beginRendering
                       end:(PFN_vkCmdEndRendering)endRendering
{
    VkRenderingAttachmentInfo colors[VVMetalMaxColorAttachments];
    VkRenderingAttachmentInfo depth = _depthAttachment, stencil = _stencilAttachment;
    memcpy(colors, _colorAttachments, sizeof colors);
    VkRenderingInfo segment = info;
    segment.pColorAttachments = colors;
    segment.pDepthAttachment = info.pDepthAttachment != NULL ? &depth : NULL;
    segment.pStencilAttachment = info.pStencilAttachment != NULL ? &stencil : NULL;
    // 첫 구간: 원래 불러오기, 저장은 늘 함
    for (uint32_t i = 0; i < _colorCount; i++) {
        colors[i].storeOp = VK_ATTACHMENT_STORE_OP_STORE;
        colors[i].resolveMode = VK_RESOLVE_MODE_NONE;  // 해결은 마지막 구간에서만
    }
    depth.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    stencil.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    depth.resolveMode = stencil.resolveMode = VK_RESOLVE_MODE_NONE;
    PFN_vkCmdPipelineBarrier pipelineBarrier = (PFN_vkCmdPipelineBarrier)[_vulkan deviceProcAddr:"vkCmdPipelineBarrier"];
    const VkMemoryBarrier barrier = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT | VK_ACCESS_SHADER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_READ_BIT | VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT |
                         VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_READ_BIT | VK_ACCESS_DEPTH_STENCIL_ATTACHMENT_WRITE_BIT,
    };
    const VkPipelineStageFlags graphics = VK_PIPELINE_STAGE_ALL_GRAPHICS_BIT;
    beginRendering(cb, &segment);
    const NSUInteger count = _commands.count;
    for (NSUInteger i = 0; i < count; i++) {
        if ([_barriers containsIndex:i]) {
            endRendering(cb);
            pipelineBarrier(cb, graphics, graphics, 0, 1, &barrier, 0, NULL, 0, NULL);
            for (uint32_t c = 0; c < _colorCount; c++) {
                colors[c].loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
            }
            depth.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
            stencil.loadOp = VK_ATTACHMENT_LOAD_OP_LOAD;
            if ([_barriers indexGreaterThanIndex:i] == NSNotFound) {
                // 마지막 구간은 원래 저장 동작
                for (uint32_t c = 0; c < _colorCount; c++) {
                    colors[c].storeOp = _colorAttachments[c].storeOp;
                    colors[c].resolveMode = _colorAttachments[c].resolveMode;
                }
                depth.storeOp = _depthAttachment.storeOp;
                depth.resolveMode = _depthAttachment.resolveMode;
                stencil.storeOp = _stencilAttachment.storeOp;
                stencil.resolveMode = _stencilAttachment.resolveMode;
            }
            beginRendering(cb, &segment);
        }
        _commands[i](cb);
    }
    endRendering(cb);
}

- (void)memoryBarrierWithScope:(MTLBarrierScope)scope afterStages:(MTLRenderStages)after beforeStages:(MTLRenderStages)before
{
    [self recordBarrier:"memoryBarrierWithScope"];
}

- (void)memoryBarrierWithResources:(const id<MTLResource> _Nonnull[_Nonnull])resources
                             count:(NSUInteger)count
                       afterStages:(MTLRenderStages)after
                      beforeStages:(MTLRenderStages)before
{
    [self recordBarrier:"memoryBarrierWithResources"];
}

- (void)textureBarrier
{
    [self recordBarrier:"textureBarrier"];
}

#pragma mark endEncoding

- (void)endEncoding
{
    if (_ended) {
        return;
    }
    if (!_failed) {
        [self endVisibilityQuery];
    }
    _ended = YES;
    if (_parent != nil) {
        _recording = nil;  // 명령은 부모가 끝날 때 재생한다
        [_parent childEnded];
        return;
    }
    VVMetalVulkan *vulkan = _vulkan;
    if (!_failed && !vulkan.deviceLost) {
        // 첨부를 쓴다고 알린다(IOSurface 텍스처면 패스 앞에 올리기, 끝에서 되돌리기, METAL-DESIGN §10.4)
        VVMetalTexture *attachments[VVMetalMaxColorAttachments + 2];
        uint32_t attachmentCount = 0;
        for (uint32_t i = 0; i < _colorCount; i++) {
            if (_colorTextures[i] != nil) {
                attachments[attachmentCount++] = _colorTextures[i];
            }
        }
        if (_depthTexture != nil) {
            attachments[attachmentCount++] = _depthTexture;
        }
        if (_stencilTexture != nil) {
            attachments[attachmentCount++] = _stencilTexture;
        }
        for (uint32_t i = 0; i < attachmentCount; i++) {
            if (![self use:attachments[i] write:YES]) {
                [self fail:@"attachment upload failed"];
                break;
            }
        }
        for (VVMetalTexture *target in _resolveTextures) {
            if (![self use:target write:YES]) {
                [self fail:@"resolve texture upload failed"];
                break;
            }
        }
        // Vulkan은 깊이와 스텐실을 둘 다 해결할 때 방법이 같아야 하는 장치가 있다
        if (_depthAttachment.resolveMode != VK_RESOLVE_MODE_NONE && _stencilAttachment.resolveMode != VK_RESOLVE_MODE_NONE &&
            _depthAttachment.resolveMode != _stencilAttachment.resolveMode && !vulkan.features.independentResolve) {
            [self fail:@"different depth and stencil resolve filters"];
        }
    }
    if (!_failed && !vulkan.deviceLost) {
        const VkCommandBuffer cb = _recording.commandBuffer;
        const VkRenderingInfo info = {
            .sType = VK_STRUCTURE_TYPE_RENDERING_INFO,
            .renderArea = _renderArea,
            .layerCount = _layers,
            .colorAttachmentCount = _colorCount,
            .pColorAttachments = _colorAttachments,
            .pDepthAttachment = _depthTexture != nil ? &_depthAttachment : NULL,
            .pStencilAttachment = _stencilTexture != nil ? &_stencilAttachment : NULL,
        };
        PFN_vkCmdBeginRendering beginRendering = (PFN_vkCmdBeginRendering)[vulkan deviceProcAddr:"vkCmdBeginRendering"];
        PFN_vkCmdEndRendering endRendering = (PFN_vkCmdEndRendering)[vulkan deviceProcAddr:"vkCmdEndRendering"];
        for (VVMetalOcclusionQueries *queries in _allQueries) {
            if (![queries resetIn:cb]) {
                [self fail:@"occlusion query pool not created"];
            }
        }
        // 패스 안에서 쓸 카운터 자리는 패스 앞에서 초기화한다(Vulkan은 패스 안의 초기화를 허용하지 않는다)
        for (NSUInteger i = 0; i < _sampleBuffers.count; i++) {
            VVMetalCounterRecordReset(_recording, cb, _sampleBuffers[i], _sampleIndices[i].unsignedIntegerValue);
        }
        if (!_failed) {
            [_passCounters recordStartIn:_recording commandBuffer:cb];
        }
        // 뒤에 그리기가 없는 장벽은 나눌 것이 없다. 남겨 두면 마지막 구간의 저장·해결 동작이 되돌려지지 않는다(WI-30.008)
        [_barriers removeIndexesInRange:NSMakeRange(_commands.count, NSNotFound - 1 - _commands.count)];
        if (_failed) {
            // 아래 명령을 기록하지 않는다. 명령 버퍼는 오류로 끝난다.
        } else if (_barriers.count == 0) {
            beginRendering(cb, &info);
            for (VVRenderCommand command in _commands) {
                command(cb);
            }
            endRendering(cb);
        } else {
            [self replayWithBarriers:cb info:info begin:beginRendering end:endRendering];
        }
        if (!_failed) {
            [_passCounters recordEndIn:_recording commandBuffer:cb];
        }
        [_recording barrierAfterCommand];
        if (_allQueries.count > 0 && !_failed) {
            for (VVMetalOcclusionQueries *queries in _allQueries) {
                [queries copyResultsTo:_visibilityBuffer.vkBuffer in:cb];
                [_recording retainObject:queries];
            }
            [_recording retainObject:_visibilityBuffer];
            [_recording barrierAfterCommand];
        }
    }
    [_commands removeAllObjects];
    // 기록은 명령 버퍼가 완료까지 쥔다. 인코더는 자동 해제 풀에 오래 남을 수 있으므로 여기서 놓아, GPU가 끝나면 기록이 쥔
    // 임시 버퍼가 바로 풀에 돌아오게 한다(WI-28.003, METAL-ANALYSIS MA-119). 이 뒤의 기록 메서드는 canRecord에서 막힌다.
    _recording = nil;
    [_owner encoderEnded];
}

#pragma mark MTLCommandEncoder

// 검증 레이어가 묻는다(WI-29.011). 명령 버퍼가 인코더의 주인이고, 끝난 인코더는 nil이다(레이어가 이것으로 인코딩이 끝났는지 본다).
- (id<MTLCommandBuffer>)commandBuffer
{
    return _ended ? nil : _parent != nil ? _parent.commandBuffer : (id<MTLCommandBuffer>)_owner;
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

// argument buffer로 쓰는 자원(WI-30.010): 완료까지 붙잡고, IOSurface·버퍼를 감싼 텍스처는 올리기·되돌리기를 연결한다(패스 기록보다
// 앞). 순서는 기록 사이의 전역 메모리 장벽이 지킨다(VVMetalRecording).
- (void)useResourceInPass:(id<MTLResource>)resource usage:(MTLResourceUsage)usage
{
    if (![self canRecord:"useResource"] || _failed || resource == nil) {
        return;
    }
    if ([(id)resource isKindOfClass:[VVMetalTexture class]]) {
        if (![self use:(VVMetalTexture *)resource write:(usage & MTLResourceUsageWrite) != 0]) {
            [self fail:@"useResource: texture upload failed"];
        }
    } else {
        [self keep:resource];
    }
}

- (void)useHeapInPass:(id<MTLHeap>)heap
{
    if ([self canRecord:"useHeap"] && !_failed && heap != nil) {
        [self keep:heap];
    }
}

- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage
{
    [self useResourceInPass:resource usage:usage];
}

- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage stages:(MTLRenderStages)stages
{
    [self useResourceInPass:resource usage:usage];
}

- (void)useResources:(const id<MTLResource> _Nonnull[_Nonnull])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useResourceInPass:resources[i] usage:usage];
    }
}

- (void)useResources:(const id<MTLResource> _Nonnull[_Nonnull])resources
               count:(NSUInteger)count
               usage:(MTLResourceUsage)usage
              stages:(MTLRenderStages)stages
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useResourceInPass:resources[i] usage:usage];
    }
}

- (void)useHeap:(id<MTLHeap>)heap
{
    [self useHeapInPass:heap];
}

- (void)useHeap:(id<MTLHeap>)heap stages:(MTLRenderStages)stages
{
    [self useHeapInPass:heap];
}

- (void)useHeaps:(const id<MTLHeap> _Nonnull[_Nonnull])heaps count:(NSUInteger)count
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useHeapInPass:heaps[i]];
    }
}

- (void)useHeaps:(const id<MTLHeap> _Nonnull[_Nonnull])heaps count:(NSUInteger)count stages:(MTLRenderStages)stages
{
    for (NSUInteger i = 0; i < count; i++) {
        [self useHeapInPass:heaps[i]];
    }
}

- (void)updateFence:(id<MTLFence>)fence afterStages:(MTLRenderStages)stages
{
}

- (void)waitForFence:(id<MTLFence>)fence beforeStages:(MTLRenderStages)stages
{
}


#pragma mark 지원하지 않는 명령(타일, 메시, 테셀레이션, 함수 표, 간접 그리기, 저장 동작 지연 등): 로그만 남긴다

- (NSUInteger)tileWidth
{
    return 0;
}

- (NSUInteger)tileHeight
{
    return 0;
}

- (void)dispatchThreadsPerTile:(MTLSize)threadsPerTile
{
    [self failUnsupported:"dispatchThreadsPerTile:"];
}

- (void)drawIndexedPatches:(NSUInteger)numberOfPatchControlPoints patchIndexBuffer:(nullable id <MTLBuffer>)patchIndexBuffer patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset controlPointIndexBuffer:(id <MTLBuffer>)controlPointIndexBuffer controlPointIndexBufferOffset:(NSUInteger)controlPointIndexBufferOffset indirectBuffer:(id <MTLBuffer>)indirectBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    [self failUnsupported:"drawIndexedPatches:patchIndexBuffer:patchIndexBufferOffset:controlPointIndexBuffer:controlPointIndexBufferOffset:indirectBuffer:indirectBufferOffset:"];
}

// 색인 패치(WI-32.006 2단계): 제어점 색인 버퍼로 Vulkan 색인 그리기를 한다(firstIndex = patchStart × 패치 정점 수). 정점 번호가
// 제어점 색인이라 패치 번호는 제어 셰이더가 PrimitiveId + patchStart로 구한다(push constant).
- (void)drawIndexedPatches:(NSUInteger)numberOfPatchControlPoints patchStart:(NSUInteger)patchStart patchCount:(NSUInteger)patchCount patchIndexBuffer:(nullable id <MTLBuffer>)patchIndexBuffer patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset controlPointIndexBuffer:(id <MTLBuffer>)controlPointIndexBuffer controlPointIndexBufferOffset:(NSUInteger)controlPointIndexBufferOffset instanceCount:(NSUInteger)instanceCount baseInstance:(NSUInteger)baseInstance
{
    if (![(id)controlPointIndexBuffer isKindOfClass:[VVMetalBuffer class]]) {
        [self fail:@"drawIndexedPatches without a control point index buffer of this device"];
        return;
    }
    if (_pipeline != nil && _pipeline.controlPointIndexType != MTLTessellationControlPointIndexTypeUInt16 &&
        _pipeline.controlPointIndexType != MTLTessellationControlPointIndexTypeUInt32) {
        [self fail:@"drawIndexedPatches with a pipeline whose tessellationControlPointIndexType is none"];
        return;
    }
    VVRenderCommand prepare = [self prepareDrawPatches:"drawIndexedPatches" patchIndexBuffer:patchIndexBuffer
                                         controlPoints:numberOfPatchControlPoints patchBase:(uint32_t)patchStart];
    if (prepare == nil || patchCount == 0 || instanceCount == 0) {
        return;
    }
    VVMetalBuffer *buffer = (VVMetalBuffer *)controlPointIndexBuffer;
    [self keep:buffer];
    const VkBuffer vkBuffer = buffer.vkBuffer;
    const VkIndexType type =
        _pipeline.controlPointIndexType == MTLTessellationControlPointIndexTypeUInt16 ? VK_INDEX_TYPE_UINT16 : VK_INDEX_TYPE_UINT32;
    const uint32_t vertices = _pipeline.verticesPerPatch;
    VVMetalVulkan *vulkan = _vulkan;
    [_commands addObject:^(VkCommandBuffer cb) {
        prepare(cb);
        ((PFN_vkCmdBindIndexBuffer)[vulkan deviceProcAddr:"vkCmdBindIndexBuffer"])(cb, vkBuffer, controlPointIndexBufferOffset, type);
        ((PFN_vkCmdDrawIndexed)[vulkan deviceProcAddr:"vkCmdDrawIndexed"])(cb, (uint32_t)patchCount * vertices, (uint32_t)instanceCount,
                                                                          (uint32_t)patchStart * vertices, 0, (uint32_t)baseInstance);
    }];
}

- (void)drawMeshThreadgroups:(MTLSize)threadgroupsPerGrid threadsPerObjectThreadgroup:(MTLSize)threadsPerObjectThreadgroup threadsPerMeshThreadgroup:(MTLSize)threadsPerMeshThreadgroup
{
    [self failUnsupported:"drawMeshThreadgroups:threadsPerObjectThreadgroup:threadsPerMeshThreadgroup:"];
}

- (void)drawMeshThreadgroupsWithIndirectBuffer:(id<MTLBuffer>)indirectBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset threadsPerObjectThreadgroup:(MTLSize)threadsPerObjectThreadgroup threadsPerMeshThreadgroup:(MTLSize)threadsPerMeshThreadgroup
{
    [self failUnsupported:"drawMeshThreadgroupsWithIndirectBuffer:indirectBufferOffset:threadsPerObjectThreadgroup:threadsPerMeshThreadgroup:"];
}

- (void) drawMeshThreads:(MTLSize)threadsPerGrid threadsPerObjectThreadgroup:(MTLSize)threadsPerObjectThreadgroup threadsPerMeshThreadgroup:(MTLSize)threadsPerMeshThreadgroup
{
    [self failUnsupported:"drawMeshThreads:threadsPerObjectThreadgroup:threadsPerMeshThreadgroup:"];
}

// MTLDrawPatchIndirectArguments {patchCount, instanceCount, patchStart, baseInstance}는 VkDrawIndirectCommand와 같은 배치다
// (패치마다 정점 하나로 그리므로, WI-32.006).
- (void)drawPatches:(NSUInteger)numberOfPatchControlPoints patchIndexBuffer:(nullable id <MTLBuffer>)patchIndexBuffer patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset indirectBuffer:(id <MTLBuffer>)indirectBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    if (_pipeline.verticesPerPatch > 1) {
        // 간접 인자의 patchCount·patchStart에 제어점 수를 곱할 수 없다(GPU가 쓴 값)
        [self failUnsupported:"drawPatches:indirectBuffer with stage_in control points"];
        return;
    }
    VVRenderCommand prepare = [self prepareDrawPatches:"drawPatches:indirectBuffer" patchIndexBuffer:patchIndexBuffer
                                         controlPoints:numberOfPatchControlPoints patchBase:VVAIR2SPV_TESS_NO_PATCH_BASE];
    VVMetalBuffer *arguments = prepare == nil ? nil
                                              : [self indirectBuffer:indirectBuffer offset:indirectBufferOffset
                                                                size:sizeof(VkDrawIndirectCommand) command:"drawPatches:indirectBuffer"];
    if (arguments == nil) {
        return;
    }
    const VkBuffer vkArguments = arguments.vkBuffer;
    VVMetalVulkan *vulkan = _vulkan;
    [_commands addObject:^(VkCommandBuffer cb) {
        prepare(cb);
        ((PFN_vkCmdDrawIndirect)[vulkan deviceProcAddr:"vkCmdDrawIndirect"])(cb, vkArguments, indirectBufferOffset, 1,
                                                                            sizeof(VkDrawIndirectCommand));
    }];
}

// 패치 하나 = 정점 하나(firstVertex = patchStart). 제어점은 테셀레이션 뒤 함수가 patch_id로 버퍼에서 읽는다(1단계).
- (void)drawPatches:(NSUInteger)numberOfPatchControlPoints patchStart:(NSUInteger)patchStart patchCount:(NSUInteger)patchCount patchIndexBuffer:(nullable id <MTLBuffer>)patchIndexBuffer patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset instanceCount:(NSUInteger)instanceCount baseInstance:(NSUInteger)baseInstance
{
    VVRenderCommand prepare = [self prepareDrawPatches:"drawPatches" patchIndexBuffer:patchIndexBuffer controlPoints:numberOfPatchControlPoints
                                             patchBase:VVAIR2SPV_TESS_NO_PATCH_BASE];
    if (prepare == nil || patchCount == 0 || instanceCount == 0) {
        return;
    }
    // 제어점 k = 정점 patch × 패치 정점 수 + k(통과 정점 셰이더가 정점 번호 / 패치 정점 수로 패치 번호를 구함)
    const uint32_t vertices = _pipeline.verticesPerPatch;
    VVMetalVulkan *vulkan = _vulkan;
    [_commands addObject:^(VkCommandBuffer cb) {
        prepare(cb);
        ((PFN_vkCmdDraw)[vulkan deviceProcAddr:"vkCmdDraw"])(cb, (uint32_t)patchCount * vertices, (uint32_t)instanceCount,
                                                            (uint32_t)patchStart * vertices, (uint32_t)baseInstance);
    }];
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandbuffer indirectBuffer:(id<MTLBuffer>)indirectRangeBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    [self failUnsupported:"executeCommandsInBuffer:indirectBuffer:indirectBufferOffset:"];
}

// 간접 명령 버퍼(WI-32.003): CPU에서 채운 명령을 이 인코더의 메서드로 풀어 낸다. 실행 범위를 GPU 버퍼에서 읽는 위
// 변형은 지원하지 않는다(인코딩 때 범위를 알 수 없다).
- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandBuffer withRange:(NSRange)executionRange
{
    if (![self canRecord:"executeCommandsInBuffer:withRange:"]) {
        return;
    }
    if (![(id)indirectCommandBuffer isKindOfClass:[VVMetalIndirectCommandBuffer class]]) {
        [self fail:@"executeCommandsInBuffer: not an indirect command buffer of this device"];
        return;
    }
    NSString *problem = [(VVMetalIndirectCommandBuffer *)indirectCommandBuffer executeRange:executionRange onRenderEncoder:self];
    if (problem != nil) {
        [self fail:problem];
    }
}

// 카운터(WI-32.002): 그리기 경계. 패스 안에 앞 그리기가 끝난 뒤의 시각을 쓴다. 자리는 패스 앞에서 초기화한다.
- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)sampleBuffer atSampleIndex:(NSUInteger)sampleIndex withBarrier:(BOOL)barrier
{
    if (![self canRecord:"sampleCountersInBuffer"]) {
        return;
    }
    if (sampleIndex == MTLCounterDontSample) {
        return;
    }
    if (!VVMetalCounterIndexValid(sampleBuffer, sampleIndex)) {
        [self fail:@"sampleCountersInBuffer with an invalid sample buffer or index"];
        return;
    }
    if (_sampleBuffers == nil) {
        _sampleBuffers = [NSMutableArray array];
        _sampleIndices = [NSMutableArray array];
    }
    [_sampleBuffers addObject:sampleBuffer];
    [_sampleIndices addObject:@(sampleIndex)];
    VVMetalRecording *recording = _recording;
    id<MTLCounterSampleBuffer> buffer = sampleBuffer;
    [_commands addObject:^(VkCommandBuffer cb) {
        VVMetalCounterRecordWrite(recording, cb, buffer, sampleIndex, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT);
    }];
}

- (void)vvSetPassCounters:(VVMetalPassCounters *)counters
{
    _passCounters = counters;
}

- (void)setColorAttachmentMap:(nullable MTLLogicalToPhysicalColorAttachmentMap *)mapping API_AVAILABLE(macos(26.0))
{
    if (mapping != nil) {
        [self failUnsupported:"setColorAttachmentMap:"];
    }
}

// 미룬 저장 방식(MTLStoreActionUnknown으로 시작한 패스): 패스는 늘 저장하므로 Store는 이미 지켜졌고 DontCare는 저장해도 맞다.
// 다중 표본 해결은 여기서 켠다(WI-30.007). 패스는 endEncoding에서 기록하므로 늦지 않다.
- (void)acceptDeferredStore:(MTLStoreAction)action
                 attachment:(VkRenderingAttachmentInfo *)attachment
                    resolve:(VkResolveModeFlagBits)resolve
                    command:(const char *)command
{
    const BOOL resolves = action == MTLStoreActionMultisampleResolve || action == MTLStoreActionStoreAndMultisampleResolve;
    if (action != MTLStoreActionStore && action != MTLStoreActionDontCare && !resolves) {
        [self failUnsupported:command];
        return;
    }
    if (resolves && attachment->resolveImageView == VK_NULL_HANDLE) {
        [self fail:[NSString stringWithFormat:@"%s resolves without a resolve texture", command]];
        return;
    }
    attachment->resolveMode = resolves ? resolve : VK_RESOLVE_MODE_NONE;
}

- (void)setColorStoreAction:(MTLStoreAction)storeAction atIndex:(NSUInteger)colorAttachmentIndex
{
    if (colorAttachmentIndex >= VVMetalMaxColorAttachments) {
        [self fail:@"setColorStoreAction index out of range"];
        return;
    }
    [self acceptDeferredStore:storeAction
                   attachment:&_colorAttachments[colorAttachmentIndex]
                      resolve:_colorResolveModes[colorAttachmentIndex]
                      command:"setColorStoreAction"];
}

- (void)setColorStoreActionOptions:(MTLStoreActionOptions)storeActionOptions atIndex:(NSUInteger)colorAttachmentIndex
{
    if (storeActionOptions != MTLStoreActionOptionNone) {
        [self failUnsupported:"setColorStoreActionOptions"];
    }
}

- (void)setDepthStoreAction:(MTLStoreAction)storeAction
{
    [self acceptDeferredStore:storeAction attachment:&_depthAttachment resolve:_depthResolveMode command:"setDepthStoreAction"];
}

- (void)setDepthStoreActionOptions:(MTLStoreActionOptions)storeActionOptions
{
    if (storeActionOptions != MTLStoreActionOptionNone) {
        [self failUnsupported:"setDepthStoreActionOptions"];
    }
}

- (void)setDepthTestMinBound:(float)minBound maxBound:(float)maxBound
{
    if (minBound > 0.0f || maxBound < 1.0f) {
        [self failUnsupported:"setDepthTestMinBound:maxBound:"];
    }
}

- (void)setFragmentAccelerationStructure:(nullable id <MTLAccelerationStructure>)accelerationStructure atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setFragmentAccelerationStructure:atBufferIndex:"];
}

- (void)setFragmentIntersectionFunctionTable:(nullable id <MTLIntersectionFunctionTable>)intersectionFunctionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setFragmentIntersectionFunctionTable:atBufferIndex:"];
}

- (void)setFragmentIntersectionFunctionTables:(const id <MTLIntersectionFunctionTable> __nullable [__nonnull])intersectionFunctionTables withBufferRange:(NSRange)range
{
    [self failUnsupported:"setFragmentIntersectionFunctionTables:withBufferRange:"];
}

- (void)setFragmentVisibleFunctionTable:(nullable id <MTLVisibleFunctionTable>)functionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setFragmentVisibleFunctionTable:atBufferIndex:"];
}

- (void)setFragmentVisibleFunctionTables:(const id <MTLVisibleFunctionTable> __nullable [__nonnull])functionTables withBufferRange:(NSRange)range
{
    [self failUnsupported:"setFragmentVisibleFunctionTables:withBufferRange:"];
}

- (void)setMeshBuffer:(nullable id <MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self failUnsupported:"setMeshBuffer:offset:atIndex:"];
}

- (void)setMeshBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self failUnsupported:"setMeshBufferOffset:atIndex:"];
}

- (void)setMeshBuffers:(const id <MTLBuffer> __nullable [__nonnull])buffers offsets:(const NSUInteger [__nonnull])offsets withRange:(NSRange)range
{
    [self failUnsupported:"setMeshBuffers:offsets:withRange:"];
}

- (void)setMeshBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    [self failUnsupported:"setMeshBytes:length:atIndex:"];
}

- (void)setMeshSamplerState:(nullable id <MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self failUnsupported:"setMeshSamplerState:atIndex:"];
}

- (void)setMeshSamplerState:(nullable id <MTLSamplerState>)sampler lodMinClamp:(float)lodMinClamp lodMaxClamp:(float)lodMaxClamp atIndex:(NSUInteger)index
{
    [self failUnsupported:"setMeshSamplerState:lodMinClamp:lodMaxClamp:atIndex:"];
}

- (void)setMeshSamplerStates:(const id <MTLSamplerState> __nullable [__nonnull])samplers lodMinClamps:(const float [__nonnull])lodMinClamps lodMaxClamps:(const float [__nonnull])lodMaxClamps withRange:(NSRange)range
{
    [self failUnsupported:"setMeshSamplerStates:lodMinClamps:lodMaxClamps:withRange:"];
}

- (void)setMeshSamplerStates:(const id <MTLSamplerState> __nullable [__nonnull])samplers withRange:(NSRange)range
{
    [self failUnsupported:"setMeshSamplerStates:withRange:"];
}

- (void)setMeshTexture:(nullable id <MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self failUnsupported:"setMeshTexture:atIndex:"];
}

- (void)setMeshTextures:(const id <MTLTexture> __nullable [__nonnull])textures withRange:(NSRange)range
{
    [self failUnsupported:"setMeshTextures:withRange:"];
}

- (void)setObjectBuffer:(nullable id <MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self failUnsupported:"setObjectBuffer:offset:atIndex:"];
}

- (void)setObjectBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self failUnsupported:"setObjectBufferOffset:atIndex:"];
}

- (void)setObjectBuffers:(const id <MTLBuffer> __nullable [__nonnull])buffers offsets:(const NSUInteger [__nonnull])offsets withRange:(NSRange)range
{
    [self failUnsupported:"setObjectBuffers:offsets:withRange:"];
}

- (void)setObjectBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    [self failUnsupported:"setObjectBytes:length:atIndex:"];
}

- (void)setObjectSamplerState:(nullable id <MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self failUnsupported:"setObjectSamplerState:atIndex:"];
}

- (void)setObjectSamplerState:(nullable id <MTLSamplerState>)sampler lodMinClamp:(float)lodMinClamp lodMaxClamp:(float)lodMaxClamp atIndex:(NSUInteger)index
{
    [self failUnsupported:"setObjectSamplerState:lodMinClamp:lodMaxClamp:atIndex:"];
}

- (void)setObjectSamplerStates:(const id <MTLSamplerState> __nullable [__nonnull])samplers lodMinClamps:(const float [__nonnull])lodMinClamps lodMaxClamps:(const float [__nonnull])lodMaxClamps withRange:(NSRange)range
{
    [self failUnsupported:"setObjectSamplerStates:lodMinClamps:lodMaxClamps:withRange:"];
}

- (void)setObjectSamplerStates:(const id <MTLSamplerState> __nullable [__nonnull])samplers withRange:(NSRange)range
{
    [self failUnsupported:"setObjectSamplerStates:withRange:"];
}

- (void)setObjectTexture:(nullable id <MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self failUnsupported:"setObjectTexture:atIndex:"];
}

- (void)setObjectTextures:(const id <MTLTexture> __nullable [__nonnull])textures withRange:(NSRange)range
{
    [self failUnsupported:"setObjectTextures:withRange:"];
}

- (void)setObjectThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    [self failUnsupported:"setObjectThreadgroupMemoryLength:atIndex:"];
}

- (void)setStencilStoreAction:(MTLStoreAction)storeAction
{
    [self acceptDeferredStore:storeAction attachment:&_stencilAttachment resolve:_stencilResolveMode command:"setStencilStoreAction"];
}

- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)storeActionOptions
{
    if (storeActionOptions != MTLStoreActionOptionNone) {
        [self failUnsupported:"setStencilStoreActionOptions"];
    }
}

// 통과 제어 셰이더가 4바이트 단위로 읽으므로 오프셋과 instanceStride는 4의 배수여야 한다(계수 구조체는 8·12바이트).
- (void)setTessellationFactorBuffer:(nullable id <MTLBuffer>)buffer offset:(NSUInteger)offset instanceStride:(NSUInteger)instanceStride
{
    if (buffer != nil && ![(id)buffer isKindOfClass:[VVMetalBuffer class]]) {
        [self fail:@"setTessellationFactorBuffer: buffer from another device"];
        return;
    }
    if ((offset % 4) != 0 || (instanceStride % 4) != 0 || offset > UINT32_MAX || instanceStride > UINT32_MAX) {
        [self failUnsupported:"setTessellationFactorBuffer with an offset or stride that is not a multiple of 4"];
        return;
    }
    _tessFactorBuffer = (VVMetalBuffer *)buffer;
    _tessFactorOffset = (uint32_t)offset;
    _tessFactorStride = (uint32_t)instanceStride;
}

// 계수 배율은 파이프라인의 tessellationFactorScaleEnabled일 때만 쓰인다. 그 파이프라인은 만들지 않으므로(WI-32.006) 1만 받는다.
- (void)setTessellationFactorScale:(float)scale
{
    if (scale != 1.0f) {
        [self failUnsupported:"setTessellationFactorScale with a scale other than 1"];
    }
}

- (void)setThreadgroupMemoryLength:(NSUInteger)length offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self failUnsupported:"setThreadgroupMemoryLength:offset:atIndex:"];
}

- (void)setTileAccelerationStructure:(nullable id <MTLAccelerationStructure>)accelerationStructure atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setTileAccelerationStructure:atBufferIndex:"];
}

- (void)setTileBuffer:(nullable id <MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self failUnsupported:"setTileBuffer:offset:atIndex:"];
}

- (void)setTileBufferOffset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    [self failUnsupported:"setTileBufferOffset:atIndex:"];
}

- (void)setTileBuffers:(const id <MTLBuffer> __nullable [__nonnull])buffers offsets:(const NSUInteger [__nonnull])offsets withRange:(NSRange)range
{
    [self failUnsupported:"setTileBuffers:offsets:withRange:"];
}

- (void)setTileBytes:(const void *)bytes length:(NSUInteger)length atIndex:(NSUInteger)index
{
    [self failUnsupported:"setTileBytes:length:atIndex:"];
}

- (void)setTileIntersectionFunctionTable:(nullable id <MTLIntersectionFunctionTable>)intersectionFunctionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setTileIntersectionFunctionTable:atBufferIndex:"];
}

- (void)setTileIntersectionFunctionTables:(const id <MTLIntersectionFunctionTable> __nullable [__nonnull])intersectionFunctionTables withBufferRange:(NSRange)range
{
    [self failUnsupported:"setTileIntersectionFunctionTables:withBufferRange:"];
}

- (void)setTileSamplerState:(nullable id <MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self failUnsupported:"setTileSamplerState:atIndex:"];
}

- (void)setTileSamplerState:(nullable id <MTLSamplerState>)sampler lodMinClamp:(float)lodMinClamp lodMaxClamp:(float)lodMaxClamp atIndex:(NSUInteger)index
{
    [self failUnsupported:"setTileSamplerState:lodMinClamp:lodMaxClamp:atIndex:"];
}

- (void)setTileSamplerStates:(const id <MTLSamplerState> __nullable [__nonnull])samplers lodMinClamps:(const float [__nonnull])lodMinClamps lodMaxClamps:(const float [__nonnull])lodMaxClamps withRange:(NSRange)range
{
    [self failUnsupported:"setTileSamplerStates:lodMinClamps:lodMaxClamps:withRange:"];
}

- (void)setTileSamplerStates:(const id <MTLSamplerState> __nullable [__nonnull])samplers withRange:(NSRange)range
{
    [self failUnsupported:"setTileSamplerStates:withRange:"];
}

- (void)setTileTexture:(nullable id <MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self failUnsupported:"setTileTexture:atIndex:"];
}

- (void)setTileTextures:(const id <MTLTexture> __nullable [__nonnull])textures withRange:(NSRange)range
{
    [self failUnsupported:"setTileTextures:withRange:"];
}

- (void)setTileVisibleFunctionTable:(nullable id <MTLVisibleFunctionTable>)functionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setTileVisibleFunctionTable:atBufferIndex:"];
}

- (void)setTileVisibleFunctionTables:(const id <MTLVisibleFunctionTable> __nullable [__nonnull])functionTables withBufferRange:(NSRange)range
{
    [self failUnsupported:"setTileVisibleFunctionTables:withBufferRange:"];
}

- (void)setVertexAccelerationStructure:(nullable id <MTLAccelerationStructure>)accelerationStructure atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setVertexAccelerationStructure:atBufferIndex:"];
}

- (void)setVertexAmplificationCount:(NSUInteger)count viewMappings:(nullable const MTLVertexAmplificationViewMapping *)viewMappings
{
    if (count > 1) {
        [self failUnsupported:"setVertexAmplificationCount:viewMappings:"];
    }
}

- (void) setVertexBuffer:(nullable id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self failUnsupported:"setVertexBuffer:offset:attributeStride:atIndex:"];
}

- (void) setVertexBufferOffset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self failUnsupported:"setVertexBufferOffset:attributeStride:atIndex:"];
}

- (void) setVertexBuffers:(id<MTLBuffer> const __nullable [__nonnull])buffers offsets:(NSUInteger const [__nonnull])offsets attributeStrides:(NSUInteger const [__nonnull])strides withRange:(NSRange)range
{
    [self failUnsupported:"setVertexBuffers:offsets:attributeStrides:withRange:"];
}

- (void) setVertexBytes:(void const *)bytes length:(NSUInteger)length attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    [self failUnsupported:"setVertexBytes:length:attributeStride:atIndex:"];
}

- (void)setVertexIntersectionFunctionTable:(nullable id <MTLIntersectionFunctionTable>)intersectionFunctionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setVertexIntersectionFunctionTable:atBufferIndex:"];
}

- (void)setVertexIntersectionFunctionTables:(const id <MTLIntersectionFunctionTable> __nullable [__nonnull])intersectionFunctionTables withBufferRange:(NSRange)range
{
    [self failUnsupported:"setVertexIntersectionFunctionTables:withBufferRange:"];
}

- (void)setVertexVisibleFunctionTable:(nullable id <MTLVisibleFunctionTable>)functionTable atBufferIndex:(NSUInteger)bufferIndex
{
    [self failUnsupported:"setVertexVisibleFunctionTable:atBufferIndex:"];
}

- (void)setVertexVisibleFunctionTables:(const id <MTLVisibleFunctionTable> __nullable [__nonnull])functionTables withBufferRange:(NSRange)range
{
    [self failUnsupported:"setVertexVisibleFunctionTables:withBufferRange:"];
}

- (void)barrierAfterQueueStages:(MTLStages)afterQueueStages beforeStages:(MTLStages)beforeStages API_AVAILABLE(macos(26.0))
{
    // 명령 버퍼 사이에는 늘 장벽을 넣는다(VVMetalRecording)
}

#pragma mark SPI

// SPI(런타임 메타데이터, WI-15.006). 근거가 없는 실험 값이다(NFR-020 v3.3): 동작 없음·nil·0으로 답한다.

- (void)addSplitHandler:(id)arg0
{
}

- (void)setDepthClipModeSPI:(unsigned long long)arg0
{
}

- (void)setLineWidth:(float)arg0
{
}

- (void)setMeshVisibleFunctionTable:(id)arg0 atBufferIndex:(unsigned long long)arg1
{
}

- (void)setMeshVisibleFunctionTables:(const __unsafe_unretained id *)arg0 withBufferRange:(NSRange)arg1
{
}

- (void)setObjectVisibleFunctionTable:(id)arg0 atBufferIndex:(unsigned long long)arg1
{
}

- (void)setObjectVisibleFunctionTables:(const __unsafe_unretained id *)arg0 withBufferRange:(NSRange)arg1
{
}

- (void)setVertexAmplificationMode:(unsigned long long)arg0 value:(unsigned long long)arg1
{
}

- (void)useResidencySet:(id)arg0
{
}

- (void)useResidencySets:(const __unsafe_unretained id *)arg0 count:(unsigned long long)arg1
{
}

- (void)setFragmentTexture:(id)texture atTextureIndex:(unsigned long long)textureIndex samplerState:(id)sampler atSamplerIndex:(unsigned long long)samplerIndex
{
    [self setFragmentTexture:texture atIndex:textureIndex];
    [self setFragmentSamplerState:sampler atIndex:samplerIndex];
}

- (BOOL)isMemorylessRender
{
    return NO;
}

- (id)endEncodingAndRetrieveProgramAddressTable
{
    [self endEncoding];
    return nil;
}

@end

#pragma mark - 병렬 렌더 인코더 (WI-30.008)

// 패스 하나를 여러 하위 인코더로 나눠 기록한다. 하위 인코더는 명령을 모으기만 하고, 부모가 끝날 때 만든 순서대로 한 패스로 재생한다.
// 하위 인코더는 서로 다른 스레드에서 쓸 수 있다(하나의 하위 인코더는 한 스레드에서만, Metal 규칙).
@implementation VVMetalParallelRenderEncoder {
    id<VVMetalEncoderOwner> _owner;
    VVMetalRecording *_recording;
    id<MTLDevice> _device;
    MTLRenderPassDescriptor *_descriptor;
    VVMetalRenderEncoder *_pass;  // 패스 전체를 기록하는 인코더. 첨부와 저장 동작을 맡는다
    NSMutableArray<VVMetalRenderEncoder *> *_children;
    NSUInteger _open;
    BOOL _ended;
    NSString *_label;
}

+ (instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                       recording:(VVMetalRecording *)recording
                          device:(id<MTLDevice>)device
                      descriptor:(MTLRenderPassDescriptor *)descriptor
{
    VVMetalRenderEncoder *pass = [VVMetalRenderEncoder encoderWithOwner:owner recording:recording device:device descriptor:descriptor];
    if (pass == nil) {
        return nil;
    }
    VVMetalParallelRenderEncoder *encoder = [[VVMetalParallelRenderEncoder alloc] initPrivate];
    encoder->_owner = owner;
    encoder->_recording = recording;
    encoder->_device = device;
    encoder->_descriptor = [descriptor copy];
    encoder->_pass = pass;
    encoder->_children = [NSMutableArray array];
    return encoder;
}

- (instancetype)initPrivate
{
    return [super init];
}

- (nullable id<MTLRenderCommandEncoder>)renderCommandEncoder
{
    @synchronized(self) {
        if (_ended) {
            [_owner encoderFailed:@"renderCommandEncoder after the parallel encoder ended"];
            return nil;
        }
        VVMetalRenderEncoder *child = [VVMetalRenderEncoder encoderWithOwner:_owner recording:_recording device:_device descriptor:_descriptor];
        if (child == nil) {
            [_owner encoderFailed:@"parallel render encoder: child not created"];
            return nil;
        }
        [child becomeChildOf:self];
        [_children addObject:child];
        _open++;
        return child;
    }
}

- (void)childEnded
{
    @synchronized(self) {
        _open--;
    }
}

- (void)endEncoding
{
    @synchronized(self) {
        if (_ended) {
            return;
        }
        _ended = YES;
        if (_open > 0) {
            [_owner encoderFailed:[NSString stringWithFormat:@"parallel render encoder ended with %lu open encoders", (unsigned long)_open]];
        } else {
            for (VVMetalRenderEncoder *child in _children) {
                [_pass absorb:child];
            }
        }
        [_pass endEncoding];
        [_children removeAllObjects];
        _recording = nil;
    }
}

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

- (void)barrierAfterQueueStages:(MTLStages)afterQueueStages beforeStages:(MTLStages)beforeStages API_AVAILABLE(macos(26.0))
{
    // 명령 버퍼 사이에는 늘 장벽을 넣는다(VVMetalRecording)
}

- (void)setColorStoreAction:(MTLStoreAction)storeAction atIndex:(NSUInteger)colorAttachmentIndex
{
    [_pass setColorStoreAction:storeAction atIndex:colorAttachmentIndex];
}

- (void)setDepthStoreAction:(MTLStoreAction)storeAction
{
    [_pass setDepthStoreAction:storeAction];
}

- (void)setStencilStoreAction:(MTLStoreAction)storeAction
{
    [_pass setStencilStoreAction:storeAction];
}

- (void)setColorStoreActionOptions:(MTLStoreActionOptions)storeActionOptions atIndex:(NSUInteger)colorAttachmentIndex
{
    [_pass setColorStoreActionOptions:storeActionOptions atIndex:colorAttachmentIndex];
}

- (void)setDepthStoreActionOptions:(MTLStoreActionOptions)storeActionOptions
{
    [_pass setDepthStoreActionOptions:storeActionOptions];
}

- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)storeActionOptions
{
    [_pass setStencilStoreActionOptions:storeActionOptions];
}

@end
