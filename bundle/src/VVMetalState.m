// MTLSamplerState·MTLDepthStencilState 구현 (WI-15.002, METAL-DESIGN §10).
//
// 샘플러는 MTLSamplerDescriptor를 VkSamplerCreateInfo로 옮긴다. 옮길 수 없는 조합은 조용히 바꾸지 않고 nil로 거절한다.
// 예외는 이방성 정도다. Metal도 장치 한계로 줄여 쓰므로 장치 한계(maxSamplerAnisotropy)로 줄인다.
#import "VVMetalState.h"

#import "VVMetalResourceHeap.h"

#import "VVMetalPolicy.h"

// 프로토콜 메서드는 Metal이 정한 서명을 그대로 따라야 한다.
#pragma clang diagnostic ignored "-Wunused-parameter"

// Metal 문서의 maxAnisotropy 범위(1~16)
static const NSUInteger kMaxMetalAnisotropy = 16;

static _Atomic long gLiveSamplers;

long VVMetalLiveSamplerCount(void)
{
    return gLiveSamplers;
}

static BOOL filterForMetal(MTLSamplerMinMagFilter filter, VkFilter *out)
{
    switch (filter) {
    case MTLSamplerMinMagFilterNearest:
        *out = VK_FILTER_NEAREST;
        return YES;
    case MTLSamplerMinMagFilterLinear:
        *out = VK_FILTER_LINEAR;
        return YES;
    }
    return NO;
}

// clampToZero는 투명 검정 경계색을 쓰는 clampToBorder와 같다. 한 샘플러의 경계색은 하나뿐이라서, clampToZero와
// clampToBorderColor(검정 투명 외)를 같이 쓰는 조합은 옮길 수 없다(*borderUse로 알린다).
typedef enum { VVBorderNone, VVBorderZero, VVBorderColor } VVBorderUse;

static BOOL addressModeForMetal(MTLSamplerAddressMode mode, BOOL mirrorClampSupported, VkSamplerAddressMode *out,
                                VVBorderUse *borderUse)
{
    switch (mode) {
    case MTLSamplerAddressModeClampToEdge:
        *out = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
        return YES;
    case MTLSamplerAddressModeMirrorClampToEdge:
        *out = VK_SAMPLER_ADDRESS_MODE_MIRROR_CLAMP_TO_EDGE;
        return mirrorClampSupported;
    case MTLSamplerAddressModeRepeat:
        *out = VK_SAMPLER_ADDRESS_MODE_REPEAT;
        return YES;
    case MTLSamplerAddressModeMirrorRepeat:
        *out = VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT;
        return YES;
    case MTLSamplerAddressModeClampToZero:
        *out = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_BORDER;
        if (*borderUse == VVBorderNone) {
            *borderUse = VVBorderZero;
        }
        return YES;
    case MTLSamplerAddressModeClampToBorderColor:
        *out = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_BORDER;
        *borderUse = VVBorderColor;
        return YES;
    }
    return NO;
}

static BOOL borderColorForMetal(MTLSamplerBorderColor color, VkBorderColor *out)
{
    switch (color) {
    case MTLSamplerBorderColorTransparentBlack:
        *out = VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK;
        return YES;
    case MTLSamplerBorderColorOpaqueBlack:
        *out = VK_BORDER_COLOR_FLOAT_OPAQUE_BLACK;
        return YES;
    case MTLSamplerBorderColorOpaqueWhite:
        *out = VK_BORDER_COLOR_FLOAT_OPAQUE_WHITE;
        return YES;
    }
    return NO;
}

static BOOL validCompareFunction(MTLCompareFunction function)
{
    return function >= MTLCompareFunctionNever && function <= MTLCompareFunctionAlways;
}

static BOOL validStencilOperation(MTLStencilOperation operation)
{
    return operation >= MTLStencilOperationKeep && operation <= MTLStencilOperationDecrementWrap;
}

