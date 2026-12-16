// MTLRenderPipelineState 구현 (WI-15.006, REQ-111).
//
// 정점 함수를 먼저 변환하고, 그 결과의 varying 이름 목록으로 조각 함수를 이어 변환한다(METAL-DESIGN §5.5). descriptor set은
// 단계별(set 0 정점, set 1 조각)이고 binding 배치는 변환 결과를 따른다(§5.6). 파이프라인은 Vulkan 1.3 동적 렌더링으로 만들고
// 렌더 인코더가 바꾸는 상태(뷰포트, 가위, 컬링, 감기, 토폴로지, 깊이·스텐실, 혼합 상수)는 동적 상태로 둔다.
#import "VVMetalRenderPipeline.h"

#import "VVMetalResourceHeap.h"
#import "VVMetalTrace.h"

#import <objc/message.h>
#include <os/lock.h>

#import "VVMetalConversionGuard.h"
#import "VVMetalFailureDump.h"
#import "VVMetalPolicy.h"
#import "VVMetalReflection.h"
#import "VVMetalState.h"
#import "VVMetalTextureFormat.h"

// 프로토콜 메서드는 Metal이 정한 서명을 그대로 따라야 한다.
#pragma clang diagnostic ignored "-Wunused-parameter"

static NSString *const kBitcodeSelectorName = @"bitcodeData";
// SPIR-V OpCapability(17)와 장치 기능이 필요한 값(SPIR-V 사양 §3.31)
static const uint32_t kSpirvOpCapability = 17;
static const size_t kSpirvHeaderWords = 5;

static _Atomic long gLiveRenderPipelines;

long VVMetalLiveRenderPipelineCount(void)
{
    return gLiveRenderPipelines;
}


