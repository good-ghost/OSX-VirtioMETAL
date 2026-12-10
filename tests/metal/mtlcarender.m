// mtlcarender: Core Animation(CARenderer)이 우리 장치에 그린 결과를 기준과 비교한다 (WI-21.002, METAL-ANALYSIS MA-83·84).
//
// WindowServer의 렌더 결과 결함(글자 뒤 검은 상자, 재질, 모달)은 QuartzCore가 실행 중에 만든 셰이더와 렌더 상태에서 나온다.
// CARenderer로 층 트리를 우리 MTLTexture에 그리면 같은 QuartzCore 경로(셰이더 생성, NoCopy 이미지 복사, 흐림)를 허용 앱에서
// WindowServer 재부팅 없이 재현할 수 있다. 장면마다 기준과 다른 픽셀 수와 첫 차이를 보고한다.
//   기준: 층 트리를 CoreGraphics(-[CALayer renderInContext:])로 그린 결과(색·이미지·글자), 또는 손으로 계산한 값(혼합 필터).
//   S2(DontCare): 내용이 있는 텍스처에 불러오기 DontCare로 일부만 그렸을 때 나머지가 남는지(정보, Metal 정의상 정해지지 않음).
//
// 사용: VVMETAL_ENABLE=1 mtlcarender [장면 이름…]   (없으면 모두)
// 종료 코드: 0 = 모든 장면이 기준과 같음, 1 = 다른 장면 있음, 2 = 장치 없음.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#include <objc/message.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";
enum { kSize = 96 };
// CoreGraphics와 GPU의 반올림·안티에일리어싱 차이(채널 값)
static const int kTolerance = 6;
// 장면이 같다고 보는 다른 픽셀의 비율 상한(글자 가장자리 안티에일리어싱)
static const double kAllowedRatio = 0.01;

static int gScenes, gDifferent;

typedef struct {
    uint8_t b, g, r, a;
} Pixel;

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

static CGColorRef color(CGFloat r, CGFloat g, CGFloat b, CGFloat a)
{
    return (CGColorRef)CFAutorelease(CGColorCreateSRGB(r, g, b, a));
}

// CARenderer로 root를 우리 텍스처에 그리고 BGRA8 픽셀(위가 0번 줄)을 돌려준다. surface면 대상이 IOSurface 텍스처이고
// (WindowServer의 창·화면 표면과 같음, WI-22.001) 결과는 IOSurface 메모리에서 읽는다(되돌리기까지 거친 값).
static NSData *renderInto(id<MTLDevice> device, id<MTLCommandQueue> queue, CALayer *root, BOOL surface)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSize
                                                                                height:kSize mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    d.storageMode = surface ? MTLStorageModeManaged : MTLStorageModeShared;
    IOSurfaceRef ioSurface = NULL;
    if (surface) {
        NSDictionary *properties = @{
            (id)kIOSurfaceWidth : @(kSize), (id)kIOSurfaceHeight : @(kSize), (id)kIOSurfaceBytesPerElement : @4,
            (id)kIOSurfacePixelFormat : @(0x42475241) /* BGRA */
        };
        ioSurface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    }
    id<MTLTexture> target = surface ? [device newTextureWithDescriptor:d iosurface:ioSurface plane:0] : [device newTextureWithDescriptor:d];
    CARenderer *renderer = [CARenderer rendererWithMTLTexture:target options:@{kCARendererMetalCommandQueue : queue}];
    renderer.layer = root;
    renderer.bounds = CGRectMake(0, 0, kSize, kSize);
    [CATransaction flush];
    [renderer beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
    [renderer addUpdateRect:renderer.bounds];
    [renderer render];
    [renderer endFrame];
    // CARenderer는 같은 큐에 제출하므로 뒤에 넣은 빈 명령 버퍼가 끝나면 그리기도 끝났다
    id<MTLCommandBuffer> fence = [queue commandBuffer];
    [fence commit];
    [fence waitUntilCompleted];
    NSMutableData *pixels = [NSMutableData dataWithLength:kSize * kSize * 4];
    if (surface) {
        IOSurfaceLock(ioSurface, kIOSurfaceLockReadOnly, NULL);
        const size_t row = IOSurfaceGetBytesPerRow(ioSurface);
        for (int y = 0; y < kSize; y++) {
            memcpy((uint8_t *)pixels.mutableBytes + y * kSize * 4, (const uint8_t *)IOSurfaceGetBaseAddress(ioSurface) + y * row, kSize * 4);
        }
        IOSurfaceUnlock(ioSurface, kIOSurfaceLockReadOnly, NULL);
        CFRelease(ioSurface);
    } else {
        [target getBytes:pixels.mutableBytes bytesPerRow:kSize * 4 fromRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0];
    }
    return pixels;
}

