// ASTC 텍스처 올리기 (WI-32.005, METAL-DESIGN §10.8, MA-169). 블록 해독은 VVAstcDecode.h.
#import <Metal/Metal.h>

#import "VVMetalTextureFormat.h"

NS_ASSUME_NONNULL_BEGIN

// 앱이 준 ASTC 블록(줄·층 간격은 블록 단위 바이트)을 size 텍셀의 빈틈 없는 RGBA8로 푼다. 원점이 블록 경계가 아니면 nil이고
// reason을 채운다(Metal도 블록 경계를 요구한다). levelWidth·levelHeight는 그 mipmap 단계의 크기(가장자리 블록 확인용).
NSData *_Nullable VVMetalAstcDecodeRegion(VVMetalFormatInfo info, MTLOrigin origin, MTLSize size, NSUInteger levelWidth,
                                          NSUInteger levelHeight, const void *blocks, NSUInteger bytesPerRow, NSUInteger bytesPerImage,
                                          NSString *_Nullable *_Nullable reason);

// 블록 단위 줄 수(높이를 블록 높이로 올림)
static inline NSUInteger VVMetalAstcBlockRows(VVMetalFormatInfo info, NSUInteger height)
{
    return info.astcHeight != 0 ? (height + info.astcHeight - 1) / info.astcHeight : height;
}

NS_ASSUME_NONNULL_END