static NSError *pipelineError(MTLLibraryError code, NSString *message)
{
    return [NSError errorWithDomain:MTLLibraryErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

static MTLLibraryError libraryErrorForStatus(vvair2spv_status status)
{
    switch (status) {
    case VVAIR2SPV_UNSUPPORTED:
    case VVAIR2SPV_NOT_IMPLEMENTED:
        return MTLLibraryErrorUnsupported;
    case VVAIR2SPV_INVALID_ARGUMENT:
    case VVAIR2SPV_INVALID_INPUT:
        return MTLLibraryErrorCompileFailure;
    case VVAIR2SPV_OK:
    case VVAIR2SPV_INTERNAL:
        break;
    }
    return MTLLibraryErrorInternal;
}

static NSData *functionBitcode(id<MTLFunction> function)
{
    const SEL selector = NSSelectorFromString(kBitcodeSelectorName);
    if (![(id)function respondsToSelector:selector]) {
        return nil;
    }
    id data = ((id (*)(id, SEL))objc_msgSend)((id)function, selector);
    return [data isKindOfClass:[NSData class]] ? data : nil;
}

// SPIR-V가 쓰는 기능 가운데 장치가 켜지 않은 것의 이름. 모두 있으면 nil.
static NSString *missingCapability(const uint32_t *words, size_t count, VVMetalVulkan *vulkan)
{
    const VVMetalVulkanFeatures f = vulkan.features;
    for (size_t i = kSpirvHeaderWords; i < count;) {
        const uint32_t length = words[i] >> 16, opcode = words[i] & 0xFFFFu;
        if (length == 0 || i + length > count) {
            break;
        }
        if (opcode == kSpirvOpCapability && length >= 2) {
            const uint32_t capability = words[i + 1];
            const struct {
                uint32_t capability;
                BOOL supported;
                const char *name;
            } needs[] = {
                {11, vulkan.supportsShaderInt64, "shaderInt64"},
                {9, f.shaderFloat16, "shaderFloat16"},
                {22, f.shaderInt16, "shaderInt16"},
                {39, f.shaderInt8, "shaderInt8"},
                {10, NO, "shaderFloat64"},
                {5379, f.demoteToHelperInvocation, "shaderDemoteToHelperInvocation"},
                {55, f.storageImageReadWithoutFormat, "shaderStorageImageReadWithoutFormat"},
                {56, f.storageImageWriteWithoutFormat, "shaderStorageImageWriteWithoutFormat"},
                {42, f.shaderResourceMinLod, "shaderResourceMinLod"},
                {35, f.sampleRateShading, "sampleRateShading"},
                {34, f.imageCubeArray, "imageCubeArray"},
                {5301, f.argumentBuffers, "argument buffers (shaderNonUniform)"},
                {5302, f.argumentBuffers, "argument buffers (runtimeDescriptorArray)"},
                {5347, f.argumentBuffers, "argument buffers (bufferDeviceAddress)"},
                {45, f.imageCubeArray, "imageCubeArray (sampled)"},
                {4427, f.shaderDrawParameters, "shaderDrawParameters"},
                {3, f.tessellation, "tessellationShader"},
                {69, f.shaderOutputLayer, "shaderOutputLayer"},
                {70, f.shaderOutputViewportIndex, "shaderOutputViewportIndex"},
            };
            for (size_t n = 0; n < sizeof needs / sizeof needs[0]; n++) {
                if (needs[n].capability == capability && !needs[n].supported) {
                    return @(needs[n].name);
                }
            }
        }
        i += length;
    }
    return nil;
}

static BOOL vertexFormat(MTLVertexFormat format, VkFormat *out)
{
    const struct {
        MTLVertexFormat metal;
        VkFormat vulkan;
    } table[] = {
        {MTLVertexFormatFloat, VK_FORMAT_R32_SFLOAT},
        {MTLVertexFormatFloat2, VK_FORMAT_R32G32_SFLOAT},
        {MTLVertexFormatFloat3, VK_FORMAT_R32G32B32_SFLOAT},
        {MTLVertexFormatFloat4, VK_FORMAT_R32G32B32A32_SFLOAT},
        {MTLVertexFormatHalf, VK_FORMAT_R16_SFLOAT},
        {MTLVertexFormatHalf2, VK_FORMAT_R16G16_SFLOAT},
        {MTLVertexFormatHalf4, VK_FORMAT_R16G16B16A16_SFLOAT},
        {MTLVertexFormatInt, VK_FORMAT_R32_SINT},
        {MTLVertexFormatInt2, VK_FORMAT_R32G32_SINT},
        {MTLVertexFormatInt3, VK_FORMAT_R32G32B32_SINT},
        {MTLVertexFormatInt4, VK_FORMAT_R32G32B32A32_SINT},
        {MTLVertexFormatUInt, VK_FORMAT_R32_UINT},
        {MTLVertexFormatUInt2, VK_FORMAT_R32G32_UINT},
        {MTLVertexFormatUInt3, VK_FORMAT_R32G32B32_UINT},
        {MTLVertexFormatUInt4, VK_FORMAT_R32G32B32A32_UINT},
        {MTLVertexFormatUChar4Normalized, VK_FORMAT_R8G8B8A8_UNORM},
        {MTLVertexFormatUChar4Normalized_BGRA, VK_FORMAT_B8G8R8A8_UNORM},
        {MTLVertexFormatChar4Normalized, VK_FORMAT_R8G8B8A8_SNORM},
        {MTLVertexFormatUChar4, VK_FORMAT_R8G8B8A8_UINT},
        {MTLVertexFormatUChar2Normalized, VK_FORMAT_R8G8_UNORM},
        {MTLVertexFormatUShort2, VK_FORMAT_R16G16_UINT},
        {MTLVertexFormatUShort2Normalized, VK_FORMAT_R16G16_UNORM},
        {MTLVertexFormatShort2Normalized, VK_FORMAT_R16G16_SNORM},
        {MTLVertexFormatUShort4Normalized, VK_FORMAT_R16G16B16A16_UNORM},
        {MTLVertexFormatUInt1010102Normalized, VK_FORMAT_A2B10G10R10_UNORM_PACK32},
    };
    for (size_t i = 0; i < sizeof table / sizeof table[0]; i++) {
        if (table[i].metal == format) {
            *out = table[i].vulkan;
            return YES;
        }
    }
    return NO;
}

// MTLBlendFactor → VkBlendFactor(이름이 같은 것끼리, 번호 순서는 다르다)
static BOOL blendFactor(MTLBlendFactor factor, VkBlendFactor *out)
{
    const VkBlendFactor table[] = {
        VK_BLEND_FACTOR_ZERO,                     // zero
        VK_BLEND_FACTOR_ONE,                      // one
        VK_BLEND_FACTOR_SRC_COLOR,                // sourceColor
        VK_BLEND_FACTOR_ONE_MINUS_SRC_COLOR,      // oneMinusSourceColor
        VK_BLEND_FACTOR_SRC_ALPHA,                // sourceAlpha
        VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA,      // oneMinusSourceAlpha
        VK_BLEND_FACTOR_DST_COLOR,                // destinationColor
        VK_BLEND_FACTOR_ONE_MINUS_DST_COLOR,      // oneMinusDestinationColor
        VK_BLEND_FACTOR_DST_ALPHA,                // destinationAlpha
        VK_BLEND_FACTOR_ONE_MINUS_DST_ALPHA,      // oneMinusDestinationAlpha
        VK_BLEND_FACTOR_SRC_ALPHA_SATURATE,       // sourceAlphaSaturated
        VK_BLEND_FACTOR_CONSTANT_COLOR,           // blendColor
        VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_COLOR, // oneMinusBlendColor
        VK_BLEND_FACTOR_CONSTANT_ALPHA,           // blendAlpha
        VK_BLEND_FACTOR_ONE_MINUS_CONSTANT_ALPHA, // oneMinusBlendAlpha
        VK_BLEND_FACTOR_SRC1_COLOR,               // source1Color
        VK_BLEND_FACTOR_ONE_MINUS_SRC1_COLOR,     // oneMinusSource1Color
        VK_BLEND_FACTOR_SRC1_ALPHA,               // source1Alpha
        VK_BLEND_FACTOR_ONE_MINUS_SRC1_ALPHA,     // oneMinusSource1Alpha
    };
    if ((NSUInteger)factor >= sizeof table / sizeof table[0]) {
        return NO;
    }
    *out = table[factor];
    return YES;
}

static VkPrimitiveTopology topologyForClass(MTLPrimitiveTopologyClass topologyClass)
{
    switch (topologyClass) {
    case MTLPrimitiveTopologyClassPoint:
        return VK_PRIMITIVE_TOPOLOGY_POINT_LIST;
    case MTLPrimitiveTopologyClassLine:
        return VK_PRIMITIVE_TOPOLOGY_LINE_LIST;
    case MTLPrimitiveTopologyClassTriangle:
    case MTLPrimitiveTopologyClassUnspecified:
        break;
    }
    return VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;
}

// _variants 색인: 묶음(점 0, 선 1, 삼각형 2) + 선으로 채우기 3 + 깊이 clamp 6
enum { kVariantCount = 12 };
static int variantIndex(VkPrimitiveTopology topologyClass, VVMetalRasterMode raster)
{
    const int topology = topologyClass == VK_PRIMITIVE_TOPOLOGY_POINT_LIST ? 0 : topologyClass == VK_PRIMITIVE_TOPOLOGY_LINE_LIST ? 1 : 2;
    return topology + (raster.lines ? 3 : 0) + (raster.depthClamp ? 6 : 0);
}

// 테셀레이션 통과 정점 셰이더의 입력 형식(정점 형식의 숫자 종류와 같아야 함, WI-32.006)
static vvair2spv_tess_scalar tessScalarFor(MTLVertexFormat format)
{
    switch (format) {
    case MTLVertexFormatUChar: case MTLVertexFormatUChar2: case MTLVertexFormatUChar3: case MTLVertexFormatUChar4:
    case MTLVertexFormatUShort: case MTLVertexFormatUShort2: case MTLVertexFormatUShort3: case MTLVertexFormatUShort4:
    case MTLVertexFormatUInt: case MTLVertexFormatUInt2: case MTLVertexFormatUInt3: case MTLVertexFormatUInt4:
        return VVAIR2SPV_TESS_UINT;
    case MTLVertexFormatChar: case MTLVertexFormatChar2: case MTLVertexFormatChar3: case MTLVertexFormatChar4:
    case MTLVertexFormatShort: case MTLVertexFormatShort2: case MTLVertexFormatShort3: case MTLVertexFormatShort4:
    case MTLVertexFormatInt: case MTLVertexFormatInt2: case MTLVertexFormatInt3: case MTLVertexFormatInt4:
        return VVAIR2SPV_TESS_INT;
    default:
        return VVAIR2SPV_TESS_FLOAT;
    }
}

// 패치 속성은 제어 셰이더가 버퍼에서 32비트 값으로 읽는다. 32비트 형식만 받는다(값의 수, 아니면 0).
static uint32_t patchComponents(MTLVertexFormat format)
{
    switch (format) {
    case MTLVertexFormatFloat: case MTLVertexFormatInt: case MTLVertexFormatUInt: return 1;
    case MTLVertexFormatFloat2: case MTLVertexFormatInt2: case MTLVertexFormatUInt2: return 2;
    case MTLVertexFormatFloat3: case MTLVertexFormatInt3: case MTLVertexFormatUInt3: return 3;
    case MTLVertexFormatFloat4: case MTLVertexFormatInt4: case MTLVertexFormatUInt4: return 4;
    default: return 0;
    }
}

#ifdef VV_DEBUG
// 렌더 상태 기록(WI-21.001): 같은 파이프라인 상태면 같은 문자열이 되게 공개 서술자 값만 쓴다.
static NSString *traceNameOf(MTLRenderPipelineDescriptor *d)
{
    NSMutableString *s = [NSMutableString stringWithFormat:@"render %@/%@", d.vertexFunction.name ?: @"-", d.fragmentFunction.name ?: @"-"];
    for (NSUInteger i = 0; i < 8; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[i];
        if (c.pixelFormat == MTLPixelFormatInvalid) {
            continue;
        }
        [s appendFormat:@" c%lu=%lu mask=%lx", (unsigned long)i, (unsigned long)c.pixelFormat, (unsigned long)c.writeMask];
        if (c.blendingEnabled) {
            [s appendFormat:@" blend=%lu,%lu,%lu/%lu,%lu,%lu", (unsigned long)c.sourceRGBBlendFactor,
                            (unsigned long)c.destinationRGBBlendFactor, (unsigned long)c.rgbBlendOperation,
                            (unsigned long)c.sourceAlphaBlendFactor, (unsigned long)c.destinationAlphaBlendFactor,
                            (unsigned long)c.alphaBlendOperation];
        } else {
            [s appendString:@" blend=off"];
        }
    }
    [s appendFormat:@" depth=%lu stencil=%lu a2c=%d a2one=%d raster=%d", (unsigned long)d.depthAttachmentPixelFormat,
                    (unsigned long)d.stencilAttachmentPixelFormat, d.alphaToCoverageEnabled, d.alphaToOneEnabled, d.rasterizationEnabled];
    return s;
}
#endif

@implementation VVMetalRenderPipeline {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    NSString *_label;
    NSArray *_reflected[VVMetalStageCount];  // 단계별 인자 정보(WI-29.010)
    VkShaderModule _shaders[VVMetalStageCount];
    VkDescriptorSetLayout _setLayouts[VVMetalStageCount];
    VkPipelineLayout _pipelineLayout;
    VkPipeline _pipeline;
    NSMutableData *_bindings[VVMetalStageCount];  // VVMetalShaderBinding 배열
    NSMutableArray<VVMetalSamplerState *> *_immutableSamplers;
    uint32_t _sampleCount;
    BOOL _usesResourceHeap;
    BOOL _alphaToOne;
    VkPrimitiveTopology _topologyClass;
    BOOL _topologyClassSpecified;
#ifdef VV_DEBUG
    NSString *_traceName;
#endif
    // 묶음을 지정하지 않은 파이프라인의 변형(점·선·삼각형, 색인 = VkPrimitiveTopology 묶음 0·1·3을 0·1·2로). 만든 뒤에도
    // 변형을 만들 수 있게 생성 상태를 남긴다(WI-19.002).
    VkPipeline _variants[kVariantCount];  // 래스터 설정의 변형도 여기에 둔다(WI-30.006)
    os_unfair_lock _variantLock;
    VkVertexInputAttributeDescription _attributes[32];
    VkVertexInputBindingDescription _inputBindings[VVMetalMaxVertexBuffers];
    uint32_t _attributeCount;
    uint32_t _bindingCount;
    VkPipelineColorBlendAttachmentState _blends[VVMetalMaxColorAttachments];
    BOOL _hasFragment;
    BOOL _rasterizerDiscard;
    BOOL _alphaToCoverage;
    uint32_t _vertexBufferMask;
    uint32_t _colorAttachmentCount;
    VkFormat _colorFormats[VVMetalMaxColorAttachments];
    VkFormat _depthFormat;
    VkFormat _stencilFormat;
    BOOL _counted;
    // 테셀레이션(WI-32.006, METAL-DESIGN §5.12): 정점 함수가 테셀레이션 뒤 함수면 패치 종류(MTLPatchType)가 0이 아니다.
    // 정점 단계는 통과 정점 셰이더 → 통과 제어 셰이더 → 변환한 TES가 된다.
    uint32_t _patchType;
    MTLTessellationPartitionMode _tessPartition;
    MTLWinding _tessWinding;
    MTLTessellationFactorStepFunction _tessStep;
    float _maxTessFactor;
    VkShaderModule _tessShaders[2];  // 통과 정점, 통과 제어
    // stage_in 제어점·패치 속성(2단계): 제어점이 있으면 Vulkan 패치 정점 수 = 함수의 제어점 수, 없으면 1
    uint32_t _patchControlPoints;
    uint32_t _verticesPerPatch;
    uint32_t _patchBufferMask;  // 패치 속성을 담은 버퍼 번호(제어 셰이더가 set 0 binding n으로 읽음)
    MTLVertexDescriptor *_vertexDescriptor;
    NSMutableData *_tessAttributes;  // vvair2spv_tess_attribute 배열
    MTLTessellationControlPointIndexType _controlPointIndexType;
}

+ (instancetype)pipelineWithDevice:(id<MTLDevice>)device
                            vulkan:(VVMetalVulkan *)vulkan
                        descriptor:(MTLRenderPipelineDescriptor *)descriptor
                             error:(NSError **)error
{
    VVMetalRenderPipeline *pipeline = [[VVMetalRenderPipeline alloc] initWithDevice:device vulkan:vulkan];
    NSError *failure = [pipeline buildFromDescriptor:descriptor];
    if (failure != nil) {
        os_log_error(VVMetalLog(), "render pipeline %{public}@/%{public}@ not created: %{public}@",
                     descriptor.vertexFunction.name ?: @"(nil)", descriptor.fragmentFunction.name ?: @"(none)",
                     failure.localizedDescription);
        if (error != NULL) {
            *error = failure;
        }
        return nil;  // dealloc이 만든 데까지 해제한다
    }
    pipeline->_label = [descriptor.label copy];
#ifdef VV_DEBUG
    pipeline->_traceName = traceNameOf(descriptor);
#endif
    os_log_debug(VVMetalLog(), "render pipeline %{public}@/%{public}@ created: colors=%u depth=%d stencil=%d vertexBuffers=0x%x",
                 descriptor.vertexFunction.name, descriptor.fragmentFunction.name ?: @"(none)", pipeline->_colorAttachmentCount,
                 pipeline->_depthFormat, pipeline->_stencilFormat, pipeline->_vertexBufferMask);
    if (error != NULL) {
        *error = nil;
    }
    return pipeline;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _vulkan = vulkan;
    _immutableSamplers = [NSMutableArray array];
    for (int s = 0; s < VVMetalStageCount; s++) {
        _bindings[s] = [NSMutableData data];
    }
    gLiveRenderPipelines++;
    _counted = YES;
    return self;
}

// 함수 하나를 변환해 셰이더 모듈과 binding 목록을 만든다. link가 있으면 조각 입력을 그 varying 목록으로 잇는다.
- (NSError *)convertFunction:(id<MTLFunction>)function
                       stage:(int)stage
                        link:(nullable NSArray<NSString *> *)link
                    varyings:(NSArray<NSString *> **)varyingsOut
             vertexInputMask:(uint32_t *)vertexInputMask
{
    const MTLFunctionType expected = stage == VVMetalStageVertex ? MTLFunctionTypeVertex : MTLFunctionTypeFragment;
    if (![(id)function conformsToProtocol:@protocol(MTLFunction)] || function.device != _device || function.functionType != expected) {
        return pipelineError(MTLLibraryErrorCompileFailure, [NSString stringWithFormat:@"%@ function %@ is not a %s function of this device",
                                                                                       stage == 0 ? @"vertex" : @"fragment", function.name,
                                                                                       stage == 0 ? "vertex" : "fragment"]);
    }
    NSData *bitcode = functionBitcode(function);
    if (bitcode.length == 0) {
        return pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"function %@ has no AIR bitcode", function.name]);
    }
    const char *names[link.count > 0 ? link.count : 1];
    for (NSUInteger i = 0; i < link.count; i++) {
        names[i] = link[i].UTF8String;
    }
    const vvair2spv_options options = {.link_varyings = link != nil ? 1 : 0,
                                       .varyings = names,
                                       .varying_count = link.count,
                                       .tessellation_partition = (uint32_t)_tessPartition,
                                       .tessellation_winding = (uint32_t)_tessWinding};
    vvair2spv_result converted;
    VVMetalConversionGuard *guard = [VVMetalConversionGuard guardForConversionOf:function.name];
#ifdef VV_DEBUG
    VVMetalConversionGuardTestHook();
#endif
    const vvair2spv_status status = vvair2spv_convert_function(bitcode.bytes, bitcode.length, function.name.UTF8String, &options, &converted);
    [guard stop];
    if (status != VVAIR2SPV_OK) {
        NSString *message = [NSString stringWithFormat:@"cannot convert function %@ (status %d): %s", function.name, (int)status,
                                                       converted.error != NULL ? converted.error : "no reason"];
        VVMetalDumpFailedFunction(function.name, bitcode, message);
        vvair2spv_result_free(&converted);
        return pipelineError(libraryErrorForStatus(status), message);
    }
#ifdef VV_DEBUG
    // 조사용(WI-21.002): VVMETAL_DUMP_FUNCTIONS의 글자열이 이름에 있으면 변환에 성공한 함수도 비트코드를 남긴다
    // (실패 진단과 같은 곳·같은 켬 조건, VVMetalFailureDump.h). WindowServer처럼 환경 변수를 줄 수 없는 프로세스는
    // 문 파일의 첫 줄을 쓴다(WI-26.001).
    NSString *dumpNames = VVMetalTraceRequestedNames();
    if (dumpNames != nil && [function.name containsString:dumpNames]) {
        VVMetalDumpFailedFunction(function.name, bitcode, @"converted; dumped on request (VVMETAL_DUMP_FUNCTIONS)");
    }
#endif
    _usesResourceHeap = _usesResourceHeap || converted.uses_resource_heap != 0;
    NSError *failure = nil;
    NSString *missing = missingCapability(converted.words, converted.word_count, _vulkan);
    if (missing != nil) {
        failure = pipelineError(MTLLibraryErrorUnsupported,
                                [NSString stringWithFormat:@"function %@ needs the Vulkan feature %@", function.name, missing]);
    }
    if (failure == nil) {
        const VkShaderModuleCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
            .codeSize = converted.word_count * sizeof(uint32_t),
            .pCode = converted.words,
        };
        const VkResult result =
            ((PFN_vkCreateShaderModule)[_vulkan deviceProcAddr:"vkCreateShaderModule"])(_vulkan.device, &info, NULL, &_shaders[stage]);
        if (result != VK_SUCCESS) {
            failure = pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreateShaderModule %d", result]);
        }
    }
    if (failure == nil) {
        NSMutableArray<NSString *> *varyings = [NSMutableArray array];
        for (size_t i = 0; i < converted.varying_count; i++) {
            [varyings addObject:@(converted.varyings[i])];
        }
        *varyingsOut = varyings;
        *vertexInputMask = converted.vertex_input_mask;
        _reflected[stage] = VVMetalBindingsFromResult(&converted);
        if (stage == VVMetalStageVertex) {
            _patchType = converted.patch_type;  // set layout이 테셀레이션 단계를 알아야 한다
            _patchControlPoints = converted.patch_control_points;
            if (_patchType != 0) {
                failure = [self collectTessAttributes:converted.vertex_input_mask patchMask:converted.patch_input_mask];
            }
        }
        if (failure == nil) {
            failure = [self createSetLayoutForStage:stage bindings:converted.bindings count:converted.binding_count];
        }
    }
    vvair2spv_result_free(&converted);
    return failure;
}