static NSData *renderOnDevice(id<MTLDevice> device, id<MTLCommandQueue> queue, CALayer *root)
{
    return renderInto(device, queue, root, NO);
}

// CoreGraphics로 그린 기준(BGRA8 미리 곱한 알파, 위가 0번 줄).
static NSData *renderOnCPU(CALayer *root)
{
    NSMutableData *pixels = [NSMutableData dataWithLength:kSize * kSize * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, kSize, kSize, 8, kSize * 4, space,
                                                 kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    // CG 원점은 왼쪽 아래다. 층은 위가 원점인 것처럼 그려지게 뒤집는다(CARenderer 결과와 같은 방향).
    CGContextTranslateCTM(context, 0, kSize);
    CGContextScaleCTM(context, 1, -1);
    [root renderInContext:context];
    CGContextRelease(context);
    return pixels;
}

// 두 결과의 다른 픽셀 수. 첫 차이를 보고한다. flipped면 got을 위아래 뒤집어 비교한다.
static long countDifferent(NSData *got, NSData *want, BOOL flipped, BOOL print)
{
    const Pixel *g = got.bytes, *w = want.bytes;
    long different = 0;
    for (int y = 0; y < kSize; y++) {
        for (int x = 0; x < kSize; x++) {
            const Pixel a = g[(flipped ? kSize - 1 - y : y) * kSize + x], b = w[y * kSize + x];
            if (abs(a.r - b.r) > kTolerance || abs(a.g - b.g) > kTolerance || abs(a.b - b.b) > kTolerance ||
                abs(a.a - b.a) > kTolerance) {
                if (different == 0 && print) {
                    printf("    first difference at (%d,%d): got %u %u %u %u want %u %u %u %u (RGBA)\n", x, y, a.r, a.g, a.b, a.a, b.r,
                           b.g, b.b, b.a);
                }
                different++;
            }
        }
    }
    return different;
}

static void report(const char *name, NSData *got, NSData *want)
{
    gScenes++;
    // CARenderer 결과의 위아래 방향을 모르므로 둘 다 보고 가까운 쪽으로 판정한다
    const long straight = countDifferent(got, want, NO, NO), flipped = countDifferent(got, want, YES, NO);
    const BOOL useFlipped = flipped < straight;
    const long different = useFlipped ? flipped : straight;
    const BOOL same = different <= (long)(kSize * kSize * kAllowedRatio);
    printf("%s %s: %ld of %d pixels differ%s\n", same ? "same" : "DIFF", name, different, kSize * kSize, useFlipped ? " (flipped)" : "");
    if (!same) {
        countDifferent(got, want, useFlipped, YES);
        gDifferent++;
    }
}

// 손으로 계산한 기준: 배경 bg 위의 rect 안은 inside, 밖은 bg(위가 0번 줄, 층 좌표는 위가 원점으로 맞춘 뒤).
static NSData *expectedRect(Pixel bg, CGRect rect, Pixel inside)
{
    NSMutableData *pixels = [NSMutableData dataWithLength:kSize * kSize * 4];
    Pixel *p = pixels.mutableBytes;
    for (int y = 0; y < kSize; y++) {
        for (int x = 0; x < kSize; x++) {
            p[y * kSize + x] = CGRectContainsPoint(rect, CGPointMake(x + 0.5, y + 0.5)) ? inside : bg;
        }
    }
    return pixels;
}

static Pixel gray(double v)
{
    const uint8_t c = (uint8_t)lround(fmin(fmax(v, 0), 1) * 255);
    return (Pixel){c, c, c, 255};
}

static CALayer *rootWithBackground(CGColorRef background)
{
    CALayer *root = [CALayer layer];
    root.frame = CGRectMake(0, 0, kSize, kSize);
    root.backgroundColor = background;
    root.geometryFlipped = YES;  // 위가 원점(창 내용과 같은 방향)
    return root;
}

// 장면 1: 색 층과 둥근 모서리(기본 합성 셰이더)
static void sceneSolid(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    CALayer *root = rootWithBackground(color(1, 1, 1, 1));
    CALayer *box = [CALayer layer];
    box.frame = CGRectMake(16, 16, 64, 40);
    box.backgroundColor = color(0.2, 0.4, 0.8, 1);
    [root addSublayer:box];
    report("solid", renderOnDevice(device, queue, root), renderOnCPU(root));
}

// 장면 2: CGImage contents(QuartzCore copy_image_to_texture: NoCopy + 선형 텍스처, S5)
static void sceneImage(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    const size_t w = 32, h = 32;
    NSMutableData *bytes = [NSMutableData dataWithLength:w * h * 4];
    uint8_t *p = bytes.mutableBytes;
    for (size_t y = 0; y < h; y++) {
        for (size_t x = 0; x < w; x++) {
            uint8_t *t = p + (y * w + x) * 4;  // BGRA, 불투명 체커
            const BOOL odd = ((x / 8) + (y / 8)) % 2 != 0;
            t[0] = odd ? 200 : 20;
            t[1] = odd ? 60 : 180;
            t[2] = odd ? 30 : 240;
            t[3] = 255;
        }
    }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)bytes);
    CGImageRef image = CGImageCreate(w, h, 8, 32, w * 4, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CALayer *root = rootWithBackground(color(0, 0, 0, 1));
    CALayer *pic = [CALayer layer];
    // 원래 크기(32×32)로 둔다: 크기를 바꾸면 CoreGraphics 기준과 GPU의 필터가 달라 가장자리가 어긋난다
    pic.frame = CGRectMake(8, 8, 32, 32);
    pic.contents = (__bridge id)image;
    [root addSublayer:pic];
    report("image", renderOnDevice(device, queue, root), renderOnCPU(root));
    CGImageRelease(image);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
}

