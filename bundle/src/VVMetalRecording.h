// 명령 버퍼 하나의 Vulkan 기록 (WI-11.006, METAL-DESIGN §3.3).
#import <Foundation/Foundation.h>

#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

@class VVMetalRecording;

// CPU 메모리(IOSurface)와 복사로 이어진 이미지(WI-15.003, METAL-DESIGN §10.4). Venus에 호스트 메모리 가져오기가 없어,
// 명령 버퍼가 처음 쓸 때 CPU 내용을 올리고 GPU가 썼으면 완료 뒤 CPU로 되돌린다.
@protocol VVMetalCopiedSurface <NSObject>
// 이 기록에서 처음 쓰일 때 부른다. CPU 내용을 임시 버퍼에 담고 이미지로 복사하는 명령을 기록한다. 돌려준 상태(임시 버퍼)는
// 기록이 붙잡았다가 되돌릴 때 넘겨준다. 올릴 것이 없으면 임시 버퍼 없이 NSNull을 돌려준다(WI-29.006). 실패하면 nil.
- (nullable id)vvRecordUploadInto:(VVMetalRecording *)recording;
// 이 기록이 이미지에 처음 쓸 때 부른다. 되돌릴 때 쓸 상태를 돌려준다: 올리기가 임시 버퍼를 남겼으면 그것, 아니면 새로 빌린
// 것. 실패하면 nil이고, 이때 vvBeginWrite를 부르지 않는다.
- (nullable id)vvDownloadStateFromUpload:(id)state;
// 이 기록이 이미지에 처음 쓸 때(인코딩 시점) 부른다. 되돌리기 전까지 이 이미지는 IOSurface보다 새롭다(WI-20.001).
- (void)vvBeginWrite;
// 기록을 끝낼 때(GPU가 이 이미지에 썼으면) 이미지 → 임시 버퍼 복사를 기록한다.
- (void)vvRecordDownloadInto:(VVMetalRecording *)recording state:(id)state;
// GPU가 끝난 뒤 임시 버퍼 → CPU 메모리로 복사하고 vvBeginWrite 하나를 끝낸다.
- (void)vvCompleteDownloadWithState:(id)state;
// 되돌리기 없이 기록을 버림(인코딩 실패, 제출 실패, 오류 완료). vvBeginWrite 하나를 끝낸다.
- (void)vvAbandonWrite;
@end

// VkCommandPool 하나와 VkCommandBuffer 하나, 그리고 GPU가 끝날 때까지 살려 둘 객체 목록.
// 명령 버퍼는 한 스레드에서 기록하므로(Metal 규칙: 인코더는 한 스레드에서 쓴다) 풀을 명령 버퍼마다 따로 둔다.
// 해제(dealloc)는 GPU가 이 기록을 다 쓴 뒤(완료 통지 뒤)나 제출하지 않았을 때만 일어나야 한다.
@interface VVMetalRecording : NSObject

// 풀과 명령 버퍼를 만들고 기록을 시작한다. 실패하면 nil이고 이유를 로그에 남긴다.
// 자동 해제를 거치지 않고 +1로 돌려준다(NS_RETURNS_RETAINED). 기록은 임시 버퍼 등을 쥐므로, 만든 스레드의 자동 해제 풀에
// 남으면 명령 버퍼가 놓아도 GPU 완료 뒤 버퍼가 돌아오지 않는다(WI-28.003, METAL-ANALYSIS MA-119).
+ (nullable instancetype)recordingWithVulkan:(VVMetalVulkan *)vulkan NS_RETURNS_RETAINED;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VkCommandBuffer commandBuffer;
// 프로세스 안에서 기록마다 다른 번호(1부터). 객체 주소는 해제 뒤 다시 쓰일 수 있어 따로 둔다(WI-20.003).
@property(nonatomic, readonly) uint64_t serial;

// 명령 하나를 기록한 뒤 부른다. 다음 명령이 앞 명령의 쓰기를 보도록 전송·compute 단계 사이 메모리 장벽을 넣는다.
// Metal 기본값(hazardTrackingMode = tracked)의 자동 의존성 추적을 보수적으로 대신한다.
- (void)barrierAfterCommand;

// 완료까지 살려 둘 객체(버퍼 등)를 붙잡는다.
- (void)retainObject:(id)object;

// 복사로 이어진 이미지를 이 기록에서 쓴다고 알린다. 처음이면 올리기를 기록한다. write면 끝낼 때 되돌리기를 기록한다.
// 올리기가 실패하면 NO(명령을 기록하지 말아야 한다).
- (BOOL)useSurface:(id<VVMetalCopiedSurface>)surface write:(BOOL)write;

// CPU가 결과를 읽을 수 있게 host 읽기 장벽을 넣고 기록을 끝낸다. 결과가 VK_SUCCESS가 아니면 제출하지 않는다.
// 쓴 복사 이미지가 있으면 그 되돌리기 복사를 먼저 기록한다.
- (VkResult)finish;

// GPU가 이 기록을 성공으로 끝낸 뒤 부른다. 쓴 복사 이미지를 CPU 메모리로 되돌린다.
- (void)completeSurfaceDownloads;

// 기록 함수(vkCmd*)를 찾는다. 인코더가 쓴다.
- (PFN_vkVoidFunction _Nullable)deviceProcAddr:(const char *)name;

@end

// 이 프로세스에서 살아 있는 기록 수(자원 회수 시험용).
long VVMetalLiveRecordingCount(void);

NS_ASSUME_NONNULL_END
