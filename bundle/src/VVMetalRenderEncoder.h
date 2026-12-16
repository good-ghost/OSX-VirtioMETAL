// MTLRenderCommandEncoder 구현 (WI-15.006, REQ-111, METAL-DESIGN §10.5).
#import <Metal/Metal.h>

#import "VVMetalBlitEncoder.h"
#import "VVMetalRecording.h"

NS_ASSUME_NONNULL_BEGIN

// 렌더 패스 하나. 그리기마다 상태를 모아 descriptor set을 채우고, 명령은 모았다가 endEncoding 때 기록한다:
// 인코딩 중에 생기는 IOSurface 올리기 복사(METAL-DESIGN §10.4)가 렌더 패스 안에 들어가면 안 되기 때문이다(Vulkan은 렌더 패스
// 안의 복사를 허용하지 않음). 사용 오류는 compute 인코더처럼 명령 버퍼를 오류로 끝낸다(VVMetalEncoderOwner).
@class VVMetalPassCounters;

@interface VVMetalRenderEncoder : NSObject <MTLRenderCommandEncoder>

// 패스 서술자가 맞지 않으면(다른 장치의 텍스처, 지원하지 않는 첨부) nil이고 이유를 로그에 남긴다.
+ (nullable instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                                recording:(VVMetalRecording *)recording
                                   device:(id<MTLDevice>)device
                               descriptor:(MTLRenderPassDescriptor *)descriptor;

- (instancetype)init NS_UNAVAILABLE;

// 패스 설명자의 샘플 자리(WI-32.002). 시작은 패스 앞, 끝은 패스 뒤에 쓴다.
- (void)vvSetPassCounters:(VVMetalPassCounters *)counters;

@end

// 패스 하나를 여러 스레드가 나눠 기록하는 인코더(WI-30.008). 하위 인코더의 그리기 순서는 만든 순서다.
@interface VVMetalParallelRenderEncoder : NSObject <MTLParallelRenderCommandEncoder>

+ (nullable instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                                recording:(VVMetalRecording *)recording
                                   device:(id<MTLDevice>)device
                               descriptor:(MTLRenderPassDescriptor *)descriptor;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly, nullable) id<MTLCommandBuffer> commandBuffer;
- (void)childEnded;  // 하위 인코더가 부른다

@end

NS_ASSUME_NONNULL_END
