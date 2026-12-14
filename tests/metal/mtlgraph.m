// MPSGraph·MPS 행렬 연산이 중단 없이 CPU 값과 같은 결과를 내는지 (WI-29.010b, REQ-132, METAL-ANALYSIS MA-137).
// MPS는 셰이더를 준비하지 못하면 assert로 프로세스를 끝내므로 연산마다 프로세스 하나로 실행한다.
//   VVMETAL_ENABLE=1 mtlgraph            모두 실행하고 요약
//   VVMETAL_ENABLE=1 mtlgraph <이름>     하나만(종료 코드 0 = 맞음, 1 = 틀림, 2 = 장치 없음)
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <MetalPerformanceShadersGraph/MetalPerformanceShadersGraph.h>
#import <spawn.h>
#import <sys/wait.h>

extern char **environ;

static const char *const kDeviceName = "Virtio GPU";
static const float kTolerance = 1e-3f;
static const int kTimeoutSeconds = 60;
static id<MTLDevice> gDevice;
static id<MTLCommandQueue> gQueue;

// 입력: 서로 다른 작은 수. a(i) = 양수, b(i) = 부호가 섞임
static float inputA(NSUInteger i)
{
    return (float)((i * 7) % 11) * 0.25f + 0.5f;
}
static float inputB(NSUInteger i)
{
    return (float)((i * 5) % 13) * 0.5f - 2.0f;
}

static MPSGraphTensorData *tensorData(NSArray<NSNumber *> *shape, float (*value)(NSUInteger))
{
    NSUInteger count = 1;
    for (NSNumber *n in shape) {
        count *= n.unsignedIntegerValue;
    }
    NSMutableData *data = [NSMutableData dataWithLength:count * sizeof(float)];
    for (NSUInteger i = 0; i < count; i++) {
        ((float *)data.mutableBytes)[i] = value(i);
    }
    return [[MPSGraphTensorData alloc] initWithDevice:[MPSGraphDevice deviceWithMTLDevice:gDevice] data:data shape:shape
                                             dataType:MPSDataTypeFloat32];
}

static BOOL nearlyEqual(const float *got, const float *want, NSUInteger count)
{
    for (NSUInteger i = 0; i < count; i++) {
        if (!(fabsf(got[i] - want[i]) <= kTolerance * fmaxf(1, fabsf(want[i])))) {
            printf("  [%lu] %g instead of %g\n", (unsigned long)i, got[i], want[i]);
            return NO;
        }
    }
    return YES;
}

typedef MPSGraphTensor * (^Build)(MPSGraph *graph, MPSGraphTensor *a, MPSGraphTensor *b);

static BOOL graphGives(NSArray<NSNumber *> *shapeA, NSArray<NSNumber *> *shapeB, Build build, const float *want, NSUInteger count)
{
    MPSGraph *graph = [MPSGraph new];
    MPSGraphTensor *a = [graph placeholderWithShape:shapeA dataType:MPSDataTypeFloat32 name:@"a"];
    MPSGraphTensor *b = [graph placeholderWithShape:shapeB dataType:MPSDataTypeFloat32 name:@"b"];
    MPSGraphTensor *result = build(graph, a, b);
    NSDictionary *results = [graph runWithMTLCommandQueue:gQueue feeds:@{a : tensorData(shapeA, inputA), b : tensorData(shapeB, inputB)}
                                            targetTensors:@[ result ] targetOperations:nil];
    float *got = calloc(count, sizeof(float));
    [[results[result] mpsndarray] readBytes:got strideBytes:nil];
    const BOOL ok = nearlyEqual(got, want, count);
    free(got);
    return ok;
}

enum { kRows = 6, kColumns = 5, kCells = kRows * kColumns };
#define SHAPE @[ @(kRows), @(kColumns) ]

static BOOL elementwise(Build build, float (^expected)(float, float))
{
    float want[kCells];
    for (NSUInteger i = 0; i < kCells; i++) {
        want[i] = expected(inputA(i), inputB(i));
    }
    return graphGives(SHAPE, SHAPE, build, want, kCells);
}

static BOOL opArithmetic(void)
{
    return elementwise(^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        MPSGraphTensor *product = [g multiplicationWithPrimaryTensor:a secondaryTensor:b name:nil];
        return [g subtractionWithPrimaryTensor:product secondaryTensor:[g divisionWithPrimaryTensor:b secondaryTensor:a name:nil] name:nil];
    }, ^(float a, float b) { return a * b - b / a; });
}

static BOOL opUnary(void)
{
    return elementwise(^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        MPSGraphTensor *left = [g additionWithPrimaryTensor:[g exponentWithTensor:b name:nil] secondaryTensor:[g squareRootWithTensor:a name:nil] name:nil];
        return [g additionWithPrimaryTensor:left secondaryTensor:[g tanhWithTensor:b name:nil] name:nil];
    }, ^(float a, float b) { return expf(b) + sqrtf(a) + tanhf(b); });
}

