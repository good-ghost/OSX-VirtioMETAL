// mtlrender: 렌더 파이프라인·렌더 패스·렌더 인코더를 시험한다 (WI-15.006, REQ-111, METAL-DESIGN §10.5).
// 셰이더는 newLibraryWithSource:로 컴파일한다(변환기 경로). 결과 이미지를 CPU 기준과 비교한다:
// 지우기, 단색 삼각형(vertex_id), 정점 버퍼 색 보간, 텍스처를 입힌 사각형(정점 서술자, 색인 그리기, setVertexBytes),
// 3D 텍스처 표본(WI-19.001), topology class를 지정하지 않은 파이프라인의 삼각형·선·점(WI-19.002), 렌더 장벽 뒤 렌더 대상
// 읽기(WI-21.003), 혼합, 깊이 판정, IOSurface 렌더 대상(완료 뒤 IOSurface 메모리), 점·uint 텍스처(WI-16.003), 사용 오류(형식 불일치·빠진 버퍼)가 명령 버퍼 오류인지,
// 반복 뒤 번들 자원이 남지 않는지.
//
// 사용: VVMETAL_ENABLE=1 mtlrender [반복 수]   (기본 100, 설치한 번들로 시험)
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// 비교 블록은 모두 (x, y, want) 서명이라 쓰지 않는 좌표가 있다.
#pragma clang diagnostic ignored "-Wunused-parameter"

static const char *const kDeviceName = "Virtio GPU";
static const char *const kBundleExecutable = "/Library/GPUBundles/VirtioMetal.bundle/Contents/MacOS/VirtioMetal";
static const long kDefaultIterations = 100;
static const long kMaxIterations = 100000;
enum { kSize = 64 };
// 8비트 정규화 값의 반올림·보간 차이 허용(1~2단계)
static const int kTolerance = 2;
// 삼각형 변에서 이 거리(픽셀)보다 가까운 픽셀은 판정하지 않는다
static const float kEdgeMargin = 0.75f;

static int gChecks, gFailures;

static void check(BOOL condition, NSString *what)
{
    gChecks++;
    if (!condition) {
        gFailures++;
        printf("FAIL %s\n", what.UTF8String);
    }
}

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

static long bundleCount(const char *symbol)
{
    void *handle = dlopen(kBundleExecutable, RTLD_NOLOAD | RTLD_LAZY);
    long (*count)(void) = handle != NULL ? (long (*)(void))dlsym(handle, symbol) : NULL;
    return count != NULL ? count() : -1;
}

static NSString *const kShaders = @
    "#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "struct Varyings { float4 position [[position]]; float4 color; float2 uv; };\n"
    "vertex float4 fullscreen_vertex(uint vid [[vertex_id]], constant float &z [[buffer(0)]]) {\n"
    "    return float4(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0, z, 1.0);\n"
    "}\n"
    "fragment float4 constant_fragment(constant float4 &color [[buffer(0)]]) { return color; }\n"
    "struct ColorVertex { float2 position; float4 color; };\n"
    "vertex Varyings color_vertex(const device ColorVertex *v [[buffer(0)]], uint vid [[vertex_id]]) {\n"
    "    Varyings out; out.position = float4(v[vid].position, 0.0, 1.0); out.color = v[vid].color; out.uv = 0; return out;\n"
    "}\n"
    "fragment float4 color_fragment(Varyings in [[stage_in]]) { return in.color; }\n"
    "struct TexturedIn { float2 position [[attribute(0)]]; float2 uv [[attribute(1)]]; };\n"
    "vertex Varyings textured_vertex(TexturedIn in [[stage_in]], constant float2 &scale [[buffer(1)]]) {\n"
    "    Varyings out; out.position = float4(in.position * scale, 0.0, 1.0); out.color = 1; out.uv = in.uv; return out;\n"
    "}\n"
    "fragment float4 textured_fragment(Varyings in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) {\n"
    "    return t.sample(s, in.uv);\n"
    "}\n"
    "struct PlainOut { float4 position [[position]]; float size [[point_size]]; };\n"
    "vertex PlainOut plain_vertex(const device float2 *p [[buffer(0)]], uint vid [[vertex_id]]) {\n"
    "    PlainOut out; out.position = float4(p[vid], 0.0, 1.0); out.size = 3.0; return out;\n"
    "}\n"
    "fragment float4 darker_fragment(float4 position [[position]], texture2d<float> target [[texture(0)]],\n"
    "                                constant float &value [[buffer(0)]]) {\n"
    "    float4 d = target.read(uint2(position.xy));\n"
    "    return float4(max(d.rgb + value - 1.0, 0.0), 1.0);\n"
    "}\n"
    "fragment float4 volume_fragment(Varyings in [[stage_in]], texture3d<float> t [[texture(0)]], sampler s [[sampler(0)]],\n"
    "                                constant float &w [[buffer(0)]]) {\n"
    "    return t.sample(s, float3(in.uv, w));\n"
    "}\n";

static id<MTLLibrary> gLibrary;

