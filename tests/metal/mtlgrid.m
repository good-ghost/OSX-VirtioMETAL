// 나누어떨어지지 않는 격자와 파이프라인 인자 정보 (WI-29.010, REQ-132, METAL-ANALYSIS MA-136).
//   VVMETAL_ENABLE=1 mtlgrid <converter/tests/fixtures/grid.metal>
// 종료 코드: 0 = 모두 통과, 1 = 실패 있음, 2 = 장치 없음·인자 오류
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include "../../converter/tests/fixtures/grid_reference.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"  // MTLArgument(예전 앱이 쓰는 arguments)도 시험한다

static const char *const kDeviceName = "Virtio GPU";
static int gChecks, gFailures;
static id<MTLDevice> gDevice;
static id<MTLLibrary> gLibrary;

static void check(BOOL ok, NSString *what)
{
    gChecks++;
    if (!ok) {
        gFailures++;
        printf("FAIL %s\n", what.UTF8String);
    }
}

// Metal 검증 레이어가 켜졌는지(WI-29.011). 켜져 있으면 일부러 잘못 쓰는 항목은 레이어가 프로세스를 끝내므로 건너뛴다.
static BOOL validationLayerIsOn(void)
{
    const char *value = getenv("MTL_DEBUG_LAYER");
    return value != NULL && strcmp(value, "0") != 0;
}

static NSString *const kRenderSource =
    @"#include <metal_stdlib>\n"
     "using namespace metal;\n"
     "struct V { float4 position [[position]]; float2 uv; };\n"
     "struct Camera { float4x4 view; float scale; };\n"
     "vertex V corner(uint v [[vertex_id]], constant Camera &camera [[buffer(2)]], const device packed_float3 *points [[buffer(4)]]) {\n"
     "  return {camera.view * float4(float3(points[v]) * camera.scale, 1), float2(v)}; }\n"
     "fragment float4 paint(V in [[stage_in]], texture2d<half> image [[texture(3)]], sampler s [[sampler(1)]],\n"
     "                      constant float4 &tint [[buffer(0)]]) { return float4(image.sample(s, in.uv)) * tint; }\n";

typedef void (^Encode)(id<MTLComputeCommandEncoder> encoder);

static BOOL run(id<MTLCommandQueue> queue, Encode encode)
{
    id<MTLCommandBuffer> commands = [queue commandBuffer];
    id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
    encode(encoder);
    [encoder endEncoding];
    [commands commit];
    [commands waitUntilCompleted];
    if (commands.error != nil) {
        printf("  %s\n", commands.error.description.UTF8String);
    }
    return commands.status == MTLCommandBufferStatusCompleted;
}

static NSUInteger mismatches(const uint32_t *out, const uint32_t grid[3], const uint32_t nominal[3])
{
    NSUInteger bad = 0;
    for (uint32_t t = 0; t < grid[0] * grid[1] * grid[2]; t++) {
        uint32_t want[kGridWords];
        gridExpected(grid, nominal, t % grid[0], t / grid[0] % grid[1], t / grid[0] / grid[1], want);
        bad += memcmp(out + (size_t)t * kGridWords, want, sizeof want) != 0;
    }
    return bad;
}