// 옮길 수 없으면 이유 문자열, 옮겼으면 nil.
static NSString *fillSamplerInfo(MTLSamplerDescriptor *d, VVMetalVulkan *vulkan, VkSamplerCreateInfo *info)
{
    *info = (VkSamplerCreateInfo){.sType = VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
    if (!filterForMetal(d.minFilter, &info->minFilter) || !filterForMetal(d.magFilter, &info->magFilter)) {
        return [NSString stringWithFormat:@"filter min=%lu mag=%lu", (unsigned long)d.minFilter, (unsigned long)d.magFilter];
    }
    float lodMin = d.lodMinClamp, lodMax = d.lodMaxClamp;
    if (!(lodMin >= 0.0f) || !(lodMax >= lodMin)) {  // NaN도 거절한다
        return [NSString stringWithFormat:@"lod clamp %g..%g", lodMin, lodMax];
    }
    switch (d.mipFilter) {
    case MTLSamplerMipFilterNotMipmapped:
        // 밉맵을 쓰지 않으면 0단계만 읽는다(Vulkan 명세가 권하는 방법: NEAREST, maxLod 0.25).
        info->mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST;
        lodMin = 0.0f;
        lodMax = 0.25f;
        break;
    case MTLSamplerMipFilterNearest:
        info->mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST;
        break;
    case MTLSamplerMipFilterLinear:
        info->mipmapMode = VK_SAMPLER_MIPMAP_MODE_LINEAR;
        break;
    default:
        return [NSString stringWithFormat:@"mipFilter %lu", (unsigned long)d.mipFilter];
    }
    info->minLod = lodMin;
    info->maxLod = lodMax;

    VVBorderUse borderUse = VVBorderNone;
    const BOOL mirrorClamp = vulkan.supportsSamplerMirrorClampToEdge;
    if (!addressModeForMetal(d.sAddressMode, mirrorClamp, &info->addressModeU, &borderUse) ||
        !addressModeForMetal(d.tAddressMode, mirrorClamp, &info->addressModeV, &borderUse) ||
        !addressModeForMetal(d.rAddressMode, mirrorClamp, &info->addressModeW, &borderUse)) {
        return [NSString stringWithFormat:@"address mode s=%lu t=%lu r=%lu (mirrorClampToEdge %s)", (unsigned long)d.sAddressMode,
                                          (unsigned long)d.tAddressMode, (unsigned long)d.rAddressMode,
                                          mirrorClamp ? "supported" : "unsupported"];
    }
    info->borderColor = VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK;
    if (borderUse == VVBorderColor) {
        if (!borderColorForMetal(d.borderColor, &info->borderColor)) {
            return [NSString stringWithFormat:@"borderColor %lu", (unsigned long)d.borderColor];
        }
        const BOOL usesZero = d.sAddressMode == MTLSamplerAddressModeClampToZero ||
                              d.tAddressMode == MTLSamplerAddressModeClampToZero ||
                              d.rAddressMode == MTLSamplerAddressModeClampToZero;
        if (usesZero && info->borderColor != VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK) {
            return @"clampToZero with a non-transparent border color";
        }
    }

    const NSUInteger anisotropy = d.maxAnisotropy;
    if (anisotropy < 1 || anisotropy > kMaxMetalAnisotropy) {
        return [NSString stringWithFormat:@"maxAnisotropy %lu", (unsigned long)anisotropy];
    }
    if (anisotropy > 1 && vulkan.supportsSamplerAnisotropy) {
        info->anisotropyEnable = VK_TRUE;
        info->maxAnisotropy = MIN((float)anisotropy, vulkan.limits.maxSamplerAnisotropy);
    }

    const MTLCompareFunction compare = d.compareFunction;
    if (!validCompareFunction(compare)) {
        return [NSString stringWithFormat:@"compareFunction %lu", (unsigned long)compare];
    }
    if (compare != MTLCompareFunctionNever) {
        // Metal의 기본값 Never는 비교하지 않는 샘플러다. 열거 순서가 VkCompareOp와 같다.
        info->compareEnable = VK_TRUE;
        info->compareOp = (VkCompareOp)compare;
    }

    if (!d.normalizedCoordinates) {
        // Vulkan의 unnormalizedCoordinates 조건(명세 VkSamplerCreateInfo VUID-01072~01076)
        const BOOL clampOnly = info->addressModeU != VK_SAMPLER_ADDRESS_MODE_REPEAT &&
                               info->addressModeU != VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT &&
                               info->addressModeU != VK_SAMPLER_ADDRESS_MODE_MIRROR_CLAMP_TO_EDGE &&
                               info->addressModeV != VK_SAMPLER_ADDRESS_MODE_REPEAT &&
                               info->addressModeV != VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT &&
                               info->addressModeV != VK_SAMPLER_ADDRESS_MODE_MIRROR_CLAMP_TO_EDGE;
        if (info->minFilter != info->magFilter || d.mipFilter != MTLSamplerMipFilterNotMipmapped || !clampOnly ||
            info->anisotropyEnable || info->compareEnable) {
            return @"pixel coordinates with mipmaps, repeat, anisotropy, compare or different min/mag filters";
        }
        info->unnormalizedCoordinates = VK_TRUE;
        info->minLod = 0.0f;
        info->maxLod = 0.0f;
    }
    return nil;
}

@implementation VVMetalSamplerState {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    NSString *_label;
    VkSampler _sampler;
    uint32_t _heapSlot;  // argument buffer 배열의 번호, 0이면 넣지 않음(WI-30.010)
}

+ (instancetype)samplerWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan descriptor:(MTLSamplerDescriptor *)descriptor
{
    if (descriptor == nil) {
        os_log_error(VVMetalLog(), "sampler not created: nil descriptor");
        return nil;
    }
    if (vulkan.deviceLost) {
        os_log_error(VVMetalLog(), "sampler not created: device lost");
        return nil;
    }
    VkSamplerCreateInfo info;
    NSString *reason = fillSamplerInfo(descriptor, vulkan, &info);
    if (reason != nil) {
        os_log_error(VVMetalLog(), "sampler %{public}@ not created: %{public}@", descriptor.label ?: @"(nil)", reason);
        return nil;
    }
    PFN_vkCreateSampler create = (PFN_vkCreateSampler)[vulkan deviceProcAddr:"vkCreateSampler"];
    VkSampler sampler = VK_NULL_HANDLE;
    const VkResult result = create != NULL ? create(vulkan.device, &info, NULL, &sampler) : VK_ERROR_INITIALIZATION_FAILED;
    if (result != VK_SUCCESS) {
        // maxSamplerAllocationCount를 넘으면 여기서 실패한다
        os_log_error(VVMetalLog(), "sampler %{public}@ not created: vkCreateSampler %d", descriptor.label ?: @"(nil)", result);
        return nil;
    }
    VVMetalSamplerState *state = [[VVMetalSamplerState alloc] initWithDevice:device vulkan:vulkan sampler:sampler];
    state->_label = [descriptor.label copy];
    state->_usesPixelCoordinates = info.unnormalizedCoordinates != VK_FALSE;
    os_log_debug(VVMetalLog(), "sampler %{public}@ created: min=%d mag=%d mip=%d address=%d,%d,%d aniso=%g compare=%d pixel=%d",
                 state->_label ?: @"(nil)", info.minFilter, info.magFilter, info.mipmapMode, info.addressModeU, info.addressModeV,
                 info.addressModeW, info.anisotropyEnable ? info.maxAnisotropy : 1.0f, info.compareEnable ? info.compareOp : -1,
                 info.unnormalizedCoordinates);
    return state;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan sampler:(VkSampler)sampler
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _vulkan = vulkan;
    _sampler = sampler;
    gLiveSamplers++;
    return self;
}

// 샘플러를 쓰는 기록(뒤 WI의 렌더 인코더)이 이 객체를 완료까지 붙잡는다는 전제로, 해제될 때 바로 지운다.
- (void)dealloc
{
    gLiveSamplers--;
    if (_vulkan.deviceLost) {
        return;  // 장치 손실 뒤에는 Vulkan을 부르지 않는다(VVMetalVulkan.deviceLost)
    }
    if (_heapSlot != 0) {
        [_vulkan.resourceHeap removeSampler:_heapSlot];
    }
    PFN_vkDestroySampler destroy = (PFN_vkDestroySampler)[_vulkan deviceProcAddr:"vkDestroySampler"];
    if (destroy != NULL) {
        destroy(_vulkan.device, _sampler, NULL);
    }
}

- (VkSampler)sampler
{
    return _sampler;
}

- (NSString *)label
{
    return _label;
}

- (id<MTLDevice>)device
{
    return _device;
}

// argument buffer 자리에 넣는 번호(WI-30.010). 처음 물을 때 배열에 넣고 해제될 때 뺀다. 넣지 못하면 0(빈 자리).
- (MTLResourceID)gpuResourceID
{
    VVMetalResourceHeap *heap = _vulkan.resourceHeap;
    @synchronized(self) {
        if (_heapSlot == 0 && heap != nil) {
            const uint32_t slot = [heap addSampler:_sampler];
            _heapSlot = slot == VVMetalHeapNoSlot ? 0 : slot;
        }
        return (MTLResourceID){._impl = _heapSlot};
    }
}

// MTLSamplerStateSPI 필수 메서드(런타임 메타데이터, WI-15.002). 설명자에서 정하는 공개 속성이 없어 형식 지정 없음으로 둔다.
- (MTLPixelFormat)pixelFormat
{
    return MTLPixelFormatInvalid;
}

@end

static BOOL fillStencilFace(MTLStencilDescriptor *d, VVMetalStencilFace *face, BOOL *reads, BOOL *writes)
{
    if (d == nil) {
        // 면 설명자가 nil이면 그 면의 스텐실 시험을 하지 않는다(통과, 쓰지 않음).
        *face = (VVMetalStencilFace){.compareOp = VK_COMPARE_OP_ALWAYS, .readMask = 0xFFFFFFFFu};
        return YES;
    }
    if (!validCompareFunction(d.stencilCompareFunction) || !validStencilOperation(d.stencilFailureOperation) ||
        !validStencilOperation(d.depthFailureOperation) || !validStencilOperation(d.depthStencilPassOperation)) {
        return NO;
    }
    *face = (VVMetalStencilFace){
        .compareOp = (VkCompareOp)d.stencilCompareFunction,
        .failOp = (VkStencilOp)d.stencilFailureOperation,
        .depthFailOp = (VkStencilOp)d.depthFailureOperation,
        .passOp = (VkStencilOp)d.depthStencilPassOperation,
        .readMask = d.readMask,
        .writeMask = d.writeMask,
    };
    if (face->compareOp != VK_COMPARE_OP_ALWAYS) {
        *reads = YES;
    }
    if (face->writeMask != 0 &&
        (face->failOp != VK_STENCIL_OP_KEEP || face->depthFailOp != VK_STENCIL_OP_KEEP || face->passOp != VK_STENCIL_OP_KEEP)) {
        *writes = YES;
    }
    return YES;
}

@implementation VVMetalDepthStencilState {
    id<MTLDevice> _device;
    NSString *_label;
    BOOL _depthTestEnable;
    BOOL _depthWriteEnable;
    VkCompareOp _depthCompareOp;
    BOOL _readsStencil;
    BOOL _writesStencil;
    VVMetalStencilFace _front;
    VVMetalStencilFace _back;
}

+ (instancetype)depthStencilWithDevice:(id<MTLDevice>)device descriptor:(MTLDepthStencilDescriptor *)descriptor
{
    if (descriptor == nil) {
        os_log_error(VVMetalLog(), "depth-stencil state not created: nil descriptor");
        return nil;
    }
    if (!validCompareFunction(descriptor.depthCompareFunction)) {
        os_log_error(VVMetalLog(), "depth-stencil state %{public}@ not created: depthCompareFunction %lu",
                     descriptor.label ?: @"(nil)", (unsigned long)descriptor.depthCompareFunction);
        return nil;
    }
    VVMetalDepthStencilState *state = [[VVMetalDepthStencilState alloc] initWithDevice:device];
    BOOL reads = NO, writes = NO;
    if (!fillStencilFace(descriptor.frontFaceStencil, &state->_front, &reads, &writes) ||
        !fillStencilFace(descriptor.backFaceStencil, &state->_back, &reads, &writes)) {
        os_log_error(VVMetalLog(), "depth-stencil state %{public}@ not created: stencil operation out of range",
                     descriptor.label ?: @"(nil)");
        return nil;
    }
    state->_label = [descriptor.label copy];
    state->_depthCompareOp = (VkCompareOp)descriptor.depthCompareFunction;
    state->_depthWriteEnable = descriptor.depthWriteEnabled;
    // Vulkan은 깊이 시험을 꺼야 쓰기도 꺼진다. 비교가 Always여도 쓰기가 있으면 시험을 켠다.
    state->_depthTestEnable = state->_depthCompareOp != VK_COMPARE_OP_ALWAYS || state->_depthWriteEnable;
    state->_readsStencil = reads;
    state->_writesStencil = writes;
    os_log_debug(VVMetalLog(), "depth-stencil state %{public}@ created: depth compare=%d write=%d stencil read=%d write=%d",
                 state->_label ?: @"(nil)", state->_depthCompareOp, state->_depthWriteEnable, reads, writes);
    return state;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    return self;
}

- (NSString *)label
{
    return _label;
}

- (id<MTLDevice>)device
{
    return _device;
}

- (BOOL)depthTestEnable
{
    return _depthTestEnable;
}

- (BOOL)depthWriteEnable
{
    return _depthWriteEnable;
}

- (VkCompareOp)depthCompareOp
{
    return _depthCompareOp;
}

- (BOOL)stencilTestEnable
{
    return _readsStencil || _writesStencil;
}

- (VVMetalStencilFace)front
{
    return _front;
}

- (VVMetalStencilFace)back
{
    return _back;
}

// SDK 헤더의 MTLDepthStencilState에 있는 속성(간접 명령 버퍼용). 지원하지 않아(METAL-DESIGN §5.4) 이 객체를 구별하는 값만 준다.
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){._impl = (uint64_t)(uintptr_t)self};
}

// MTLDepthStencilStateSPI 필수 메서드(런타임 메타데이터, WI-15.002)
- (BOOL)readsDepth
{
    return _depthCompareOp != VK_COMPARE_OP_ALWAYS;
}

- (BOOL)writesDepth
{
    return _depthWriteEnable;
}

- (BOOL)readsStencil
{
    return _readsStencil;
}

- (BOOL)writesStencil
{
    return _writesStencil;
}

@end
