// MTLSamplerState·MTLDepthStencilState 구현 (WI-15.002, METAL-DESIGN §10).
// WindowServer 합성기가 장치를 열자마자 만드는 상태 객체다(MA-58). 렌더 인코더(뒤 WI)가 이 값을 쓴다.
#import <Metal/Metal.h>

#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

// VkSampler 하나를 가진 샘플러. Vulkan으로 옮길 수 없는 조합(지원하지 않는 기능, 범위 밖 값)은 nil이고 이유를 로그에 남긴다.
@interface VVMetalSamplerState : NSObject <MTLSamplerState>

+ (nullable instancetype)samplerWithDevice:(id<MTLDevice>)device
                                    vulkan:(VVMetalVulkan *)vulkan
                                descriptor:(MTLSamplerDescriptor *)descriptor;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VkSampler sampler;
@property(nonatomic, readonly) BOOL usesPixelCoordinates;  // MTLSamplerDescriptor.normalizedCoordinates = NO

@end

// Vulkan 동적 상태로 옮길 스텐실 한 면의 값. 열거 값의 순서가 Metal과 Vulkan에서 같다(MTLStencilOperation = VkStencilOp,
// MTLCompareFunction = VkCompareOp).
typedef struct {
    VkCompareOp compareOp;
    VkStencilOp failOp;
    VkStencilOp depthFailOp;
    VkStencilOp passOp;
    uint32_t readMask;
    uint32_t writeMask;
} VVMetalStencilFace;

// 깊이 스텐실 상태. Vulkan 객체가 없고 값만 가진다(렌더 인코더가 VK_EXT_extended_dynamic_state 계열 동적 상태로 건다,
// Vulkan 1.3 핵심 기능).
@interface VVMetalDepthStencilState : NSObject <MTLDepthStencilState>

+ (nullable instancetype)depthStencilWithDevice:(id<MTLDevice>)device descriptor:(MTLDepthStencilDescriptor *)descriptor;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) BOOL depthTestEnable;
@property(nonatomic, readonly) BOOL depthWriteEnable;
@property(nonatomic, readonly) VkCompareOp depthCompareOp;
@property(nonatomic, readonly) BOOL stencilTestEnable;
@property(nonatomic, readonly) VVMetalStencilFace front;
@property(nonatomic, readonly) VVMetalStencilFace back;

@end

// 이 프로세스에서 살아 있는 샘플러 수(자원 회수 시험용).
long VVMetalLiveSamplerCount(void);

NS_ASSUME_NONNULL_END