static id<MTLRenderPipelineState> pipeline(id<MTLDevice> device, NSString *vertex, NSString *fragment, MTLPixelFormat color,
                                           MTLPixelFormat depth, BOOL blend, MTLVertexDescriptor *vertexDescriptor)
{
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:vertex];
    d.fragmentFunction = [gLibrary newFunctionWithName:fragment];
    d.colorAttachments[0].pixelFormat = color;
    d.depthAttachmentPixelFormat = depth;
    d.vertexDescriptor = vertexDescriptor;
    if (blend) {
        d.colorAttachments[0].blendingEnabled = YES;
        d.colorAttachments[0].sourceRGBBlendFactor = MTLBlendFactorSourceAlpha;
        d.colorAttachments[0].destinationRGBBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
        d.colorAttachments[0].sourceAlphaBlendFactor = MTLBlendFactorOne;
        d.colorAttachments[0].destinationAlphaBlendFactor = MTLBlendFactorZero;
    }
    NSError *error = nil;
    id<MTLRenderPipelineState> state = [device newRenderPipelineStateWithDescriptor:d error:&error];
    if (state == nil) {
        printf("  pipeline %s/%s: %s\n", vertex.UTF8String, fragment.UTF8String, error.localizedDescription.UTF8String);
    }
    return state;
}

static id<MTLTexture> target(id<MTLDevice> device, MTLPixelFormat format)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:kSize height:kSize mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    d.storageMode = format == MTLPixelFormatDepth32Float ? MTLStorageModePrivate : MTLStorageModeShared;
    return [device newTextureWithDescriptor:d];
}

static MTLRenderPassDescriptor *pass(id<MTLTexture> color, MTLClearColor clear, id<MTLTexture> depth)
{
    MTLRenderPassDescriptor *p = [MTLRenderPassDescriptor renderPassDescriptor];
    p.colorAttachments[0].texture = color;
    p.colorAttachments[0].loadAction = MTLLoadActionClear;
    p.colorAttachments[0].storeAction = MTLStoreActionStore;
    p.colorAttachments[0].clearColor = clear;
    if (depth != nil) {
        p.depthAttachment.texture = depth;
        p.depthAttachment.loadAction = MTLLoadActionClear;
        p.depthAttachment.storeAction = MTLStoreActionDontCare;
        p.depthAttachment.clearDepth = 1.0;
    }
    return p;
}

typedef struct {
    uint8_t b, g, r, a;  // BGRA8
} Pixel;

static uint8_t unorm(float v)
{
    return (uint8_t)lroundf(fminf(fmaxf(v, 0.0f), 1.0f) * 255.0f);
}

typedef BOOL (^Expect)(int x, int y, Pixel *want);  // NO면 그 픽셀은 판정하지 않음

static void compare(NSString *what, id<MTLTexture> texture, Expect expect)
{
    Pixel pixels[kSize * kSize];
    [texture getBytes:pixels bytesPerRow:kSize * 4 fromRegion:MTLRegionMake2D(0, 0, kSize, kSize) mipmapLevel:0];
    long compared = 0, mismatches = 0;
    for (int y = 0; y < kSize; y++) {
        for (int x = 0; x < kSize; x++) {
            Pixel want;
            if (!expect(x, y, &want)) {
                continue;
            }
            compared++;
            const Pixel got = pixels[y * kSize + x];
            if (abs(got.r - want.r) > kTolerance || abs(got.g - want.g) > kTolerance || abs(got.b - want.b) > kTolerance ||
                abs(got.a - want.a) > kTolerance) {
                if (mismatches++ < 3) {
                    printf("  %s (%d,%d): got %u %u %u %u want %u %u %u %u (rgba)\n", what.UTF8String, x, y, got.r, got.g, got.b, got.a,
                           want.r, want.g, want.b, want.a);
                }
            }
        }
    }
    printf("  %s: %ld pixels compared, %ld mismatches\n", what.UTF8String, compared, mismatches);
    check(mismatches == 0 && compared > kSize * kSize / 8, what);
}

static Pixel rgba(float r, float g, float b, float a)
{
    return (Pixel){unorm(b), unorm(g), unorm(r), unorm(a)};
}

// 픽셀 중심의 무게중심 좌표(Metal 정규화 좌표 → 픽셀: y 위쪽 +1이 첫 줄). 변 가까이면 NO.
static BOOL barycentric(const float (*ndc)[2], int px, int py, float w[3], BOOL *inside)
{
    float v[3][2];
    for (int i = 0; i < 3; i++) {
        v[i][0] = (ndc[i][0] + 1.0f) * 0.5f * kSize;
        v[i][1] = (1.0f - ndc[i][1]) * 0.5f * kSize;
    }
    const float p[2] = {px + 0.5f, py + 0.5f};
    const float area = (v[1][0] - v[0][0]) * (v[2][1] - v[0][1]) - (v[2][0] - v[0][0]) * (v[1][1] - v[0][1]);
    *inside = YES;
    for (int i = 0; i < 3; i++) {
        const float *a = v[(i + 1) % 3], *b = v[(i + 2) % 3];
        w[i] = ((b[0] - a[0]) * (p[1] - a[1]) - (p[0] - a[0]) * (b[1] - a[1])) / area;
        const float distance = w[i] * fabsf(area) / hypotf(b[0] - a[0], b[1] - a[1]);
        if (distance < -kEdgeMargin) {
            *inside = NO;
            return YES;
        }
        if (distance < kEdgeMargin) {
            return NO;
        }
    }
    return YES;
}

static BOOL runAndWait(id<MTLCommandBuffer> commandBuffer)
{
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    return commandBuffer.status == MTLCommandBufferStatusCompleted;
}