static BOOL opRelu(void)
{
    return elementwise(^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        return [g additionWithPrimaryTensor:[g reLUWithTensor:b name:nil] secondaryTensor:[g sigmoidWithTensor:a name:nil] name:nil];
    }, ^(float a, float b) { return fmaxf(b, 0) + 1 / (1 + expf(-a)); });
}

static BOOL opSelect(void)
{
    return elementwise(^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        MPSGraphTensor *less = [g lessThanWithPrimaryTensor:a secondaryTensor:b name:nil];
        return [g selectWithPredicateTensor:less truePredicateTensor:a falsePredicateTensor:b name:nil];
    }, ^(float a, float b) { return a < b ? a : b; });
}

static BOOL opReduction(void)
{
    float want[kRows];
    for (int r = 0; r < kRows; r++) {
        want[r] = 0;
        float best = -INFINITY;
        for (int c = 0; c < kColumns; c++) {
            want[r] += inputA((NSUInteger)(r * kColumns + c));
            best = fmaxf(best, inputB((NSUInteger)(r * kColumns + c)));
        }
        want[r] += best;
    }
    return graphGives(SHAPE, SHAPE, ^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        return [g additionWithPrimaryTensor:[g reductionSumWithTensor:a axis:1 name:nil]
                            secondaryTensor:[g reductionMaximumWithTensor:b axis:1 name:nil] name:nil];
    }, want, kRows);
}

static BOOL opSoftmax(void)
{
    float want[kCells];
    for (int r = 0; r < kRows; r++) {
        float total = 0;
        for (int c = 0; c < kColumns; c++) {
            total += expf(inputB((NSUInteger)(r * kColumns + c)));
        }
        for (int c = 0; c < kColumns; c++) {
            want[r * kColumns + c] = expf(inputB((NSUInteger)(r * kColumns + c))) / total;
        }
    }
    return graphGives(SHAPE, SHAPE, ^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        (void)a;
        return [g softMaxWithTensor:b axis:1 name:nil];
    }, want, kCells);
}

static BOOL opTransposeConcat(void)
{
    float want[2 * kCells];
    for (int c = 0; c < kColumns; c++) {
        for (int r = 0; r < kRows; r++) {
            want[c * 2 * kRows + r] = inputA((NSUInteger)(r * kColumns + c));
            want[c * 2 * kRows + kRows + r] = inputB((NSUInteger)(r * kColumns + c));
        }
    }
    return graphGives(SHAPE, SHAPE, ^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        return [g concatTensors:@[ [g transposeTensor:a dimension:0 withDimension:1 name:nil], [g transposeTensor:b dimension:0 withDimension:1 name:nil] ]
                      dimension:1 name:nil];
    }, want, 2 * kCells);
}

static BOOL opMatmul(void)
{
    enum { kInner = 7, kOut = 4 };
    float want[kRows * kOut] = {0};
    for (int r = 0; r < kRows; r++) {
        for (int c = 0; c < kOut; c++) {
            for (int k = 0; k < kInner; k++) {
                want[r * kOut + c] += inputA((NSUInteger)(r * kInner + k)) * inputB((NSUInteger)(k * kOut + c));
            }
        }
    }
    return graphGives(@[ @(kRows), @(kInner) ], @[ @(kInner), @(kOut) ], ^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        return [g matrixMultiplicationWithPrimaryTensor:a secondaryTensor:b name:nil];
    }, want, kRows * kOut);
}

static BOOL opConvolution(void)
{
    enum { kSide = 8, kKernel = 3, kResult = kSide - kKernel + 1, kInputs = 2, kOutputs = 3 };
    static float want[kResult * kResult * kOutputs];
    for (int y = 0; y < kResult; y++) {
        for (int x = 0; x < kResult; x++) {
            for (int o = 0; o < kOutputs; o++) {
                float sum = 0;
                for (int j = 0; j < kKernel; j++) {
                    for (int i = 0; i < kKernel; i++) {
                        for (int c = 0; c < kInputs; c++) {
                            sum += inputA((NSUInteger)(((y + j) * kSide + x + i) * kInputs + c)) *
                                   inputB((NSUInteger)(((j * kKernel + i) * kInputs + c) * kOutputs + o));
                        }
                    }
                }
                want[(y * kResult + x) * kOutputs + o] = sum;
            }
        }
    }
    MPSGraphConvolution2DOpDescriptor *d =
        [MPSGraphConvolution2DOpDescriptor descriptorWithStrideInX:1 strideInY:1 dilationRateInX:1 dilationRateInY:1 groups:1
                                                      paddingStyle:MPSGraphPaddingStyleTF_VALID dataLayout:MPSGraphTensorNamedDataLayoutNHWC
                                                     weightsLayout:MPSGraphTensorNamedDataLayoutHWIO];
    return graphGives(@[ @1, @(kSide), @(kSide), @(kInputs) ], @[ @(kKernel), @(kKernel), @(kInputs), @(kOutputs) ],
                      ^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
                          return [g convolution2DWithSourceTensor:a weightsTensor:b descriptor:d name:nil];
                      }, want, kResult * kResult * kOutputs);
}

