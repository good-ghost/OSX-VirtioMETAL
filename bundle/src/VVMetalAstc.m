// ASTC 텍스처 올리기 (WI-32.005, METAL-DESIGN §10.8, MA-169). 설명은 VVMetalAstc.h.
#import "VVMetalAstc.h"

#import "VVAstcDecode.h"

NSData *VVMetalAstcDecodeRegion(VVMetalFormatInfo info, MTLOrigin origin, MTLSize size, NSUInteger levelWidth, NSUInteger levelHeight,
                                const void *blocks, NSUInteger bytesPerRow, NSUInteger bytesPerImage, NSString **reason)
{
    const NSUInteger bw = info.astcWidth, bh = info.astcHeight;
    // Metal 규칙: 원점은 블록 경계, 크기는 블록 배수(텍스처 가장자리에 닿는 블록만 예외)
    if (bw == 0 || origin.x % bw != 0 || origin.y % bh != 0 ||
        (size.width % bw != 0 && origin.x + size.width != levelWidth) || (size.height % bh != 0 && origin.y + size.height != levelHeight)) {
        if (reason != NULL) {
            *reason = [NSString stringWithFormat:@"ASTC %lux%lu region (%lu,%lu %lux%lu) is not block aligned", (unsigned long)bw,
                                                 (unsigned long)bh, (unsigned long)origin.x, (unsigned long)origin.y,
                                                 (unsigned long)size.width, (unsigned long)size.height];
        }
        return nil;
    }
    const NSUInteger blocksWide = (size.width + bw - 1) / bw, blocksHigh = (size.height + bh - 1) / bh;
    if (bytesPerRow < blocksWide * VV_ASTC_BLOCK_BYTES || (size.depth > 1 && bytesPerImage < bytesPerRow * blocksHigh)) {
        if (reason != NULL) {
            *reason = [NSString stringWithFormat:@"ASTC row %lu or image %lu bytes too small", (unsigned long)bytesPerRow,
                                                 (unsigned long)bytesPerImage];
        }
        return nil;
    }
    const NSUInteger rowBytes = size.width * 4;
    NSMutableData *texels = [NSMutableData dataWithLength:rowBytes * size.height * size.depth];
    uint8_t decoded[VV_ASTC_MAX_TEXELS * 4];
    const int srgb = info.sRGB ? 1 : 0;
    for (NSUInteger z = 0; z < size.depth; z++) {
        for (NSUInteger by = 0; by < blocksHigh; by++) {
            for (NSUInteger bx = 0; bx < blocksWide; bx++) {
                const uint8_t *block = (const uint8_t *)blocks + z * bytesPerImage + by * bytesPerRow + bx * VV_ASTC_BLOCK_BYTES;
                (void)vv_astc_decode_block(block, (unsigned)bw, (unsigned)bh, srgb, decoded);  // 잘못된 블록은 사양대로 마젠타
                // 영역 안에 드는 텍셀만 옮긴다(가장자리 블록의 넘치는 텍셀은 버린다)
                for (NSUInteger ty = 0; ty < bh && by * bh + ty < size.height; ty++) {
                    const NSUInteger x0 = bx * bw;
                    const NSUInteger count = MIN(bw, size.width - x0);
                    memcpy((uint8_t *)texels.mutableBytes + z * rowBytes * size.height + (by * bh + ty) * rowBytes + x0 * 4,
                           decoded + ty * bw * 4, count * 4);
                }
            }
        }
    }
    return texels;
}
