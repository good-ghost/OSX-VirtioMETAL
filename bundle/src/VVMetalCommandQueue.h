// MTLCommandQueue·MTLCommandBuffer 구현 (WI-11.005, REQ-096, METAL-DESIGN §3.3).
#import <Metal/Metal.h>

#import "VVMetalSubmitter.h"

NS_ASSUME_NONNULL_BEGIN

// 공개 프로토콜을 컴파일 때 채택한 NSObject 하위 클래스다. Apple 드라이버는 _MTLCommandQueue·_MTLCommandBuffer를
// 상속하지만, 그 생명주기 구현이 드라이버에 기대는 연결 지점(SPI)을 확인하지 않았으므로 쓰지 않는다(MU-15, MA-40).
@interface VVMetalCommandQueue : NSObject <MTLCommandQueue>

+ (instancetype)queueWithDevice:(id<MTLDevice>)device
                      submitter:(VVMetalSubmitter *)submitter
          maxCommandBufferCount:(NSUInteger)maxCommandBufferCount;

- (instancetype)init NS_UNAVAILABLE;

@end

// 명령 버퍼. 상태는 NotEnqueued → Enqueued → Committed → Scheduled → Completed|Error 순서로만 바뀐다.
// 제출 순서는 enqueue(또는 commit) 순서다. 처리기는 명령 큐마다 하나인 직렬 큐에서 scheduled → completed 순서로 부른다.
@interface VVMetalCommandBuffer : NSObject <MTLCommandBuffer>

- (instancetype)init NS_UNAVAILABLE;

@end

// 이 프로세스에서 끝나지 않은(완료·오류로 끝나지 않고 해제되지도 않은) 명령 버퍼 수(시험용).
long VVMetalLiveCommandBufferCount(void);

NS_ASSUME_NONNULL_END