// 셰이더 안 constexpr sampler의 값을 풀어 VkSampler를 만든다(VVMetalSamplerState와 같은 옮김).
VVMetalSamplerState *VVMetalConstantSampler(id<MTLDevice> device, VVMetalVulkan *vulkan, const vvair2spv_binding *binding,
                                            NSString **reason)
{
    vvair2spv_sampler_desc d;
    if (vvair2spv_decode_constant_sampler(binding->sampler_state, &d) != VVAIR2SPV_OK) {
        *reason = [NSString stringWithFormat:@"constexpr sampler value 0x%llx is not understood", binding->sampler_state[0]];
        return nil;
    }
    MTLSamplerDescriptor *descriptor = [MTLSamplerDescriptor new];
    descriptor.minFilter = (MTLSamplerMinMagFilter)d.min_filter;
    descriptor.magFilter = (MTLSamplerMinMagFilter)d.mag_filter;
    descriptor.mipFilter = (MTLSamplerMipFilter)d.mip_filter;
    descriptor.sAddressMode = (MTLSamplerAddressMode)d.address[0];
    descriptor.tAddressMode = (MTLSamplerAddressMode)d.address[1];
    descriptor.rAddressMode = (MTLSamplerAddressMode)d.address[2];
    descriptor.normalizedCoordinates = d.normalized_coordinates != 0;
    descriptor.maxAnisotropy = d.max_anisotropy;
    descriptor.compareFunction = d.compare_enabled ? (MTLCompareFunction)d.compare_function : MTLCompareFunctionNever;
    descriptor.lodMinClamp = d.lod_min_clamp;
    descriptor.lodMaxClamp = d.lod_max_clamp;
    descriptor.borderColor = (MTLSamplerBorderColor)d.border_color;
    VVMetalSamplerState *sampler = [VVMetalSamplerState samplerWithDevice:device vulkan:vulkan descriptor:descriptor];
    if (sampler == nil) {
        *reason = @"constexpr sampler cannot be created on the Vulkan device";
    }
    return sampler;
}

