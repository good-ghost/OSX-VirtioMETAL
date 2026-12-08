// 관찰 기록 (WI-14.002, REQ-115, NFR-020): 다른 프로세스(QuartzCore 시험 앱, WindowServer)가 우리 장치와 객체에
// 무엇을 부르는지 남긴다. 우리 코드가 자기에게 들어온 호출만 기록하고, Apple 코드는 읽거나 바꾸지 않는다.
//
// 방식: 번들 클래스(와 장치가 물려받은 _MTLDevice)의 인스턴스 메서드를 공개 런타임 API로 _objc_msgForward에 돌리고,
// forwardInvocation:에서 기록한 뒤 원래 구현(별칭 선택자)을 부른다. 기록은 os_log(category observe)로 남기며 같은
// 선택자는 1, 2, 4, 8 … 번째 호출에서만 남긴다(로그 폭주 방지, PHASE-PLAN-14 P14-R3). respondsToSelector:에 NO로
// 답한 질문과 인식하지 못한 선택자도 남긴다. 정리는 scripts/metal-observe.sh.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// VVMetalObservationRequested()일 때 장치를 만들기 전에 한 번 부른다. 두 번째 호출부터는 아무 일도 하지 않는다.
void VVMetalObserveInstall(void);

NS_ASSUME_NONNULL_END
