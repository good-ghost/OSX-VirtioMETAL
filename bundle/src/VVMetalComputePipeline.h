// MTLComputePipelineState 구현 (WI-11.007, REQ-099·101, METAL-DESIGN §3.3·§5.3).
#import <Metal/Metal.h>

#import "VVMetalRenderPipeline.h"
#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

// [[buffer(n)]]·[[threadgroup(n)]] 번호의 수(Metal compute 버퍼 인자 31개, 변환기 kMaxArgumentSlots와 같음).
enum { VVMetalArgumentSlotCount = 31 };

// 함수 객체의 AIR을 변환한 SPIR-V로 만든 compute 파이프라인. NSObject + 공개 프로토콜이다(MU-15는 시험으로 확인).
// threadgroup 크기와 threadgroup 메모리 길이는 dispatch 때 정해지므로(spec 상수, METAL-DESIGN §5.3) VkPipeline을
// 그 값마다 만들어 캐시한다. 만들 때 기본값(크기 1×1×1)으로 한 번 만들어 장치가 셰이더를 받는지 확인한다.
@interface VVMetalComputePipeline : NSObject <MTLComputePipelineState>

// 실패하면 nil이고 *error에 원인을 담는다(REQ-101). maxTotalThreads가 0이 아니면 그 값으로 상한을 낮춘다(descriptor).
+ (nullable instancetype)pipelineWithDevice:(id<MTLDevice>)device
                                     vulkan:(VVMetalVulkan *)vulkan
                                   function:(id<MTLFunction>)function
                                      label:(nullable NSString *)label
                            maxTotalThreads:(NSUInteger)maxTotalThreads
                                      error:(NSError *_Nullable *_Nullable)error;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) uint32_t bufferMask;       // 커널이 선언한 [[buffer(n)]](비트 n)
@property(nonatomic, readonly) uint32_t threadgroupMask;  // 커널이 선언한 [[threadgroup(n)]](비트 n)
@property(nonatomic, readonly, copy) NSString *functionName;
@property(nonatomic, readonly) VkPipelineLayout pipelineLayout;
@property(nonatomic, readonly) VkDescriptorSetLayout setLayout;

// 커널의 텍스처·샘플러 binding(WI-20.007, 버퍼는 bufferMask로 따로 다룬다. constexpr sampler는 immutable이라 빠짐).
- (const VVMetalShaderBinding *)imageBindingsWithCount:(NSUInteger *)count;

// threadgroup 크기와 [[threadgroup(n)]]의 길이(32비트 워드 수, threadgroupMask의 번호만 읽음)에 맞는 VkPipeline.
// 없으면 만들어 캐시한다. 실패하면 VK_NULL_HANDLE이고 이유를 로그에 남긴다. 반환한 파이프라인은 이 객체가 살아 있는
// 동안 유효하다(기록이 이 객체를 완료까지 붙잡는다).
- (VkPipeline)pipelineForThreadgroupSize:(MTLSize)size threadgroupWords:(const uint32_t[_Nonnull VVMetalArgumentSlotCount])words;

@end

// 이 프로세스에서 살아 있는 파이프라인 객체 수(자원 회수 시험용).
long VVMetalLivePipelineCount(void);

NS_ASSUME_NONNULL_END