static BOOL opPooling(void)
{
    enum { kSide = 8, kHalf = 4 };
    float want[kHalf * kHalf];
    for (int y = 0; y < kHalf; y++) {
        for (int x = 0; x < kHalf; x++) {
            want[y * kHalf + x] = -INFINITY;
            for (int k = 0; k < 4; k++) {
                want[y * kHalf + x] = fmaxf(want[y * kHalf + x], inputB((NSUInteger)((2 * y + k / 2) * kSide + 2 * x + k % 2)));
            }
        }
    }
    MPSGraphPooling2DOpDescriptor *d = [MPSGraphPooling2DOpDescriptor descriptorWithKernelWidth:2 kernelHeight:2 strideInX:2 strideInY:2
                                                                                   paddingStyle:MPSGraphPaddingStyleTF_VALID
                                                                                     dataLayout:MPSGraphTensorNamedDataLayoutNHWC];
    return graphGives(@[ @1 ], @[ @1, @(kSide), @(kSide), @1 ], ^(MPSGraph *g, MPSGraphTensor *a, MPSGraphTensor *b) {
        (void)a;
        return [g maxPooling2DWithSourceTensor:b descriptor:d name:nil];
    }, want, kHalf * kHalf);
}

// MPSMatrixMultiplication(MPSGraph를 거치지 않는 오래된 API)
static BOOL opMatrix(void)
{
    enum { kSize = 16 };
    float a[kSize * kSize], b[kSize * kSize], want[kSize * kSize] = {0};
    for (int i = 0; i < kSize * kSize; i++) {
        a[i] = inputA((NSUInteger)i);
        b[i] = inputB((NSUInteger)i);
    }
    for (int r = 0; r < kSize; r++) {
        for (int c = 0; c < kSize; c++) {
            for (int k = 0; k < kSize; k++) {
                want[r * kSize + c] += a[r * kSize + k] * b[k * kSize + c];
            }
        }
    }
    MPSMatrixDescriptor *d = [MPSMatrixDescriptor matrixDescriptorWithRows:kSize columns:kSize rowBytes:kSize * 4 dataType:MPSDataTypeFloat32];
    id<MTLBuffer> out = [gDevice newBufferWithLength:sizeof want options:MTLResourceStorageModeShared];
    MPSMatrix *left = [[MPSMatrix alloc] initWithBuffer:[gDevice newBufferWithBytes:a length:sizeof a options:0] descriptor:d];
    MPSMatrix *right = [[MPSMatrix alloc] initWithBuffer:[gDevice newBufferWithBytes:b length:sizeof b options:0] descriptor:d];
    MPSMatrixMultiplication *multiply = [[MPSMatrixMultiplication alloc] initWithDevice:gDevice resultRows:kSize resultColumns:kSize interiorColumns:kSize];
    id<MTLCommandBuffer> commands = [gQueue commandBuffer];
    [multiply encodeToCommandBuffer:commands leftMatrix:left rightMatrix:right resultMatrix:[[MPSMatrix alloc] initWithBuffer:out descriptor:d]];
    [commands commit];
    [commands waitUntilCompleted];
    return commands.error == nil && nearlyEqual(out.contents, want, kSize * kSize);
}

static const struct {
    const char *name;
    BOOL (*run)(void);
} kOperations[] = {
    {"arithmetic", opArithmetic}, {"unary", opUnary},     {"relu", opRelu},       {"select", opSelect},
    {"reduction", opReduction},   {"softmax", opSoftmax}, {"transpose-concat", opTransposeConcat},
    {"matmul", opMatmul},         {"convolution", opConvolution}, {"pooling", opPooling}, {"mpsmatrix", opMatrix},
};

static int runOne(const char *name)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if ([device.name containsString:@(kDeviceName)]) {
            gDevice = device;
        }
    }
    if (gDevice == nil) {
        return 2;
    }
    gQueue = [gDevice newCommandQueue];
    for (size_t i = 0; i < sizeof kOperations / sizeof kOperations[0]; i++) {
        if (strcmp(kOperations[i].name, name) == 0) {
            return kOperations[i].run() ? 0 : 1;
        }
    }
    return 2;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        if (argc == 2) {
            alarm((unsigned)kTimeoutSeconds);
            return runOne(argv[1]);
        }
        int failures = 0, total = 0;
        for (size_t i = 0; i < sizeof kOperations / sizeof kOperations[0]; i++) {
            char *arguments[] = {argv[0], (char *)(uintptr_t)kOperations[i].name, NULL};
            pid_t child = 0;
            int status = 0;
            total++;
            const int spawned = posix_spawn(&child, argv[0], NULL, NULL, arguments, environ);
            if (spawned != 0 || waitpid(child, &status, 0) < 0 || status != 0) {
                failures++;
                printf("%-18s %s %d\n", kOperations[i].name, WIFSIGNALED(status) ? "stopped by signal" : "FAIL exit", WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
            } else {
                printf("%-18s ok\n", kOperations[i].name);
            }
        }
        printf("mtlgraph checks=%d failures=%d\n", total, failures);
        return failures == 0 ? 0 : 1;
    }
}