static void testClearAndSolid(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
    // 지우기만
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0.2, 0.4, 0.6, 1.0), nil)];
    check(e != nil, @"render encoder created");
    [e endEncoding];
    check(runAndWait(cb), @"clear command buffer completed");
    compare(@"clear", color, ^BOOL(int x, int y, Pixel *want) {
        *want = rgba(0.2f, 0.4f, 0.6f, 1.0f);
        return YES;
    });
    // 단색 삼각형(vertex_id, setVertexBytes·setFragmentBytes)
    id<MTLRenderPipelineState> solid = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                                MTLPixelFormatInvalid, NO, nil);
    check(solid != nil, @"solid pipeline created");
    if (solid == nil) {
        return;
    }
    cb = [queue commandBuffer];
    e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
    [e setRenderPipelineState:solid];
    const float z = 0.5f;
    const float c[4] = {0.9f, 0.1f, 0.3f, 1.0f};
    [e setVertexBytes:&z length:sizeof z atIndex:0];
    [e setFragmentBytes:c length:sizeof c atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    check(runAndWait(cb), @"solid command buffer completed");
    compare(@"solid triangle", color, ^BOOL(int x, int y, Pixel *want) {
        *want = rgba(0.9f, 0.1f, 0.3f, 1.0f);
        return YES;
    });
}

static void testInterpolation(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    typedef struct {
        float position[2], pad[2], color[4];
    } ColorVertex;
    const ColorVertex vertices[3] = {{{-0.8f, -0.8f}, {0, 0}, {1, 0, 0, 1}}, {{0.8f, -0.8f}, {0, 0}, {0, 1, 0, 1}}, {{-0.8f, 0.8f}, {0, 0}, {0, 0, 1, 1}}};
    id<MTLBuffer> buffer = [device newBufferWithBytes:vertices length:sizeof vertices options:MTLResourceStorageModeShared];
    id<MTLRenderPipelineState> state = pipeline(device, @"color_vertex", @"color_fragment", MTLPixelFormatBGRA8Unorm, MTLPixelFormatInvalid, NO, nil);
    check(state != nil, @"interpolation pipeline created");
    if (state == nil) {
        return;
    }
    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
    [e setRenderPipelineState:state];
    [e setVertexBuffer:buffer offset:0 atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    check(runAndWait(cb), @"interpolation command buffer completed");
    static const float ndc[3][2] = {{-0.8f, -0.8f}, {0.8f, -0.8f}, {-0.8f, 0.8f}};
    compare(@"vertex buffer color interpolation", color, ^BOOL(int x, int y, Pixel *want) {
        float w[3];
        BOOL inside = NO;
        if (!barycentric(ndc, x, y, w, &inside)) {
            return NO;
        }
        *want = inside ? rgba(w[0], w[1], w[2], 1.0f) : rgba(0, 0, 0, 0);
        return YES;
    });
}

static void testTexturedQuad(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    MTLVertexDescriptor *vd = [MTLVertexDescriptor new];
    vd.attributes[0].format = MTLVertexFormatFloat2;
    vd.attributes[0].offset = 0;
    vd.attributes[0].bufferIndex = 0;
    vd.attributes[1].format = MTLVertexFormatFloat2;
    vd.attributes[1].offset = 8;
    vd.attributes[1].bufferIndex = 0;
    vd.layouts[0].stride = 16;
    id<MTLRenderPipelineState> state = pipeline(device, @"textured_vertex", @"textured_fragment", MTLPixelFormatBGRA8Unorm,
                                                MTLPixelFormatInvalid, NO, vd);
    check(state != nil, @"textured pipeline created");
    if (state == nil) {
        return;
    }
    // 화면 전체 사각형(색인 4개, 삼각형 2개). scale(1, 1)은 setVertexBytes로.
    const float quad[4][4] = {{-1, -1, 0, 1}, {1, -1, 1, 1}, {-1, 1, 0, 0}, {1, 1, 1, 0}};
    const uint16_t indices[6] = {0, 1, 2, 2, 1, 3};
    id<MTLBuffer> vertices = [device newBufferWithBytes:quad length:sizeof quad options:MTLResourceStorageModeShared];
    id<MTLBuffer> indexBuffer = [device newBufferWithBytes:indices length:sizeof indices options:MTLResourceStorageModeShared];
    // 4×4 텍스처(텍셀 (x, y) = (x × 64, y × 64, 128))
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:4 height:4 mipmapped:NO];
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [device newTextureWithDescriptor:td];
    uint8_t texels[4 * 4 * 4];
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            uint8_t *t = texels + (y * 4 + x) * 4;
            t[0] = (uint8_t)(x * 64);
            t[1] = (uint8_t)(y * 64);
            t[2] = 128;
            t[3] = 255;
        }
    }
    [texture replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:texels bytesPerRow:16];
    MTLSamplerDescriptor *sd = [MTLSamplerDescriptor new];
    id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:sd];  // 기본: 최근접, 가장자리 고정
    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
    [e setRenderPipelineState:state];
    [e setVertexBuffer:vertices offset:0 atIndex:0];
    const float scale[2] = {1.0f, 1.0f};
    [e setVertexBytes:scale length:sizeof scale atIndex:1];
    [e setFragmentTexture:texture atIndex:0];
    [e setFragmentSamplerState:sampler atIndex:0];
    [e drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:indexBuffer indexBufferOffset:0];
    [e endEncoding];
    check(runAndWait(cb), @"textured quad command buffer completed");
    // A8Unorm 텍스처(WI-15.007): 표본 값은 (0, 0, 0, a)
    MTLTextureDescriptor *ad = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatA8Unorm width:4 height:4 mipmapped:NO];
    ad.storageMode = MTLStorageModeShared;
    id<MTLTexture> alpha = [device newTextureWithDescriptor:ad];
    uint8_t alphas[16];
    for (int i = 0; i < 16; i++) {
        alphas[i] = (uint8_t)(i * 16 + 8);
    }
    [alpha replaceRegion:MTLRegionMake2D(0, 0, 4, 4) mipmapLevel:0 withBytes:alphas bytesPerRow:4];
    id<MTLTexture> alphaTarget = target(device, MTLPixelFormatBGRA8Unorm);
    id<MTLCommandBuffer> alphaCommands = [queue commandBuffer];
    id<MTLRenderCommandEncoder> ae = [alphaCommands renderCommandEncoderWithDescriptor:pass(alphaTarget, MTLClearColorMake(1, 1, 1, 1), nil)];
    [ae setRenderPipelineState:state];
    [ae setVertexBuffer:vertices offset:0 atIndex:0];
    [ae setVertexBytes:scale length:sizeof scale atIndex:1];
    [ae setFragmentTexture:alpha atIndex:0];
    [ae setFragmentSamplerState:sampler atIndex:0];
    [ae drawIndexedPrimitives:MTLPrimitiveTypeTriangle indexCount:6 indexType:MTLIndexTypeUInt16 indexBuffer:indexBuffer indexBufferOffset:0];
    [ae endEncoding];
    check(alpha != nil && runAndWait(alphaCommands), @"A8 textured quad command buffer completed");
    compare(@"A8Unorm texture samples as (0, 0, 0, a)", alphaTarget, ^BOOL(int x, int y, Pixel *want) {
        *want = (Pixel){0, 0, 0, (uint8_t)((y / 16) * 64 + (x / 16) * 16 + 8)};
        return YES;
    });
    compare(@"textured quad (vertex descriptor, indexed draw)", color, ^BOOL(int x, int y, Pixel *want) {
        // uv는 왼쪽 위 (0,0) → 텍셀 (x / 16, y / 16). 대각선(두 삼각형 경계)은 같은 값이라 판정한다.
        const int tx = x / 16, ty = y / 16;
        want->r = (uint8_t)(tx * 64);
        want->g = (uint8_t)(ty * 64);
        want->b = 128;
        want->a = 255;
        return YES;
    });
}

