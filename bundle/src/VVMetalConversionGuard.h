// 셰이더 변환 감시 (WI-13.002, NFR-019, REQ-101).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 변환기 안의 LLVM 비트코드 리더는 일부 망가진 입력에서 멈추지 않고 메모리를 초당 약 2 GB씩 늘린다(METAL-ANALYSIS MA-45).
// 그대로 두면 앱 하나가 게스트 메모리 전체를 압박하므로, 변환하는 동안 시간(변환 스레드의 CPU 시간, WI-18.001)과 프로세스
// 메모리 증가를 감시하다가 상한을
// 넘으면 원인을 로그에 남기고 프로세스를 끝낸다(2026-12-04 사용자 결정 "번들 감시로 빨리 끝냄"). 끝나는 범위는 LLVM 충돌과
// 같다(호출 프로세스 하나, NFR-019 v2.9).
@interface VVMetalConversionGuard : NSObject

// 감시를 시작한다. 변환하는 스레드에서 부른다(그 스레드의 CPU 시간을 잰다). what은 로그에 남길 이름(함수 이름).
+ (instancetype)guardForConversionOf:(NSString *)what;

- (instancetype)init NS_UNAVAILABLE;

// 변환이 끝나면 부른다. 부르지 않고 해제돼도 감시는 멈춘다.
- (void)stop;

@end

#ifdef VV_DEBUG
// 디버그 빌드 시험용(WI-18.001): VVMETAL_TEST_GUARD=spin:<초>면 CPU를 쓰며 돌고(감시가 끝내야 함), sleep:<초>면 CPU를 쓰지 않고
// 기다린다(감시가 끝내면 안 됨). 파이프라인 생성 코드가 감시를 시작한 바로 뒤에 부른다.
void VVMetalConversionGuardTestHook(void);
#endif

NS_ASSUME_NONNULL_END
