// MTLRenderCommandEncoder 구현 (WI-15.006, REQ-111).
//
// 대응(METAL-DESIGN §10.5):
// - 패스: 색·깊이·스텐실 첨부의 level·slice 하나를 뷰로 vkCmdBeginRendering(레이아웃 GENERAL), 불러오기·저장·지우기 그대로.
// - 뷰포트: 높이를 음수로(y = originY + height, height = -height) 두어 Metal 정규화 좌표(y 위쪽 +1)를 그대로 쓴다.
//   감기(MTLWinding)는 같은 값의 VkFrontFace로(음수 높이 뷰포트에서 방향이 Metal과 같아짐, MA-61).
// - 버퍼·텍스처·샘플러: 파이프라인의 단계별 binding(set 0 정점, set 1 조각)에 그리기마다 descriptor set을 채운다.
//   정점 서술자가 쓰는 버퍼 b는 정점 입력 binding b로도 묶는다.
#import "VVMetalRenderEncoder.h"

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

// 그리기 하나에 거는 동적 상태(인코딩 때의 값을 담아 둔다)
typedef struct {
    VkViewport viewport;
    VkRect2D scissor;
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
} VVDynamicState;

@implementation VVMetalRenderEncoder {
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
- (NSString *)attachment:(MTLRenderPassAttachmentDescriptor *)a
                    kind:(const char *)kind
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
    if (a.resolveTexture != nil || a.storeAction == MTLStoreActionMultisampleResolve ||
        a.storeAction == MTLStoreActionStoreAndMultisampleResolve) {
        return [NSString stringWithFormat:@"%s attachment multisample resolve is not supported", kind];
    }
    VVMetalTexture *texture = (VVMetalTexture *)a.texture;
    const VkImageView view = [texture attachmentViewForLevel:a.level slice:a.slice];
    if (view == VK_NULL_HANDLE) {
        return [NSString stringWithFormat:@"%s attachment level %lu slice %lu has no view", kind, (unsigned long)a.level,
                                          (unsigned long)a.slice];
    }
    *textureOut = texture;
    info->imageView = view;
    info->imageLayout = VK_IMAGE_LAYOUT_GENERAL;
    info->loadOp = loadOp(a.loadAction);
    info->storeOp = a.storeAction == MTLStoreActionDontCare ? VK_ATTACHMENT_STORE_OP_DONT_CARE : VK_ATTACHMENT_STORE_OP_STORE;
    const MTLSize size = [texture sizeOfLevel:a.level];
    _renderArea.extent.width = MIN(_renderArea.extent.width, (uint32_t)size.width);
    _renderArea.extent.height = MIN(_renderArea.extent.height, (uint32_t)size.height);
    return nil;
}

- (NSString *)setUpPass:(MTLRenderPassDescriptor *)d
{
    if (d == nil) {
        return @"nil render pass descriptor";
    }
    _renderArea = (VkRect2D){{0, 0}, {UINT32_MAX, UINT32_MAX}};
    for (uint32_t i = 0; i < VVMetalMaxColorAttachments; i++) {
        MTLRenderPassColorAttachmentDescriptor *color = d.colorAttachments[i];
        VVMetalTexture *texture = nil;
        NSString *problem = [self attachment:color kind:"color" texture:&texture info:&_colorAttachments[i]];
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
            _colorAttachments[i].clearValue.color = (VkClearColorValue){{(float)c.red, (float)c.green, (float)c.blue, (float)c.alpha}};
            _colorCount = i + 1;
        }
    }
    VVMetalTexture *depth = nil, *stencil = nil;
    NSString *problem = [self attachment:d.depthAttachment kind:"depth" texture:&depth info:&_depthAttachment];
    if (problem == nil) {
        problem = [self attachment:d.stencilAttachment kind:"stencil" texture:&stencil info:&_stencilAttachment];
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
    }
    if (d.renderTargetArrayLength > 1) {
        return @"layered rendering is not supported";
    }
    // Metal 기본 상태: 전체 뷰포트(깊이 0~1)·가위, 컬링 없음, 시계 방향이 앞면, 깊이·스텐실 시험 없음
    const float width = (float)_renderArea.extent.width, height = (float)_renderArea.extent.height;
    _state.viewport = (VkViewport){0.0f, height, width, -height, 0.0f, 1.0f};
    _state.scissor = _renderArea;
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

- (void)setViewport:(MTLViewport)v
{
    // Metal의 originY는 위쪽 기준. 음수 높이 뷰포트로 y를 뒤집는다.
    _state.viewport = (VkViewport){(float)v.originX, (float)(v.originY + v.height), (float)v.width, (float)-v.height, (float)v.znear,
                                   (float)v.zfar};
}

