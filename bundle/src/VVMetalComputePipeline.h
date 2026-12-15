// MTLComputePipelineState 구현 (WI-11.007, REQ-099·101, METAL-DESIGN §3.3·§5.3).
#import <Metal/Metal.h>

#import "VVMetalBuffer.h"
#import "VVMetalRenderPipeline.h"
#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

// [[buffer(n)]]·[[threadgroup(n)]] 번호의 수(Metal compute 버퍼 인자 31개, 변환기 kMaxArgumentSlots와 같음).
enum { VVMetalArgumentSlotCount = 31 };

// 격자 크기를 읽는 커널의 push constant(WI-29.010, METAL-DESIGN §5.3). 0이면 셰이더가 NumWorkgroups에서 구한다.
typedef struct VVMetalGridConstants {
    uint32_t threads[4];       // threads_per_grid(x·y·z, 채움)
    uint32_t threadgroups[4];  // threadgroups_per_grid
} VVMetalGridConstants;

// 함수 객체의 AIR을 변환한 SPIR-V로 만든 compute 파이프라인. NSObject + 공개 프로토콜이다(MU-15는 시험으로 확인).
// threadgroup 크기와 threadgroup 메모리 길이는 dispatch 때 정해지므로(spec 상수, METAL-DESIGN §5.3) VkPipeline을
// 그 값마다 만들어 캐시한다. 만들 때 기본값(크기 1×1×1)으로 한 번 만들어 장치가 셰이더를 받는지 확인한다.
@interface VVMetalComputePipeline : NSObject <MTLComputePipelineState>

// 실패하면 nil이고 *error에 원인을 담는다(REQ-101). maxTotalThreads가 0이 아니면 그 값으로 상한을 낮춘다(descriptor).
+ (nullable instancetype)pipelineWithDevice:(id<MTLDevice>)device
                                     vulkan:(VVMetalVulkan *)vulkan
                                   function:(id<MTLFunction>)function
                            linkedFunctions:(nullable MTLLinkedFunctions *)linkedFunctions
                                      label:(nullable NSString *)label
                            maxTotalThreads:(NSUInteger)maxTotalThreads
                                      error:(NSError *_Nullable *_Nullable)error;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) uint32_t bufferMask;       // 커널이 선언한 [[buffer(n)]](비트 n)
@property(nonatomic, readonly) uint32_t threadgroupMask;  // 커널이 선언한 [[threadgroup(n)]](비트 n)
// [[buffer(n)]]이 비어 있어도 되는 번호면 대신 묶을 0으로 채운 버퍼, 아니면 nil(WI-29.010b, MA-137).
- (nullable VVMetalBuffer *)substituteForBuffer:(uint32_t)slot;
@property(nonatomic, readonly) BOOL usesResourceHeap;     // set 2에 VVMetalResourceHeap을 묶어야 한다(WI-30.010)
@property(nonatomic, readonly) BOOL usesGridConstants;    // dispatch 전에 VVMetalGridConstants를 넣어야 한다
@property(nonatomic, readonly, copy) NSString *functionName;
@property(nonatomic, readonly) VkPipelineLayout pipelineLayout;
@property(nonatomic, readonly) VkDescriptorSetLayout setLayout;

// 커널의 텍스처·샘플러 binding(WI-20.007, 버퍼는 bufferMask로 따로 다룬다. constexpr sampler는 immutable이라 빠짐).
- (const VVMetalShaderBinding *)imageBindingsWithCount:(NSUInteger *)count;

// threadgroup 크기와 [[threadgroup(n)]]의 길이(32비트 워드 수, threadgroupMask의 번호만 읽음)에 맞는 VkPipeline.
// 없으면 만들어 캐시한다. 실패하면 VK_NULL_HANDLE이고 이유를 로그에 남긴다. 반환한 파이프라인은 이 객체가 살아 있는
// 동안 유효하다(기록이 이 객체를 완료까지 붙잡는다). nominal은 dispatch가 정한 크기로, 격자의 가장자리 조각만 size와 다르다.
// 다르면 vkCmdDispatchBase로 실행할 수 있는 파이프라인이다(WI-29.010).
- (VkPipeline)pipelineForThreadgroupSize:(const uint32_t[_Nonnull 3])size
                             nominalSize:(const uint32_t[_Nonnull 3])nominal
                        threadgroupWords:(const uint32_t[_Nonnull VVMetalArgumentSlotCount])words;

// 인자 정보(WI-29.010). 부를 때마다 새 객체를 준다.
- (MTLComputePipelineReflection *)reflection;

@end

// 이 프로세스에서 살아 있는 파이프라인 객체 수(자원 회수 시험용).
long VVMetalLivePipelineCount(void);

NS_ASSUME_NONNULL_END
