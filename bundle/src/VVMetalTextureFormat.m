// MTLPixelFormat → VkFormat 표 (WI-15.003).
//
// 범위: WI-15.001 관찰(BGRA8, RG8)과 계획(PHASE-PLAN-15 §WI-15.003)의 색 형식, 깊이·스텐실. 팩 형식은 비트 순서를 맞춰
// 고른다: Metal RGB10A2Unorm(R이 낮은 비트) = VK_FORMAT_A2B10G10R10_UNORM_PACK32, BGR10A2Unorm = A2R10G10B10,
// RG11B10Float = B10G11R11_UFLOAT, RGB9E5Float = E5B9G9R9_UFLOAT(Vulkan 팩 형식은 이름의 왼쪽이 높은 비트).
// Depth24Unorm_Stencil8은 AMD 장치가 지원하지 않아 뺀다.
#import "VVMetalTextureFormat.h"

static const VkImageAspectFlags kColorAspect = VK_IMAGE_ASPECT_COLOR_BIT;

typedef struct {
    MTLPixelFormat pixelFormat;
    VVMetalFormatInfo info;
} VVFormatEntry;

static const VVFormatEntry kFormats[] = {
    // A8Unorm은 Vulkan 기본 형식에 없어(VK_FORMAT_A8_UNORM은 maintenance5 확장) R8에 알파를 담는다
    {MTLPixelFormatA8Unorm, {VK_FORMAT_R8_UNORM, 1, kColorAspect, NO, YES}},
    {MTLPixelFormatR8Unorm, {VK_FORMAT_R8_UNORM, 1, kColorAspect, NO, NO}},
    {MTLPixelFormatR8Unorm_sRGB, {VK_FORMAT_R8_SRGB, 1, kColorAspect, YES, NO}},
    {MTLPixelFormatR8Snorm, {VK_FORMAT_R8_SNORM, 1, kColorAspect, NO, NO}},
    {MTLPixelFormatR8Uint, {VK_FORMAT_R8_UINT, 1, kColorAspect, NO, NO}},
    {MTLPixelFormatR8Sint, {VK_FORMAT_R8_SINT, 1, kColorAspect, NO, NO}},
    {MTLPixelFormatR16Unorm, {VK_FORMAT_R16_UNORM, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatR16Snorm, {VK_FORMAT_R16_SNORM, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatR16Uint, {VK_FORMAT_R16_UINT, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatR16Sint, {VK_FORMAT_R16_SINT, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatR16Float, {VK_FORMAT_R16_SFLOAT, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatRG8Unorm, {VK_FORMAT_R8G8_UNORM, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatRG8Unorm_sRGB, {VK_FORMAT_R8G8_SRGB, 2, kColorAspect, YES, NO}},
    {MTLPixelFormatRG8Snorm, {VK_FORMAT_R8G8_SNORM, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatRG8Uint, {VK_FORMAT_R8G8_UINT, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatRG8Sint, {VK_FORMAT_R8G8_SINT, 2, kColorAspect, NO, NO}},
    {MTLPixelFormatR32Uint, {VK_FORMAT_R32_UINT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatR32Sint, {VK_FORMAT_R32_SINT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatR32Float, {VK_FORMAT_R32_SFLOAT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRG16Unorm, {VK_FORMAT_R16G16_UNORM, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRG16Snorm, {VK_FORMAT_R16G16_SNORM, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRG16Uint, {VK_FORMAT_R16G16_UINT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRG16Sint, {VK_FORMAT_R16G16_SINT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRG16Float, {VK_FORMAT_R16G16_SFLOAT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA8Unorm, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA8Unorm_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO}},
    {MTLPixelFormatRGBA8Snorm, {VK_FORMAT_R8G8B8A8_SNORM, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA8Uint, {VK_FORMAT_R8G8B8A8_UINT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA8Sint, {VK_FORMAT_R8G8B8A8_SINT, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatBGRA8Unorm, {VK_FORMAT_B8G8R8A8_UNORM, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatBGRA8Unorm_sRGB, {VK_FORMAT_B8G8R8A8_SRGB, 4, kColorAspect, YES, NO}},
    {MTLPixelFormatRGB10A2Unorm, {VK_FORMAT_A2B10G10R10_UNORM_PACK32, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRGB10A2Uint, {VK_FORMAT_A2B10G10R10_UINT_PACK32, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatBGR10A2Unorm, {VK_FORMAT_A2R10G10B10_UNORM_PACK32, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRG11B10Float, {VK_FORMAT_B10G11R11_UFLOAT_PACK32, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRGB9E5Float, {VK_FORMAT_E5B9G9R9_UFLOAT_PACK32, 4, kColorAspect, NO, NO}},
    {MTLPixelFormatRG32Uint, {VK_FORMAT_R32G32_UINT, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRG32Sint, {VK_FORMAT_R32G32_SINT, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRG32Float, {VK_FORMAT_R32G32_SFLOAT, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA16Unorm, {VK_FORMAT_R16G16B16A16_UNORM, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA16Snorm, {VK_FORMAT_R16G16B16A16_SNORM, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA16Uint, {VK_FORMAT_R16G16B16A16_UINT, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA16Sint, {VK_FORMAT_R16G16B16A16_SINT, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA16Float, {VK_FORMAT_R16G16B16A16_SFLOAT, 8, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA32Uint, {VK_FORMAT_R32G32B32A32_UINT, 16, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA32Sint, {VK_FORMAT_R32G32B32A32_SINT, 16, kColorAspect, NO, NO}},
    {MTLPixelFormatRGBA32Float, {VK_FORMAT_R32G32B32A32_SFLOAT, 16, kColorAspect, NO, NO}},
    {MTLPixelFormatDepth16Unorm, {VK_FORMAT_D16_UNORM, 2, VK_IMAGE_ASPECT_DEPTH_BIT, NO, NO}},
    {MTLPixelFormatDepth32Float, {VK_FORMAT_D32_SFLOAT, 4, VK_IMAGE_ASPECT_DEPTH_BIT, NO, NO}},
    {MTLPixelFormatStencil8, {VK_FORMAT_S8_UINT, 1, VK_IMAGE_ASPECT_STENCIL_BIT, NO, NO}},
    {MTLPixelFormatDepth32Float_Stencil8,
     {VK_FORMAT_D32_SFLOAT_S8_UINT, 8, VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT, NO, NO}},
};

BOOL VVMetalFormatLookup(MTLPixelFormat pixelFormat, VVMetalFormatInfo *info)
{
    for (size_t i = 0; i < sizeof kFormats / sizeof kFormats[0]; i++) {
        if (kFormats[i].pixelFormat == pixelFormat) {
            *info = kFormats[i].info;
            return YES;
        }
    }
    return NO;
}
