// 이 프로세스에 Metal 장치를 만들어도 되는지 판단한다 (WI-11.002, REQ-094, NFR-022, METAL-DESIGN §4).
#import <Foundation/Foundation.h>
#import <os/log.h>

NS_ASSUME_NONNULL_BEGIN

// 번들의 로그 (subsystem local.virtiovga.VirtioMetal, category device).
os_log_t VVMetalLog(void);

// +allocWithZone:의 첫 일로 부른다. 허용이면 YES, 아니면 이유를 로그에 남기고 NO.
// 판단 순서: 환경 변수 또는 허용 목록 → OS 빌드 → Metal 비공개 인터페이스 배치 → 커널 서비스.
// 허용 목록(WI-27.004, REQ-125): root 소유 파일 VV_METAL_ALLOW_LIST_PATH에 번들 ID가 있는 앱. 시스템 실행 파일(/System)과
// Apple 번들 ID는 목록에 있어도 허용하지 않는다. 목록 파일이 없으면 lstat 하나로 끝난다.
// 환경 변수가 없으면 다른 호출 없이 바로 NO다(번들은 거의 모든 GUI 프로세스에 로드됨, MA-16·18).
// WindowServer는 환경 변수 대신 커널 서비스 속성 VVMetalWindowServer(boot-arg vvideo_metal_ws=1)가 있을 때만 허용한다
// (WI-14.002, REQ-116). 그 밖의 조건(OS 빌드 등)은 같다.
BOOL VVMetalProcessIsAllowed(void);

// 관찰 기록을 켤지(WI-14.002, REQ-115): VVMETAL_OBSERVE=1이거나 WindowServer로 허용됐을 때. 허용 판단 뒤에 부른다.
BOOL VVMetalObservationRequested(void);

// 이 프로세스를 WindowServer로 허용했는지(WI-14.008). 그렇다면 Venus 연결을 가속기 서비스로 연다.
BOOL VVMetalAllowedAsWindowServer(void);
// 이 프로세스가 매핑할 수 있는 호스트 창(바이트). 커널 서비스 속성에서 처음 한 번 읽는다(WI-29.006). 장치를 허용한 뒤에 부른다.
uint64_t VVMetalWindowQuota(void);

#ifdef VV_DEBUG
// 디버그 빌드 시험용: VVMETAL_TEST_INIT_FAIL=1이면 -initWithAcceleratorPort:가 실패 경로를 탄다(MU-16).
BOOL VVMetalTestInitFailure(void);
#endif

NS_ASSUME_NONNULL_END
