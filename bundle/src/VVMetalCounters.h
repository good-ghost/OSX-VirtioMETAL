// 카운터(타임스탬프 샘플) (WI-32.002, REQ-139, METAL-DESIGN §10.8, MA-165).
//
// 카운터 집합은 타임스탬프 하나다(MTLCommonCounterSetTimestamp). 샘플 버퍼는 VK_QUERY_TYPE_TIMESTAMP query pool이고,
// 값은 GPU 틱 그대로 둔다(resolveCounterRange:와 blit의 resolveCounters가 같은 값을 주고, 앱은 sampleTimestamps:로
// 받은 CPU·GPU 시각 두 쌍으로 단위를 바꾼다). Vulkan은 이미 쓴 query에 다시 쓰기 전에 초기화가 필요하므로, 샘플을 쓰기
// 직전에 그 자리를 초기화한다. 렌더 패스 안에서는 초기화할 수 없어 렌더 인코더는 패스 앞에서 모아 초기화한다.
#import <Metal/Metal.h>

#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

@class VVMetalRecording;

@interface VVMetalCounterSampleBuffer : NSObject <MTLCounterSampleBuffer>
// 설명자가 맞지 않거나(우리 집합이 아님, 크기 0, 저장 방식) query pool을 만들지 못하면 nil이고 error를 채운다.
+ (nullable instancetype)bufferWithDevice:(id<MTLDevice>)device
                                   vulkan:(VVMetalVulkan *)vulkan
                               descriptor:(MTLCounterSampleBufferDescriptor *)descriptor
                                    error:(NSError **)error;
- (instancetype)init NS_UNAVAILABLE;
@property(nonatomic, readonly) VkQueryPool pool;
@end

// 장치가 답하는 카운터 집합(타임스탬프 하나). 장치가 타임스탬프를 지원하지 않으면 빈 배열.
NSArray<id<MTLCounterSet>> *VVMetalCounterSets(VVMetalVulkan *vulkan);
// 샘플링 지점 지원 여부. 타일 dispatch 경계는 타일 셰이더가 없어 NO다.
BOOL VVMetalCounterSamplingSupported(VVMetalVulkan *vulkan, MTLCounterSamplingPoint point);

// 인코더가 쓰는 도우미. sampleBuffer가 우리 객체가 아니거나 index가 범위 밖이면 NO를 돌려주고 아무것도 기록하지 않는다.
// MTLCounterDontSample은 "쓰지 않음"이라 YES를 돌려주고 기록하지 않는다.
BOOL VVMetalCounterIndexValid(id<MTLCounterSampleBuffer> _Nullable sampleBuffer, NSUInteger index);
// 그 자리를 초기화한다(렌더 패스 밖에서만).
void VVMetalCounterRecordReset(VVMetalRecording *recording, VkCommandBuffer cb, id<MTLCounterSampleBuffer> sampleBuffer,
                               NSUInteger index);
// 그 자리에 타임스탬프를 쓴다. 샘플 버퍼는 기록이 완료까지 붙잡는다.
void VVMetalCounterRecordWrite(VVMetalRecording *recording, VkCommandBuffer cb, id<MTLCounterSampleBuffer> sampleBuffer,
                               NSUInteger index, VkPipelineStageFlagBits stage);
// GPU 쪽 해석(blit resolveCounters): 범위를 MTLCounterResultTimestamp 배열로 버퍼에 복사한다. 쓴 적 없는 자리는
// MTLCounterErrorValue로 남긴다(먼저 채운 뒤, 쓴 자리만 복사). 범위가 맞지 않으면 NO.
BOOL VVMetalCounterRecordResolve(VVMetalRecording *recording, VkCommandBuffer cb, id<MTLCounterSampleBuffer> sampleBuffer,
                                 NSRange range, VkBuffer destination, VkDeviceSize offset);

// 패스 설명자의 sampleBufferAttachments(WI-32.002): 인코더 시작·끝에 쓸 샘플 자리. 렌더 패스의 정점·조각 시작은 패스
// 앞, 끝은 패스 뒤에 쓴다(Vulkan 패스 안에서는 단계별 경계를 따로 잡을 수 없어 인코더 경계와 같게 둔다).
@interface VVMetalPassCounters : NSObject
// 설명자 배열에서 읽는다. 샘플 버퍼가 하나도 없으면 nil. 맞지 않는 자리가 있으면 그 첨부를 빼고 로그를 남긴다.
+ (nullable instancetype)countersFromAttachments:(id)attachments
                                           count:(NSUInteger)count
                                     startOfPass:(NSString *)startKey
                                       endOfPass:(NSString *)endKey
                                   otherStartKey:(nullable NSString *)otherStartKey
                                     otherEndKey:(nullable NSString *)otherEndKey;
// 시작 자리를 초기화하고 쓴다(렌더 패스 밖에서).
- (void)recordStartIn:(VVMetalRecording *)recording commandBuffer:(VkCommandBuffer)cb;
// 끝 자리를 초기화하고 쓴다(렌더 패스 밖에서).
- (void)recordEndIn:(VVMetalRecording *)recording commandBuffer:(VkCommandBuffer)cb;
@end

NS_ASSUME_NONNULL_END