// 3D 텍스처 표본(WI-19.001): 4×4×4 텍스처(텍셀 (x, y, z) = (x × 64, y × 64, z × 64 + 32))를 최근접으로 깊이 w에서 읽는다.
static void testVolumeTexture(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    MTLVertexDescriptor *vd = [MTLVertexDescriptor new];
    vd.attributes[0].format = MTLVertexFormatFloat2;
    vd.attributes[0].offset = 0;
    vd.attributes[0].bufferIndex = 0;
    vd.attributes[1].format = MTLVertexFormatFloat2;
    vd.attributes[1].offset = 8;
    vd.attributes[1].bufferIndex = 0;
    vd.layouts[0].stride = 16;
    id<MTLRenderPipelineState> state = pipeline(device, @"textured_vertex", @"volume_fragment", MTLPixelFormatBGRA8Unorm,
                                                MTLPixelFormatInvalid, NO, vd);
    check(state != nil, @"3D texture pipeline created");
    MTLTextureDescriptor *td = [MTLTextureDescriptor new];
    td.textureType = MTLTextureType3D;
    td.pixelFormat = MTLPixelFormatRGBA8Unorm;
    td.width = 4;
    td.height = 4;
    td.depth = 4;
    td.storageMode = MTLStorageModeShared;
    id<MTLTexture> texture = [device newTextureWithDescriptor:td];
    check(texture != nil, @"3D texture for sampling created");
    if (state == nil || texture == nil) {
        return;
    }
    uint8_t texels[4 * 4 * 4 * 4];
    for (int z = 0; z < 4; z++) {
        for (int y = 0; y < 4; y++) {
            for (int x = 0; x < 4; x++) {
                uint8_t *t = texels + ((z * 4 + y) * 4 + x) * 4;
                t[0] = (uint8_t)(x * 64);
                t[1] = (uint8_t)(y * 64);
                t[2] = (uint8_t)(z * 64 + 32);
                t[3] = 255;
            }
        }
    }
    [texture replaceRegion:MTLRegionMake3D(0, 0, 0, 4, 4, 4) mipmapLevel:0 slice:0 withBytes:texels bytesPerRow:16
             bytesPerImage:64];
    const float quad[4][4] = {{-1, -1, 0, 1}, {1, -1, 1, 1}, {-1, 1, 0, 0}, {1, 1, 1, 0}};
    id<MTLBuffer> vertices = [device newBufferWithBytes:quad length:sizeof quad options:MTLResourceStorageModeShared];
    id<MTLSamplerState> sampler = [device newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];  // 최근접, 가장자리 고정
    const float scale[2] = {1.0f, 1.0f};
    const int depths[2] = {1, 3};
    for (int i = 0; i < 2; i++) {
        const int z = depths[i];
        const float w = ((float)z + 0.5f) / 4.0f;
        id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
        [e setRenderPipelineState:state];
        [e setVertexBuffer:vertices offset:0 atIndex:0];
        [e setVertexBytes:scale length:sizeof scale atIndex:1];
        [e setFragmentBytes:&w length:sizeof w atIndex:0];
        [e setFragmentTexture:texture atIndex:0];
        [e setFragmentSamplerState:sampler atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        [e endEncoding];
        check(runAndWait(cb), [NSString stringWithFormat:@"3D texture quad (depth %d) command buffer completed", z]);
        compare([NSString stringWithFormat:@"3D texture sample at depth %d", z], color, ^BOOL(int x, int y, Pixel *want) {
            want->r = (uint8_t)((x / 16) * 64);
            want->g = (uint8_t)((y / 16) * 64);
            want->b = (uint8_t)(z * 64 + 32);
            want->a = 255;
            return YES;
        });
    }
}

// topology class Unspecified(WI-19.002): 파이프라인 하나로 삼각형 스트립·선·선 스트립·점·삼각형을 차례로 그린다.
// 픽셀 좌표(왼쪽 위 0, 픽셀 p의 중심은 p + 0.5)를 정규화 좌표로: x = px / 32 - 1, y = 1 - py / 32.
static float ndcX(float px)
{
    return px / (kSize / 2.0f) - 1.0f;
}

static float ndcY(float py)
{
    return 1.0f - py / (kSize / 2.0f);
}

static void testUnspecifiedTopology(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    id<MTLRenderPipelineState> state = pipeline(device, @"plain_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                                MTLPixelFormatInvalid, NO, nil);
    check(state != nil, @"pipeline with an unspecified topology class created");
    if (state == nil) {
        return;
    }
    // 사각형 1(x 0~24), 사각형 2(x 26~30)는 삼각형 스트립. 선은 줄 40·48(x 32~60), 선 스트립은 줄 56(두 조각). 점 2개(크기 3).
    const float vertices[][2] = {
        {ndcX(0), ndcY(0)},       {ndcX(24), ndcY(0)},       {ndcX(0), ndcY(64)},       {ndcX(24), ndcY(64)},        // 0 사각형 1
        {ndcX(32), ndcY(40.5f)},  {ndcX(60), ndcY(40.5f)},   {ndcX(32), ndcY(48.5f)},   {ndcX(60), ndcY(48.5f)},     // 4 선 2개
        {ndcX(32), ndcY(56.5f)},  {ndcX(46), ndcY(56.5f)},   {ndcX(60), ndcY(56.5f)},                                // 8 선 스트립
        {ndcX(40.5f), ndcY(10.5f)}, {ndcX(52.5f), ndcY(10.5f)},                                                      // 11 점
        {ndcX(26), ndcY(0)},      {ndcX(30), ndcY(0)},       {ndcX(26), ndcY(64)},      {ndcX(30), ndcY(64)},        // 13 사각형 2
    };
    id<MTLBuffer> buffer = [device newBufferWithBytes:vertices length:sizeof vertices options:MTLResourceStorageModeShared];
    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 1), nil)];
    [e setRenderPipelineState:state];
    [e setVertexBuffer:buffer offset:0 atIndex:0];
    const float red[4] = {1, 0, 0, 1}, green[4] = {0, 1, 0, 1}, cyan[4] = {0, 1, 1, 1}, blue[4] = {0, 0, 1, 1}, yellow[4] = {1, 1, 0, 1};
    [e setFragmentBytes:red length:sizeof red atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    [e setFragmentBytes:green length:sizeof green atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeLine vertexStart:4 vertexCount:4];
    [e setFragmentBytes:cyan length:sizeof cyan atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeLineStrip vertexStart:8 vertexCount:3];
    [e setFragmentBytes:blue length:sizeof blue atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:11 vertexCount:2];
    [e setFragmentBytes:yellow length:sizeof yellow atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:13 vertexCount:4];  // 다시 삼각형 묶음
    [e endEncoding];
    check(runAndWait(cb), @"unspecified-class draws (triangle, line, line strip, point) command buffer completed");
    compare(@"one unspecified-class pipeline draws triangles, lines, line strips and points", color, ^BOOL(int x, int y, Pixel *want) {
        const BOOL lineRow = y == 40 || y == 48 || y == 56;
        if (lineRow && ((x >= 31 && x <= 33) || (x >= 58 && x <= 60))) {
            return NO;  // 선 끝 픽셀은 래스터화 규칙에 따라 다를 수 있어 판정하지 않는다
        }
        if (x < 24) {
            *want = rgba(1, 0, 0, 1);
        } else if (x >= 26 && x < 30) {
            *want = rgba(1, 1, 0, 1);
        } else if ((y == 40 || y == 48) && x > 33 && x < 58) {
            *want = rgba(0, 1, 0, 1);
        } else if (y == 56 && x > 33 && x < 58) {
            *want = rgba(0, 1, 1, 1);
        } else if (y >= 9 && y <= 11 && ((x >= 39 && x <= 41) || (x >= 51 && x <= 53))) {
            *want = rgba(0, 0, 1, 1);
        } else {
            *want = rgba(0, 0, 0, 1);
        }
        return YES;
    });

    // class를 지정한 파이프라인(삼각형)으로 선을 그리면 지금처럼 명령 버퍼 오류
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gLibrary newFunctionWithName:@"plain_vertex"];
    d.fragmentFunction = [gLibrary newFunctionWithName:@"constant_fragment"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.inputPrimitiveTopology = MTLPrimitiveTopologyClassTriangle;
    NSError *error = nil;
    id<MTLRenderPipelineState> triangles = [device newRenderPipelineStateWithDescriptor:d error:&error];
    check(triangles != nil, [NSString stringWithFormat:@"triangle-class pipeline created (%@)", error.localizedDescription]);
    if (triangles != nil) {
        cb = [queue commandBuffer];
        e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 1), nil)];
        [e setRenderPipelineState:triangles];
        [e setVertexBuffer:buffer offset:0 atIndex:0];
        [e setFragmentBytes:green length:sizeof green atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeLine vertexStart:4 vertexCount:4];
        [e endEncoding];
        [cb commit];
        [cb waitUntilCompleted];
        check(cb.status == MTLCommandBufferStatusError, @"a line draw with a triangle-class pipeline ends the command buffer with an error");
    }
}