static void testGrid(void)
{
    id<MTLCommandQueue> queue = [gDevice newCommandQueue];
    id<MTLComputePipelineState> values = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"grid_values"] error:NULL];
    id<MTLComputePipelineState> narrow = [gDevice newComputePipelineStateWithFunction:[gLibrary newFunctionWithName:@"grid_narrow"] error:NULL];
    check(values != nil && narrow != nil, @"grid pipelines");
    if (values == nil || narrow == nil) {
        return;
    }
    for (size_t i = 0; i < sizeof kGridCases / sizeof kGridCases[0]; i++) {
        const uint32_t *grid = kGridCases[i][0], *nominal = kGridCases[i][1];
        const MTLSize group = MTLSizeMake(nominal[0], nominal[1], nominal[2]);
        NSString *label = [NSString stringWithFormat:@"%ux%ux%u by %ux%ux%u", grid[0], grid[1], grid[2], nominal[0], nominal[1], nominal[2]];
        const NSUInteger bytes = (NSUInteger)grid[0] * grid[1] * grid[2] * kGridWords * sizeof(uint32_t);
        id<MTLBuffer> out = [gDevice newBufferWithLength:bytes options:MTLResourceStorageModeShared];
        memset(out.contents, 0, bytes);
        const BOOL ran = run(queue, ^(id<MTLComputeCommandEncoder> e) {
            [e setComputePipelineState:values];
            [e setBuffer:out offset:0 atIndex:0];
            [e setBytes:grid length:2 * sizeof(uint32_t) atIndex:1];
            [e dispatchThreads:MTLSizeMake(grid[0], grid[1], grid[2]) threadsPerThreadgroup:group];
        });
        NSUInteger bad = mismatches(out.contents, grid, nominal);
        check(ran && bad == 0, [NSString stringWithFormat:@"dispatchThreads %@: %lu wrong", label, (unsigned long)bad]);
        if (grid[0] % nominal[0] != 0 || grid[1] % nominal[1] != 0 || grid[2] % nominal[2] != 0) {
            continue;
        }
        // 나누어떨어지면 threadgroup 수로 주거나 GPU가 수를 읽어도 같은 값이어야 한다
        const MTLSize counts = MTLSizeMake(grid[0] / nominal[0], grid[1] / nominal[1], grid[2] / nominal[2]);
        const MTLDispatchThreadgroupsIndirectArguments arguments = {{(uint32_t)counts.width, (uint32_t)counts.height, (uint32_t)counts.depth}};
        id<MTLBuffer> indirect = [gDevice newBufferWithBytes:&arguments length:sizeof arguments options:MTLResourceStorageModeShared];
        for (int useIndirect = 0; useIndirect < 2; useIndirect++) {
            memset(out.contents, 0, bytes);
            const BOOL same = run(queue, ^(id<MTLComputeCommandEncoder> e) {
                [e setComputePipelineState:values];
                [e setBuffer:out offset:0 atIndex:0];
                [e setBytes:grid length:2 * sizeof(uint32_t) atIndex:1];
                if (useIndirect) {
                    [e dispatchThreadgroupsWithIndirectBuffer:indirect indirectBufferOffset:0 threadsPerThreadgroup:group];
                } else {
                    [e dispatchThreadgroups:counts threadsPerThreadgroup:group];
                }
            });
            bad = mismatches(out.contents, grid, nominal);
            check(same && bad == 0, [NSString stringWithFormat:@"%s %@: %lu wrong", useIndirect ? "indirect" : "dispatchThreadgroups", label,
                                                               (unsigned long)bad]);
        }
    }
    // 같은 파이프라인 하나로 크기가 다른 격자를 이어서, 앞 결과를 뒤가 덮는지(명령 사이 순서)도 본다
    enum { kThreads = 100, kNominal = 16 };
    id<MTLBuffer> out = [gDevice newBufferWithLength:kThreads * sizeof(uint32_t) options:MTLResourceStorageModeShared];
    const BOOL ran = run(queue, ^(id<MTLComputeCommandEncoder> e) {
        [e setComputePipelineState:narrow];
        [e setBuffer:out offset:0 atIndex:0];
        for (NSUInteger threads = kThreads - 5; threads <= kThreads; threads++) {
            [e dispatchThreads:MTLSizeMake(threads, 1, 1) threadsPerThreadgroup:MTLSizeMake(kNominal, 1, 1)];
        }
        if (!validationLayerIsOn()) {
            [e dispatchThreads:MTLSizeMake(0, 1, 1) threadsPerThreadgroup:MTLSizeMake(kNominal, 1, 1)];  // 할 일 없음
        }
    });
    NSUInteger bad = 0;
    for (uint32_t x = 0; x < kThreads; x++) {
        bad += ((uint32_t *)out.contents)[x] != gridNarrowExpected(kThreads, kNominal, x);
    }
    check(ran && bad == 0, [NSString stringWithFormat:@"grid_narrow repeated: %lu wrong", (unsigned long)bad]);
}

static id<MTLBinding> bindingNamed(NSArray<id<MTLBinding>> *bindings, NSString *name)
{
    for (id<MTLBinding> binding in bindings) {
        if ([binding.name isEqualToString:name]) {
            return binding;
        }
    }
    return nil;
}

static void expectBinding(NSArray<id<MTLBinding>> *bindings, NSString *name, MTLBindingType type, NSUInteger index, MTLBindingAccess access, BOOL used)
{
    id<MTLBinding> b = bindingNamed(bindings, name);
    check(b != nil && b.type == type && b.index == index && b.access == access && b.used == used && b.argument,
          [NSString stringWithFormat:@"binding %@: %@", name, b]);
}

