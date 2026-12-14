// MTLFence (WI-29.009). 인코더 사이와 명령 버퍼 사이에 늘 장벽을 넣으므로(VVMetalRecording) fence가 지킬 순서는 이미 지켜진다.
// 객체는 앱이 만들고 넘길 수 있게만 있다.
#import <Metal/Metal.h>

NS_ASSUME_NONNULL_BEGIN

@interface VVMetalFence : NSObject <MTLFence>
- (instancetype)initWithDevice:(id<MTLDevice>)device NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

NS_ASSUME_NONNULL_END
