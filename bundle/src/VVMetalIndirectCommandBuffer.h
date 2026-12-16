// 간접 명령 버퍼 (WI-32.003, REQ-139, METAL-DESIGN §10.8, MA-165).
//
// 장치에 GPU가 명령을 만드는 Vulkan 확장(device_generated_commands)이 없어, 명령은 CPU에서만 채운다. 명령 자리마다
// 앱이 기록한 상태(파이프라인, 버퍼, 그리기·dispatch 인자)를 객체로 담아 두고, 렌더·compute 인코더의
// executeCommandsInBuffer:withRange:가 그 인코더의 공개 메서드를 차례로 불러 풀어 낸다. 그래서 그리기 경로는 직접 호출과
// 같다. 명령 내용은 executeCommands를 인코딩하는 때 읽는다(그 뒤 커밋 전에 CPU가 고친 내용은 반영되지 않는다).
// 셰이더에서 채우기(argument buffer의 command_buffer), GPU 버퍼에서 읽는 실행 범위, mesh 명령은 지원하지 않는다.
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

@interface VVMetalIndirectCommandBuffer : NSObject <MTLIndirectCommandBuffer>
// 설명자가 지원 범위 밖(mesh 명령, 렌더·compute 섞기, 개수 0)이면 nil이고 로그를 남긴다.
+ (nullable instancetype)bufferWithDevice:(id<MTLDevice>)device
                               descriptor:(MTLIndirectCommandBufferDescriptor *)descriptor
                          maxCommandCount:(NSUInteger)maxCount
                                  options:(MTLResourceOptions)options;
- (instancetype)init NS_UNAVAILABLE;
@property(nonatomic, readonly) MTLIndirectCommandBufferDescriptor *descriptor;

// 범위 안의 명령을 렌더 인코더에서 풀어 낸다. 실패 이유가 있으면 nil이 아닌 글을 돌려준다.
- (nullable NSString *)executeRange:(NSRange)range onRenderEncoder:(id<MTLRenderCommandEncoder>)encoder;
- (nullable NSString *)executeRange:(NSRange)range onComputeEncoder:(id<MTLComputeCommandEncoder>)encoder;
// blit의 초기화·복사(명령을 기록하는 때 바로 반영한다. 실행도 그때 풀어 내므로 순서가 맞다).
- (BOOL)resetRange:(NSRange)range;
- (BOOL)copyRange:(NSRange)range to:(VVMetalIndirectCommandBuffer *)destination at:(NSUInteger)destinationIndex;
@end

NS_ASSUME_NONNULL_END