static void testComputeReflection(void)
{
    id<MTLFunction> function = [gLibrary newFunctionWithName:@"grid_arguments"];
    MTLComputePipelineReflection *reflection = nil;
    NSError *error = nil;
    const MTLPipelineOption options = MTLPipelineOptionArgumentInfo | MTLPipelineOptionBufferTypeInfo;
    id<MTLComputePipelineState> pipeline = [gDevice newComputePipelineStateWithFunction:function options:options reflection:&reflection error:&error];
    check(pipeline != nil && [reflection isKindOfClass:[MTLComputePipelineReflection class]],
          [NSString stringWithFormat:@"compute reflection: %@ %@", reflection, error]);
    NSArray<id<MTLBinding>> *bindings = reflection.bindings;
    check(bindings.count == 9 && reflection.arguments.count == 9, @"compute reflection: 9 bindings");
    expectBinding(bindings, @"out", MTLBindingTypeBuffer, 3, MTLBindingAccessReadWrite, YES);
    expectBinding(bindings, @"params", MTLBindingTypeBuffer, 5, MTLBindingAccessReadOnly, YES);
    expectBinding(bindings, @"source", MTLBindingTypeTexture, 1, MTLBindingAccessReadOnly, YES);
    expectBinding(bindings, @"target", MTLBindingTypeTexture, 2, MTLBindingAccessWriteOnly, YES);
    expectBinding(bindings, @"smp", MTLBindingTypeSampler, 0, MTLBindingAccessReadOnly, YES);
    expectBinding(bindings, @"scratch", MTLBindingTypeThreadgroupMemory, 0, MTLBindingAccessReadWrite, YES);
    expectBinding(bindings, @"unusedOne", MTLBindingTypeBuffer, 7, MTLBindingAccessReadWrite, NO);
    expectBinding(bindings, @"list", MTLBindingTypeBuffer, 8, MTLBindingAccessReadOnly, YES);
    expectBinding(bindings, @"shadow", MTLBindingTypeTexture, 4, MTLBindingAccessReadOnly, NO);

    id<MTLBufferBinding> params = (id<MTLBufferBinding>)bindingNamed(bindings, @"params");
    check([params conformsToProtocol:@protocol(MTLBufferBinding)] && params.bufferDataSize == 192 && params.bufferAlignment == 16 &&
              params.bufferDataType == MTLDataTypeStruct && params.bufferPointerType.elementStructType == params.bufferStructType,
          @"params buffer type");
    MTLStructType *type = params.bufferStructType;
    check(type.members.count == 6 && [type memberByName:@"none"] == nil, @"params members");
    MTLStructMember *count = [type memberByName:@"count"], *matrix = [type memberByName:@"matrix"], *inner = [type memberByName:@"inner"];
    check(count.offset == 16 && count.dataType == MTLDataTypeUInt, @"member count");
    check(matrix.offset == 112 && matrix.dataType == MTLDataTypeFloat4x4, @"member matrix");
    check([type memberByName:@"packed"].dataType == MTLDataTypeFloat3 && [type memberByName:@"flag"].dataType == MTLDataTypeBool,
          @"members packed and flag");
    MTLArrayType *array = inner.arrayType;
    check(inner.offset == 32 && inner.dataType == MTLDataTypeArray && array.arrayLength == 2 && array.stride == 32 &&
              array.elementType == MTLDataTypeStruct,
          @"member inner array");
    MTLArrayType *b = [array.elementStructType memberByName:@"b"].arrayType;
    check(b.elementType == MTLDataTypeUShort && b.arrayLength == 4 && b.stride == 2, @"nested member b");
    id<MTLTextureBinding> shadow = (id<MTLTextureBinding>)bindingNamed(bindings, @"shadow");
    check([shadow conformsToProtocol:@protocol(MTLTextureBinding)] && shadow.depthTexture && shadow.textureType == MTLTextureType2D &&
              shadow.textureDataType == MTLDataTypeFloat && shadow.arrayLength == 1,
          @"shadow texture type");
    id<MTLThreadgroupBinding> scratch = (id<MTLThreadgroupBinding>)bindingNamed(bindings, @"scratch");
    check([scratch conformsToProtocol:@protocol(MTLThreadgroupBinding)] && scratch.threadgroupMemoryDataSize == 4 &&
              scratch.threadgroupMemoryAlignment == 4,
          @"scratch threadgroup type");
    MTLArgument *old = reflection.arguments.firstObject;
    check([old isKindOfClass:[MTLArgument class]] && [old.name isEqualToString:@"out"] && old.active && old.type == MTLArgumentTypeBuffer &&
              old.bufferDataType == MTLDataTypeFloat && old.bufferStructType == nil,
          @"MTLArgument view");

    // 비동기와 descriptor 변형
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSUInteger asyncCount = 0;
    [gDevice newComputePipelineStateWithFunction:function options:options
                               completionHandler:^(id<MTLComputePipelineState> p, MTLComputePipelineReflection *r, NSError *e) {
                                   (void)e;
                                   asyncCount = p != nil ? r.bindings.count : 0;
                                   dispatch_semaphore_signal(done);
                               }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    MTLComputePipelineDescriptor *descriptor = [MTLComputePipelineDescriptor new];
    descriptor.computeFunction = function;
    MTLComputePipelineReflection *fromDescriptor = nil;
    [gDevice newComputePipelineStateWithDescriptor:descriptor options:options reflection:&fromDescriptor error:NULL];
    check(asyncCount == 9 && fromDescriptor.bindings.count == 9, @"async and descriptor variants");
    // 파이프라인이 없으면 인자 정보도 없다
    MTLComputePipelineReflection *none = reflection;
    MTLComputePipelineDescriptor *empty = [MTLComputePipelineDescriptor new];
    check(validationLayerIsOn() ||
              ([gDevice newComputePipelineStateWithDescriptor:empty options:options reflection:&none error:NULL] == nil && none == nil),
          @"failed pipeline has no reflection");
}

static void testRenderReflection(void)
{
    NSError *error = nil;
    id<MTLLibrary> library = [gDevice newLibraryWithSource:kRenderSource options:nil error:&error];
    MTLRenderPipelineDescriptor *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = [library newFunctionWithName:@"corner"];
    descriptor.fragmentFunction = [library newFunctionWithName:@"paint"];
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    MTLRenderPipelineReflection *reflection = nil;
    const MTLPipelineOption options = MTLPipelineOptionArgumentInfo | MTLPipelineOptionBufferTypeInfo;
    id<MTLRenderPipelineState> pipeline = [gDevice newRenderPipelineStateWithDescriptor:descriptor options:options reflection:&reflection
                                                                                  error:&error];
    check(pipeline != nil && reflection.vertexBindings.count == 2 && reflection.fragmentBindings.count == 3,
          [NSString stringWithFormat:@"render reflection: %@ %@", reflection, error]);
    expectBinding(reflection.vertexBindings, @"camera", MTLBindingTypeBuffer, 2, MTLBindingAccessReadOnly, YES);
    expectBinding(reflection.vertexBindings, @"points", MTLBindingTypeBuffer, 4, MTLBindingAccessReadOnly, YES);
    expectBinding(reflection.fragmentBindings, @"image", MTLBindingTypeTexture, 3, MTLBindingAccessReadOnly, YES);
    expectBinding(reflection.fragmentBindings, @"s", MTLBindingTypeSampler, 1, MTLBindingAccessReadOnly, YES);
    expectBinding(reflection.fragmentBindings, @"tint", MTLBindingTypeBuffer, 0, MTLBindingAccessReadOnly, YES);
    id<MTLTextureBinding> image = (id<MTLTextureBinding>)bindingNamed(reflection.fragmentBindings, @"image");
    check(image.textureType == MTLTextureType2D && image.textureDataType == MTLDataTypeHalf && !image.depthTexture, @"image texture type");
    id<MTLBufferBinding> camera = (id<MTLBufferBinding>)bindingNamed(reflection.vertexBindings, @"camera");
    check([camera.bufferStructType memberByName:@"scale"].offset == 64, @"camera scale offset");
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSUInteger count = 0;
    [gDevice newRenderPipelineStateWithDescriptor:descriptor options:options
                                completionHandler:^(id<MTLRenderPipelineState> p, MTLRenderPipelineReflection *r, NSError *e) {
                                    (void)p;
                                    (void)e;
                                    count = r.vertexArguments.count + r.fragmentArguments.count;
                                    dispatch_semaphore_signal(done);
                                }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    check(count == 5, @"render reflection async");
}

int main(int argc, const char **argv)
{
    @autoreleasepool {
        if (argc != 2) {
            fprintf(stderr, "usage: mtlgrid <grid.metal>\n");
            return 2;
        }
        for (id<MTLDevice> device in MTLCopyAllDevices()) {
            if ([device.name containsString:@(kDeviceName)]) {
                gDevice = device;
            }
        }
        if (gDevice == nil) {
            printf("no %s device\n", kDeviceName);
            return 2;
        }
        NSError *error = nil;
        NSString *source = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&error];
        gLibrary = source == nil ? nil : [gDevice newLibraryWithSource:source options:nil error:&error];
        if (gLibrary == nil) {
            printf("FAIL library: %s\n", error.description.UTF8String);
            return 1;
        }
        testGrid();
        testComputeReflection();
        testRenderReflection();
        printf("mtlgrid checks=%d failures=%d\n", gChecks, gFailures);
    }
    return gFailures == 0 ? 0 : 1;
}