// 장면 3: 반투명 이미지(미리 곱한 알파) 위 겹침
static void sceneTranslucentImage(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    const size_t w = 16, h = 16;
    NSMutableData *bytes = [NSMutableData dataWithLength:w * h * 4];
    uint8_t *p = bytes.mutableBytes;
    for (size_t i = 0; i < w * h; i++) {
        p[i * 4 + 0] = 0;    // b
        p[i * 4 + 1] = 64;   // g (미리 곱함)
        p[i * 4 + 2] = 0;    // r
        p[i * 4 + 3] = 128;  // a
    }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)bytes);
    CGImageRef image = CGImageCreate(w, h, 8, 32, w * 4, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little,
                                     provider, NULL, false, kCGRenderingIntentDefault);
    CALayer *root = rootWithBackground(color(1, 1, 1, 1));
    CALayer *pic = [CALayer layer];
    pic.frame = CGRectMake(20, 20, 48, 48);
    pic.contents = (__bridge id)image;
    [root addSublayer:pic];
    report("translucent-image", renderOnDevice(device, queue, root), renderOnCPU(root));
    CGImageRelease(image);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
}

// 장면 3b: 회색·알파 이미지(부트 로고와 같은 RG8 경로, WI-26.001). 밝은 원 모양 가운데, 바깥은 투명.
// alpha면 회색+알파(16비트, 미리 곱한 알파 뒤), 아니면 회색만(8비트). 검은 바탕 위에 원래 크기로 둔다.
static void sceneGrayImage(id<MTLDevice> device, id<MTLCommandQueue> queue, BOOL alpha)
{
    const size_t w = 32, h = 32, bytesPerPixel = alpha ? 2 : 1;
    NSMutableData *bytes = [NSMutableData dataWithLength:w * h * bytesPerPixel];
    uint8_t *p = bytes.mutableBytes;
    for (size_t y = 0; y < h; y++) {
        for (size_t x = 0; x < w; x++) {
            const double dx = (double)x - 15.5, dy = (double)y - 15.5;
            const BOOL inside = dx * dx + dy * dy <= 10.0 * 10.0;
            uint8_t *t = p + (y * w + x) * bytesPerPixel;
            if (alpha) {
                t[0] = inside ? 230 : 0;
                t[1] = inside ? 255 : 0;
            } else {
                t[0] = inside ? 230 : 40;
            }
        }
    }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)bytes);
    CGImageRef image = CGImageCreate(w, h, 8, 8 * bytesPerPixel, w * bytesPerPixel, space,
                                     alpha ? (CGBitmapInfo)kCGImageAlphaPremultipliedLast : (CGBitmapInfo)kCGImageAlphaNone, provider, NULL, false,
                                     kCGRenderingIntentDefault);
    CALayer *root = rootWithBackground(color(0, 0, 0, 1));
    CALayer *pic = [CALayer layer];
    pic.frame = CGRectMake(8, 8, 32, 32);
    pic.contents = (__bridge id)image;
    [root addSublayer:pic];
    report(alpha ? "gray-alpha-image" : "gray-image", renderOnDevice(device, queue, root), renderOnCPU(root));
    CGImageRelease(image);
    CGDataProviderRelease(provider);
    CGColorSpaceRelease(space);
}

