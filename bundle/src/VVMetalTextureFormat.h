// MTLPixelFormat → VkFormat 표 (WI-15.003, METAL-DESIGN §10.4).
#import <Metal/Metal.h>

#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    VkFormat format;
    uint32_t bytesPerPixel;           // 한 텍셀(압축 형식은 블록 하나)의 바이트. 깊이+스텐실 복합 형식은 Metal의 텍셀 크기
    VkImageAspectFlags aspects;       // 색, 깊이, 스텐실
    BOOL sRGB;
    BOOL alphaOnly;  // A8Unorm: R8로 저장하고 셰이더가 읽을 때 (0, 0, 0, R)로 스위즐한다(WI-15.007)
    BOOL compressed; // BC: 4×4 텍셀이 블록 하나(WI-30.006)
    // Depth24Unorm_Stencil8(WI-32.005): 장치에 D24S8이 없어 D32S8로 대체한 형식. 깊이 비교·표본은 float32라 같거나 더
    // 정확하지만, 깊이 면을 버퍼로 복사하면 24비트 정수가 아니어서 복사는 지원하지 않는다.
    BOOL depthSubstitute;
    // ASTC LDR(WI-32.005): 장치에 ASTC가 없어 RGBA8(sRGB는 RGBA8 sRGB)로 저장하고 올릴 때 블록을 푼다(VVAstcDecode.h).
    // 블록 한 변의 텍셀 수. 0이면 ASTC가 아니다. 저장 형식이 압축이 아니므로 compressed는 NO이고 크기는 텍셀 단위다.
    uint8_t astcWidth;
    uint8_t astcHeight;
} VVMetalFormatInfo;

// 지원하는 형식이면 YES. 비디오 형식(YUV), 깊이 24비트, BC가 아닌 압축 형식(ASTC·ETC·PVRTC)은 없다. BC는 장치가 지원할 때만
// 만들 수 있으므로 부르는 쪽이 features.textureCompressionBC를 본다.
BOOL VVMetalFormatLookup(MTLPixelFormat pixelFormat, VVMetalFormatInfo *info);

// 블록 한 변의 텍셀 수(압축하지 않은 형식은 1)
static inline uint32_t VVMetalFormatBlockSide(VVMetalFormatInfo info)
{
    return info.compressed ? 4 : 1;
}

// 텍셀 수 → 블록 수(끝의 일부만 찬 블록도 하나)
static inline NSUInteger VVMetalFormatBlocks(VVMetalFormatInfo info, NSUInteger texels)
{
    const NSUInteger side = VVMetalFormatBlockSide(info);
    return (texels + side - 1) / side;
}

// 뷰·복사에서 서로 바꿀 수 있는 BC 형식인지: Vulkan 형식 호환 묶음은 같은 BC 종류의 두 변형(UNORM·SRGB, UNORM·SNORM)이다.
static inline BOOL VVMetalFormatSameBlockClass(VVMetalFormatInfo a, VVMetalFormatInfo b)
{
    return a.compressed == b.compressed &&
           (!a.compressed || (a.format - VK_FORMAT_BC1_RGB_UNORM_BLOCK) / 2 == (b.format - VK_FORMAT_BC1_RGB_UNORM_BLOCK) / 2);
}

// 정수 색 형식: 0 아님, 1 부호 없음, 2 부호 있음. 지우는 값과 다중 표본 해결 방법이 실수 형식과 다르다(WI-30.007).
int VVMetalFormatIntegerKind(VkFormat format);

NS_ASSUME_NONNULL_END