- (VVMetalSamplerState *)immutableSamplerFor:(const vvair2spv_binding *)binding error:(NSError **)error
{
    NSString *reason = nil;
    VVMetalSamplerState *sampler = VVMetalConstantSampler(_device, _vulkan, binding, &reason);
    if (sampler == nil) {
        *error = pipelineError(MTLLibraryErrorUnsupported, reason);
    }
    return sampler;
}

// stage_in 속성을 정점 서술자에서 찾아 통과 셰이더의 속성 목록을 만든다(WI-32.006 2단계). 제어점 속성은 정점 입력(속성마다
// 숫자 종류), 패치 속성(stepFunction PerPatch)은 제어 셰이더가 버퍼에서 읽는다.
- (NSError *)collectTessAttributes:(uint32_t)controlMask patchMask:(uint32_t)patchMask
{
    _tessAttributes = [NSMutableData data];
    _verticesPerPatch = controlMask != 0 ? _patchControlPoints : 1;
    MTLVertexDescriptor *vd = _vertexDescriptor;
    for (uint32_t location = 0; location < 31; location++) {
        const uint32_t bit = 1u << location;
        if (((controlMask | patchMask) & bit) == 0) {
            continue;
        }
        MTLVertexAttributeDescriptor *attribute = vd.attributes[location];
        if (vd == nil || attribute.format == MTLVertexFormatInvalid) {
            return pipelineError(MTLLibraryErrorCompileFailure,
                                 [NSString stringWithFormat:@"stage_in attribute %u is used but not described", location]);
        }
        vvair2spv_tess_attribute a = {.location = location, .scalar = tessScalarFor(attribute.format)};
        if ((patchMask & bit) != 0) {
            MTLVertexBufferLayoutDescriptor *layout = vd.layouts[attribute.bufferIndex];
            a.per_patch = 1;
            a.components = patchComponents(attribute.format);
            a.buffer_index = (uint32_t)attribute.bufferIndex;
            a.offset = (uint32_t)attribute.offset;
            a.stride = (uint32_t)layout.stride;
            if (a.components == 0 || layout.stepFunction != MTLVertexStepFunctionPerPatch || attribute.bufferIndex >= VVAIR2SPV_TESS_FACTOR_BINDING ||
                (attribute.offset % 4) != 0 || (layout.stride % 4) != 0) {
                return pipelineError(MTLLibraryErrorUnsupported,
                                     [NSString stringWithFormat:@"per-patch attribute %u (format %lu): only 32-bit formats, step function "
                                                                @"perPatch and 4-byte aligned offsets are supported",
                                                                location, (unsigned long)attribute.format]);
            }
            _patchBufferMask |= 1u << attribute.bufferIndex;
        }
        [_tessAttributes appendBytes:&a length:sizeof a];
    }
    return nil;
}

- (NSError *)createSetLayoutForStage:(int)stage bindings:(const vvair2spv_binding *)bindings count:(size_t)count
{
    VkDescriptorSetLayoutBinding layout[count + 32];
    VkSampler immutable[count > 0 ? count : 1];
    const BOOL tessellated = stage == VVMetalStageVertex && _patchType != 0;
    const VkShaderStageFlags stageFlag = stage == VVMetalStageFragment ? VK_SHADER_STAGE_FRAGMENT_BIT
                                         : tessellated                ? VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT
                                                                      : VK_SHADER_STAGE_VERTEX_BIT;
    for (size_t i = 0; i < count; i++) {
        const VkDescriptorType type = VVMetalDescriptorType(&bindings[i]);
        layout[i] = (VkDescriptorSetLayoutBinding){
            .binding = bindings[i].binding, .descriptorType = type, .descriptorCount = 1, .stageFlags = stageFlag};
        if (bindings[i].kind == VVAIR2SPV_BINDING_CONSTANT_SAMPLER) {
            NSError *error = nil;
            VVMetalSamplerState *sampler = [self immutableSamplerFor:&bindings[i] error:&error];
            if (sampler == nil) {
                return error;
            }
            [_immutableSamplers addObject:sampler];
            immutable[i] = sampler.sampler;
            layout[i].pImmutableSamplers = &immutable[i];
        } else {
            const VVMetalShaderBinding record = VVMetalShaderBindingOf(&bindings[i]);
            [_bindings[stage] appendBytes:&record length:sizeof record];
        }
    }
    uint32_t total = (uint32_t)count;
    if (tessellated) {
        // 통과 제어 셰이더가 읽는 계수 버퍼(인코더의 setTessellationFactorBuffer)와 패치 속성 버퍼. TES도 같은 버퍼 번호를
        // [[buffer(n)]]로 쓰면 그 binding에 제어 단계를 더한다.
        layout[total++] = (VkDescriptorSetLayoutBinding){.binding = VVAIR2SPV_TESS_FACTOR_BINDING,
                                                         .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                                                         .descriptorCount = 1,
                                                         .stageFlags = VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT};
        for (uint32_t b = 0; b < 31; b++) {
            if ((_patchBufferMask & (1u << b)) == 0) {
                continue;
            }
            BOOL shared = NO;
            for (size_t i = 0; i < count; i++) {
                if (layout[i].binding == b && layout[i].descriptorType == VK_DESCRIPTOR_TYPE_STORAGE_BUFFER) {
                    layout[i].stageFlags |= VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT;
                    shared = YES;
                }
            }
            if (!shared) {
                layout[total++] = (VkDescriptorSetLayoutBinding){.binding = b,
                                                                 .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                                                                 .descriptorCount = 1,
                                                                 .stageFlags = VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT};
            }
        }
    }
    const VkDescriptorSetLayoutCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = total,
        .pBindings = layout,
    };
    const VkResult result = ((PFN_vkCreateDescriptorSetLayout)[_vulkan deviceProcAddr:"vkCreateDescriptorSetLayout"])(
        _vulkan.device, &info, NULL, &_setLayouts[stage]);
    return result == VK_SUCCESS ? nil
                                : pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreateDescriptorSetLayout %d", result]);
}