// 장면 4: 글자(CATextLayer, 글자 마스크·이미지 경로). 글자 밖은 배경이어야 함(검은 상자 S1·S5)
static void sceneText(id<MTLDevice> device, id<MTLCommandQueue> queue, CGFloat backgroundGray)
{
    CALayer *root = rootWithBackground(color(backgroundGray, backgroundGray, backgroundGray, 1));
    CATextLayer *text = [CATextLayer layer];
    text.frame = CGRectMake(4, 30, 88, 30);
    text.string = @"Recents";
    text.fontSize = 18;
    text.foregroundColor = color(0.1, 0.1, 0.1, 1);
    text.contentsScale = 1;
    [root addSublayer:text];
    report(backgroundGray >= 0.99 ? "text-on-white" : "text-on-gray", renderOnDevice(device, queue, root), renderOnCPU(root));
}

// 혼합 필터(CAFilter, 비공개 이름). 없으면 nil.
static id compositingFilter(NSString *type)
{
    Class cls = NSClassFromString(@"CAFilter");
    SEL make = NSSelectorFromString(@"filterWithType:");
    if (cls == Nil || ![cls respondsToSelector:make]) {
        return nil;
    }
    return ((id(*)(id, SEL, id))objc_msgSend)(cls, make, type);
}

// 장면 5·6: 셰이더 쪽 혼합(S1). 불투명 회색 v 사각형을 배경 위에 plusD·plusL로 합성.
//   plusD(어둡게 더하기): max(0, s + d - 1), plusL(밝게 더하기): min(1, s + d)
static void sceneBlend(id<MTLDevice> device, id<MTLCommandQueue> queue, NSString *type, double background, double value)
{
    id filter = compositingFilter(type);
    if (filter == nil) {
        printf("skip blend-%s: CAFilter not available\n", type.UTF8String);
        return;
    }
    CALayer *root = rootWithBackground(color(background, background, background, 1));
    CALayer *box = [CALayer layer];
    const CGRect rect = CGRectMake(24, 24, 48, 48);
    box.frame = rect;
    box.backgroundColor = color(value, value, value, 1);
    box.compositingFilter = filter;
    [root addSublayer:box];
    const double result = [type isEqualToString:@"plusD"] ? fmax(0, value + background - 1) : fmin(1, value + background);
    char name[64];
    snprintf(name, sizeof name, "blend-%s(%.2f on %.2f)", type.UTF8String, value, background);
    report(name, renderOnDevice(device, queue, root), expectedRect(gray(background), rect, gray(result)));
}

// 판정: 장면 이름과 결과
static void verdict(const char *name, BOOL ok, NSString *detail)
{
    gScenes++;
    printf("%s %s: %s\n", ok ? "same" : "DIFF", name, detail.UTF8String);
    if (!ok) {
        gDifferent++;
    }
}

