// 이 프로세스에 Metal 장치를 만들어도 되는지 판단한다 (WI-11.002, REQ-094, NFR-022, METAL-DESIGN §4).
#import <Foundation/Foundation.h>
#import <os/log.h>

NS_ASSUME_NONNULL_BEGIN

// 번들의 로그 (subsystem local.virtiovga.VirtioMetal, category device).
os_log_t VVMetalLog(void);

// +allocWithZone:의 첫 일로 부른다. 허용이면 YES, 아니면 이유를 로그에 남기고 NO.
// 판단 순서: 환경 변수 → OS 빌드 → Metal 비공개 인터페이스 배치 → 커널 서비스.
// 환경 변수가 없으면 다른 호출 없이 바로 NO다(번들은 거의 모든 GUI 프로세스에 로드됨, MA-16·18).
// WindowServer는 환경 변수 대신 커널 서비스 속성 VVMetalWindowServer(boot-arg vvideo_metal_ws=1)가 있을 때만 허용한다
// (WI-14.002, REQ-116). 그 밖의 조건(OS 빌드 등)은 같다.
BOOL VVMetalProcessIsAllowed(void);

// 관찰 기록을 켤지(WI-14.002, REQ-115): VVMETAL_OBSERVE=1이거나 WindowServer로 허용됐을 때. 허용 판단 뒤에 부른다.
BOOL VVMetalObservationRequested(void);

// 이 프로세스를 WindowServer로 허용했는지(WI-14.008). 그렇다면 Venus 연결을 가속기 서비스로 연다.
BOOL VVMetalAllowedAsWindowServer(void);

#ifdef VV_DEBUG
// 디버그 빌드 시험용: VVMETAL_TEST_INIT_FAIL=1이면 -initWithAcceleratorPort:가 실패 경로를 탄다(MU-16).
BOOL VVMetalTestInitFailure(void);
#endif

NS_ASSUME_NONNULL_END
