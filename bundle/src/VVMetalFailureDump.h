// 변환 실패 진단 (WI-16.001, REQ-118, METAL-ANALYSIS MA-64).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// WindowServer의 합성기는 QuartzCore가 실행 중에 만든 셰이더로 파이프라인을 만들고, 그 변환이 실패하면 중단한다(MA-64).
// 그 셰이더는 디스크에 없으므로, 변환에 실패한 함수의 AIR 비트코드를 실패 이유와 함께 남겨 리눅스 변환기로 재현한다.
//
// debug 빌드에서만 동작하고(release에서는 아무것도 하지 않음), 켬 조건은 VVMETAL_DUMP_FAILED=1이거나 WindowServer로
// 허용됐을 때다(WindowServer는 환경 변수를 받을 수 없음, REQ-116). 같은 비트코드는 프로세스마다 한 번만 남긴다.
//
// 남기는 곳: VVMETAL_DUMP_DIR, /private/tmp/vvmetal-failed, 프로세스 임시 폴더의 vvmetal-failed 순으로 처음 쓸 수 있는 폴더.
// 샌드박스 때문에 모두 실패하면(또는 시험용 VVMETAL_DUMP_LOG_ONLY=1) 비트코드를 base64로 나눠 os_log(category "dump")에 남긴다(PHASE-PLAN-16 P16-R2).
// 수집은 scripts/metal-failed.sh.
void VVMetalDumpFailedFunction(NSString *functionName, NSData *bitcode, NSString *reason);

NS_ASSUME_NONNULL_END