// 4픽셀 폭 흑백 세로 줄 배경
static CALayer *stripedRoot(void)
{
    CALayer *root = rootWithBackground(color(0, 0, 0, 1));
    for (int i = 0; i < kSize / 4; i++) {
        CALayer *stripe = [CALayer layer];
        stripe.frame = CGRectMake(i * 4, 0, 2, kSize);
        stripe.backgroundColor = color(1, 1, 1, 1);
        [root addSublayer:stripe];
    }
    return root;
}

// 가운데 16×16의 밝기 범위: 흐렸다면 좁고(대략 0.5), 흐리지 않았다면 0·1이 섞임
static void judgeBlur(const char *name, NSData *got)
{
    const Pixel *p = got.bytes;
    int lo = 255, hi = 0;
    for (int y = 40; y < 56; y++) {
        for (int x = 40; x < 56; x++) {
            lo = MIN(lo, p[y * kSize + x].g);
            hi = MAX(hi, p[y * kSize + x].g);
        }
    }
    verdict(name, hi - lo < 64 && lo > 60 && hi < 196,
            [NSString stringWithFormat:@"center green %d..%d (blurred stripes average to about 128)", lo, hi]);
}

// 장면 7: 뒤 배경 흐림(S4). 줄무늬 위 가운데 층에 gaussianBlur backgroundFilters.
static void sceneBackdropBlur(id<MTLDevice> device, id<MTLCommandQueue> queue, BOOL surface)
{
    id blur = compositingFilter(@"gaussianBlur");
    if (blur == nil) {
        printf("skip backdrop-blur: CAFilter not available\n");
        return;
    }
    [blur setValue:@8 forKey:@"inputRadius"];
    CALayer *root = stripedRoot();
    CALayer *glass = [CALayer layer];
    glass.frame = CGRectMake(24, 24, 48, 48);
    glass.backgroundFilters = @[ blur ];
    glass.masksToBounds = YES;
    [root addSublayer:glass];
    judgeBlur(surface ? "backdrop-blur(iosurface)" : "backdrop-blur", renderInto(device, queue, root, surface));
}

// 장면 8: 뒤 배경 층(비공개 CABackdropLayer, WindowServer 재질과 같은 종류, WI-22.001)
static void sceneBackdropLayer(id<MTLDevice> device, id<MTLCommandQueue> queue, BOOL surface)
{
    Class backdropClass = NSClassFromString(@"CABackdropLayer");
    id blur = compositingFilter(@"gaussianBlur");
    if (backdropClass == Nil || blur == nil) {
        printf("skip backdrop-layer: CABackdropLayer or CAFilter not available\n");
        return;
    }
    [blur setValue:@8 forKey:@"inputRadius"];
    CALayer *root = stripedRoot();
    CALayer *backdrop = [backdropClass layer];
    backdrop.frame = CGRectMake(24, 24, 48, 48);
    backdrop.filters = @[ blur ];
    [root addSublayer:backdrop];
    judgeBlur(surface ? "backdrop-layer(iosurface)" : "backdrop-layer", renderInto(device, queue, root, surface));
}

// 장면 9: 반투명 더하기 혼합(plusL, Dock 구간에만 나온 One+One 파이프라인, MA-83). 미리 곱한 값을 더함: 0.2 + 0.3×0.5 = 0.35
static void sceneTranslucentAdd(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    id filter = compositingFilter(@"plusL");
    if (filter == nil) {
        printf("skip translucent-plusL: CAFilter not available\n");
        return;
    }
    CALayer *root = rootWithBackground(color(0.2, 0.2, 0.2, 1));
    CALayer *box = [CALayer layer];
    const CGRect rect = CGRectMake(24, 24, 48, 48);
    box.frame = rect;
    box.backgroundColor = color(0.3, 0.3, 0.3, 0.5);
    box.compositingFilter = filter;
    [root addSublayer:box];
    report("translucent-plusL(0.30x0.5 on 0.20)", renderOnDevice(device, queue, root), expectedRect(gray(0.2), rect, gray(0.35)));
}