- (void)setViewports:(const MTLViewport[_Nonnull])viewports count:(NSUInteger)count
{
    if (count >= 1) {
        [self setViewport:viewports[0]];
    }
    if (count > 1) {
        [self failUnsupported:"setViewports with more than one viewport"];
    }
}

- (void)setScissorRect:(MTLScissorRect)rect
{
    _state.scissor = (VkRect2D){{(int32_t)rect.x, (int32_t)rect.y}, {(uint32_t)rect.width, (uint32_t)rect.height}};
}

- (void)setScissorRects:(const MTLScissorRect[_Nonnull])scissorRects count:(NSUInteger)count
{
    if (count >= 1) {
        [self setScissorRect:scissorRects[0]];
    }
    if (count > 1) {
        [self failUnsupported:"setScissorRects with more than one rect"];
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
    if (fillMode != MTLTriangleFillModeFill) {
        [self failUnsupported:"setTriangleFillMode lines"];
    }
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
    if (depthClipMode != MTLDepthClipModeClip) {
        [self failUnsupported:"setDepthClipMode clamp"];
    }
}

- (void)setVisibilityResultMode:(MTLVisibilityResultMode)mode offset:(NSUInteger)offset
{
    if (mode != MTLVisibilityResultModeDisabled) {
        [self failUnsupported:"setVisibilityResultMode"];
    }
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
        [_recording retainObject:_uploadChunk];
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
    VkDescriptorBufferInfo bufferInfos[count > 0 ? count : 1];
    VkDescriptorImageInfo imageInfos[count > 0 ? count : 1];
    VkWriteDescriptorSet writes[count > 0 ? count : 1];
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
            [_recording retainObject:buffer];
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
            if (![texture useInRecording:_recording write:storage]) {
                return [NSString stringWithFormat:@"%s texture %u upload failed", stageName, b.index];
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
            [_recording retainObject:sampler];
            imageInfos[i] = (VkDescriptorImageInfo){sampler.sampler, VK_NULL_HANDLE, VK_IMAGE_LAYOUT_UNDEFINED};
            writes[i].descriptorType = VK_DESCRIPTOR_TYPE_SAMPLER;
            writes[i].pImageInfo = &imageInfos[i];
            break;
        }
        case VVAIR2SPV_BINDING_CONSTANT_SAMPLER:
            return @"internal: constexpr sampler in the binding list";  // immutable sampler라 목록에 넣지 않는다
        }
    }
    if (count > 0) {
        ((PFN_vkUpdateDescriptorSets)[_vulkan deviceProcAddr:"vkUpdateDescriptorSets"])(_vulkan.device, (uint32_t)count, writes, 0, NULL);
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
    const VkPrimitiveTopology topology = topologyFor(type);
    NSString *topologyProblem = nil;
    // 묶음을 지정하지 않은 파이프라인은 그리기 묶음의 변형을 쓴다(WI-19.002, MA-74의 선 그리기)
    const VkPipeline pipeline = [_pipeline pipelineForTopologyClass:classOf(topology) reason:&topologyProblem];
    if (pipeline == VK_NULL_HANDLE) {
        [self fail:[NSString stringWithFormat:@"%s primitive type %lu: %@", command, (unsigned long)type, topologyProblem]];
        return nil;
    }
#ifdef VV_DEBUG
    // 대상 크기를 붙여 같은 파이프라인이 어느 표면에 그렸는지 나눈다(WI-22.001)
    VVMetalTraceDraw([NSString stringWithFormat:@"%@ @%ux%u", _pipeline.traceName, _renderArea.extent.width, _renderArea.extent.height]);
    [self traceRequestedDraw:command];
#endif
    if (_checkedPipeline != _pipeline) {
        NSString *mismatch = [_pipeline mismatchWithColorFormats:_colorFormats count:_colorCount depth:_depthFormat stencil:_stencilFormat];
        if (mismatch != nil) {
            [self fail:mismatch];
            return nil;
        }
        _checkedPipeline = _pipeline;
    }
    if (_arena == nil) {
        _arena = [[VVMetalRenderDescriptorArena alloc] initWithVulkan:_vulkan];
        [_recording retainObject:_arena];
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
        [_recording retainObject:buffer];
        vertexBuffers[vertexCount] = buffer.vkBuffer;
        vertexOffsets[vertexCount] = _offsets[VVMetalStageVertex][b];
        vertexBindings[vertexCount++] = b;
    }
    [_recording retainObject:_pipeline];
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
    // 스트립의 색인 그리기는 Metal에서 늘 다시 시작(primitive restart)이 켜져 있다.
    const BOOL restart = indexed && (type == MTLPrimitiveTypeLineStrip || type == MTLPrimitiveTypeTriangleStrip);
    NSData *vertexData = [NSData dataWithBytes:vertexBuffers length:sizeof(VkBuffer) * vertexCount];
    NSData *offsetData = [NSData dataWithBytes:vertexOffsets length:sizeof(VkDeviceSize) * vertexCount];
    NSData *bindingData = [NSData dataWithBytes:vertexBindings length:sizeof(uint32_t) * vertexCount];
    const VkDescriptorSet vertexSet = sets[VVMetalStageVertex], fragmentSet = sets[VVMetalStageFragment];
    return ^(VkCommandBuffer cb) {
        const VkDescriptorSet boundSets[VVMetalStageCount] = {vertexSet, fragmentSet};
        ((PFN_vkCmdBindPipeline)[vulkan deviceProcAddr:"vkCmdBindPipeline"])(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
        ((PFN_vkCmdBindDescriptorSets)[vulkan deviceProcAddr:"vkCmdBindDescriptorSets"])(cb, VK_PIPELINE_BIND_POINT_GRAPHICS, layout, 0,
                                                                                         VVMetalStageCount, boundSets, 0, NULL);
        const VkBuffer *buffers = vertexData.bytes;
        const VkDeviceSize *offsets = offsetData.bytes;
        const uint32_t *bindings = bindingData.bytes;
        for (uint32_t i = 0; i < vertexCount; i++) {
            ((PFN_vkCmdBindVertexBuffers)[vulkan deviceProcAddr:"vkCmdBindVertexBuffers"])(cb, bindings[i], 1, &buffers[i], &offsets[i]);
        }
        ((PFN_vkCmdSetViewport)[vulkan deviceProcAddr:"vkCmdSetViewport"])(cb, 0, 1, &state.viewport);
        ((PFN_vkCmdSetScissor)[vulkan deviceProcAddr:"vkCmdSetScissor"])(cb, 0, 1, &state.scissor);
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
    [_recording retainObject:buffer];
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
    [_recording retainObject:(VVMetalBuffer *)indirectBuffer];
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
    [_recording retainObject:indices];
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
    if (_commands.count > 0) {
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
    }
    depth.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    stencil.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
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
                }
                depth.storeOp = _depthAttachment.storeOp;
                stencil.storeOp = _stencilAttachment.storeOp;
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
    _ended = YES;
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
            if (![attachments[i] useInRecording:_recording write:YES]) {
                [self fail:@"attachment upload failed"];
                break;
            }
        }
    }
    if (!_failed && !vulkan.deviceLost) {
        const VkCommandBuffer cb = _recording.commandBuffer;
        const VkRenderingInfo info = {
            .sType = VK_STRUCTURE_TYPE_RENDERING_INFO,
            .renderArea = _renderArea,
            .layerCount = 1,
            .colorAttachmentCount = _colorCount,
            .pColorAttachments = _colorAttachments,
            .pDepthAttachment = _depthTexture != nil ? &_depthAttachment : NULL,
            .pStencilAttachment = _stencilTexture != nil ? &_stencilAttachment : NULL,
        };
        PFN_vkCmdBeginRendering beginRendering = (PFN_vkCmdBeginRendering)[vulkan deviceProcAddr:"vkCmdBeginRendering"];
        PFN_vkCmdEndRendering endRendering = (PFN_vkCmdEndRendering)[vulkan deviceProcAddr:"vkCmdEndRendering"];
        if (_barriers.count == 0) {
            beginRendering(cb, &info);
            for (VVRenderCommand command in _commands) {
                command(cb);
            }
            endRendering(cb);
        } else {
            [self replayWithBarriers:cb info:info begin:beginRendering end:endRendering];
        }
        [_recording barrierAfterCommand];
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

// 자원 사용 선언과 펜스·장벽: 기록 사이 장벽이 전역 메모리 장벽이라(VVMetalRecording) 할 일이 없다.
- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage
{
}

- (void)useResource:(id<MTLResource>)resource usage:(MTLResourceUsage)usage stages:(MTLRenderStages)stages
{
}

- (void)useResources:(const id<MTLResource> _Nonnull[_Nonnull])resources count:(NSUInteger)count usage:(MTLResourceUsage)usage
{
}

- (void)useResources:(const id<MTLResource> _Nonnull[_Nonnull])resources
               count:(NSUInteger)count
               usage:(MTLResourceUsage)usage
              stages:(MTLRenderStages)stages
{
}

- (void)useHeap:(id<MTLHeap>)heap
{
}

- (void)useHeap:(id<MTLHeap>)heap stages:(MTLRenderStages)stages
{
}

- (void)useHeaps:(const id<MTLHeap> _Nonnull[_Nonnull])heaps count:(NSUInteger)count
{
}

- (void)useHeaps:(const id<MTLHeap> _Nonnull[_Nonnull])heaps count:(NSUInteger)count stages:(MTLRenderStages)stages
{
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

- (void)drawIndexedPatches:(NSUInteger)numberOfPatchControlPoints patchStart:(NSUInteger)patchStart patchCount:(NSUInteger)patchCount patchIndexBuffer:(nullable id <MTLBuffer>)patchIndexBuffer patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset controlPointIndexBuffer:(id <MTLBuffer>)controlPointIndexBuffer controlPointIndexBufferOffset:(NSUInteger)controlPointIndexBufferOffset instanceCount:(NSUInteger)instanceCount baseInstance:(NSUInteger)baseInstance
{
    [self failUnsupported:"drawIndexedPatches:patchStart:patchCount:patchIndexBuffer:patchIndexBufferOffset:controlPointIndexBuffer:controlPointIndexBufferOffset:instanceCount:baseInstance:"];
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

- (void)drawPatches:(NSUInteger)numberOfPatchControlPoints patchIndexBuffer:(nullable id <MTLBuffer>)patchIndexBuffer patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset indirectBuffer:(id <MTLBuffer>)indirectBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    [self failUnsupported:"drawPatches:patchIndexBuffer:patchIndexBufferOffset:indirectBuffer:indirectBufferOffset:"];
}

- (void)drawPatches:(NSUInteger)numberOfPatchControlPoints patchStart:(NSUInteger)patchStart patchCount:(NSUInteger)patchCount patchIndexBuffer:(nullable id <MTLBuffer>)patchIndexBuffer patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset instanceCount:(NSUInteger)instanceCount baseInstance:(NSUInteger)baseInstance
{
    [self failUnsupported:"drawPatches:patchStart:patchCount:patchIndexBuffer:patchIndexBufferOffset:instanceCount:baseInstance:"];
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandbuffer indirectBuffer:(id<MTLBuffer>)indirectRangeBuffer indirectBufferOffset:(NSUInteger)indirectBufferOffset
{
    [self failUnsupported:"executeCommandsInBuffer:indirectBuffer:indirectBufferOffset:"];
}

- (void)executeCommandsInBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandBuffer withRange:(NSRange)executionRange
{
    [self failUnsupported:"executeCommandsInBuffer:withRange:"];
}

- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)sampleBuffer atSampleIndex:(NSUInteger)sampleIndex withBarrier:(BOOL)barrier
{
    [self failUnsupported:"sampleCountersInBuffer:atSampleIndex:withBarrier:"];
}

- (void)setColorAttachmentMap:(nullable MTLLogicalToPhysicalColorAttachmentMap *)mapping API_AVAILABLE(macos(26.0))
{
    if (mapping != nil) {
        [self failUnsupported:"setColorAttachmentMap:"];
    }
}

// 미룬 저장 방식(MTLStoreActionUnknown으로 시작한 패스): 패스는 늘 저장하므로 Store는 이미 지켜졌고 DontCare는 저장해도 맞다.
- (void)acceptDeferredStore:(MTLStoreAction)action command:(const char *)command
{
    if (action != MTLStoreActionStore && action != MTLStoreActionDontCare) {
        [self failUnsupported:command];
    }
}

- (void)setColorStoreAction:(MTLStoreAction)storeAction atIndex:(NSUInteger)colorAttachmentIndex
{
    [self acceptDeferredStore:storeAction command:"setColorStoreAction"];
}

- (void)setColorStoreActionOptions:(MTLStoreActionOptions)storeActionOptions atIndex:(NSUInteger)colorAttachmentIndex
{
    if (storeActionOptions != MTLStoreActionOptionNone) {
        [self failUnsupported:"setColorStoreActionOptions"];
    }
}

- (void)setDepthStoreAction:(MTLStoreAction)storeAction
{
    [self acceptDeferredStore:storeAction command:"setDepthStoreAction"];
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
    [self acceptDeferredStore:storeAction command:"setStencilStoreAction"];
}

- (void)setStencilStoreActionOptions:(MTLStoreActionOptions)storeActionOptions
{
    if (storeActionOptions != MTLStoreActionOptionNone) {
        [self failUnsupported:"setStencilStoreActionOptions"];
    }
}

- (void)setTessellationFactorBuffer:(nullable id <MTLBuffer>)buffer offset:(NSUInteger)offset instanceStride:(NSUInteger)instanceStride
{
    [self failUnsupported:"setTessellationFactorBuffer:offset:instanceStride:"];
}

- (void)setTessellationFactorScale:(float)scale
{
    [self failUnsupported:"setTessellationFactorScale:"];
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