- (NSError *)buildFromDescriptor:(MTLRenderPipelineDescriptor *)d
{
    if (!_vulkan.features.rendering) {
        return pipelineError(MTLLibraryErrorUnsupported, @"the Vulkan device has no dynamic rendering (Vulkan 1.3) or graphics queue");
    }
    if (_vulkan.deviceLost) {
        return pipelineError(MTLLibraryErrorInternal, @"the Vulkan device was lost");
    }
    if (d == nil || d.vertexFunction == nil) {
        return pipelineError(MTLLibraryErrorCompileFailure, @"render pipeline without a vertex function");
    }
    const NSUInteger samples = MAX(d.rasterSampleCount, (NSUInteger)1);
    if ((samples & (samples - 1)) != 0 || samples > 64 || (samples > 1 && (_vulkan.features.sampleCounts & samples) == 0)) {
        return pipelineError(MTLLibraryErrorUnsupported, [NSString stringWithFormat:@"raster sample count %lu", (unsigned long)samples]);
    }
    _sampleCount = (uint32_t)samples;
    if (d.alphaToOneEnabled && !_vulkan.features.alphaToOne) {
        return pipelineError(MTLLibraryErrorUnsupported, @"alpha to one");
    }
    _alphaToOne = d.alphaToOneEnabled;
    _tessPartition = d.tessellationPartitionMode;
    _tessWinding = d.tessellationOutputWindingOrder;
    _tessStep = d.tessellationFactorStepFunction;
    _maxTessFactor = (float)d.maxTessellationFactor;
    _vertexDescriptor = d.vertexDescriptor;
    _controlPointIndexType = d.tessellationControlPointIndexType;
    // 1. 정점 → 조각(정점의 varyings로 잇기)
    NSArray<NSString *> *varyings = nil;
    uint32_t vertexInputs = 0;
    NSError *failure = [self convertFunction:d.vertexFunction stage:VVMetalStageVertex link:nil varyings:&varyings vertexInputMask:&vertexInputs];
    if (failure != nil) {
        return failure;
    }
    if (_patchType != 0) {
        failure = [self setUpTessellation:d];
        if (failure != nil) {
            return failure;
        }
    }
    const BOOL hasFragment = d.fragmentFunction != nil && d.rasterizationEnabled;
    _hasFragment = hasFragment;
    if (hasFragment) {
        NSArray<NSString *> *unused = nil;
        uint32_t none = 0;
        failure = [self convertFunction:d.fragmentFunction stage:VVMetalStageFragment link:varyings varyings:&unused vertexInputMask:&none];
        if (failure != nil) {
            return failure;
        }
    } else {
        failure = [self createSetLayoutForStage:VVMetalStageFragment bindings:NULL count:0];
        if (failure != nil) {
            return failure;
        }
    }
    VVMetalResourceHeap *heap = _usesResourceHeap ? _vulkan.resourceHeap : nil;
    if (_usesResourceHeap && heap == nil) {
        return pipelineError(MTLLibraryErrorInternal, @"argument buffer descriptor arrays not created");
    }
    const VkDescriptorSetLayout sets[VVMetalHeapDescriptorSet + 1] = {_setLayouts[VVMetalStageVertex], _setLayouts[VVMetalStageFragment], heap.layout};
    // 테셀레이션: 통과 제어 셰이더의 push constant(계수 버퍼 오프셋, instanceStride)
    const VkPushConstantRange tessPush = {VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT, 0, VVAIR2SPV_TESS_PUSH_CONSTANT_BYTES};
    const VkPipelineLayoutCreateInfo layoutInfo = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = heap != nil ? VVMetalHeapDescriptorSet + 1 : VVMetalStageCount,
        .pSetLayouts = sets,
        .pushConstantRangeCount = _patchType != 0 ? 1u : 0u,
        .pPushConstantRanges = &tessPush,
    };
    VkResult result = ((PFN_vkCreatePipelineLayout)[_vulkan deviceProcAddr:"vkCreatePipelineLayout"])(_vulkan.device, &layoutInfo, NULL,
                                                                                                    &_pipelineLayout);
    if (result != VK_SUCCESS) {
        return pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreatePipelineLayout %d", result]);
    }

    // 2. 정점 서술자 → 정점 입력(속성 n = Location n, 버퍼 b = 정점 입력 binding b)
    VkVertexInputAttributeDescription *attributes = _attributes;
    VkVertexInputBindingDescription *inputBindings = _inputBindings;
    uint32_t attributeCount = 0, bindingCount = 0;
    MTLVertexDescriptor *vertexDescriptor = d.vertexDescriptor;
    for (uint32_t location = 0; location < 31; location++) {
        if ((vertexInputs & (1u << location)) == 0) {
            continue;
        }
        MTLVertexAttributeDescriptor *attribute = vertexDescriptor.attributes[location];
        VkFormat format = VK_FORMAT_UNDEFINED;
        if (vertexDescriptor == nil || attribute.format == MTLVertexFormatInvalid) {
            return pipelineError(MTLLibraryErrorCompileFailure,
                                 [NSString stringWithFormat:@"vertex attribute %u is used but not described", location]);
        }
        if (!vertexFormat(attribute.format, &format) ||
            ([_vulkan bufferFeaturesForFormat:format] & VK_FORMAT_FEATURE_VERTEX_BUFFER_BIT) == 0) {
            return pipelineError(MTLLibraryErrorUnsupported,
                                 [NSString stringWithFormat:@"vertex format %lu is not supported", (unsigned long)attribute.format]);
        }
        if (attribute.bufferIndex >= VVMetalMaxVertexBuffers) {
            return pipelineError(MTLLibraryErrorCompileFailure, @"vertex attribute buffer index out of range");
        }
        attributes[attributeCount++] = (VkVertexInputAttributeDescription){
            .location = location, .binding = (uint32_t)attribute.bufferIndex, .format = format, .offset = (uint32_t)attribute.offset};
        _vertexBufferMask |= 1u << attribute.bufferIndex;
    }
    for (uint32_t b = 0; b < VVMetalMaxVertexBuffers; b++) {
        if ((_vertexBufferMask & (1u << b)) == 0) {
            continue;
        }
        MTLVertexBufferLayoutDescriptor *layout = vertexDescriptor.layouts[b];
        BOOL dynamicStride = NO;
        if (@available(macOS 14.0, *)) {
            dynamicStride = layout.stride == MTLBufferLayoutStrideDynamic;
        }
        if (layout.stepFunction == MTLVertexStepFunctionConstant || layout.stepRate != 1 || dynamicStride) {
            return pipelineError(MTLLibraryErrorUnsupported,
                                 [NSString stringWithFormat:@"vertex buffer layout %u (step function %lu, rate %lu) is not supported", b,
                                                            (unsigned long)layout.stepFunction, (unsigned long)layout.stepRate]);
        }
        inputBindings[bindingCount++] = (VkVertexInputBindingDescription){
            .binding = b,
            .stride = (uint32_t)layout.stride,
            .inputRate = layout.stepFunction == MTLVertexStepFunctionPerInstance ? VK_VERTEX_INPUT_RATE_INSTANCE
                                                                                 : VK_VERTEX_INPUT_RATE_VERTEX,
        };
    }

    _attributeCount = attributeCount;
    _bindingCount = bindingCount;

    // 3. 색 첨부·혼합, 깊이·스텐실 형식
    VkPipelineColorBlendAttachmentState *blends = _blends;
    for (uint32_t i = 0; i < VVMetalMaxColorAttachments; i++) {
        MTLRenderPipelineColorAttachmentDescriptor *color = d.colorAttachments[i];
        _colorFormats[i] = VK_FORMAT_UNDEFINED;
        blends[i] = (VkPipelineColorBlendAttachmentState){.colorWriteMask = 0xF};
        if (color.pixelFormat == MTLPixelFormatInvalid) {
            continue;
        }
        VVMetalFormatInfo info;
        if (!VVMetalFormatLookup(color.pixelFormat, &info) || info.aspects != VK_IMAGE_ASPECT_COLOR_BIT || info.compressed) {
            return pipelineError(MTLLibraryErrorUnsupported,
                                 [NSString stringWithFormat:@"color attachment %u pixel format %lu", i, (unsigned long)color.pixelFormat]);
        }
        _colorFormats[i] = info.format;
        _colorAttachmentCount = i + 1;
        // MTLColorWriteMask: 빨강 8, 초록 4, 파랑 2, 알파 1 → Vulkan R 1, G 2, B 4, A 8
        const MTLColorWriteMask mask = color.writeMask;
        VkPipelineColorBlendAttachmentState blend = {
            .blendEnable = color.blendingEnabled,
            .colorWriteMask = ((mask & MTLColorWriteMaskRed) ? VK_COLOR_COMPONENT_R_BIT : 0) |
                              ((mask & MTLColorWriteMaskGreen) ? VK_COLOR_COMPONENT_G_BIT : 0) |
                              ((mask & MTLColorWriteMaskBlue) ? VK_COLOR_COMPONENT_B_BIT : 0) |
                              ((mask & MTLColorWriteMaskAlpha) ? VK_COLOR_COMPONENT_A_BIT : 0),
            // MTLBlendOperation과 VkBlendOp는 add·subtract·reverseSubtract·min·max 순서가 같다
            .colorBlendOp = (VkBlendOp)color.rgbBlendOperation,
            .alphaBlendOp = (VkBlendOp)color.alphaBlendOperation,
        };
        if (!blendFactor(color.sourceRGBBlendFactor, &blend.srcColorBlendFactor) ||
            !blendFactor(color.destinationRGBBlendFactor, &blend.dstColorBlendFactor) ||
            !blendFactor(color.sourceAlphaBlendFactor, &blend.srcAlphaBlendFactor) ||
            !blendFactor(color.destinationAlphaBlendFactor, &blend.dstAlphaBlendFactor) || color.rgbBlendOperation > MTLBlendOperationMax ||
            color.alphaBlendOperation > MTLBlendOperationMax) {
            return pipelineError(MTLLibraryErrorUnsupported, [NSString stringWithFormat:@"color attachment %u blend state", i]);
        }
        blends[i] = blend;
    }
    for (uint32_t i = 1; i < _colorAttachmentCount && !_vulkan.features.independentBlend; i++) {
        if (memcmp(&blends[i], &blends[0], sizeof blends[0]) != 0) {
            return pipelineError(MTLLibraryErrorUnsupported, @"different blend states per attachment need independentBlend");
        }
    }
    VVMetalFormatInfo depthInfo, stencilInfo;
    _depthFormat = VK_FORMAT_UNDEFINED;
    _stencilFormat = VK_FORMAT_UNDEFINED;
    if (d.depthAttachmentPixelFormat != MTLPixelFormatInvalid) {
        if (!VVMetalFormatLookup(d.depthAttachmentPixelFormat, &depthInfo) || (depthInfo.aspects & VK_IMAGE_ASPECT_DEPTH_BIT) == 0) {
            return pipelineError(MTLLibraryErrorUnsupported, @"depth attachment pixel format");
        }
        _depthFormat = depthInfo.format;
    }
    if (d.stencilAttachmentPixelFormat != MTLPixelFormatInvalid) {
        if (!VVMetalFormatLookup(d.stencilAttachmentPixelFormat, &stencilInfo) ||
            (stencilInfo.aspects & VK_IMAGE_ASPECT_STENCIL_BIT) == 0) {
            return pipelineError(MTLLibraryErrorUnsupported, @"stencil attachment pixel format");
        }
        _stencilFormat = stencilInfo.format;
    }

    // 4. VkPipeline(만들 때의 묶음. 지정하지 않았으면 삼각형을 먼저 만들고 다른 묶음은 처음 그릴 때, WI-19.002)
    _topologyClass = _patchType != 0 ? VK_PRIMITIVE_TOPOLOGY_PATCH_LIST : topologyForClass(d.inputPrimitiveTopology);
    _topologyClassSpecified = _patchType != 0 || d.inputPrimitiveTopology != MTLPrimitiveTopologyClassUnspecified;
    _rasterizerDiscard = !d.rasterizationEnabled;
    _alphaToCoverage = d.alphaToCoverageEnabled;
    result = [self createPipelineWithTopology:_topologyClass raster:(VVMetalRasterMode){NO, NO} pipeline:&_pipeline];
    if (result != VK_SUCCESS) {
        _pipeline = VK_NULL_HANDLE;
        return pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreateGraphicsPipelines %d", result]);
    }
    _variants[variantIndex(_topologyClass, (VVMetalRasterMode){NO, NO})] = _pipeline;
    return nil;
}