// 장면 10: 모달과 같은 구성(둥근 모서리·그림자·반투명 흰 바탕 위 색 상자). 상자 가운데와 바탕 가운데 색을 본다.
static void sceneModal(id<MTLDevice> device, id<MTLCommandQueue> queue, BOOL surface)
{
    CALayer *root = rootWithBackground(color(0.3, 0.3, 0.3, 1));
    CALayer *sheet = [CALayer layer];
    sheet.frame = CGRectMake(12, 12, 72, 72);
    sheet.cornerRadius = 10;
    sheet.backgroundColor = color(1, 1, 1, 0.9);
    sheet.shadowOpacity = 0.5;
    sheet.shadowRadius = 6;
    sheet.shadowOffset = CGSizeMake(0, 3);
    CALayer *content = [CALayer layer];
    content.frame = CGRectMake(20, 36, 32, 16);
    content.backgroundColor = color(0.2, 0.5, 0.9, 1);
    [sheet addSublayer:content];
    [root addSublayer:sheet];
    NSData *got = renderInto(device, queue, root, surface);
    const Pixel *p = got.bytes;
    // 위아래 방향을 모르므로 상자(층 좌표 y 36..52 → 화면 y 48..64)를 두 방향에서 찾는다
    const Pixel boxA = p[56 * kSize + 48], boxB = p[(kSize - 1 - 56) * kSize + 48];
    const Pixel box = abs(boxA.b - 230) < abs(boxB.b - 230) ? boxA : boxB;
    const Pixel sheetBg = p[24 * kSize + 48];  // 위쪽 바탕(상자 밖, 모서리 밖)
    const int expectBg = (int)lround((0.9 + 0.1 * 0.3) * 255);
    const BOOL boxOK = abs(box.r - 51) <= kTolerance && abs(box.g - 128) <= kTolerance && abs(box.b - 230) <= kTolerance;
    const BOOL bgOK = abs(sheetBg.r - expectBg) <= kTolerance && abs(sheetBg.g - expectBg) <= kTolerance;
    verdict(surface ? "modal(iosurface)" : "modal", boxOK && bgOK,
            [NSString stringWithFormat:@"content %u %u %u (want 51 128 230), sheet %u %u %u (want %d)", box.r, box.g, box.b, sheetBg.r,
                                       sheetBg.g, sheetBg.b, expectBg]);
}

// S2: 내용이 있는 텍스처에 DontCare로 일부(가위)만 그렸을 때 나머지가 남는지. 정보(Metal 정의상 정해지지 않음).
// IOSurface contents (WI-23.006, MA-90): WindowServer의 창·메뉴 막대 표면처럼 층 내용이 IOSurface일 때. QuartzCore는
// 장치가 답한 정렬에 맞지 않는 줄 길이의 표면에서는 Metal 텍스처를 만들지 않았다("Row bytes (192) not 256 aligned").
// rowBytes를 직접 정한 BGRA 표면을 단색으로 채워 원래 크기로 놓고, 그 자리가 그 색인지 손 계산 기준과 비교한다.
static void sceneSurfaceContents(id<MTLDevice> device, id<MTLCommandQueue> queue, size_t rowBytes)
{
    enum { kSurfaceWidth = 44, kSurfaceHeight = 24, kOriginX = 10, kOriginY = 12 };
    const Pixel fill = {200, 100, 50, 255};
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth : @(kSurfaceWidth), (id)kIOSurfaceHeight : @(kSurfaceHeight), (id)kIOSurfaceBytesPerElement : @4,
        (id)kIOSurfaceBytesPerRow : @(rowBytes), (id)kIOSurfacePixelFormat : @(0x42475241) /* BGRA */
    };
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    char name[64];
    snprintf(name, sizeof name, "surface-contents(row %zu)", rowBytes);
    if (surface == NULL || IOSurfaceGetBytesPerRow(surface) != rowBytes) {
        verdict(name, NO, [NSString stringWithFormat:@"surface not created with row bytes %zu", rowBytes]);
        if (surface != NULL) {
            CFRelease(surface);
        }
        return;
    }
    IOSurfaceLock(surface, 0, NULL);
    for (int y = 0; y < kSurfaceHeight; y++) {
        Pixel *line = (Pixel *)((uint8_t *)IOSurfaceGetBaseAddress(surface) + y * rowBytes);
        for (int x = 0; x < kSurfaceWidth; x++) {
            line[x] = fill;
        }
    }
    IOSurfaceUnlock(surface, 0, NULL);
    CALayer *root = rootWithBackground(color(1, 1, 1, 1));
    CALayer *content = [CALayer layer];
    const CGRect frame = CGRectMake(kOriginX, kOriginY, kSurfaceWidth, kSurfaceHeight);
    content.frame = frame;
    content.contents = (__bridge id)surface;
    [root addSublayer:content];
    report(name, renderOnDevice(device, queue, root), expectedRect(gray(1), frame, fill));
    CFRelease(surface);
}

