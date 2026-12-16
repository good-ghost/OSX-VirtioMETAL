// Metal 장치 하나가 쓰는 Vulkan 백엔드 (WI-11.003, METAL-DESIGN §3.4, REQ-093).
// 번들 Contents/Frameworks의 Mesa Venus ICD(libvulkan_virtio.dylib)를 로더 없이 직접 쓴다.
#import <Foundation/Foundation.h>

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>

NS_ASSUME_NONNULL_BEGIN

// 장치 객체가 Metal에 답할 때 쓰는 값. Vulkan 장치 속성에서 계산한다.
typedef struct {
    uint32_t maxTotalThreadsPerThreadgroup;
    uint32_t maxThreadsPerThreadgroup[3];
    uint32_t maxThreadgroupMemory;
    uint32_t maxComputeBuffers;
    uint32_t minConstantBufferAlignment;
    uint64_t maxBufferLength;
    uint64_t deviceLocalMemorySize;
    uint64_t hostVisibleOnlyMemorySize;
    // compute 파이프라인·인코더용(WI-11.007)
    uint32_t threadExecutionWidth;            // subgroup 크기(MTLComputePipelineState.threadExecutionWidth)
    uint32_t minStorageBufferOffsetAlignment;  // setBuffer:offset:의 offset 정렬
    uint32_t maxThreadgroupsPerGrid[3];        // vkCmdDispatch 그룹 수 상한
    // 샘플러용(WI-15.002)
    float maxSamplerAnisotropy;                // 이방성 필터링을 켤 수 없으면 1
} VVMetalVulkanLimits;

// 렌더링·변환 결과가 쓰는 장치 기능(WI-15.006, METAL-DESIGN §5.6·§10.5). 장치가 지원하면 켜 둔다.
typedef struct {
    BOOL rendering;                // Vulkan 1.3 동적 렌더링 + 그래픽 큐. 없으면 렌더 파이프라인을 만들지 않는다
    BOOL shaderFloat16;
    BOOL shaderInt8;
    BOOL shaderInt16;
    BOOL shaderDrawParameters;
    BOOL demoteToHelperInvocation;
    BOOL storageImageReadWithoutFormat;
    BOOL storageImageWriteWithoutFormat;
    BOOL shaderResourceMinLod;
    BOOL independentBlend;
    BOOL sampleRateShading;
    BOOL drawIndirectFirstInstance;  // 간접 그리기의 baseInstance(WI-29.009)
    BOOL depthBiasClamp;             // setDepthBias의 clamp(WI-29.009)
    BOOL textureCompressionBC;       // BC1~7 텍스처(WI-30.006)
    BOOL imageCubeArray;             // 큐브 배열 이미지 뷰(WI-30.006)
    BOOL depthClamp;                 // MTLDepthClipModeClamp(WI-30.006)
    BOOL fillModeNonSolid;           // MTLTriangleFillModeLines(WI-30.006)
    BOOL occlusionQueryPrecise;      // MTLVisibilityResultModeCounting(WI-30.008)
    BOOL alphaToOne;                 // alphaToOneEnabled(WI-30.007)
    // 다중 표본(WI-30.007): 색·깊이·스텐실 첨부와 표본 읽기가 모두 되는 표본 수, 깊이·스텐실 해결 방법
    VkSampleCountFlags sampleCounts;
    VkResolveModeFlags depthResolveModes;
    VkResolveModeFlags stencilResolveModes;
    BOOL independentResolve;         // 깊이와 스텐실의 해결 방법이 달라도 됨
    BOOL argumentBuffers;            // argument buffer(WI-30.010): 버퍼 장치 주소와 묶은 뒤 고칠 수 있는 descriptor 배열
    // SIMD 그룹(WI-27.003): compute 파이프라인의 subgroup 크기를 이 값(32)으로 고정한다. 0이면 고정하지 않는다
    // (subgroupSizeControl이 없거나 32가 compute 단계에서 안 됨). 8·16비트 값의 subgroup 연산은 extended types가 필요하다.
    uint32_t computeSubgroupSize;
    BOOL subgroupExtendedTypes;
    // 카운터(WI-32.002): 고른 큐에서 타임스탬프를 쓸 수 있는지, 틱 하나의 ns, 호스트에서 query를 초기화하는지,
    // CPU·GPU 시각을 함께 읽는 VK_EXT_calibrated_timestamps(장치 시간 영역)를 켰는지
    BOOL timestamps;
    float timestampPeriod;
    BOOL hostQueryReset;
    BOOL calibratedTimestamps;
    // 렌더 확장(WI-32.006): 뷰포트 여러 개(최대 수), 정점 함수의 층·뷰포트 번호 출력, 층으로 된 첨부의 최대 층 수
    BOOL multiViewport;
    uint32_t maxViewports;
    BOOL shaderOutputLayer;
    BOOL shaderOutputViewportIndex;
    uint32_t maxFramebufferLayers;
    // 테셀레이션(WI-32.006): 테셀레이션 셰이더와 최대 계수(maxTessellationGenerationLevel)
    BOOL tessellation;
    uint32_t maxTessellationLevel;
    uint32_t maxPatchVertices;  // maxTessellationPatchSize
} VVMetalVulkanFeatures;

