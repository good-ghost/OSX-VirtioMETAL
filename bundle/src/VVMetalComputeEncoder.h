// MTLComputeCommandEncoder 구현 (WI-11.007, REQ-099, METAL-DESIGN §3.3·§5.3).
#import <Metal/Metal.h>

#import "VVMetalBlitEncoder.h"
#import "VVMetalRecording.h"

NS_ASSUME_NONNULL_BEGIN

// 바인딩 상태(파이프라인, 버퍼, threadgroup 메모리 길이)를 모았다가 dispatch 때 descriptor set을 채우고 vkCmdDispatch를
// 기록한다. 텍스처·샘플러·함수 표·간접 dispatch는 M7 범위 밖이라 기록하지 않고 로그만 남긴다.
// 사용 오류(버퍼가 빠짐, 크기 초과 등)로 dispatch를 기록하지 못하면 로그를 남기고 명령 버퍼를 오류로 끝낸다
// (VVMetalEncoderOwner의 encoderFailed:, 결과가 틀린 채 성공으로 보이지 않게).
@class VVMetalPassCounters;

@interface VVMetalComputeEncoder : NSObject <MTLComputeCommandEncoder>

+ (instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                       recording:(VVMetalRecording *)recording
                          device:(id<MTLDevice>)device
                    dispatchType:(MTLDispatchType)dispatchType;

- (instancetype)init NS_UNAVAILABLE;

// 패스 설명자의 샘플 자리를 받아 시작 샘플을 쓰고, endEncoding에서 끝 샘플을 쓴다(WI-32.002).
- (void)vvBeginPassCounters:(VVMetalPassCounters *)counters;
@end

NS_ASSUME_NONNULL_END
