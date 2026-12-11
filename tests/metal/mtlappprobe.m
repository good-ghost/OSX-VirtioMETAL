// mtlappprobe: Finder(LaunchServices)로 연 앱이 Metal 장치를 보는지 시험한다 (WI-27.004, REQ-125).
// build-tools.sh가 build/metal-tools/MetalProbe.app(번들 ID local.virtiovga.metalprobe)으로 묶는다. `open`이나 Finder로 열면
// 환경 변수 없이 실행되므로 허용 목록만으로 장치가 보이는지 알 수 있다. 결과는 /private/var/tmp/vvmetal-appprobe.txt에
// "device=<이름> devices=<수> width=<threadExecutionWidth> compute=<ok|fail|none> enable=<VVMETAL_ENABLE>" 한 줄로 쓰고 끝난다.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <stdlib.h>

static NSString *const kResultPath = @"/private/var/tmp/vvmetal-appprobe.txt";
static NSString *const kSource = @"#include <metal_stdlib>\nusing namespace metal;\n"
                                  "kernel void twice(device uint *v [[buffer(0)]], uint i [[thread_position_in_grid]]) { v[i] = i * 2; }\n";
enum { kCount = 1024, kThreadgroup = 64 };

static NSString *runCompute(id<MTLDevice> device, NSUInteger *width)
{
    NSError *error = nil;
    id<MTLLibrary> library = [device newLibraryWithSource:kSource options:nil error:&error];
    id<MTLComputePipelineState> pipeline =
        library != nil ? [device newComputePipelineStateWithFunction:[library newFunctionWithName:@"twice"] error:&error] : nil;
    if (pipeline == nil) {
        return @"fail";
    }
    *width = pipeline.threadExecutionWidth;
    id<MTLBuffer> buffer = [device newBufferWithLength:kCount * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> commandBuffer = [[device newCommandQueue] commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commandBuffer computeCommandEncoder];
    [encoder setComputePipelineState:pipeline];
    [encoder setBuffer:buffer offset:0 atIndex:0];
    [encoder dispatchThreadgroups:MTLSizeMake(kCount / kThreadgroup, 1, 1) threadsPerThreadgroup:MTLSizeMake(kThreadgroup, 1, 1)];
    [encoder endEncoding];
    [commandBuffer commit];
    [commandBuffer waitUntilCompleted];
    const uint32_t *values = buffer.contents;
    for (uint32_t i = 0; i < kCount; i++) {
        if (values[i] != i * 2) {
            return @"fail";
        }
    }
    return commandBuffer.status == MTLCommandBufferStatusCompleted ? @"ok" : @"fail";
}

int main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        NSArray<id<MTLDevice>> *devices = MTLCopyAllDevices();
        NSUInteger width = 0;
        NSString *compute = device != nil ? runCompute(device, &width) : @"none";
        const char *enable = getenv("VVMETAL_ENABLE");
        NSString *line = [NSString stringWithFormat:@"device=%@ devices=%lu width=%lu compute=%@ enable=%s\n",
                                                    device.name ?: @"(none)", (unsigned long)devices.count, (unsigned long)width,
                                                    compute, enable != NULL ? enable : "(unset)"];
        [line writeToFile:kResultPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        return device != nil && [compute isEqualToString:@"ok"] ? 0 : 1;
    }
}