// 렌더 장벽(WI-21.003, MA-84): 회색 0.8로 채운 뒤 memoryBarrierWithScope:, 렌더 대상을 [[texture(0)]]로 읽는 plus-darker
// 그리기(QuartzCore의 셰이더 쪽 혼합과 같은 방식). 장벽 뒤에는 앞 그리기가 보여야 하므로 결과는 max(0, 0.8 + 0.6 - 1) = 0.4.
static void testRenderTargetRead(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    id<MTLRenderPipelineState> fill = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                               MTLPixelFormatInvalid, NO, nil);
    id<MTLRenderPipelineState> darker = pipeline(device, @"fullscreen_vertex", @"darker_fragment", MTLPixelFormatBGRA8Unorm,
                                                 MTLPixelFormatInvalid, NO, nil);
    check(fill != nil && darker != nil, @"render target read pipelines created");
    if (fill == nil || darker == nil) {
        return;
    }
    const MTLBarrierScope scopes[2] = {MTLBarrierScopeRenderTargets, MTLBarrierScopeTextures};
    for (int variant = 0; variant < 3; variant++) {
        id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
        const float z = 0.5f, gray[4] = {0.8f, 0.8f, 0.8f, 1.0f}, value = 0.6f;
        [e setRenderPipelineState:fill];
        [e setVertexBytes:&z length:sizeof z atIndex:0];
        [e setFragmentBytes:gray length:sizeof gray atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        if (variant < 2) {
            [e memoryBarrierWithScope:scopes[variant] afterStages:MTLRenderStageFragment beforeStages:MTLRenderStageFragment];
        } else {
            // 오래된 API지만 QuartzCore 같은 기존 코드가 부를 수 있어 같은 동작인지 본다
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [e textureBarrier];
#pragma clang diagnostic pop
        }
        [e setRenderPipelineState:darker];
        [e setFragmentTexture:color atIndex:0];
        [e setFragmentBytes:&value length:sizeof value atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        NSString *name = variant == 2 ? @"textureBarrier" : variant == 0 ? @"memoryBarrier(renderTargets)" : @"memoryBarrier(textures)";
        check(runAndWait(cb), [NSString stringWithFormat:@"render target read after %@ completed", name]);
        compare([NSString stringWithFormat:@"render target read after %@ sees the earlier draw", name], color,
                ^BOOL(int x, int y, Pixel *want) {
                    *want = rgba(0.4f, 0.4f, 0.4f, 1.0f);
                    return YES;
                });
    }
}

static void testBlendAndDepth(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    id<MTLRenderPipelineState> blend = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                                MTLPixelFormatInvalid, YES, nil);
    check(blend != nil, @"blend pipeline created");
    if (blend != nil) {
        id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 1, 1), nil)];
        [e setRenderPipelineState:blend];
        const float z = 0.5f;
        const float c[4] = {1.0f, 0.0f, 0.0f, 0.25f};
        [e setVertexBytes:&z length:sizeof z atIndex:0];
        [e setFragmentBytes:c length:sizeof c atIndex:0];
        [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [e endEncoding];
        check(runAndWait(cb), @"blend command buffer completed");
        // (1,0,0) × 0.25 + (0,0,1) × 0.75, 알파는 source(0.25)
        compare(@"source-over blending", color, ^BOOL(int x, int y, Pixel *want) {
            *want = rgba(0.25f, 0.0f, 0.75f, 0.25f);
            return YES;
        });
    }
    // 깊이: z 0.3 빨강 다음 z 0.7 초록(less → 버림), z 0.2 파랑(통과)
    id<MTLRenderPipelineState> depthPipeline = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                                        MTLPixelFormatDepth32Float, NO, nil);
    check(depthPipeline != nil, @"depth pipeline created");
    if (depthPipeline == nil) {
        return;
    }
    MTLDepthStencilDescriptor *dd = [MTLDepthStencilDescriptor new];
    dd.depthCompareFunction = MTLCompareFunctionLess;
    dd.depthWriteEnabled = YES;
    id<MTLDepthStencilState> less = [device newDepthStencilStateWithDescriptor:dd];
    const struct {
        float z;
        float color[4];
        float expect[3];
    } steps[] = {{0.3f, {1, 0, 0, 1}, {1, 0, 0}}, {0.7f, {0, 1, 0, 1}, {1, 0, 0}}, {0.2f, {0, 0, 1, 1}, {0, 0, 1}}};
    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
    id<MTLTexture> depth = target(device, MTLPixelFormatDepth32Float);
    for (size_t n = 1; n <= 3; n++) {
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 1), depth)];
        [e setRenderPipelineState:depthPipeline];
        [e setDepthStencilState:less];
        for (size_t i = 0; i < n; i++) {
            [e setVertexBytes:&steps[i].z length:sizeof(float) atIndex:0];
            [e setFragmentBytes:steps[i].color length:sizeof steps[i].color atIndex:0];
            [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        }
        [e endEncoding];
        check(runAndWait(cb), @"depth command buffer completed");
        const float *want = steps[n - 1].expect;
        compare([NSString stringWithFormat:@"depth test after %zu draws", n], color, ^BOOL(int x, int y, Pixel *p) {
            *p = rgba(want[0], want[1], want[2], 1.0f);
            return YES;
        });
    }
}