// 테셀레이션 파이프라인의 조건을 보고 통과 셰이더를 만든다(WI-32.006). 1단계: 제어점은 함수가 버퍼에서 직접 읽는다(stage_in 없음).
- (NSError *)setUpTessellation:(MTLRenderPipelineDescriptor *)d
{
    if (!_vulkan.features.tessellation) {
        return pipelineError(MTLLibraryErrorUnsupported, @"the Vulkan device has no tessellation shaders");
    }
    if (d.tessellationFactorScaleEnabled) {
        return pipelineError(MTLLibraryErrorUnsupported, @"tessellation factor scale is not supported");
    }
    if (d.tessellationFactorFormat != MTLTessellationFactorFormatHalf) {
        return pipelineError(MTLLibraryErrorUnsupported, @"tessellation factor format");
    }
    if (d.tessellationPartitionMode > MTLTessellationPartitionModeFractionalEven || d.tessellationOutputWindingOrder > MTLWindingCounterClockwise ||
        d.tessellationFactorStepFunction > MTLTessellationFactorStepFunctionPerPatchAndPerInstance) {
        return pipelineError(MTLLibraryErrorUnsupported, @"tessellation partition, winding or step function");
    }
    if (d.maxTessellationFactor < 1 || d.maxTessellationFactor > _vulkan.features.maxTessellationLevel) {
        return pipelineError(MTLLibraryErrorUnsupported, [NSString stringWithFormat:@"maxTessellationFactor %lu (the device supports %u)",
                                                                                    (unsigned long)d.maxTessellationFactor,
                                                                                    _vulkan.features.maxTessellationLevel]);
    }
    if (_verticesPerPatch > _vulkan.features.maxPatchVertices) {
        return pipelineError(MTLLibraryErrorUnsupported, [NSString stringWithFormat:@"patch with %u control points", _verticesPerPatch]);
    }
    vvair2spv_result shaders[2];
    const vvair2spv_status status =
        vvair2spv_tessellation_shaders(_verticesPerPatch, _tessAttributes.bytes, _tessAttributes.length / sizeof(vvair2spv_tess_attribute),
                                       &shaders[0], &shaders[1]);
    NSError *failure = nil;
    if (status != VVAIR2SPV_OK) {
        failure = pipelineError(libraryErrorForStatus(status), [NSString stringWithFormat:@"tessellation shaders: %s",
                                                                                          shaders[0].error != NULL ? shaders[0].error : "failed"]);
    }
    for (int i = 0; i < 2 && failure == nil; i++) {
        const VkShaderModuleCreateInfo info = {.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
                                               .codeSize = shaders[i].word_count * sizeof(uint32_t),
                                               .pCode = shaders[i].words};
        const VkResult result =
            ((PFN_vkCreateShaderModule)[_vulkan deviceProcAddr:"vkCreateShaderModule"])(_vulkan.device, &info, NULL, &_tessShaders[i]);
        if (result != VK_SUCCESS) {
            failure = pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreateShaderModule (tessellation) %d", result]);
        }
    }
    vvair2spv_result_free(&shaders[0]);
    vvair2spv_result_free(&shaders[1]);
    return failure;
}

// buildFromDescriptor:가 남긴 상태(셰이더, layout, 정점 입력, 혼합, 첨부 형식)로 VkPipeline 하나를 만든다.
- (VkResult)createPipelineWithTopology:(VkPrimitiveTopology)topology raster:(VVMetalRasterMode)mode pipeline:(VkPipeline *)pipeline
{
    const BOOL hasFragment = _hasFragment;
    const BOOL tessellated = _patchType != 0;
    // 통과 제어 셰이더의 특수화 상수(converter TessShaders, VVAIR2SPV_TESS_SPEC_*)
    const struct {
        uint32_t quad, pow2, step;
        float maxFactor;
    } tessValues = {_patchType == MTLPatchTypeQuad ? 1u : 0u, _tessPartition == MTLTessellationPartitionModePow2 ? 1u : 0u, (uint32_t)_tessStep,
                    _maxTessFactor};
    const VkSpecializationMapEntry tessEntries[4] = {
        {VVAIR2SPV_TESS_SPEC_QUAD, 0, 4}, {VVAIR2SPV_TESS_SPEC_POW2, 4, 4}, {VVAIR2SPV_TESS_SPEC_STEP, 8, 4}, {VVAIR2SPV_TESS_SPEC_MAX_FACTOR, 12, 4}};
    const VkSpecializationInfo tessSpecialization = {4, tessEntries, sizeof tessValues, &tessValues};
    VkPipelineShaderStageCreateInfo stages[4];
    uint32_t stageCount = 0;
    if (tessellated) {
        stages[stageCount++] = (VkPipelineShaderStageCreateInfo){
            .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_VERTEX_BIT, .module = _tessShaders[0], .pName = "main"};
        stages[stageCount++] = (VkPipelineShaderStageCreateInfo){.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                                                                 .stage = VK_SHADER_STAGE_TESSELLATION_CONTROL_BIT,
                                                                 .module = _tessShaders[1],
                                                                 .pName = "main",
                                                                 .pSpecializationInfo = &tessSpecialization};
    }
    stages[stageCount++] = (VkPipelineShaderStageCreateInfo){.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                                                             .stage = tessellated ? VK_SHADER_STAGE_TESSELLATION_EVALUATION_BIT
                                                                                  : VK_SHADER_STAGE_VERTEX_BIT,
                                                             .module = _shaders[0],
                                                             .pName = "main"};
    if (hasFragment) {
        stages[stageCount++] = (VkPipelineShaderStageCreateInfo){
            .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_FRAGMENT_BIT, .module = _shaders[1], .pName = "main"};
    }
    // 패치 정점 수: stage_in 제어점이 없으면 1(통과 정점 셰이더가 패치 번호를 넘김), 있으면 함수의 제어점 수
    const VkPipelineTessellationStateCreateInfo tessellation = {.sType = VK_STRUCTURE_TYPE_PIPELINE_TESSELLATION_STATE_CREATE_INFO,
                                                                .patchControlPoints = _verticesPerPatch};
    const VkPipelineVertexInputStateCreateInfo vertexInput = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
        .vertexBindingDescriptionCount = _bindingCount,
        .pVertexBindingDescriptions = _inputBindings,
        .vertexAttributeDescriptionCount = _attributeCount,
        .pVertexAttributeDescriptions = _attributes,
    };
    const VkPipelineInputAssemblyStateCreateInfo assembly = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .topology = topology,
    };
    // 뷰포트·가위 수도 동적 상태(WI-32.006, Vulkan 1.3 VIEWPORT_WITH_COUNT): 그리기마다 인코더가 정한 수를 건다
    const VkPipelineViewportStateCreateInfo viewport = {.sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
    const VkPipelineRasterizationStateCreateInfo raster = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
        .rasterizerDiscardEnable = _rasterizerDiscard,
        .polygonMode = mode.lines ? VK_POLYGON_MODE_LINE : VK_POLYGON_MODE_FILL,
        .depthClampEnable = mode.depthClamp,  // 켜면 깊이 방향으로 자르지 않고 뷰포트 깊이 범위로 맞춘다
        .lineWidth = 1.0f,
    };
    const VkPipelineMultisampleStateCreateInfo multisample = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .rasterizationSamples = (VkSampleCountFlagBits)_sampleCount,
        .alphaToCoverageEnable = _alphaToCoverage,
        .alphaToOneEnable = _alphaToOne,
    };
    const VkPipelineDepthStencilStateCreateInfo depthStencil = {.sType = VK_STRUCTURE_TYPE_PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO};
    const VkPipelineColorBlendStateCreateInfo blend = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
        .attachmentCount = _colorAttachmentCount,
        .pAttachments = _blends,
    };
    const VkDynamicState dynamics[] = {
        VK_DYNAMIC_STATE_VIEWPORT_WITH_COUNT, VK_DYNAMIC_STATE_SCISSOR_WITH_COUNT,
        VK_DYNAMIC_STATE_CULL_MODE,          VK_DYNAMIC_STATE_FRONT_FACE,
        VK_DYNAMIC_STATE_PRIMITIVE_TOPOLOGY, VK_DYNAMIC_STATE_PRIMITIVE_RESTART_ENABLE,
        VK_DYNAMIC_STATE_DEPTH_TEST_ENABLE,  VK_DYNAMIC_STATE_DEPTH_WRITE_ENABLE,
        VK_DYNAMIC_STATE_DEPTH_COMPARE_OP,   VK_DYNAMIC_STATE_STENCIL_TEST_ENABLE,
        VK_DYNAMIC_STATE_STENCIL_OP,         VK_DYNAMIC_STATE_STENCIL_COMPARE_MASK,
        VK_DYNAMIC_STATE_STENCIL_WRITE_MASK, VK_DYNAMIC_STATE_STENCIL_REFERENCE,
        VK_DYNAMIC_STATE_BLEND_CONSTANTS,    VK_DYNAMIC_STATE_DEPTH_BIAS_ENABLE,
        VK_DYNAMIC_STATE_DEPTH_BIAS,
    };
    const VkPipelineDynamicStateCreateInfo dynamic = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO,
        .dynamicStateCount = sizeof dynamics / sizeof dynamics[0],
        .pDynamicStates = dynamics,
    };
    const VkPipelineRenderingCreateInfo rendering = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO,
        .colorAttachmentCount = _colorAttachmentCount,
        .pColorAttachmentFormats = _colorFormats,
        .depthAttachmentFormat = _depthFormat,
        .stencilAttachmentFormat = _stencilFormat,
    };
    const VkGraphicsPipelineCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO,
        .pNext = &rendering,
        .stageCount = stageCount,
        .pStages = stages,
        .pTessellationState = tessellated ? &tessellation : NULL,
        .pVertexInputState = &vertexInput,
        .pInputAssemblyState = &assembly,
        .pViewportState = &viewport,
        .pRasterizationState = &raster,
        .pMultisampleState = &multisample,
        .pDepthStencilState = &depthStencil,
        .pColorBlendState = &blend,
        .pDynamicState = &dynamic,
        .layout = _pipelineLayout,
    };
    return ((PFN_vkCreateGraphicsPipelines)[_vulkan deviceProcAddr:"vkCreateGraphicsPipelines"])(_vulkan.device, VK_NULL_HANDLE, 1, &info,
                                                                                                NULL, pipeline);
}

