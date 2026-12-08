// setBytes:length:atIndex:용 작은 업로드 버퍼 풀 (WI-11.007, METAL-DESIGN §5.3).
#import <Foundation/Foundation.h>

#import "VVMetalBuffer.h"

NS_ASSUME_NONNULL_BEGIN

@class VVMetalUploadPool;

// 풀에서 빌린 Shared 버퍼 하나. 인코더가 앞에서부터 잘라 쓰고, 기록이 GPU 완료까지 붙잡는다.
// 해제되면 버퍼를 풀에 돌려준다(Venus는 매핑한 메모리를 해제할 때 장치가 멈추므로 버퍼를 지우지 않고 다시 쓴다, T-12).
@interface VVMetalUploadChunk : NSObject

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VVMetalBuffer *buffer;

// bytes를 정렬된 위치에 복사하고 그 offset을 돌려준다. 남은 공간이 없으면 NSNotFound.
- (NSUInteger)copyBytes:(const void *)bytes length:(NSUInteger)length alignment:(NSUInteger)alignment;

@end

// 장치마다 하나. 스레드 안전하다.
@interface VVMetalUploadPool : NSObject

+ (instancetype)poolWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan;

- (instancetype)init NS_UNAVAILABLE;

// 쉬고 있는 버퍼가 있으면 다시 쓰고, 없으면 새로 만든다. 만들지 못하면 nil.
- (nullable VVMetalUploadChunk *)acquireChunk;

@end

// 이 프로세스의 풀들이 쉬게 둔 버퍼 수(자원 회수 시험용). 이 버퍼들은 장치가 사는 동안 남는다.
long VVMetalIdleUploadChunkCount(void);

// 한 조각의 크기. Metal은 setBytes를 4 KiB 이하로 쓰라고 안내한다(MTLComputeCommandEncoder 문서).
enum { VVMetalUploadChunkLength = 64 * 1024, VVMetalMaxSetBytesLength = 4096 };

NS_ASSUME_NONNULL_END
