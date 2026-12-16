// MTLRenderPipelineState 구현 (WI-15.006, REQ-111, METAL-DESIGN §10.5).
#import <Metal/Metal.h>

#import "VVMetalVulkan.h"

#include "vvair2spv/vvair2spv.h"

NS_ASSUME_NONNULL_BEGIN

// 단계(정점 0, 조각 1)의 descriptor binding 하나. 변환기 결과(vvair2spv_binding)에서 옮긴다(METAL-DESIGN §5.5·§5.6).
typedef struct {
    uint32_t binding;
    vvair2spv_binding_kind kind;
    uint32_t index;  // [[buffer/texture/sampler(n)]]의 n
    BOOL needsNormalizedCoordinates;  // 샘플러: 픽셀 좌표 샘플러를 묶으면 거절한다(WI-29.010b)
    BOOL texelBuffer;   // 텍스처: texture_buffer라 texel buffer로 묶는다(WI-30.006)
    BOOL multisampled;  // 텍스처: 다중 표본 텍스처를 받는다(WI-30.007)
} VVMetalShaderBinding;

// 동적 상태로 바꿀 수 없어 변형을 만드는 래스터 설정(WI-30.006): 선으로 채우기, 깊이 clamp
typedef struct {
    BOOL lines;
    BOOL depthClamp;
} VVMetalRasterMode;

// 변환 결과의 텍스처·버퍼·샘플러 binding → descriptor 종류(렌더·compute 공용)
static inline VkDescriptorType VVMetalDescriptorType(const vvair2spv_binding *binding)
{
    const BOOL texelBuffer = binding->dimension == 5;
    switch (binding->kind) {
    case VVAIR2SPV_BINDING_BUFFER:
        return VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
    case VVAIR2SPV_BINDING_SAMPLED_IMAGE:
        return texelBuffer ? VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE;
    case VVAIR2SPV_BINDING_STORAGE_IMAGE:
        return texelBuffer ? VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER : VK_DESCRIPTOR_TYPE_STORAGE_IMAGE;
    case VVAIR2SPV_BINDING_SAMPLER:
    case VVAIR2SPV_BINDING_CONSTANT_SAMPLER:
        break;
    }
    return VK_DESCRIPTOR_TYPE_SAMPLER;
}

static inline VVMetalShaderBinding VVMetalShaderBindingOf(const vvair2spv_binding *b)
{
    const BOOL image = b->kind == VVAIR2SPV_BINDING_SAMPLED_IMAGE || b->kind == VVAIR2SPV_BINDING_STORAGE_IMAGE;
    return (VVMetalShaderBinding){.binding = b->binding,
                                  .kind = b->kind,
                                  .index = b->index,
                                  .needsNormalizedCoordinates = b->requires_normalized_coordinates != 0,
                                  .texelBuffer = image && b->dimension == 5,
                                  .multisampled = image && b->multisampled != 0};
}

enum { VVMetalStageVertex = 0, VVMetalStageFragment = 1, VVMetalStageCount = 2, VVMetalMaxVertexBuffers = 31,
       VVMetalMaxColorAttachments = 8 };

// 정점·조각 함수를 변환한 VkPipeline 하나(동적 렌더링, 뷰포트·가위·컬링·감기·토폴로지·깊이·스텐실·혼합 상수는 동적 상태).
// 셰이더 안 constexpr sampler는 descriptor set layout의 immutable sampler로 넣는다.
@interface VVMetalRenderPipeline : NSObject <MTLRenderPipelineState>

// 실패하면 nil이고 *error에 원인을 담는다(MTLLibraryErrorDomain).
+ (nullable instancetype)pipelineWithDevice:(id<MTLDevice>)device
                                     vulkan:(VVMetalVulkan *)vulkan
                                 descriptor:(MTLRenderPipelineDescriptor *)descriptor
                                      error:(NSError *_Nullable *_Nullable)error;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VkPipeline pipeline;  // 만들 때의 묶음(지정하지 않았으면 삼각형)
