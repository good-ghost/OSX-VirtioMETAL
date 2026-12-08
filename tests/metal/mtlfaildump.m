// mtlfaildump: 변환 실패 진단(WI-16.001, bundle/src/VVMetalFailureDump.h)을 시험한다.
// 변환기가 아직 받지 않는 기능(원자 연산, framebuffer fetch)을 쓴 커널·조각 함수로 파이프라인을 만들어
// 실패하는지, 실패한 함수의 비트코드와 설명이 남는지, 같은 함수를 다시 만들 때는 다시 남지 않는지 본다.
// 변환기가 이 기능을 받게 되면 파이프라인이 만들어지므로 이 도구는 "변환됨"으로 끝난다(종료 코드 3).
//
// 사용: VVMETAL_ENABLE=1 VVMETAL_DUMP_FAILED=1 VVMETAL_DUMP_DIR=<빈 폴더> mtlfaildump   (debug 번들 필요)
//       VVMETAL_DUMP_LOG_ONLY=1이면 파일 대신 로그 조각으로 남으므로 폴더 검사를 건너뛴다(scripts/metal-failed.sh로 확인).
// 종료 코드: 0 = 모든 검사 통과, 1 = 실패 있음, 2 = 장치 없음·사용법 오류, 3 = 변환기가 시험 함수를 변환함.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";

// 변환기가 아직 받지 않는 기능을 쓴다: 원자 연산(커널), framebuffer fetch(조각에서 [[color(0)]] 읽기, METAL-DESIGN §5.6).
// (WI-16.002 전에는 switch를 썼지만 이제 변환된다.)
static NSString *const kSource = @"#include <metal_stdlib>\n"
                                  "using namespace metal;\n"
                                  "kernel void vv_dump_atomic_kernel(device atomic_uint *counter [[buffer(0)]], uint gid [[thread_position_in_grid]]) {\n"
                                  "    atomic_fetch_add_explicit(counter, gid, memory_order_relaxed);\n"
                                  "}\n"
                                  "struct VVDumpOut { float4 position [[position]]; float value; };\n"
                                  "vertex VVDumpOut vv_dump_vertex(uint vid [[vertex_id]]) {\n"
                                  "    VVDumpOut o;\n"
                                  "    o.position = float4(float(vid & 1u) * 2.0f - 1.0f, float(vid >> 1) * 2.0f - 1.0f, 0.0f, 1.0f);\n"
                                  "    o.value = float(vid);\n"
                                  "    return o;\n"
                                  "}\n"
                                  "fragment float4 vv_dump_fetch_fragment(VVDumpOut in [[stage_in]], float4 previous [[color(0)]]) {\n"
                                  "    return previous * 0.5f + float4(in.value, 0.0f, 0.0f, 0.5f);\n"
                                  "}\n";

static int gFailures = 0;

static void check(BOOL ok, const char *what)
{
    printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    if (!ok) {
        gFailures++;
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

// 폴더에서 이름에 needle이 들어간 파일 중 확장자가 extension인 것의 수.
static NSUInteger countFiles(NSString *directory, NSString *needle, NSString *extension)
{
    NSUInteger count = 0;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
        if ([name containsString:needle] && [name.pathExtension isEqualToString:extension]) {
            count++;
        }
    }
    return count;
}

static BOOL environmentIsOne(const char *name)
{
    const char *value = getenv(name);
    return value != NULL && strcmp(value, "1") == 0;
}

int main(void)
{
    @autoreleasepool {
        const char *directoryValue = getenv("VVMETAL_DUMP_DIR");
        const BOOL logOnly = environmentIsOne("VVMETAL_DUMP_LOG_ONLY");
        if (!environmentIsOne("VVMETAL_DUMP_FAILED") || (!logOnly && (directoryValue == NULL || directoryValue[0] == '\0'))) {
            fprintf(stderr, "usage: VVMETAL_ENABLE=1 VVMETAL_DUMP_FAILED=1 VVMETAL_DUMP_DIR=<empty dir> mtlfaildump\n");
            return 2;
        }
        NSString *directory = directoryValue != NULL ? @(directoryValue) : nil;
        if (!logOnly && [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil].count != 0) {
            fprintf(stderr, "mtlfaildump: %s must exist and be empty\n", directoryValue);
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "mtlfaildump: no %s device (VVMETAL_ENABLE=1?)\n", kDeviceName);
            return 2;
        }
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:kSource options:nil error:&error];
        if (library == nil) {
            fprintf(stderr, "mtlfaildump: library: %s\n", error.description.UTF8String);
            return 2;
        }

        // compute: 같은 함수를 두 번 만들어 두 번째는 새로 남지 않는지 본다.
        id<MTLFunction> kernel = [library newFunctionWithName:@"vv_dump_atomic_kernel"];
        id<MTLComputePipelineState> compute = nil;
        for (int attempt = 0; attempt < 2; attempt++) {
            error = nil;
            compute = [device newComputePipelineStateWithFunction:kernel error:&error];
            if (compute != nil) {
                printf("converted: vv_dump_atomic_kernel (the converter now accepts this feature)\n");
                return 3;
            }
        }
        check(error != nil && [error.localizedDescription containsString:@"cannot convert"], "kernel: pipeline nil with a conversion error");
        printf("     %s\n", error.localizedDescription.UTF8String);

        MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
        descriptor.vertexFunction = [library newFunctionWithName:@"vv_dump_vertex"];
        descriptor.fragmentFunction = [library newFunctionWithName:@"vv_dump_fetch_fragment"];
        descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        error = nil;
        id<MTLRenderPipelineState> render = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
        if (render != nil) {
            printf("converted: vv_dump_fetch_fragment (the converter now accepts this feature)\n");
            return 3;
        }
        check(error != nil && [error.localizedDescription containsString:@"cannot convert"], "fragment: pipeline nil with a conversion error");
        printf("     %s\n", error.localizedDescription.UTF8String);

        if (logOnly) {
            printf("log-only: check with scripts/metal-failed.sh\n");
        } else {
            check(countFiles(directory, @"vv_dump_atomic_kernel", @"bc") == 1, "kernel: one .bc (second attempt not written again)");
            check(countFiles(directory, @"vv_dump_atomic_kernel", @"txt") == 1, "kernel: one .txt");
            check(countFiles(directory, @"vv_dump_fetch_fragment", @"bc") == 1, "fragment: one .bc");
            check(countFiles(directory, @"vv_dump_fetch_fragment", @"txt") == 1, "fragment: one .txt");
            check(countFiles(directory, @"vv_dump_vertex", @"bc") == 0, "vertex: converted, nothing written");
        }
        printf("%d failures\n", gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
