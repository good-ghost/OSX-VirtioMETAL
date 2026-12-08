// 렌더 상태 기록 (WI-21.001, METAL-ANALYSIS MA-83). debug 번들에만 있다.
//
// WindowServer의 렌더 결과 결함(글자 뒤 검은 상자, 재질, 모달)을 좁히려고, 구간마다 그리기·dispatch에 쓰인 파이프라인과
// 처음 보는 텍스처 뷰 같은 사건을 os_log(category "trace")에 남긴다. 구간은 표시 파일(/private/tmp/vvmetal-mark의 첫 줄)로
// 나눈다: 사용자가 `echo focus > /private/tmp/vvmetal-mark`처럼 바꾸면 앞 구간의 그리기 수를 남기고 새 구간을 시작한다.
// 표시 파일이 없으면 구간 이름은 "-"이고 10초마다 남긴다.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef VV_DEBUG
// 그리기·dispatch 하나에 쓰인 파이프라인(요지 문자열)을 지금 구간에 센다.
void VVMetalTraceDraw(NSString *pipeline);
// 처음 나오는 사건(텍스처 뷰 등)을 한 번씩 남긴다(최대 개수 안에서).
void VVMetalTraceEvent(NSString *event);
// 시각 기록(WI-23.001): 로그인 전후 화면 합성이 언제 바뀌는지 보려고, 키마다 1초 단위로 세어 그 초가 지나면
// "tick" 한 줄로 남긴다. 아무 일도 없는 초는 남기지 않으므로, tick이 끊긴 곳이 멈춘 시각이다.
void VVMetalTraceTick(NSString *key);
// 시각 기록(WI-23.001): 드문 사건(큰 IOSurface 이미지·명령 큐의 만들기와 해제)을 매번 남긴다.
void VVMetalTraceTimeline(NSString *event);
#endif

NS_ASSUME_NONNULL_END