@class VVMetalResourceHeap;

@interface VVMetalVulkan : NSObject

// ICD를 불러 인스턴스·물리 장치(CPU 형식 제외)·논리 장치·compute 큐를 만든다. 실패하면 nil이고 이유를 로그에 남긴다.
// bundle은 ICD를 찾을 번들(우리 번들)이다.
+ (nullable instancetype)backendForBundle:(NSBundle *)bundle;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VVMetalVulkanLimits limits;
// 버퍼 메모리 형식을 고를 때 쓴다(WI-11.004).
@property(nonatomic, readonly) VkPhysicalDeviceMemoryProperties memoryProperties;
@property(nonatomic, readonly) NSString *physicalDeviceName;
@property(nonatomic, readonly) VkDevice device;
@property(nonatomic, readonly) VkQueue queue;
@property(nonatomic, readonly) uint32_t queueFamilyIndex;
// 변환 결과는 Int64 기능을 쓸 수 있다(METAL-DESIGN §5.3). 장치가 지원하면 켜 두고, 없으면 그런 셰이더를 거절한다.
@property(nonatomic, readonly) BOOL supportsShaderInt64;
// 샘플러 기능(WI-15.002). 장치가 지원하면 켜 두고, 아니면 그런 샘플러를 거절한다.
@property(nonatomic, readonly) BOOL supportsSamplerAnisotropy;
@property(nonatomic, readonly) BOOL supportsSamplerMirrorClampToEdge;
// 큐가 그래픽 명령(vkCmdBlitImage, 렌더 패스)을 받는지(WI-15.003). compute 큐만 있는 장치면 NO.
@property(nonatomic, readonly) BOOL supportsGraphics;
@property(nonatomic, readonly) VVMetalVulkanFeatures features;
// argument buffer의 텍스처·샘플러 배열(WI-30.010). 처음 부를 때 만들고, 지원하지 않거나 만들지 못하면 nil.
@property(nonatomic, readonly, nullable) VVMetalResourceHeap *resourceHeap;
// 이 형식·용도의 2D 이미지가 지원하는 표본 수(WI-30.007). 만들 수 없는 조합이면 0.
- (VkSampleCountFlags)sampleCountsForFormat:(VkFormat)format usage:(VkImageUsageFlags)usage flags:(VkImageCreateFlags)flags;

// 이 형식·용도의 3D 이미지를 만들 수 있는지(WI-32.005, 3D BC).
- (BOOL)supports3DImageForFormat:(VkFormat)format usage:(VkImageUsageFlags)usage;

// 최적 타일링 형식 기능(WI-15.003, 텍스처 형식이 용도를 지원하는지 확인).
- (VkFormatFeatureFlags)optimalTilingFeaturesForFormat:(VkFormat)format;
// 버퍼 형식 기능(WI-15.006, 정점 속성 형식 확인).
- (VkFormatFeatureFlags)bufferFeaturesForFormat:(VkFormat)format;

// 장치 손실(T-15, WI-11.007). Mesa Venus는 호스트가 ring을 FATAL로 표시한 뒤 ring에 명령을 쓰면 프로세스를 abort한다
// (vn_ring.c "vn_ring_submit abort on fatal"). 그래서 손실을 안 뒤로는 번들이 Vulkan 함수(생성·해제·기록 종료)를 부르지
// 않는다. 해제하지 못한 객체는 프로세스가 끝날 때 커널이 회수한다(REQ-102). 손실을 알기 전에 호스트가 ring을 FATAL로
// 표시하면 그 사이의 호출은 막을 수 없다.
@property(readonly) BOOL deviceLost;
- (void)markDeviceLost;
// GPU 타임스탬프(틱)와 그 순간의 CPU 시각(ns, CLOCK_UPTIME_RAW)을 함께 읽는다(WI-32.002). Venus의 보정 타임스탬프는
// 호스트 시계라 게스트 시계와 다르므로, 장치 시간 영역만 읽고 그 앞뒤 게스트 시각의 가운데를 CPU 시각으로 쓴다.
// 장치가 지원하지 않거나 실패하면 NO.
- (BOOL)sampleCPUTime:(uint64_t *)cpuNanoseconds gpuTime:(uint64_t *)gpuTicks;
// 논리 장치에서 함수를 찾는다(이후 WI의 버퍼·명령 구현용).
- (PFN_vkVoidFunction _Nullable)deviceProcAddr:(const char *)name;

@end

NS_ASSUME_NONNULL_END
