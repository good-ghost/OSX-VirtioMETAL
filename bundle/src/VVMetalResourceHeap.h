// argument buffer가 번호로 가리키는 텍스처·샘플러의 descriptor 배열 (WI-30.010, METAL-DESIGN §5.11).
// 셰이더는 set 2의 런타임 배열에서 argument buffer 자리의 번호로 자원을 꺼낸다(converter/include/vvair2spv/vvair2spv.h의
// uses_resource_heap). 처음 쓸 때 만들고 Vulkan 장치와 함께 사라진다.
#import <Foundation/Foundation.h>

#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

enum { VVMetalHeapDescriptorSet = 2 };
extern const uint32_t VVMetalHeapNoSlot;  // 빈 자리가 없거나 만들지 못함

@interface VVMetalResourceHeap : NSObject

// 만들지 못하면 nil.
- (nullable instancetype)initWithVulkan:(VVMetalVulkan *)vulkan;
- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VkDescriptorSetLayout layout;
@property(nonatomic, readonly) VkDescriptorSetLayout emptyLayout;  // 쓰지 않는 set 번호를 채운다(compute의 set 1)
@property(nonatomic, readonly) VkDescriptorSet descriptorSet;

// 텍스처 하나의 번호. 표본 뷰와 저장 뷰(없으면 VK_NULL_HANDLE)를 같은 번호에 넣는다. texture buffer는 texel buffer 뷰를 준다.
- (uint32_t)addImage:(VkImageView)sampled storage:(VkImageView)storage;
- (uint32_t)addTexelBuffer:(VkBufferView)view storage:(BOOL)storage;
- (uint32_t)addSampler:(VkSampler)sampler;
// 자원이 해제될 때 부른다. GPU가 쓰는 동안은 기록이 자원을 붙잡는다(useResource:).
- (void)removeTexture:(uint32_t)slot;
- (void)removeSampler:(uint32_t)slot;

- (void)destroy;  // 장치를 지우기 전에 vulkan이 부른다

@end

NS_ASSUME_NONNULL_END
