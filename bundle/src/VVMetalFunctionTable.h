// 함수 테이블과 함수 핸들 (WI-32.004, REQ-139, METAL-DESIGN §10.8).
//
// SPIR-V에는 함수 포인터가 없어, 변환기가 테이블 호출을 "칸의 함수 번호 → 연결 함수 직접 호출" 분기로 바꾼다
// (converter AirReader rewriteFunctionTableCalls). 함수 번호는 파이프라인이 변환기에 넘긴 연결 함수 목록의 순번 + 1이고,
// 0은 빈 칸이다. 테이블은 칸마다 8바이트(아래 32비트가 번호)인 Shared 버퍼이고, compute 인코더가 그 버퍼를 테이블의 버퍼
// 번호에 묶는다. 렌더 단계의 테이블, 교차(raytracing) 테이블, 셰이더 밖에서 만든 함수의 실행 중 추가는 지원하지 않는다.
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

@class VVMetalBuffer;

@interface VVMetalFunctionHandle : NSObject <MTLFunctionHandle>
- (instancetype)initWithFunction:(id<MTLFunction>)function number:(uint32_t)number device:(id<MTLDevice>)device;
- (instancetype)init NS_UNAVAILABLE;
// 테이블 칸에 넣는 함수 번호(1부터)
@property(nonatomic, readonly) uint32_t number;
@end

@interface VVMetalVisibleFunctionTable : NSObject <MTLVisibleFunctionTable>
// 칸 수가 0이거나 버퍼를 만들지 못하면 nil.
+ (nullable instancetype)tableWithDevice:(id<MTLDevice>)device functionCount:(NSUInteger)count;
- (instancetype)init NS_UNAVAILABLE;
// 셰이더에 묶는 버퍼(칸마다 8바이트)
@property(nonatomic, readonly) VVMetalBuffer *vvBuffer;
@end

NS_ASSUME_NONNULL_END