@property(nonatomic, readonly) VkPipelineLayout pipelineLayout;
@property(nonatomic, readonly) VkPrimitiveTopology topologyClass;  // 파이프라인을 만든 토폴로지(그리기의 종류는 같은 묶음만)
@property(nonatomic, readonly) BOOL topologyClassSpecified;
#ifdef VV_DEBUG
// 렌더 상태 기록용 요지(함수, 색 첨부 형식·혼합·쓰기 마스크, 알파 투 커버리지, WI-21.001)
@property(nonatomic, readonly, copy) NSString *traceName;
#endif        // NO면 점·선·삼각형 모두 그릴 수 있음(WI-19.002)
@property(nonatomic, readonly) uint32_t vertexBufferMask;          // 정점 서술자가 쓰는 [[buffer(n)]](정점 입력 binding n)
@property(nonatomic, readonly) uint32_t colorAttachmentCount;
@property(nonatomic, readonly) BOOL hasDepth;
@property(nonatomic, readonly) BOOL hasStencil;
@property(nonatomic, readonly) uint32_t patchType;
@property(nonatomic, readonly) uint32_t verticesPerPatch;     // Vulkan 패치의 정점 수(stage_in 제어점이 없으면 1)
@property(nonatomic, readonly) uint32_t patchControlPoints;   // 함수의 제어점 수(air.patch_control_point)
@property(nonatomic, readonly) uint32_t patchBufferMask;      // 패치 속성을 담은 버퍼 번호(set 0 binding n)
@property(nonatomic, readonly) MTLTessellationControlPointIndexType controlPointIndexType;  // 테셀레이션 뒤 정점 함수의 MTLPatchType(WI-32.006). 0이 아니면 drawPatches로만 그린다
@property(nonatomic, readonly) BOOL usesResourceHeap;     // set 2에 VVMetalResourceHeap을 묶어야 한다(WI-30.010)
@property(nonatomic, readonly) uint32_t sampleCount;  // 래스터 표본 수(WI-30.007)

// 그리기 토폴로지 묶음(POINT_LIST·LINE_LIST·TRIANGLE_LIST)에 맞는 VkPipeline. 묶음을 지정하지 않은 파이프라인은 처음 쓰는
// 묶음의 변형을 그때 만들어 둔다(Vulkan 동적 토폴로지는 같은 묶음 안에서만 바뀜). 지정한 묶음과 다르거나 만들지 못하면
// VK_NULL_HANDLE과 *reason. raster가 기본값이 아니면 그 설정의 변형도 같은 방법으로 만든다.
- (VkPipeline)pipelineForTopologyClass:(VkPrimitiveTopology)topologyClass raster:(VVMetalRasterMode)raster reason:(NSString *_Nullable *_Nonnull)reason;
- (VkDescriptorSetLayout)setLayoutForStage:(int)stage;
// 정점·조각 함수의 인자 정보(WI-29.010). 부를 때마다 새 객체를 준다.
- (MTLRenderPipelineReflection *)reflection;
- (const VVMetalShaderBinding *)bindingsForStage:(int)stage count:(NSUInteger *)count;
// 렌더 패스 첨부 형식과 맞는지(Vulkan은 같아야 한다). 맞지 않으면 이유.
- (nullable NSString *)mismatchWithColorFormats:(const VkFormat *)formats count:(uint32_t)count depth:(VkFormat)depth stencil:(VkFormat)stencil;

@end

long VVMetalLiveRenderPipelineCount(void);

@class VVMetalSamplerState;

// 셰이더 안 constexpr sampler의 값(vvair2spv_binding.sampler_state)을 풀어 만든 샘플러(렌더·compute 공용, WI-20.007).
// 실패하면 nil이고 *reason에 이유를 담는다.
VVMetalSamplerState *_Nullable VVMetalConstantSampler(id<MTLDevice> device, VVMetalVulkan *vulkan, const vvair2spv_binding *binding,
                                                      NSString *_Nullable *_Nonnull reason);

NS_ASSUME_NONNULL_END
