// MTLHeap 구현 (WI-29.004, REQ-130, METAL-ANALYSIS MA-128).
// macOS 26의 QuartzCore는 WindowServer 시작 때 힙을 만들고, 만들지 못하면 임시 표면 없이 그리다 assert로 끝난다(MA-128).
// Venus에 한 메모리를 여러 자원이 나눠 쓰는 배치를 그대로 옮기지는 않는다. 자동 배치(MTLHeapTypeAutomatic) 힙만 받고,
// 힙의 자원은 장치의 보통 생성 경로로 따로 만들되 힙 크기 한도 안에서만 내준다(한도를 넘으면 nil, Metal과 같음).
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

@interface VVMetalHeap : NSObject <MTLHeap>

// 자동 배치 힙만 만든다. 배치(placement)·sparse 힙, 크기 0, Memoryless는 이유를 로그에 남기고 nil.
+ (nullable instancetype)heapWithDevice:(id<MTLDevice>)device descriptor:(MTLHeapDescriptor *)descriptor;

- (instancetype)init NS_UNAVAILABLE;

@end

// 힙에서 텍스처·버퍼 하나가 차지하는 크기와 정렬(장치의 heap…SizeAndAlign과 힙이 같은 값을 쓴다).
// 지원하지 않는 형식·종류면 크기 0.
MTLSizeAndAlign VVMetalHeapTextureSizeAndAlign(MTLTextureDescriptor *descriptor);
MTLSizeAndAlign VVMetalHeapBufferSizeAndAlign(NSUInteger length);

// 힙 자리 하나. 만들 때 자리를 잡고 해제될 때 돌려준다. 자원이 붙잡아 자원과 수명이 같다.
@interface VVMetalHeapAllocation : NSObject
- (instancetype)init NS_UNAVAILABLE;
@property(nonatomic, readonly) id<MTLHeap> heap;
@end

// 힙이 만든 자원에 그 자리를 알려 준다. 자원의 heap 속성은 자리의 힙이다.
@protocol VVMetalHeapResource <NSObject>
- (void)vvSetHeapAllocation:(VVMetalHeapAllocation *)allocation;
@end

NS_ASSUME_NONNULL_END
