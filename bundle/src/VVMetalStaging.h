// 텍스처 복사용 임시 버퍼 풀 (WI-15.003, METAL-DESIGN §10.4).
#import <Foundation/Foundation.h>

#import "VVMetalBuffer.h"

NS_ASSUME_NONNULL_BEGIN

// 풀에서 빌린 Shared 버퍼 하나. 해제되면 버퍼를 풀에 돌려준다. 버퍼를 쓰는 기록이 GPU 완료까지 이 객체를 붙잡는다.
@interface VVMetalStagingLease : NSObject

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VVMetalBuffer *buffer;
@property(nonatomic, readonly) void *contents;

@end

// 텍스처의 CPU 접근(replaceRegion·getBytes)과 IOSurface 텍스처의 복사가 쓰는 host-visible 버퍼. 크기가 제각각이라
// 2의 거듭제곱으로 올려 만들고, 쉬는 버퍼를 다시 쓴다(Venus는 매핑한 메모리를 해제할 때 장치가 약 80~95 ms 멈춘다, T-12).
// 쉬는 버퍼의 합이 상한을 넘으면 그 버퍼는 해제한다. 장치마다 하나, 스레드 안전.
@interface VVMetalStagingPool : NSObject

+ (instancetype)poolWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan;

- (instancetype)init NS_UNAVAILABLE;

// length 바이트 이상인 버퍼. 만들지 못하면 nil이고 이유를 로그에 남긴다. 자동 해제를 거치지 않고 +1로 돌려준다: 부른 쪽의
// 자동 해제 풀에 남으면 쓴 기록이 끝나도 버퍼가 풀에 돌아오지 않는다(WI-28.003, METAL-ANALYSIS MA-119).
- (nullable VVMetalStagingLease *)leaseWithLength:(NSUInteger)length NS_RETURNS_RETAINED;

@end

// 이 프로세스의 풀들이 쉬게 둔 임시 버퍼 수(자원 회수 시험용). 이 버퍼들은 장치가 사는 동안 남는다.
long VVMetalIdleStagingBufferCount(void);

// 매핑한 버퍼는 커널이 컨텍스트마다 호스트 창의 몫까지만 허락하므로(MA-94·131), 쉬는 임시 버퍼가 그 몫을 차지하면 새 버퍼의
// 매핑이 VK_ERROR_MEMORY_MAP_FAILED로 실패한다. VVMetalReclaim이 이 함수로 자리를 낸다.
// 쉬는 임시 버퍼가 keepBytes를 넘는 풀에서 가장 오래 쉰 것 하나를 내놓고 그 바이트 수를, 없으면 0을 돌려준다(WI-29.006).
NSUInteger VVMetalStagingReleaseOldest(NSUInteger keepBytes);
// 막혔을 때 자리를 낸다: minBytes가 0이 아니면 그 크기 이상인 것 가운데 가장 작은 것, 0이면 가장 큰 것 하나를 놓고 그 바이트
// 수를, 없으면 0을 돌려준다(WI-29.006).
NSUInteger VVMetalStagingRelease(NSUInteger minBytes);

NS_ASSUME_NONNULL_END