- (VkPipeline)pipelineForTopologyClass:(VkPrimitiveTopology)topologyClass raster:(VVMetalRasterMode)raster reason:(NSString **)reason
{
    if (topologyClass == _topologyClass && !raster.lines && !raster.depthClamp) {
        return _pipeline;
    }
    if (_topologyClassSpecified && topologyClass != _topologyClass) {
        *reason = @"does not match the pipeline's topology class";
        return VK_NULL_HANDLE;
    }
    // 변형 생성은 드물어(묶음마다 한 번) 잠금 안에서 만든다. 같은 파이프라인을 쓰는 다른 인코더만 잠시 기다린다.
    const int index = variantIndex(topologyClass, raster);
    os_unfair_lock_lock(&_variantLock);
    VkPipeline variant = _variants[index];
    VkResult result = VK_SUCCESS;
    if (variant == VK_NULL_HANDLE && !_vulkan.deviceLost) {
        result = [self createPipelineWithTopology:topologyClass raster:raster pipeline:&variant];
        _variants[index] = result == VK_SUCCESS ? variant : VK_NULL_HANDLE;
    }
    os_unfair_lock_unlock(&_variantLock);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "render pipeline %{public}@: variant for topology class %d not created (vkCreateGraphicsPipelines %d)",
                     _label ?: @"(no label)", topologyClass, result);
        *reason = [NSString stringWithFormat:@"pipeline variant for topology class %d not created (%d)", topologyClass, result];
        return VK_NULL_HANDLE;
    }
    if (variant == VK_NULL_HANDLE) {
        *reason = @"the Vulkan device was lost";
    } else {
        os_log_debug(VVMetalLog(), "render pipeline %{public}@: variant for topology class %d", _label ?: @"(no label)", topologyClass);
    }
    return variant;
}

// 기록이 이 객체를 완료까지 붙잡으므로, 해제될 때는 GPU가 이 파이프라인을 더 쓰지 않는다.
- (void)dealloc
{
    if (_counted) {
        gLiveRenderPipelines--;
    }
    if (_vulkan.deviceLost) {
        return;  // 장치 손실 뒤에는 Vulkan을 부르지 않는다(VVMetalVulkan.deviceLost)
    }
    const VkDevice device = _vulkan.device;
    // _pipeline은 _variants 중 하나다
    for (int i = 0; i < kVariantCount; i++) {
        if (_variants[i] != VK_NULL_HANDLE) {
            ((PFN_vkDestroyPipeline)[_vulkan deviceProcAddr:"vkDestroyPipeline"])(device, _variants[i], NULL);
        }
    }
    if (_pipelineLayout != VK_NULL_HANDLE) {
        ((PFN_vkDestroyPipelineLayout)[_vulkan deviceProcAddr:"vkDestroyPipelineLayout"])(device, _pipelineLayout, NULL);
    }
    for (int i = 0; i < 2; i++) {
        if (_tessShaders[i] != VK_NULL_HANDLE) {
            ((PFN_vkDestroyShaderModule)[_vulkan deviceProcAddr:"vkDestroyShaderModule"])(device, _tessShaders[i], NULL);
        }
    }
    for (int s = 0; s < VVMetalStageCount; s++) {
        if (_setLayouts[s] != VK_NULL_HANDLE) {
            ((PFN_vkDestroyDescriptorSetLayout)[_vulkan deviceProcAddr:"vkDestroyDescriptorSetLayout"])(device, _setLayouts[s], NULL);
        }
        if (_shaders[s] != VK_NULL_HANDLE) {
            ((PFN_vkDestroyShaderModule)[_vulkan deviceProcAddr:"vkDestroyShaderModule"])(device, _shaders[s], NULL);
        }
    }
}

#pragma mark 내부 접근

- (uint32_t)patchType
{
    return _patchType;
}

- (uint32_t)verticesPerPatch
{
    return _verticesPerPatch;
}

- (uint32_t)patchControlPoints
{
    return _patchControlPoints;
}

- (uint32_t)patchBufferMask
{
    return _patchBufferMask;
}

- (MTLTessellationControlPointIndexType)controlPointIndexType
{
    return _controlPointIndexType;
}

- (BOOL)usesResourceHeap
{
    return _usesResourceHeap;
}

- (uint32_t)sampleCount
{
    return _sampleCount;
}

- (VkPipeline)pipeline
{
    return _pipeline;
}

- (VkPipelineLayout)pipelineLayout
{
    return _pipelineLayout;
}

- (VkPrimitiveTopology)topologyClass
{
    return _topologyClass;
}

- (BOOL)topologyClassSpecified
{
    return _topologyClassSpecified;
}

#ifdef VV_DEBUG
- (NSString *)traceName
{
    return _traceName ?: @"render (unnamed)";
}
#endif

- (uint32_t)vertexBufferMask
{
    return _vertexBufferMask;
}

- (uint32_t)colorAttachmentCount
{
    return _colorAttachmentCount;
}

- (BOOL)hasDepth
{
    return _depthFormat != VK_FORMAT_UNDEFINED;
}

- (BOOL)hasStencil
{
    return _stencilFormat != VK_FORMAT_UNDEFINED;
}

- (VkDescriptorSetLayout)setLayoutForStage:(int)stage
{
    return _setLayouts[stage];
}

- (const VVMetalShaderBinding *)bindingsForStage:(int)stage count:(NSUInteger *)count
{
    *count = _bindings[stage].length / sizeof(VVMetalShaderBinding);
    return _bindings[stage].bytes;
}

- (NSString *)mismatchWithColorFormats:(const VkFormat *)formats count:(uint32_t)count depth:(VkFormat)depth stencil:(VkFormat)stencil
{
    for (uint32_t i = 0; i < MAX(count, _colorAttachmentCount); i++) {
        const VkFormat pass = i < count ? formats[i] : VK_FORMAT_UNDEFINED;
        const VkFormat pipeline = i < _colorAttachmentCount ? _colorFormats[i] : VK_FORMAT_UNDEFINED;
        if (pass != pipeline) {
            return [NSString stringWithFormat:@"color attachment %u format %d does not match the pipeline (%d)", i, pass, pipeline];
        }
    }
    if (depth != _depthFormat || stencil != _stencilFormat) {
        return [NSString stringWithFormat:@"depth/stencil formats %d/%d do not match the pipeline (%d/%d)", depth, stencil, _depthFormat,
                                          _stencilFormat];
    }
    return nil;
}

#pragma mark MTLRenderPipelineState

- (NSString *)label
{
    return _label;
}

- (id<MTLDevice>)device
{
    return _device;
}

// 타일·메시·함수 표·간접 명령은 지원하지 않는다(값은 "없음"으로 답한다).
- (NSUInteger)maxTotalThreadsPerThreadgroup
{
    return 0;
}

- (BOOL)threadgroupSizeMatchesTileSize
{
    return NO;
}

- (NSUInteger)imageblockSampleLength
{
    return 0;
}

