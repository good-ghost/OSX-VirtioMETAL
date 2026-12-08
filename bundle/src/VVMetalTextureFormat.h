// MTLPixelFormat → VkFormat 표 (WI-15.003, METAL-DESIGN §10.4).
#import <Metal/Metal.h>

#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    VkFormat format;
    uint32_t bytesPerPixel;           // 한 텍셀의 바이트(깊이+스텐실 복합 형식은 Metal의 텍셀 크기)
    VkImageAspectFlags aspects;       // 색, 깊이, 스텐실
    BOOL sRGB;
    BOOL alphaOnly;  // A8Unorm: R8로 저장하고 셰이더가 읽을 때 (0, 0, 0, R)로 스위즐한다(WI-15.007)
} VVMetalFormatInfo;

// 지원하는 형식이면 YES. 압축 형식, A8, 비디오 형식(YUV), 깊이 24비트는 아직 없다.
BOOL VVMetalFormatLookup(MTLPixelFormat pixelFormat, VVMetalFormatInfo *info);

NS_ASSUME_NONNULL_END
