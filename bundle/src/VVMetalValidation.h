// Metal 검증 레이어(MTL_DEBUG_LAYER=1) 연결 (WI-29.011, REQ-132, MU-17, MA-138).
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

// 이 프로세스에서 Metal API 검증(또는 셰이더 검증)이 켜졌는지. 장치를 초기화하기 전에도 쓸 수 있다.
BOOL VVMetalValidationEnabled(void);

// 검증 모드에서 앱에 보일 장치. Metal은 장치를 등록할 때 -[device _deviceWrapper]의 답을 목록에 넣고 nil이면 장치를 버린다.
// device를 감싼 MTLDebugDevice를 준다. 감쌀 수 없는 macOS 버전이면 device 자신을 주고(검증 없이 동작) 로그에 남긴다.
// 셰이더 검증(MTL_SHADER_VALIDATION=1)이 켜져 있으면 nil이다(지원하지 않음).
id _Nullable VVMetalValidationDevice(id<MTLDevice> device);

NS_ASSUME_NONNULL_END