static void dontCareProbe(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:@"#include <metal_stdlib>\nusing namespace metal;\n"
                                                           "vertex float4 v(uint i [[vertex_id]]) { return float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0, 1); }\n"
                                                           "fragment float4 f() { return float4(0, 1, 0, 1); }\n"
                                                  options:nil
                                                    error:&error];
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [library newFunctionWithName:@"v"];
    pd.fragmentFunction = [library newFunctionWithName:@"f"];
    pd.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> pipeline = [device newRenderPipelineStateWithDescriptor:pd error:&error];
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSize
                                                                                height:kSize mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [device newTextureWithDescriptor:d];
    if (pipeline == nil || texture == nil) {
        printf("skip dontcare: setup failed\n");
        return;
    }
    NSMutableData *red = [NSMutableData dataWithLength:kSize * kSize * 4];
    for (int i = 0; i < kSize * kSize; i++) {
        ((Pixel *)red.mutableBytes)[i] = (Pixel){0, 0, 255, 255};
    }
    [texture replaceRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0 withBytes:red.bytes bytesPerRow:kSize * 4];
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass];
    [e setRenderPipelineState:pipeline];
    [e setScissorRect:(MTLScissorRect){0, 0, kSize / 2, kSize}];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    NSMutableData *got = [NSMutableData dataWithLength:kSize * kSize * 4];
    [texture getBytes:got.mutableBytes bytesPerRow:kSize * 4 fromRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0];
    const Pixel right = ((const Pixel *)got.bytes)[(kSize / 2) * kSize + kSize - 4];
    printf("info dontcare: untouched area after a DontCare pass is %u %u %u %u (RGBA, was red 255 0 0 255)\n", right.r, right.g, right.b,
           right.a);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "mtlcarender: no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        id<MTLCommandQueue> queue = [device newCommandQueue];
        NSSet<NSString *> *only = nil;
        if (argc > 1) {
            NSMutableSet *names = [NSMutableSet set];
            for (int i = 1; i < argc; i++) {
                [names addObject:@(argv[i])];
            }
            only = names;
        }
        BOOL (^want)(NSString *) = ^BOOL(NSString *name) {
            return only == nil || [only containsObject:name];
        };
        if (want(@"solid")) sceneSolid(device, queue);
        if (want(@"image")) sceneImage(device, queue);
        if (want(@"translucent")) sceneTranslucentImage(device, queue);
        if (want(@"gray")) {
            sceneGrayImage(device, queue, NO);
            sceneGrayImage(device, queue, YES);
        }
        if (want(@"text")) {
            sceneText(device, queue, 1.0);
            sceneText(device, queue, 0.85);
        }
        if (want(@"blend")) {
            sceneBlend(device, queue, @"plusD", 1.0, 0.6);
            sceneBlend(device, queue, @"plusD", 0.8, 0.6);
            sceneBlend(device, queue, @"plusL", 0.2, 0.3);
        }
        if (want(@"blur")) sceneBackdropBlur(device, queue, NO);
        // 재질 경로(WI-22.001)
        if (want(@"material")) {
            sceneBackdropBlur(device, queue, YES);
            sceneBackdropLayer(device, queue, NO);
            sceneBackdropLayer(device, queue, YES);
            sceneTranslucentAdd(device, queue);
            sceneModal(device, queue, NO);
            sceneModal(device, queue, YES);
        }
        // IOSurface 층 내용과 줄 길이 정렬(WI-23.006): 256 배수와 아닌 것(WindowServer에서 관찰한 192)
        if (want(@"surface")) {
            sceneSurfaceContents(device, queue, 256);
            sceneSurfaceContents(device, queue, 192);
        }
        if (want(@"dontcare")) dontCareProbe(device, queue);
        printf("scenes=%d different=%d\n", gScenes, gDifferent);
        return gDifferent == 0 ? 0 : 1;
    }
}