static void testIOSurfaceTarget(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    NSDictionary *properties = @{
        (id)kIOSurfaceWidth : @(kSize), (id)kIOSurfaceHeight : @(kSize), (id)kIOSurfaceBytesPerElement : @4,
        (id)kIOSurfacePixelFormat : @(0x42475241) /* BGRA */
    };
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)properties);
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:kSize height:kSize mipmapped:NO];
    d.usage = MTLTextureUsageRenderTarget;
    d.storageMode = MTLStorageModeManaged;
    id<MTLTexture> texture = [device newTextureWithDescriptor:d iosurface:surface plane:0];
    id<MTLRenderPipelineState> solid = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                                MTLPixelFormatInvalid, NO, nil);
    check(texture != nil && solid != nil, @"IOSurface render target created");
    if (texture == nil || solid == nil) {
        CFRelease(surface);
        return;
    }
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(texture, MTLClearColorMake(0, 0, 0, 0), nil)];
    [e setRenderPipelineState:solid];
    const float z = 0.5f;
    const float c[4] = {0.0f, 0.6f, 0.2f, 1.0f};
    [e setVertexBytes:&z length:sizeof z atIndex:0];
    [e setFragmentBytes:c length:sizeof c atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    check(runAndWait(cb), @"IOSurface render command buffer completed");
    IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
    const size_t row = IOSurfaceGetBytesPerRow(surface);
    long mismatches = 0;
    const Pixel want = rgba(0.0f, 0.6f, 0.2f, 1.0f);
    for (int y = 0; y < kSize; y++) {
        const Pixel *line = (const Pixel *)((const uint8_t *)IOSurfaceGetBaseAddress(surface) + y * row);
        for (int x = 0; x < kSize; x++) {
            mismatches += abs(line[x].r - want.r) > kTolerance || abs(line[x].g - want.g) > kTolerance ||
                          abs(line[x].b - want.b) > kTolerance || line[x].a != want.a;
        }
    }
    IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
    printf("  IOSurface render target: %d pixels compared, %ld mismatches\n", kSize * kSize, mismatches);
    check(mismatches == 0, @"rendered pixels written back to the IOSurface");
    CFRelease(surface);
}

