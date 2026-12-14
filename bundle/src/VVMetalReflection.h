// 파이프라인의 인자 정보(reflection, WI-29.010, METAL-DESIGN §3.3).
// Metal은 함수 객체의 인자 정보를 장치의 컴파일러 연결에서 얻는데 우리 장치에는 그것이 없다(MA-136). 변환기가 AIR에서 읽은
// 이름·형식으로 공개 클래스의 하위 클래스 객체를 만든다.
#import <Metal/Metal.h>

#include "vvair2spv/vvair2spv.h"

NS_ASSUME_NONNULL_BEGIN

// 변환 결과의 인자마다 MTLArgument의 하위 클래스이면서 종류에 맞는 MTLBinding 프로토콜을 따르는 객체(선언 순서).
NSArray *VVMetalBindingsFromResult(const vvair2spv_result *result);

MTLComputePipelineReflection *VVMetalComputeReflection(NSArray *bindings);
MTLRenderPipelineReflection *VVMetalRenderReflection(NSArray *vertexBindings, NSArray *fragmentBindings);

NS_ASSUME_NONNULL_END
