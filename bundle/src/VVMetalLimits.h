// _MTLDevice의 _limits 구조체를 런타임 메타데이터로 확인하고 채운다 (WI-11.002, METAL-ANALYSIS MA-31·32).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// _MTLDevice의 _limits ivar 인코딩이 이 번들이 아는 배치(필드 65개, 264바이트. macOS 13은 마지막 필드가 없는 64개, 264바이트.
// 지원 타입 I·f·Q)와 같으면 YES.
// 다르면 reason에 이유를 담고 NO. 다른 macOS 빌드에서 구조가 바뀌었을 때 잘못된 메모리를 쓰지 않기 위해서다(NFR-022).
BOOL VVMetalLimitsLayoutIsKnown(NSString *_Nullable *_Nullable reason);

// 표의 값을 덮어쓸 항목(Vulkan 장치에서 계산한 값, WI-11.003).
typedef struct {
    const char *name;
    double value;
} VVMetalLimitOverride;

// device의 _limits를 0으로 지운 뒤 이 번들의 한계값 표로 채우고, overrides에 있는 필드는 그 값으로 쓴다.
// 배치 확인(VVMetalLimitsLayoutIsKnown)을 통과한 뒤에만 부른다. 반환값은 쓴 필드 수다.
unsigned VVMetalFillLimits(id device, const VVMetalLimitOverride *_Nullable overrides, size_t overrideCount);

// 표의 값 하나를 돌려준다(장치의 공개 속성과 _limits가 같은 값을 쓰게 하려고). 없으면 0.
uint64_t VVMetalLimitValue(const char *name);

NS_ASSUME_NONNULL_END