static void testMisuse(id<MTLDevice> device, id<MTLCommandQueue> queue)
{
    id<MTLRenderPipelineState> rgbaPipeline = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatRGBA8Unorm,
                                                       MTLPixelFormatInvalid, NO, nil);
    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
    // 형식 불일치(파이프라인 RGBA8, 첨부 BGRA8)
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
    [e setRenderPipelineState:rgbaPipeline];
    const float z = 0.5f;
    [e setVertexBytes:&z length:sizeof z atIndex:0];
    const float c[4] = {1, 1, 1, 1};
    [e setFragmentBytes:c length:sizeof c atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    check(cb.status == MTLCommandBufferStatusError, @"format mismatch ends the command buffer with an error");
    // 빠진 버퍼(z를 주지 않음)
    id<MTLRenderPipelineState> solid = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                                MTLPixelFormatInvalid, NO, nil);
    cb = [queue commandBuffer];
    e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
    [e setRenderPipelineState:solid];
    [e setFragmentBytes:c length:sizeof c atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    [cb commit];
    [cb waitUntilCompleted];
    check(cb.status == MTLCommandBufferStatusError, @"missing vertex buffer ends the command buffer with an error");
    // 그 뒤의 명령 버퍼는 정상
    cb = [queue commandBuffer];
    e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
    [e endEncoding];
    check(runAndWait(cb), @"later command buffer completes");
    // 정점 함수 없는 파이프라인은 nil
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    NSError *error = nil;
    check([device newRenderPipelineStateWithDescriptor:d error:&error] == nil && error != nil, @"pipeline without a vertex function rejected");
}

