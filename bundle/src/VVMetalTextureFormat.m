// MTLPixelFormat → VkFormat 표 (WI-15.003).
//
// 범위: WI-15.001 관찰(BGRA8, RG8)과 계획(PHASE-PLAN-15 §WI-15.003)의 색 형식, 깊이·스텐실. 팩 형식은 비트 순서를 맞춰
// 고른다: Metal RGB10A2Unorm(R이 낮은 비트) = VK_FORMAT_A2B10G10R10_UNORM_PACK32, BGR10A2Unorm = A2R10G10B10,
// RG11B10Float = B10G11R11_UFLOAT, RGB9E5Float = E5B9G9R9_UFLOAT(Vulkan 팩 형식은 이름의 왼쪽이 높은 비트).
// Depth24Unorm_Stencil8은 AMD 장치가 지원하지 않아 D32_SFLOAT_S8_UINT로 대체한다(WI-32.005, MA-165).
#import "VVMetalTextureFormat.h"

static const VkImageAspectFlags kColorAspect = VK_IMAGE_ASPECT_COLOR_BIT;

typedef struct {
    MTLPixelFormat pixelFormat;
    VVMetalFormatInfo info;
} VVFormatEntry;

static const VVFormatEntry kFormats[] = {
    // A8Unorm은 Vulkan 기본 형식에 없어(VK_FORMAT_A8_UNORM은 maintenance5 확장) R8에 알파를 담는다
    {MTLPixelFormatA8Unorm, {VK_FORMAT_R8_UNORM, 1, kColorAspect, NO, YES, NO, NO, 0, 0}},
    {MTLPixelFormatR8Unorm, {VK_FORMAT_R8_UNORM, 1, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR8Unorm_sRGB, {VK_FORMAT_R8_SRGB, 1, kColorAspect, YES, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR8Snorm, {VK_FORMAT_R8_SNORM, 1, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR8Uint, {VK_FORMAT_R8_UINT, 1, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR8Sint, {VK_FORMAT_R8_SINT, 1, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR16Unorm, {VK_FORMAT_R16_UNORM, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR16Snorm, {VK_FORMAT_R16_SNORM, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR16Uint, {VK_FORMAT_R16_UINT, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR16Sint, {VK_FORMAT_R16_SINT, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR16Float, {VK_FORMAT_R16_SFLOAT, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG8Unorm, {VK_FORMAT_R8G8_UNORM, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG8Unorm_sRGB, {VK_FORMAT_R8G8_SRGB, 2, kColorAspect, YES, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG8Snorm, {VK_FORMAT_R8G8_SNORM, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG8Uint, {VK_FORMAT_R8G8_UINT, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG8Sint, {VK_FORMAT_R8G8_SINT, 2, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR32Uint, {VK_FORMAT_R32_UINT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR32Sint, {VK_FORMAT_R32_SINT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatR32Float, {VK_FORMAT_R32_SFLOAT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG16Unorm, {VK_FORMAT_R16G16_UNORM, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG16Snorm, {VK_FORMAT_R16G16_SNORM, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG16Uint, {VK_FORMAT_R16G16_UINT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG16Sint, {VK_FORMAT_R16G16_SINT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG16Float, {VK_FORMAT_R16G16_SFLOAT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA8Unorm, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA8Unorm_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA8Snorm, {VK_FORMAT_R8G8B8A8_SNORM, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA8Uint, {VK_FORMAT_R8G8B8A8_UINT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA8Sint, {VK_FORMAT_R8G8B8A8_SINT, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatBGRA8Unorm, {VK_FORMAT_B8G8R8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatBGRA8Unorm_sRGB, {VK_FORMAT_B8G8R8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGB10A2Unorm, {VK_FORMAT_A2B10G10R10_UNORM_PACK32, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGB10A2Uint, {VK_FORMAT_A2B10G10R10_UINT_PACK32, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatBGR10A2Unorm, {VK_FORMAT_A2R10G10B10_UNORM_PACK32, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG11B10Float, {VK_FORMAT_B10G11R11_UFLOAT_PACK32, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGB9E5Float, {VK_FORMAT_E5B9G9R9_UFLOAT_PACK32, 4, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG32Uint, {VK_FORMAT_R32G32_UINT, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG32Sint, {VK_FORMAT_R32G32_SINT, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRG32Float, {VK_FORMAT_R32G32_SFLOAT, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA16Unorm, {VK_FORMAT_R16G16B16A16_UNORM, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA16Snorm, {VK_FORMAT_R16G16B16A16_SNORM, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA16Uint, {VK_FORMAT_R16G16B16A16_UINT, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA16Sint, {VK_FORMAT_R16G16B16A16_SINT, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA16Float, {VK_FORMAT_R16G16B16A16_SFLOAT, 8, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA32Uint, {VK_FORMAT_R32G32B32A32_UINT, 16, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA32Sint, {VK_FORMAT_R32G32B32A32_SINT, 16, kColorAspect, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatRGBA32Float, {VK_FORMAT_R32G32B32A32_SFLOAT, 16, kColorAspect, NO, NO, NO, NO, 0, 0}},
    // BC 압축(WI-30.006). 값의 크기는 블록(4×4 텍셀) 하나다
    {MTLPixelFormatBC1_RGBA, {VK_FORMAT_BC1_RGBA_UNORM_BLOCK, 8, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC1_RGBA_sRGB, {VK_FORMAT_BC1_RGBA_SRGB_BLOCK, 8, kColorAspect, YES, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC2_RGBA, {VK_FORMAT_BC2_UNORM_BLOCK, 16, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC2_RGBA_sRGB, {VK_FORMAT_BC2_SRGB_BLOCK, 16, kColorAspect, YES, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC3_RGBA, {VK_FORMAT_BC3_UNORM_BLOCK, 16, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC3_RGBA_sRGB, {VK_FORMAT_BC3_SRGB_BLOCK, 16, kColorAspect, YES, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC4_RUnorm, {VK_FORMAT_BC4_UNORM_BLOCK, 8, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC4_RSnorm, {VK_FORMAT_BC4_SNORM_BLOCK, 8, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC5_RGUnorm, {VK_FORMAT_BC5_UNORM_BLOCK, 16, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC5_RGSnorm, {VK_FORMAT_BC5_SNORM_BLOCK, 16, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC6H_RGBFloat, {VK_FORMAT_BC6H_SFLOAT_BLOCK, 16, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC6H_RGBUfloat, {VK_FORMAT_BC6H_UFLOAT_BLOCK, 16, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC7_RGBAUnorm, {VK_FORMAT_BC7_UNORM_BLOCK, 16, kColorAspect, NO, NO, YES, NO, 0, 0}},
    {MTLPixelFormatBC7_RGBAUnorm_sRGB, {VK_FORMAT_BC7_SRGB_BLOCK, 16, kColorAspect, YES, NO, YES, NO, 0, 0}},
    {MTLPixelFormatDepth16Unorm, {VK_FORMAT_D16_UNORM, 2, VK_IMAGE_ASPECT_DEPTH_BIT, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatDepth32Float, {VK_FORMAT_D32_SFLOAT, 4, VK_IMAGE_ASPECT_DEPTH_BIT, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatStencil8, {VK_FORMAT_S8_UINT, 1, VK_IMAGE_ASPECT_STENCIL_BIT, NO, NO, NO, NO, 0, 0}},
    {MTLPixelFormatDepth32Float_Stencil8,
     {VK_FORMAT_D32_SFLOAT_S8_UINT, 8, VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT, NO, NO, NO, NO, 0, 0}},
    // Metal의 텍셀 크기는 4바이트(24비트 깊이 + 8비트 스텐실)
    {MTLPixelFormatDepth24Unorm_Stencil8,
     {VK_FORMAT_D32_SFLOAT_S8_UINT, 4, VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT, NO, NO, NO, YES, 0, 0}},
    // ASTC LDR(WI-32.005): RGBA8로 저장하고 올릴 때 푼다. 텍셀 하나는 저장 형식의 4바이트
    {MTLPixelFormatASTC_4x4_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 4, 4}},
    {MTLPixelFormatASTC_4x4_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 4, 4}},
    {MTLPixelFormatASTC_5x4_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 5, 4}},
    {MTLPixelFormatASTC_5x4_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 5, 4}},
    {MTLPixelFormatASTC_5x5_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 5, 5}},
    {MTLPixelFormatASTC_5x5_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 5, 5}},
    {MTLPixelFormatASTC_6x5_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 6, 5}},
    {MTLPixelFormatASTC_6x5_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 6, 5}},
    {MTLPixelFormatASTC_6x6_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 6, 6}},
    {MTLPixelFormatASTC_6x6_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 6, 6}},
    {MTLPixelFormatASTC_8x5_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 8, 5}},
    {MTLPixelFormatASTC_8x5_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 8, 5}},
    {MTLPixelFormatASTC_8x6_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 8, 6}},
    {MTLPixelFormatASTC_8x6_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 8, 6}},
    {MTLPixelFormatASTC_8x8_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 8, 8}},
    {MTLPixelFormatASTC_8x8_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 8, 8}},
    {MTLPixelFormatASTC_10x5_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 10, 5}},
    {MTLPixelFormatASTC_10x5_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 10, 5}},
    {MTLPixelFormatASTC_10x6_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 10, 6}},
    {MTLPixelFormatASTC_10x6_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 10, 6}},
    {MTLPixelFormatASTC_10x8_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 10, 8}},
    {MTLPixelFormatASTC_10x8_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 10, 8}},
    {MTLPixelFormatASTC_10x10_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 10, 10}},
    {MTLPixelFormatASTC_10x10_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 10, 10}},
    {MTLPixelFormatASTC_12x10_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 12, 10}},
    {MTLPixelFormatASTC_12x10_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 12, 10}},
    {MTLPixelFormatASTC_12x12_LDR, {VK_FORMAT_R8G8B8A8_UNORM, 4, kColorAspect, NO, NO, NO, NO, 12, 12}},
    {MTLPixelFormatASTC_12x12_sRGB, {VK_FORMAT_R8G8B8A8_SRGB, 4, kColorAspect, YES, NO, NO, NO, 12, 12}},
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

int VVMetalFormatIntegerKind(VkFormat format)
{
    switch (format) {
    case VK_FORMAT_R8_UINT:
    case VK_FORMAT_R16_UINT:
    case VK_FORMAT_R8G8_UINT:
    case VK_FORMAT_R32_UINT:
    case VK_FORMAT_R16G16_UINT:
    case VK_FORMAT_R8G8B8A8_UINT:
    case VK_FORMAT_A2B10G10R10_UINT_PACK32:
    case VK_FORMAT_R32G32_UINT:
    case VK_FORMAT_R16G16B16A16_UINT:
    case VK_FORMAT_R32G32B32A32_UINT:
        return 1;
    case VK_FORMAT_R8_SINT:
    case VK_FORMAT_R16_SINT:
    case VK_FORMAT_R8G8_SINT:
    case VK_FORMAT_R32_SINT:
    case VK_FORMAT_R16G16_SINT:
    case VK_FORMAT_R8G8B8A8_SINT:
    case VK_FORMAT_R32G32_SINT:
    case VK_FORMAT_R16G16B16A16_SINT:
    case VK_FORMAT_R32G32B32A32_SINT:
        return 2;
    default:
        return 0;
    }
}
