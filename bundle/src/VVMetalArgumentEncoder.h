// MTLArgumentEncoder 구현 (WI-30.010, REQ-136, METAL-DESIGN §5.11). argument buffer Tier 1 범위: 버퍼, 텍스처, 샘플러, 상수.
#import <Metal/Metal.h>

#import "VVMetalBlitEncoder.h"

NS_ASSUME_NONNULL_BEGIN

@interface VVMetalArgumentEncoder : NSObject <MTLArgumentEncoder>

// 함수의 [[buffer(index)]]가 가리키는 구조체의 자리 배치로 만든다. 배치는 AIR 메타데이터에서 읽는다. 그 인자가 argument buffer가
// 아니거나 읽지 못하면 nil이고 이유를 로그에 남긴다. reflection이 NULL이 아니면 그 인자의 정보를 준다.
+ (nullable instancetype)encoderWithDevice:(id<MTLDevice>)device
                                  function:(id<MTLFunction>)function
                               bufferIndex:(NSUInteger)index
                                reflection:(id _Nullable __autoreleasing *_Nullable)reflection;  // MTLArgument

// 서술자 배열로 만든다(-[MTLDevice newArgumentEncoderWithArguments:]). 자리는 번호 순서로 자연 정렬해 놓는다.
+ (nullable instancetype)encoderWithDevice:(id<MTLDevice>)device arguments:(NSArray<MTLArgumentDescriptor *> *)arguments;

- (instancetype)init NS_UNAVAILABLE;

@end

// 함수 객체는 Metal의 클래스라 -newArgumentEncoderWithBufferIndex:가 우리 장치를 거치지 않고, 인자 정보가 없는 함수에서 앱을
// 중단시킨다(MA-148). 함수 클래스에 이 선택자를 더해 우리 장치의 함수만 위의 생성자로 보낸다. 장치를 만들 때 한 번 부른다.
void VVMetalInstallArgumentEncoderHook(void);

NS_ASSUME_NONNULL_END
