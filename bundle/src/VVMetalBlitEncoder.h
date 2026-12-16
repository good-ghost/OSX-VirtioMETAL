// MTLBlitCommandEncoder 구현 (WI-11.006, REQ-097, METAL-DESIGN §3.3).
#import <Metal/Metal.h>

#import "VVMetalBuffer.h"
#import "VVMetalRecording.h"
#import "VVMetalUploadPool.h"

NS_ASSUME_NONNULL_BEGIN

@class VVMetalStagingPool;

// 인코더를 만든 명령 버퍼. endEncoding 때 알린다.
@protocol VVMetalEncoderOwner <NSObject>
- (void)encoderEnded;
// 인코더가 사용 오류로 명령을 기록하지 못했다. 명령 버퍼는 제출하지 않고 오류(reason을 담음)로 끝난다(WI-11.007).
- (void)encoderFailed:(NSString *)reason;
@end

// 장치가 인코더에 주는 내부 기능.
@protocol VVMetalDeviceInternal <NSObject>
// fillBuffer의 4바이트 정렬 밖 앞뒤 바이트를 복사해 올 패턴 버퍼. 바이트 값 v마다 v를 4번 담는다(1 KiB).
// 장치마다 한 번 만들어 계속 쓴다(Venus는 매핑한 메모리를 해제할 때 장치가 멈추므로 임시 버퍼를 만들지 않는다, T-12).
- (nullable VVMetalBuffer *)vvFillPatternBuffer;
// 장치의 Vulkan 백엔드(compute 인코더가 한계값과 함수를 찾는 데 씀, WI-11.007).
- (VVMetalVulkan *)vvVulkan;
// setBytes 데이터를 담을 업로드 버퍼 조각(WI-11.007). 만들지 못하면 nil.
- (nullable VVMetalUploadChunk *)vvUploadChunk;
// 텍스처 복사용 임시 버퍼 풀(WI-15.003).
- (VVMetalStagingPool *)vvStagingPool;
// 명령 버퍼 밖에서 만든 기록(텍스처 레이아웃 전환, CPU 복사)을 끝내고 제출한다. wait면 GPU가 끝날 때까지 기다려 그 결과를,
// 아니면 제출 결과를 돌려준다. 기록은 완료까지 살아 있다(WI-15.003).
- (VkResult)vvSubmitRecording:(VVMetalRecording *)recording wait:(BOOL)wait;
@end

// 버퍼 복사·채우기(M7), 텍스처 복사·mipmap 생성(WI-15.003). 카운터·간접 명령 버퍼 관련 메서드는 기록하지 않고 로그만 남긴다.
@class VVMetalPassCounters;

@interface VVMetalBlitEncoder : NSObject <MTLBlitCommandEncoder>

+ (instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                       recording:(VVMetalRecording *)recording
                          device:(id<MTLDevice>)device;

- (instancetype)init NS_UNAVAILABLE;

// 패스 설명자의 샘플 자리를 받아 시작 샘플을 쓰고, endEncoding에서 끝 샘플을 쓴다(WI-32.002).
- (void)vvBeginPassCounters:(VVMetalPassCounters *)counters;
@end

NS_ASSUME_NONNULL_END