// 작은 빈틈(WI-16.003, converter/tests/fixtures/gap.metal): ushort vertex_id·point_size·point_coord로 점 4개를 그리고, uint 텍스처를
// 픽셀 위치로 읽어 그린다. 셰이더 파일은 실행 파일(build/metal-tools/mtlrender) 기준 ../../converter/tests/fixtures에 있다.
static void testGapShaders(id<MTLDevice> device, id<MTLCommandQueue> queue, const char *argv0)
{
    NSURL *tools = [[NSURL fileURLWithPath:@(argv0)] URLByDeletingLastPathComponent];
    NSURL *file = [tools URLByAppendingPathComponent:@"../../converter/tests/fixtures/gap.metal"];
    NSString *source = [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:NULL];
    NSError *error = nil;
    id<MTLLibrary> gap = source != nil ? [device newLibraryWithSource:source options:nil error:&error] : nil;
    check(gap != nil, [NSString stringWithFormat:@"gap.metal library (%@)", error.localizedDescription ?: file.path]);
    if (gap == nil) {
        return;
    }
    // 점 4개: 중심 (16,16)·(48,16)·(16,48)·(48,48), 크기 16 → 점 안은 (coord.x, coord.y, 0.5, 1)
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = [gap newFunctionWithName:@"gap_point_vertex"];
    d.fragmentFunction = [gap newFunctionWithName:@"gap_point_fragment"];
    d.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    d.inputPrimitiveTopology = MTLPrimitiveTopologyClassPoint;
    id<MTLRenderPipelineState> points = [device newRenderPipelineStateWithDescriptor:d error:&error];
    check(points != nil, [NSString stringWithFormat:@"point pipeline created (%@)", error.localizedDescription]);
    if (points != nil) {
        id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
        id<MTLCommandBuffer> cb = [queue commandBuffer];
        id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
        [e setRenderPipelineState:points];
        [e drawPrimitives:MTLPrimitiveTypePoint vertexStart:0 vertexCount:4];
        [e endEncoding];
        check(runAndWait(cb), @"point command buffer completed");
        compare(@"points (ushort vertex_id, point_size, point_coord)", color, ^BOOL(int x, int y, Pixel *want) {
            const int cx = x < 32 ? 16 : 48;
            const int cy = y < 32 ? 16 : 48;
            if (x < cx - 8 || x >= cx + 8 || y < cy - 8 || y >= cy + 8) {
                *want = rgba(0, 0, 0, 0);
            } else {
                *want = rgba((x + 0.5f - (cx - 8)) / 16.0f, (y + 0.5f - (cy - 8)) / 16.0f, 0.5f, 1.0f);
            }
            return YES;
        });
    }
    // uint 텍스처 8×8(RGBA8Uint)을 픽셀 위치 / 8로 읽어 화면 전체에: 색 = 텍셀 / 255
    MTLRenderPipelineDescriptor *t = [MTLRenderPipelineDescriptor new];
    t.vertexFunction = [gLibrary newFunctionWithName:@"fullscreen_vertex"];
    t.fragmentFunction = [gap newFunctionWithName:@"gap_uint_texture_fragment"];
    t.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLRenderPipelineState> uintPipeline = [device newRenderPipelineStateWithDescriptor:t error:&error];
    check(uintPipeline != nil, [NSString stringWithFormat:@"uint texture pipeline created (%@)", error.localizedDescription]);
    if (uintPipeline == nil) {
        return;
    }
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Uint width:8 height:8 mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> texels = [device newTextureWithDescriptor:td];
    uint8_t data[8 * 8 * 4];
    for (int y = 0; y < 8; y++) {
        for (int x = 0; x < 8; x++) {
            uint8_t *p = &data[(y * 8 + x) * 4];
            p[0] = (uint8_t)(x * 30 + 7);
            p[1] = (uint8_t)(y * 30 + 3);
            p[2] = (uint8_t)((x ^ y) * 17);
            p[3] = 255;
        }
    }
    [texels replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:data bytesPerRow:8 * 4];
    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
    const float z = 0.5f;
    [e setRenderPipelineState:uintPipeline];
    [e setVertexBytes:&z length:sizeof z atIndex:0];
    [e setFragmentTexture:texels atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
    check(runAndWait(cb), @"uint texture command buffer completed");
    const uint8_t *texelData = data;  // 블록은 배열을 직접 잡을 수 없다
    compare(@"uint texture read", color, ^BOOL(int x, int y, Pixel *want) {
        const uint8_t *p = &texelData[((y / 8) * 8 + x / 8) * 4];
        *want = (Pixel){p[2], p[1], p[0], p[3]};
        return YES;
    });
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        long iterations = kDefaultIterations;
        if (argc > 2 || (argc == 2 && ((iterations = strtol(argv[1], NULL, 10)) < 1 || iterations > kMaxIterations))) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlrender [반복 수 1..%ld]\n", kMaxIterations);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "장치 없음: %s (VVMETAL_ENABLE=1과 설치한 번들 필요)\n", kDeviceName);
            return 2;
        }
        NSError *error = nil;
        gLibrary = [device newLibraryWithSource:kShaders options:nil error:&error];
        if (gLibrary == nil) {
            fprintf(stderr, "셰이더 컴파일 실패: %s\n", error.localizedDescription.UTF8String);
            return 2;
        }
        @autoreleasepool {
            id<MTLCommandQueue> queue = [device newCommandQueue];
            testClearAndSolid(device, queue);
            testInterpolation(device, queue);
            testTexturedQuad(device, queue);
            testVolumeTexture(device, queue);
            testUnspecifiedTopology(device, queue);
            testRenderTargetRead(device, queue);
            testBlendAndDepth(device, queue);
            testIOSurfaceTarget(device, queue);
            testMisuse(device, queue);
            testGapShaders(device, queue, argv[0]);
            // 반복: 파이프라인을 만들고 한 번 그리고 버린다
            NSDate *start = [NSDate date];
            long failures = 0;
            for (long i = 0; i < iterations; i++) {
                @autoreleasepool {
                    id<MTLRenderPipelineState> p = pipeline(device, @"fullscreen_vertex", @"constant_fragment", MTLPixelFormatBGRA8Unorm,
                                                            MTLPixelFormatInvalid, NO, nil);
                    id<MTLTexture> color = target(device, MTLPixelFormatBGRA8Unorm);
                    id<MTLCommandBuffer> cb = [queue commandBuffer];
                    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:pass(color, MTLClearColorMake(0, 0, 0, 0), nil)];
                    const float z = 0.5f;
                    const float c[4] = {1, 1, 1, 1};
                    [e setRenderPipelineState:p];
                    [e setVertexBytes:&z length:sizeof z atIndex:0];
                    [e setFragmentBytes:c length:sizeof c atIndex:0];
                    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
                    [e endEncoding];
                    failures += !runAndWait(cb);
                }
            }
            printf("churn iterations=%ld seconds=%.2f failures=%ld\n", iterations, -start.timeIntervalSinceNow, failures);
            check(failures == 0, @"pipeline create, draw and release loop");
        }
        gLibrary = nil;
        usleep(200000);
        const long pipelines = bundleCount("VVMetalLiveRenderPipelineCount");
        const long images = bundleCount("VVMetalLiveImageCount");
        const long recordings = bundleCount("VVMetalLiveRecordingCount");
        printf("live after tests: renderPipelines=%ld images=%ld recordings=%ld\n", pipelines, images, recordings);
        check(pipelines == 0 && images == 0 && recordings == 0, @"no live render pipelines, images or recordings");
        printf("checks=%d failures=%d\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
