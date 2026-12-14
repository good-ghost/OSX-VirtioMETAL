// MTLBuffer 구현 (WI-11.004, REQ-095, METAL-DESIGN §3.3).
#import <Metal/Metal.h>

#import "VVMetalHeap.h"
#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

@class VVMetalRecording;

// VkBuffer + VkDeviceMemory 하나. Shared·Managed는 host-visible·coherent 메모리를 계속 매핑해 contents로 주고,
// Private는 device-local 메모리라 contents가 NULL이다. 공개 MTLBuffer 프로토콜을 컴파일 때 채택해, SDK가 요구하는 메서드를
// 컴파일러가 확인한다. Metal 비공개 기반 클래스(_MTLResource)는 상속하지 않는다(MU-15, METAL-ANALYSIS MA-38).
@interface VVMetalBuffer : NSObject <MTLBuffer, VVMetalHeapResource>

// length가 0이거나 maxLength를 넘거나, 지원하지 않는 저장 방식이거나, Vulkan 할당이 실패하면 nil이다.
// bytes가 있으면 Shared·Managed 버퍼에 복사한다(Private에는 CPU로 쓸 수 없으므로 nil).
+ (nullable instancetype)bufferWithDevice:(id<MTLDevice>)device
                                  vulkan:(VVMetalVulkan *)vulkan
                                  length:(NSUInteger)length
                               maxLength:(NSUInteger)maxLength
                                 options:(MTLResourceOptions)options
                                   bytes:(nullable const void *)bytes;

// newBufferWithBytesNoCopy 흉내(WI-20.003, METAL-ANALYSIS MA-79). Venus에 호스트 메모리 가져오기가 없어 같은 메모리를 쓰지
// 못한다. 대신 Shared 버퍼를 만들어 사용자 메모리를 복사하고, 명령 버퍼가 처음 쓸 때(인코딩 시점)와 didModifyRange 때 다시
// 복사한다. contents는 사용자 포인터다. GPU가 쓴 결과는 사용자 메모리로 되돌리지 않는다(WindowServer는 이미지 복사의 원본으로만
// 씀). 해제할 때 deallocator를 부른다. 포인터가 페이지 정렬이 아니거나 Private이면 nil.
+ (nullable instancetype)copiedBufferWithDevice:(id<MTLDevice>)device
                                         vulkan:(VVMetalVulkan *)vulkan
                                          bytes:(void *)bytes
                                         length:(NSUInteger)length
                                      maxLength:(NSUInteger)maxLength
                                        options:(MTLResourceOptions)options
                                    deallocator:(nullable void (^)(void *pointer, NSUInteger length))deallocator;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VkBuffer vkBuffer;

// 기록이 이 버퍼를 쓸 때(인코딩 시점) 부른다. NoCopy 흉내 버퍼면 그 기록에서 처음일 때 사용자 메모리를 복사한다.
- (void)vvWillUseInRecording:(VVMetalRecording *)recording;

@end

// 버퍼 메모리 풀(WI-26.004)의 쉬는 메모리를 모두 놓는다(매핑 해제 정지 T-12가 생긴다). 놓은 수.
// 매핑할 버퍼가 커널의 창 몫에 막혔을 때 부른다.
NSUInteger VVMetalBufferPoolTrim(void);
// 쉬는 메모리가 keepBytes를 넘으면 가장 오래 쉰 것 하나를 놓고 그 바이트 수를, 아니면 0을 돌려준다(WI-29.006).
NSUInteger VVMetalBufferPoolReleaseOldest(NSUInteger keepBytes);
// 막혔을 때 자리를 낸다: minBytes가 0이 아니면 그 크기 이상인 것 가운데 가장 작은 것, 0이면 가장 큰 것 하나를 놓고 그 바이트
// 수를, 없으면 0을 돌려준다(WI-29.006).
NSUInteger VVMetalBufferPoolRelease(NSUInteger minBytes);
// 이 Vulkan 백엔드의 풀 메모리를 모두 놓는다. 백엔드가 장치를 없애기 직전에 부른다. 풀은 백엔드를 붙잡지 않으므로
// (장치·커널 컨텍스트가 남지 않게) 백엔드가 사라지기 전에 반드시 불러야 한다. 장치 손실 뒤에는 Vulkan을 부르지 않고 버린다.
void VVMetalBufferPoolPurge(VVMetalVulkan *vulkan);

// 이 프로세스에서 살아 있는 VVMetalBuffer 수(자원 회수 시험용, WI-11.004).
long VVMetalLiveBufferCount(void);

NS_ASSUME_NONNULL_END