- (NSUInteger)imageblockMemoryLengthForDimensions:(MTLSize)imageblockDimensions
{
    return 0;
}

// 간접 명령 버퍼(WI-32.003)는 인코더 메서드로 풀어 내므로 어떤 파이프라인이든 쓸 수 있다.
- (BOOL)supportIndirectCommandBuffers
{
    return YES;
}

- (NSUInteger)maxTotalThreadsPerObjectThreadgroup
{
    return 0;
}

- (NSUInteger)maxTotalThreadsPerMeshThreadgroup
{
    return 0;
}

- (NSUInteger)objectThreadExecutionWidth
{
    return 0;
}

- (NSUInteger)meshThreadExecutionWidth
{
    return 0;
}

- (NSUInteger)maxTotalThreadgroupsPerMeshGrid
{
    return 0;
}

- (MTLSize)requiredThreadsPerTileThreadgroup API_AVAILABLE(macos(26.0))
{
    return MTLSizeMake(0, 0, 0);
}

- (MTLSize)requiredThreadsPerObjectThreadgroup API_AVAILABLE(macos(26.0))
{
    return MTLSizeMake(0, 0, 0);
}

- (MTLSize)requiredThreadsPerMeshThreadgroup API_AVAILABLE(macos(26.0))
{
    return MTLSizeMake(0, 0, 0);
}

- (MTLRenderPipelineReflection *)reflection
{
    return VVMetalRenderReflection(_reflected[VVMetalStageVertex] ?: @[], _reflected[VVMetalStageFragment] ?: @[]);
}

// 파이프라인 객체가 잡은 메모리 크기(MTLAllocation). 셰이더·파이프라인 메모리는 드라이버가 들고 있어 알 수 없다.
- (NSUInteger)allocatedSize
{
    return 0;
}

- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){._impl = (uint64_t)(uintptr_t)self};
}

- (MTLShaderValidation)shaderValidation API_AVAILABLE(macos(15.0))
{
    return MTLShaderValidationDefault;
}

- (nullable id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function stage:(MTLRenderStages)stage
{
    return nil;
}

- (nullable id<MTLVisibleFunctionTable>)newVisibleFunctionTableWithDescriptor:(MTLVisibleFunctionTableDescriptor *)descriptor
                                                                        stage:(MTLRenderStages)stage
{
    return nil;
}

- (nullable id<MTLIntersectionFunctionTable>)newIntersectionFunctionTableWithDescriptor:(MTLIntersectionFunctionTableDescriptor *)descriptor
                                                                                  stage:(MTLRenderStages)stage
{
    return nil;
}

- (nullable id<MTLRenderPipelineState>)newRenderPipelineStateWithAdditionalBinaryFunctions:(MTLRenderPipelineFunctionsDescriptor *)additionalBinaryFunctions
                                                                                     error:(NSError **)error
{
    if (error != NULL) {
        *error = pipelineError(MTLLibraryErrorUnsupported, @"binary functions are not supported");
    }
    return nil;
}

#pragma mark 지원하지 않는 기능(이진 함수, 특수화 서술자)

- (nullable id<MTLFunctionHandle>)functionHandleWithBinaryFunction:(id<MTL4BinaryFunction>)function stage:(MTLRenderStages)stage API_AVAILABLE(macos(26.0))
{
    return nil;
}

- (nullable id<MTLFunctionHandle>)functionHandleWithName:(NSString*)name stage:(MTLRenderStages)stage
{
    return nil;
}

- (MTL4PipelineDescriptor*)newRenderPipelineDescriptorForSpecialization API_AVAILABLE(macos(26.0))
{
    return nil;
}

- (nullable id<MTLRenderPipelineState>)newRenderPipelineStateWithBinaryFunctions:(MTL4RenderPipelineBinaryFunctionsDescriptor*)binaryFunctionsDescriptor error:(NSError**)error API_AVAILABLE(macos(26.0))
{
    return nil;
}

#pragma mark SPI

// SPI(런타임 메타데이터, WI-15.006). 근거가 없는 실험 값이다(NFR-020 v3.3): 메시 에뮬레이션·디버그 정보·함수 표는 없음(nil·0).

- (unsigned long long)emulationMeshMaxPrimitiveCount
{
    return 0;
}

- (unsigned long long)emulationMeshMaxVertexCount
{
    return 0;
}

- (id)emulationMeshPrefixSum1PSO
{
    return nil;
}

- (id)emulationMeshPrefixSum2PSO
{
    return nil;
}

- (id)emulationMeshPrefixSum3PSO
{
    return nil;
}

- (unsigned long long)emulationMeshShaderIntermediateBufferSlot
{
    return 0;
}

- (id)emulationMeshShaderPSO
{
    return nil;
}

- (unsigned long long)emulationMeshSize
{
    return 0;
}

- (id)emulationNoObjectPrefixSumPSO
{
    return nil;
}

- (id)emulationObjectPrefixSumPSO
{
    return nil;
}

- (unsigned long long)emulationObjectShaderIntermediateBufferSlot
{
    return 0;
}

- (id)emulationObjectShaderPSO
{
    return nil;
}

- (unsigned long long)emulationPayloadMemoryLength
{
    return 0;
}

- (unsigned long long)emulationPrimitiveTopology
{
    return 0;
}

- (unsigned long long)emulationVertexShaderIntermediateBufferSlot
{
    return 0;
}

- (id)fragmentDebugInstrumentationData
{
    return nil;
}

- (id)fragmentFunctionHandleWithFunction:(id)arg0
{
    return nil;
}

- (unsigned int)getFragmentShaderTelemetryID
{
    return 0;
}

- (unsigned int)getVertexShaderTelemetryID
{
    return 0;
}

- (unsigned long long)gpuHandle
{
    return 0;
}

- (id)meshDebugInstrumentationData
{
    return nil;
}

- (id)meshFunctionHandleWithFunction:(id)arg0
{
    return nil;
}

- (id)newFragmentIntersectionFunctionTableWithDescriptor:(id)arg0
{
    return nil;
}

- (id)newFragmentShaderDebugInfo
{
    return nil;
}

- (id)newRenderPipelineStateWithAdditionalBinaryFunctions:(id)arg0 fragmentAdditionalBinaryFunctions:(id)arg1 error:(id __autoreleasing *)arg2
{
    return nil;
}

- (id)newTileIntersectionFunctionTableWithDescriptor:(id)arg0
{
    return nil;
}

- (id)newTileRenderPipelineStateWithAdditionalBinaryFunctions:(id)arg0 error:(id __autoreleasing *)arg1
{
    return nil;
}

- (id)newVertexIntersectionFunctionTableWithDescriptor:(id)arg0
{
    return nil;
}

- (id)newVertexShaderDebugInfo
{
    return nil;
}

- (id)newVisibleFunctionTableFromFragmentStageWithDescriptor:(id)arg0
{
    return nil;
}

- (id)newVisibleFunctionTableFromMeshStageWithDescriptor:(id)arg0
{
    return nil;
}

- (id)newVisibleFunctionTableFromObjectStageWithDescriptor:(id)arg0
{
    return nil;
}

- (id)newVisibleFunctionTableFromTileStageWithDescriptor:(id)arg0
{
    return nil;
}

- (id)newVisibleFunctionTableFromVertexStageWithDescriptor:(id)arg0
{
    return nil;
}

- (id)objectDebugInstrumentationData
{
    return nil;
}

- (id)objectFunctionHandleWithFunction:(id)arg0
{
    return nil;
}

- (void)setEmulationMeshMaxPrimitiveCount:(unsigned long long)arg0
{
}

- (void)setEmulationMeshMaxVertexCount:(unsigned long long)arg0
{
}

- (void)setEmulationMeshShaderIntermediateBufferSlot:(unsigned long long)arg0
{
}

- (void)setEmulationMeshShaderPSO:(id)arg0
{
}

- (void)setEmulationMeshSize:(unsigned long long)arg0
{
}

- (void)setEmulationObjectShaderIntermediateBufferSlot:(unsigned long long)arg0
{
}

- (void)setEmulationObjectShaderPSO:(id)arg0
{
}

- (void)setEmulationPayloadMemoryLength:(unsigned long long)arg0
{
}

- (void)setEmulationPrimitiveTopology:(unsigned long long)arg0
{
}

- (void)setEmulationVertexShaderIntermediateBufferSlot:(unsigned long long)arg0
{
}

- (void)setUsesMeshShaderEmulation:(BOOL)arg0
{
}

- (long long)shaderValidationState
{
    return 0;
}

- (long long)textureWriteRoundingMode
{
    return 0;
}

- (id)tileDebugInstrumentationData
{
    return nil;
}

- (id)tileFunctionHandleWithFunction:(id)arg0
{
    return nil;
}

- (unsigned long long)uniqueIdentifier
{
    return 0;
}

- (BOOL)usesMeshShaderEmulation
{
    return 0;
}

- (id)vertexDebugInstrumentationData
{
    return nil;
}

- (id)vertexFunctionHandleWithFunction:(id)arg0
{
    return nil;
}

@end
