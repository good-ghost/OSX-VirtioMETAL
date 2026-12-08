// metallib 사전 검사 (WI-13.002b, REQ-101, AC-17).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Metal은 망가진 metallib 일부(함수 종류가 알 수 없는 값 등)에서 오류를 돌려주지 않고 내부 assert로 앱을 끝낸다
// (METAL-ANALYSIS MA-45). 번들은 라이브러리를 Metal에 넘기기 전에 이 검사로 그런 입력을 걸러 nil과 NSError로 끝낸다
// (2026-12-04 사용자 결정 "metallib 사전 검증 추가").
//
// 검사하는 것은 Apple 도구(metal-readobj)가 우리 파일에 대해 보여 준 필드뿐이다(MA-47, NFR-020). 매직이 MTLB가 아닌
// 형식(fat 파일, 바이너리 아카이브)은 검사하지 않는다(nil을 돌려줌). 그런 파일은 Metal이 스스로 판단한다.
// 돌려주는 값: nil = 통과 또는 검사하지 않는 형식, 아니면 거부 이유(로그와 오류 설명에 씀).
NSString *_Nullable VVMetalLibraryRejectionReason(const uint8_t *bytes, size_t length);

// Metal이 해석할 수 없는 metallib에 돌려주는 것과 같은 도메인·코드(MTLLibraryErrorDomain, MTLLibraryErrorUnsupported,
// "Invalid library file")에 거부 이유를 붙인 오류.
NSError *VVMetalInvalidLibraryError(NSString *reason);

NS_ASSUME_NONNULL_END
