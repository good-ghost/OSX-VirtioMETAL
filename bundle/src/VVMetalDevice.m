// VirtioMetal.bundle의 진입 클래스(METAL-DESIGN §3.2, REQ-092 K2, REQ-093·094).
//
// 이 번들은 /Library/GPUBundles에 있으면 Metal을 쓰는 거의 모든 GUI 프로세스(WindowServer 포함)에 로드된다(MA-16).
// 허용 판단은 +allocWithZone:에서 하고(VVMetalPolicy), 허용하지 않으면 다른 일 없이 nil을 돌려준다(MA-18).
//
// Metal이 부르는 순서(MA-32): -initWithAcceleratorPort: → -_setAcceleratorService: → conformsToProtocol:(MTLDevice,
// MTLDeviceSPI) → -initLimits → -featureProfile → 공개 속성. 프로토콜 필수 메서드 중 _MTLDevice가 구현하지 않는 것
// (MTLDevice 33개, MTLDeviceSPI 19개, tests/metal/protocol-gap.m으로 확인)은 아래에서 모두 구현한다. 구현하지 않으면
// Metal이 부를 때 "unrecognized selector"로 프로세스가 죽는다.
// 장치마다 Vulkan 백엔드(VVMetalVulkan, WI-11.003)를 하나 가진다. 백엔드를 만들지 못하면 장치를 만들지 않는다
// ([super init] 뒤 nil은 안전, MA-35). 한계값과 메모리 속성은 Vulkan 장치에서 계산한 값으로 답한다.
// 버퍼는 VVMetalBuffer(WI-11.004), 명령 큐는 VVMetalCommandQueue(WI-11.005), compute 파이프라인은 VVMetalComputePipeline
// (WI-11.007). 라이브러리·함수는 Metal(_MTLDevice)의 구현을 쓰되(MA-36), metallib은 넘기기 전에 검사한다(WI-13.002b).
// 텍스처 등 다른 만들기 메서드는 nil이다.
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurfaceRef.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>

#include <IOKit/IOKitLib.h>
#include <string.h>
#ifdef VV_DEBUG
#include <dlfcn.h>
#include <execinfo.h>
#include <mach/vm_page_size.h>
#endif

#include <unistd.h>

#import "VVMetalIndirectCommandBuffer.h"
#import "VVMetalAnswers.h"
#import "VVMetalArgumentEncoder.h"
#import "VVMetalBlitEncoder.h"
#import "VVMetalBuffer.h"
#import "VVMetalCommandQueue.h"
#import "VVMetalComputePipeline.h"
#import "VVMetalCounters.h"
#import "VVMetalFence.h"
#import "VVMetalHeap.h"
#import "VVMetalLibraryCheck.h"
#import "VVMetalLimits.h"
#import "VVMetalObserve.h"
#import "VVMetalPolicy.h"
#import "VVMetalRenderPipeline.h"
#import "VVMetalStaging.h"
#import "VVMetalState.h"
#import "VVMetalStats.h"
#import "VVMetalSubmitter.h"
#import "VVMetalTexture.h"
#import "VVMetalTrace.h"
#import "VVMetalUploadPool.h"
#import "VVMetalValidation.h"
#import "VVMetalVulkan.h"

// 프로토콜 메서드는 Metal이 정한 서명을 그대로 따라야 해서, 쓰지 않는 인자가 많다.
#pragma clang diagnostic ignored "-Wunused-parameter"

// REQ-093: 장치 이름
static NSString *const kDeviceName = @"Virtio GPU";
// Metal이 장치에 확인하는 프로토콜(MA-21). MTLDeviceSPI는 SDK 헤더에 없어 런타임에 이름으로 찾는다.
static const char *const kDeviceProtocols[] = {"MTLDevice", "MTLDeviceSPI"};

static void installTraceObjectIDs(void);

// Metal.framework가 내보내는 비공개 기반 클래스(Metal.tbd의 objc-classes, MA-11).
// 선택자는 런타임 메타데이터로 확인한 것만 선언한다(MA-30·31).
@interface _MTLDevice : NSObject
- (instancetype)init;
- (void)initLimits;
- (id)newLibraryWithData:(dispatch_data_t)data error:(NSError **)error;
- (id)newLibraryWithURL:(NSURL *)url error:(NSError **)error;
- (id)newLibraryWithFile:(NSString *)filepath error:(NSError **)error;
- (id)newDefaultLibrary;
- (id)newDefaultLibraryWithBundle:(NSBundle *)bundle error:(NSError **)error;
@end

@interface VVMetalDevice : _MTLDevice <VVMetalDeviceInternal>
@end

@implementation VVMetalDevice {
    VVMetalVulkan *_vulkan;
    VVMetalSubmitter *_submitter;
    VVMetalBuffer *_fillPattern;  // vvFillPatternBuffer, 처음 필요할 때 만든다
    NSLock *_fillPatternLock;
    VVMetalUploadPool *_uploadPool;
    VVMetalStagingPool *_stagingPool;  // 텍스처 복사용 임시 버퍼(WI-15.003)
    uint64_t _registryID;
    io_service_t _acceleratorPort;  // WindowServer로 허용됐을 때만 보관한다(WI-14.008). 아니면 IO_OBJECT_NULL
    BOOL _metalAssertionsEnabled;
    id _validationDevice;  // 검증 모드에서 앱에 보일 장치(WI-29.011)
}

// 허용된 프로세스에서 한 번만 프로토콜 채택을 붙인다. 허용하지 않은 프로세스에서는 클래스를 건드리지 않는다.
static BOOL adoptDeviceProtocols(Class cls)
{
    for (size_t i = 0; i < sizeof kDeviceProtocols / sizeof kDeviceProtocols[0]; i++) {
        Protocol *protocol = objc_getProtocol(kDeviceProtocols[i]);
        if (protocol == NULL) {
            os_log_error(VVMetalLog(), "device refused: protocol %{public}s not found", kDeviceProtocols[i]);
            return NO;
        }
        class_addProtocol(cls, protocol);
    }
    return YES;
}

+ (instancetype)allocWithZone:(struct _NSZone *)zone
{
    if (!VVMetalProcessIsAllowed()) {
        return nil;
    }
    static BOOL adopted;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        adopted = adoptDeviceProtocols([VVMetalDevice class]);
        installTraceObjectIDs();
#ifdef VV_DEBUG
        VVMetalAnswersInstall();
#endif
        // 관찰 기록은 장치를 만들기 전에 깔아야 Metal이 처음 부르는 메서드부터 남는다(WI-14.002).
        if (adopted && VVMetalObservationRequested()) {
            VVMetalObserveInstall();
        }
    });
    return adopted ? [super allocWithZone:zone] : nil;
}

- (instancetype)initWithAcceleratorPort:(io_service_t)port
{
    // 상위의 -initWithAcceleratorPort:는 추상이라 부르지 않고 -[_MTLDevice init]만 부른다(MA-21).
    self = [super init];
    if (self == nil) {
        return nil;
    }
#ifdef VV_DEBUG
    if (VVMetalTestInitFailure()) {
        os_log_error(VVMetalLog(), "device init: test failure path, returning nil after [super init]");
        return nil;
    }
#endif
    // REQ-093, WI-11.003: Vulkan 장치가 없으면 Metal 장치를 만들지 않는다. 이유는 백엔드가 로그에 남긴다.
    _vulkan = [VVMetalVulkan backendForBundle:[NSBundle bundleForClass:[VVMetalDevice class]]];
    if (_vulkan == nil) {
        os_log_error(VVMetalLog(), "device not created: no Vulkan backend");
        VVMetalCount(VVMetalCounterDeviceFailures);
        return nil;
    }
    _fillPatternLock = [[NSLock alloc] init];
    _uploadPool = [VVMetalUploadPool poolWithDevice:(id<MTLDevice>)self vulkan:_vulkan];
    _stagingPool = [VVMetalStagingPool poolWithDevice:(id<MTLDevice>)self vulkan:_vulkan];
    _submitter = [VVMetalSubmitter submitterWithVulkan:_vulkan];
    if (_submitter == nil) {
        os_log_error(VVMetalLog(), "device not created: no submitter");
        VVMetalCount(VVMetalCounterDeviceFailures);
        return nil;
    }
    if (port == IO_OBJECT_NULL || IORegistryEntryGetRegistryEntryID(port, &_registryID) != KERN_SUCCESS) {
        _registryID = 0;
    }
    if (VVMetalAllowedAsWindowServer() && port != IO_OBJECT_NULL && IOObjectRetain(port) == KERN_SUCCESS) {
        _acceleratorPort = port;
    }
    os_log(VVMetalLog(), "device created: registryID=0x%llx vulkan=%{public}@ rendering=%d", _registryID, _vulkan.physicalDeviceName,
           _vulkan.features.rendering);
    if (_vulkan.features.argumentBuffers) {
        VVMetalInstallArgumentEncoderHook();
    }
    VVMetalCount(VVMetalCounterDevicesCreated);
    VVMetalStatsStart();
    return self;
}

// 완료 스레드를 멈춘다. 스레드가 끝나야 제출기와 Vulkan 백엔드가 해제된다.
- (void)dealloc
{
    if (_acceleratorPort != IO_OBJECT_NULL) {
        IOObjectRelease(_acceleratorPort);
    }
    [_submitter shutdown];
    if (_submitter != nil) {
        VVMetalStatsLog("device-released");
    }
}

// 초기화 때 받은 가속기 포트(WI-14.008 판단 실험). 런타임 메타데이터에서 -[_MTLDevice acceleratorPort]와
// -initWithAcceleratorPort:가 같은 형식(unsigned int)이고 _MTLDevice에는 포트를 저장하는 곳이 없다. WindowServer는 isHeadless가
// NO이면 Metal 합성기를 켜고 이 값을 계속 물었다(0일 때). 허용 앱에는 지금처럼 0(상위 구현)으로 답한다.
- (unsigned int)acceleratorPort
{
#ifdef VV_DEBUG
    VVMetalTraceTick(@"query acceleratorPort");  // WI-23.001
#endif
    return _acceleratorPort;
}

// Metal이 장치 등록 전에 넘기는 서비스 객체(MTLIOAccelService, MA-21). K2에서는 쓰지 않는다(REQ-092).
- (void)_setAcceleratorService:(id)service
{
}

// MA-31·32: 상위 구현은 featureProfile로 한계값을 찾으므로, 우리 표로 직접 채운다.
- (void)initLimits
{
    const VVMetalVulkanLimits vk = _vulkan.limits;
    const VVMetalLimitOverride overrides[] = {
        {"maxTotalComputeThreadsPerThreadgroup", vk.maxTotalThreadsPerThreadgroup},
        {"maxComputeThreadgroupMemory", vk.maxThreadgroupMemory},
        {"maxComputeBuffers", vk.maxComputeBuffers},
        {"minConstantBufferAlignmentBytes", vk.minConstantBufferAlignment},
        {"maxBufferLength", (double)vk.maxBufferLength},
    };
    const unsigned written = VVMetalFillLimits(self, overrides, sizeof overrides / sizeof overrides[0]);
    os_log_debug(VVMetalLog(), "initLimits: %u fields written", written);
}

#pragma mark - 기능 조회 (REQ-093: 구현한 범위만 참)

// M7은 compute 일부만 구현한다. GPU family·feature set 하나를 참으로 답하면 그 family의 렌더·텍스처 기능 전체를
// 약속하게 되므로 모두 거짓으로 답한다.
- (BOOL)supportsFamily:(MTLGPUFamily)gpuFamily
{
    return NO;
}

// MTLFeatureSet은 SDK에서 deprecated라 같은 크기의 NSUInteger로 받는다.
- (BOOL)supportsFeatureSet:(NSUInteger)featureSet
{
    return NO;
}

// 색·깊이·스텐실 첨부와 표본 읽기가 모두 되는 표본 수만(WI-30.007)
- (BOOL)supportsSampleCount:(NSUInteger)sampleCount
{
    return sampleCount == 1 || (sampleCount <= 64 && (sampleCount & (sampleCount - 1)) == 0 &&
                                ([self vvVulkan].features.sampleCounts & sampleCount) != 0);
}

- (BOOL)supportsTextureSampleCount:(NSUInteger)sampleCount
{
    return [self supportsSampleCount:sampleCount];
}

- (BOOL)supportsVertexAmplificationCount:(NSUInteger)count
{
    return NO;
}

// D24S8은 D32S8로 대체한다(WI-32.005). 깊이 면의 버퍼 복사만 지원하지 않는다.
- (BOOL)isDepth24Stencil8PixelFormatSupported
{
    VVMetalFormatInfo info;
    return VVMetalFormatLookup(MTLPixelFormatDepth24Unorm_Stencil8, &info) &&
           ([[self vvVulkan] optimalTilingFeaturesForFormat:info.format] & VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT) != 0;
}

- (BOOL)depth24Stencil8PixelFormatSupported
{
    return [self isDepth24Stencil8PixelFormatSupported];
}

- (BOOL)supportPriorityBand
{
    return NO;
}

#pragma mark ASTC (WI-32.005, METAL-DESIGN §10.8)

// 장치에 ASTC가 없어 올릴 때 풀어 RGBA8로 담는다(VVAstcDecode.h). LDR 2D만이고 HDR·3D는 지원하지 않는다.
- (BOOL)supportsASTCTextureCompression
{
    return YES;
}

- (BOOL)supportsASTCHDRTextureCompression
{
    return NO;
}

- (BOOL)supports3DASTCTextures
{
    return NO;
}

#pragma mark 함수 포인터 (WI-32.004, METAL-DESIGN §10.8)

// compute 파이프라인의 함수 테이블은 변환기의 분기로 지원한다. 렌더 단계의 테이블과 raytracing은 지원하지 않는다.
- (BOOL)supportsFunctionPointers
{
    return YES;
}

- (BOOL)supportsFunctionPointersFromRender
{
    return NO;
}

#pragma mark 간접 명령 버퍼 (WI-32.003, METAL-DESIGN §10.8)

- (nullable id<MTLIndirectCommandBuffer>)newIndirectCommandBufferWithDescriptor:(MTLIndirectCommandBufferDescriptor *)descriptor
                                                                maxCommandCount:(NSUInteger)maxCount
                                                                        options:(MTLResourceOptions)options
{
    return [VVMetalIndirectCommandBuffer bufferWithDevice:(id<MTLDevice>)self descriptor:descriptor maxCommandCount:maxCount
                                                  options:options];
}

#pragma mark 카운터 (WI-32.002, METAL-DESIGN §10.8)

- (nullable NSArray<id<MTLCounterSet>> *)counterSets
{
    return VVMetalCounterSets([self vvVulkan]);
}

- (nullable id<MTLCounterSampleBuffer>)newCounterSampleBufferWithDescriptor:(MTLCounterSampleBufferDescriptor *)descriptor
                                                                       error:(NSError **)error
{
    return [VVMetalCounterSampleBuffer bufferWithDevice:(id<MTLDevice>)self vulkan:[self vvVulkan] descriptor:descriptor error:error];
}

- (BOOL)supportsCounterSampling:(MTLCounterSamplingPoint)samplingPoint
{
    return VVMetalCounterSamplingSupported([self vvVulkan], samplingPoint);
}

// CPU 시각은 ns(CLOCK_UPTIME_RAW, 인텔 Mac의 mach_absolute_time과 같은 단위), GPU 시각은 샘플 버퍼와 같은 틱이다.
// 장치가 보정 타임스탬프를 지원하지 않으면 둘 다 0(앱이 단위를 바꿀 수 없다는 뜻).
- (void)sampleTimestamps:(MTLTimestamp *)cpuTimestamp gpuTimestamp:(MTLTimestamp *)gpuTimestamp
{
    uint64_t cpu = 0;
    uint64_t gpu = 0;
    if (![[self vvVulkan] sampleCPUTime:&cpu gpuTime:&gpu]) {
        cpu = 0;
        gpu = 0;
    }
    if (cpuTimestamp != NULL) {
        *cpuTimestamp = cpu;
    }
    if (gpuTimestamp != NULL) {
        *gpuTimestamp = gpu;
    }
}

// 상위 구현은 아래를 늘 YES로 답한다. 앱이 이 답을 믿고 압축 텍스처를 고르므로 실제로 되는 것만 답한다(WI-29.009, METAL-ANALYSIS
// MA-134). BC는 장치가 지원하면 된다(WI-30.006). 32비트 실수 형식의 여러 표본(MSAA)도 장치에 묻는다(WI-30.007). 3D BC는 장치가 3D 이미지를 만들 수 있을 때 된다(WI-32.005). is…·…3D…·…bpc…는 같은 뜻의
// 비공개 이름이다.
- (BOOL)supportsBCTextureCompression
{
    return [self vvVulkan].features.textureCompressionBC;
}

- (BOOL)isBCTextureCompressionSupported
{
    return [self supportsBCTextureCompression];
}

// 3D BC(WI-32.005): BC를 지원하고 대표 형식(BC1·BC7)의 3D 이미지를 만들 수 있을 때.
- (BOOL)supports3DBCTextures
{
    VVMetalVulkan *vulkan = [self vvVulkan];
    const VkImageUsageFlags usage = VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    return vulkan.features.textureCompressionBC && [vulkan supports3DImageForFormat:VK_FORMAT_BC1_RGBA_UNORM_BLOCK usage:usage] &&
           [vulkan supports3DImageForFormat:VK_FORMAT_BC7_UNORM_BLOCK usage:usage];
}

- (BOOL)supports32BitMSAA
{
    const VkImageUsageFlags usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
                                    VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    VVMetalVulkan *vulkan = [self vvVulkan];
    return (vulkan.features.sampleCounts & VK_SAMPLE_COUNT_4_BIT) != 0 &&
           ([vulkan sampleCountsForFormat:VK_FORMAT_R32G32B32A32_SFLOAT usage:usage flags:VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT] &
            VK_SAMPLE_COUNT_4_BIT) != 0;
}

- (BOOL)supports32bpcMSAATextures
{
    return [self supports32BitMSAA];
}

- (BOOL)isMsaa32bSupported
{
    return [self supports32BitMSAA];
}

#pragma mark - 검증 레이어 (WI-29.011, MA-138)

// 검증 모드에서 Metal이 장치를 등록할 때 부른다. 감싼 장치는 이 장치를 붙잡고, 장치는 프로세스가 끝날 때까지 산다.
// macOS 26의 WindowServer는 검증 모드가 아닌데도 부르므로(WI-29.004b), 그때는 상위 구현처럼 nil로 답한다.
- (id)_deviceWrapper
{
    if (!VVMetalValidationEnabled()) {
        return nil;
    }
    @synchronized(self) {
        if (_validationDevice == nil) {
            _validationDevice = VVMetalValidationDevice((id<MTLDevice>)self);
        }
        return _validationDevice;
    }
}

- (void)_setDeviceWrapper:(id)wrapper
{
    @synchronized(self) {
        _validationDevice = wrapper;
    }
}

// 검증 레이어가 장치에 묻는다(상위 클래스에는 없음).
- (NSBundle *)bundleForClass
{
    return [NSBundle bundleForClass:[self class]];
}

// set…Bytes로 넣을 수 있는 길이. 상위 클래스의 값은 0이라 검증 레이어가 모든 setBytes를 막는다.
- (NSUInteger)maxComputeInlineDataSize
{
    return VVMetalMaxSetBytesLength;
}

- (NSUInteger)maxVertexInlineDataSize
{
    return VVMetalMaxSetBytesLength;
}

- (NSUInteger)maxFragmentInlineDataSize
{
    return VVMetalMaxSetBytesLength;
}

// 검증 레이어가 기능을 허용할지 묻는 속성. 시험으로 동작을 확인한 기능만, 검증 모드에서만 YES다. QuartzCore·MPS도 이 속성으로 경로를
// 고를 수 있어 평소에는 상위 클래스의 답(NO)을 그대로 둔다(MA-138).
#define VV_VALIDATION_FEATURE(name)                                                                                              \
    -(BOOL)name                                                                                                                  \
    {                                                                                                                            \
        return VVMetalValidationEnabled();                                                                                                      \
    }
VV_VALIDATION_FEATURE(supportsNonUniformThreadgroupSize)  // WI-29.010
VV_VALIDATION_FEATURE(supportsIndirectDrawAndDispatch)  // WI-29.009
VV_VALIDATION_FEATURE(supportsBaseVertexInstanceDrawing)  // WI-15.006
VV_VALIDATION_FEATURE(supportsReadWriteTextureArguments)  // 32비트 한 채널, MA-134
VV_VALIDATION_FEATURE(supportsResourceHeaps)  // WI-29.004
VV_VALIDATION_FEATURE(supportsSharedStorageHeapResources)  // WI-29.004
VV_VALIDATION_FEATURE(supportsSharedStorageTextures)  // WI-15.003
VV_VALIDATION_FEATURE(supportsSamplerCompareFunction)  // WI-27.008
VV_VALIDATION_FEATURE(supportsTextureSwizzle)  // WI-15.003
VV_VALIDATION_FEATURE(supportsComputeMemoryBarrier)  // 늘 넣는 장벽
VV_VALIDATION_FEATURE(supportsSIMDGroup)  // WI-27.003
VV_VALIDATION_FEATURE(supportsSIMDReduction)  // WI-27.003
VV_VALIDATION_FEATURE(supportsSIMDShufflesAndBroadcast)  // WI-27.003
VV_VALIDATION_FEATURE(supportsQuadGroup)  // WI-27.003
VV_VALIDATION_FEATURE(supportsQuadReduction)  // WI-27.003
VV_VALIDATION_FEATURE(supportsQuadShufflesAndBroadcast)  // WI-27.003
#undef VV_VALIDATION_FEATURE

// 검증 레이어가 쓸 수 있는 [[threadgroup(n)]] 번호의 수
- (NSUInteger)maxComputeLocalMemorySizes
{
    return VVMetalArgumentSlotCount;
}

#pragma mark - 장치 속성

- (NSString *)name
{
    return kDeviceName;
}

- (uint64_t)registryID
{
#ifdef VV_DEBUG
    VVMetalTraceTick(@"query registryID");  // WI-23.001
#endif
    return _registryID;
}

- (BOOL)isLowPower
{
    return NO;
}

// 허용 앱에는 디스플레이를 구동하지 않는 장치로 답한다(M7, REQ-110 범위 밖). WindowServer로 허용됐을 때는(WI-14.008 판단 실험)
// 이 virtio-gpu가 실제로 화면을 내보내므로 NO로 답한다. WindowServer는 장치를 받은 뒤 이 값을 물었고 YES일 때 CPU 합성기를
// 골랐다(METAL-ANALYSIS, WI-14.008 실험 1).
- (BOOL)isHeadless
{
#ifdef VV_DEBUG
    VVMetalTraceTick(@"query isHeadless");  // WI-23.001
    // 조사용(WI-29.004, 디버그 번들만): 이 파일이 있으면 WindowServer에도 headless로 답해 Metal 합성기를 켜지 않게 한다.
    if (access("/private/var/tmp/vvmetal-ws-headless", F_OK) == 0) {
        return YES;
    }
#endif
    return !VVMetalAllowedAsWindowServer();
}

- (BOOL)isRemovable
{
    return NO;
}

// Venus 메모리 특성은 WI-11.003에서 Vulkan 메모리 형식으로 정한다. 그 전에는 통합 메모리를 약속하지 않는다.
- (BOOL)hasUnifiedMemory
{
    return NO;
}

- (MTLDeviceLocation)location
{
    return MTLDeviceLocationSlot;
}

- (NSUInteger)locationNumber
{
    return 0;
}

- (uint64_t)maxTransferRate
{
    return 0;
}

// 다른 GPU와 묶이지 않은 장치(Metal 문서: peer group이 없으면 0).
- (uint64_t)peerGroupID
{
    return 0;
}

- (uint32_t)peerIndex
{
    return 0;
}

- (uint32_t)peerCount
{
    return 0;
}

- (NSUInteger)currentAllocatedSize
{
    return 0;
}

// 장치 전용(device-local) 힙 가운데 가장 큰 것. Venus가 보여 주는 호스트 GPU 메모리다.
- (uint64_t)recommendedMaxWorkingSetSize
{
    return _vulkan.limits.deviceLocalMemorySize;
}

- (uint64_t)dedicatedMemorySize
{
    return _vulkan.limits.deviceLocalMemorySize;
}

- (uint64_t)sharedMemorySize
{
    return _vulkan.limits.hostVisibleOnlyMemorySize;
}

- (NSUInteger)maxBufferLength
{
    return (NSUInteger)_vulkan.limits.maxBufferLength;
}

- (NSUInteger)maxThreadgroupMemoryLength
{
    return _vulkan.limits.maxThreadgroupMemory;
}

- (MTLSize)maxThreadsPerThreadgroup
{
    const uint32_t *axes = _vulkan.limits.maxThreadsPerThreadgroup;
    return MTLSizeMake(axes[0], axes[1], axes[2]);
}

- (NSUInteger)minimumTextureBufferAlignmentForPixelFormat:(MTLPixelFormat)format
{
    return (NSUInteger)VVMetalLimitValue("linearTextureAlignmentBytes");
}

// MTLDeviceSPI(MA-30). 비트 의미는 확인하지 않았으므로 0(정보 없음)으로 둔다.
- (uint64_t)featureProfile
{
    return 0;
}

- (uint64_t)halfFPConfig
{
    return 0;
}

- (uint64_t)singleFPConfig
{
    return 0;
}

- (uint64_t)doubleFPConfig
{
    return 0;
}

- (BOOL)metalAssertionsEnabled
{
    return _metalAssertionsEnabled;
}

- (void)setMetalAssertionsEnabled:(BOOL)enabled
{
    _metalAssertionsEnabled = enabled;
}

#pragma mark - 크기 계산 (힙은 WI-29.004, sparse 텍스처는 범위 밖)

- (MTLSizeAndAlign)heapBufferSizeAndAlignWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    (void)options;
    return VVMetalHeapBufferSizeAndAlign(length);
}

- (MTLSizeAndAlign)heapTextureSizeAndAlignWithDescriptor:(MTLTextureDescriptor *)descriptor
{
    return VVMetalHeapTextureSizeAndAlign(descriptor);
}

- (MTLSize)sparseTileSizeWithTextureType:(MTLTextureType)textureType
                             pixelFormat:(MTLPixelFormat)pixelFormat
                             sampleCount:(NSUInteger)sampleCount
{
    return MTLSizeMake(0, 0, 0);
}

- (MTLSize)sparseTileSizeWithTextureType:(MTLTextureType)textureType
                             pixelFormat:(MTLPixelFormat)pixelFormat
                             sampleCount:(NSUInteger)sampleCount
                         sparsePageSize:(MTLSparsePageSize)sparsePageSize
{
    return MTLSizeMake(0, 0, 0);
}

#pragma mark - 추적 ID (WI-20.006)

// Metal SPI의 globalTraceObjectID(uint64_t, 읽기 전용). MPS(MPSCore)가 SkyLight 창 효과에서 우리 객체에 부른다(MA-81).
// 공개 Metal 객체 클래스 모두에 같은 구현을 더한다. 값은 객체가 살아 있는 동안 다른 객체와 겹치지 않으면 되므로 주소를 쓴다.
static uint64_t traceObjectID(id self, SEL _cmd)
{
    return (uint64_t)(uintptr_t)(__bridge void *)self;
}

static void installTraceObjectIDs(void)
{
    static const char *const kClasses[] = {
        "VVMetalDevice",        "VVMetalBuffer",         "VVMetalCommandQueue",      "VVMetalCommandBuffer",
        "VVMetalBlitEncoder",   "VVMetalComputeEncoder", "VVMetalComputePipeline",   "VVMetalSamplerState",
        "VVMetalDepthStencilState", "VVMetalTexture",    "VVMetalRenderPipeline",    "VVMetalRenderEncoder",
    };
    const SEL selector = sel_registerName("globalTraceObjectID");
    for (size_t i = 0; i < sizeof kClasses / sizeof kClasses[0]; i++) {
        Class cls = objc_getClass(kClasses[i]);
        if (cls != Nil && !class_addMethod(cls, selector, (IMP)traceObjectID, "Q16@0:8")) {
            os_log_debug(VVMetalLog(), "globalTraceObjectID already on %{public}s", kClasses[i]);
        }
    }
}

#pragma mark - 버퍼 (WI-11.004, REQ-095)

// 상한은 Vulkan 장치에서 계산한 maxBufferLength다(storage buffer 범위와 할당 한도 중 작은 값, MA-37).
- (id)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    return [VVMetalBuffer bufferWithDevice:(id<MTLDevice>)self
                                    vulkan:_vulkan
                                    length:length
                                 maxLength:(NSUInteger)_vulkan.limits.maxBufferLength
                                   options:options
                                     bytes:NULL];
}

- (id)newBufferWithBytes:(const void *)pointer length:(NSUInteger)length options:(MTLResourceOptions)options
{
    if (pointer == NULL) {
        return nil;
    }
    return [VVMetalBuffer bufferWithDevice:(id<MTLDevice>)self
                                    vulkan:_vulkan
                                    length:length
                                 maxLength:(NSUInteger)_vulkan.limits.maxBufferLength
                                   options:options
                                     bytes:pointer];
}

// 사용자 메모리를 그대로 GPU 메모리로 쓰는 기능은 Venus가 제공하지 않는다(외부 메모리 가져오기 없음, docs/VULKAN.md §5).
// WindowServer(QuartzCore)는 CPU 이미지를 텍스처로 복사하려고 이것을 쓰고, nil이면 그 텍스처가 채워지지 않는다(MA-79).
// 그래서 복사로 흉내 낸다(VVMetalBuffer copiedBufferWithDevice:, 같은 메모리가 아니라는 한계는 METAL-DESIGN §10.4).
#ifdef VV_DEBUG
static void logNoCopyRequest(const void *pointer, NSUInteger length, MTLResourceOptions options, BOOL hasDeallocator);
#endif

- (id)newBufferWithBytesNoCopy:(void *)pointer
                        length:(NSUInteger)length
                       options:(MTLResourceOptions)options
                   deallocator:(void (^)(void *pointer, NSUInteger length))deallocator
{
#ifdef VV_DEBUG
    logNoCopyRequest(pointer, length, options, deallocator != nil);
#endif
    return [VVMetalBuffer copiedBufferWithDevice:(id<MTLDevice>)self
                                          vulkan:_vulkan
                                           bytes:pointer
                                          length:length
                                       maxLength:(NSUInteger)_vulkan.limits.maxBufferLength
                                         options:options
                                     deallocator:deallocator];
}

#ifdef VV_DEBUG
// NoCopy 버퍼 조사(WI-20.002): 크기, 옵션(저장 방식·CPU 캐시 방식·위험 추적), 포인터·길이의 페이지 정렬, deallocator 유무,
// 부른 곳(번들·관찰 전달·CoreFoundation·libobjc 프레임을 건너뛴 바깥 네 프레임의 이미지와 기호). 흉내 방식(복사 시점)을
// 정하는 자료다. 관찰 기록을 켜면 호출이 NSInvocation으로 전달되어 그 프레임들이 끼므로 건너뛴다.
enum { kNoCopyStackFrames = 32, kNoCopyCallerFrames = 4 };

static BOOL skippedCallerImage(const char *image)
{
    static const char *const kSkipped[] = {"VirtioMetal", "CoreFoundation", "libobjc.A.dylib"};
    for (size_t i = 0; i < sizeof kSkipped / sizeof kSkipped[0]; i++) {
        if (strcmp(image, kSkipped[i]) == 0) {
            return YES;
        }
    }
    return NO;
}

static void logNoCopyRequest(const void *pointer, NSUInteger length, MTLResourceOptions options, BOOL hasDeallocator)
{
    void *frames[kNoCopyStackFrames];
    const int count = backtrace(frames, kNoCopyStackFrames);
    char callers[768] = "";
    size_t used = 0;
    int shown = 0;
    for (int i = 1; i < count && shown < kNoCopyCallerFrames && used < sizeof callers; i++) {
        Dl_info info;
        const char *image = "?", *symbol = "?";
        if (dladdr(frames[i], &info) != 0) {
            image = info.dli_fname != NULL && strrchr(info.dli_fname, '/') != NULL ? strrchr(info.dli_fname, '/') + 1 : "?";
            symbol = info.dli_sname != NULL ? info.dli_sname : "?";
        }
        if (skippedCallerImage(image)) {
            continue;
        }
        used += (size_t)snprintf(callers + used, sizeof callers - used, "%s%s`%s", shown > 0 ? " < " : "", image, symbol);
        shown++;
    }
    const uintptr_t address = (uintptr_t)pointer;
    os_log(VVMetalLog(),
           "nocopy request: length=%lu storage=%lu cpuCache=%lu hazard=%lu pageAlignedPointer=%d pageAlignedLength=%d "
           "deallocator=%d caller=%{public}s",
           (unsigned long)length, (unsigned long)((options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift),
           (unsigned long)(options & MTLResourceCPUCacheModeMask),
           (unsigned long)((options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift),
           (address & (vm_page_size - 1)) == 0, (length & (vm_page_size - 1)) == 0, hasDeallocator, callers);
}
#endif

#pragma mark - 인코더 지원 (WI-11.006)

// 바이트 값 v마다 v를 4번 담은 1 KiB Shared 버퍼. fillBuffer의 정렬 밖 앞뒤 바이트를 여기서 복사한다(VVMetalBlitEncoder).
- (VVMetalBuffer *)vvFillPatternBuffer
{
    enum { kValues = 256, kBytesPerValue = 4 };
    [_fillPatternLock lock];
    if (_fillPattern == nil) {
        uint8_t bytes[kValues * kBytesPerValue];
        for (unsigned v = 0; v < kValues; v++) {
            memset(bytes + v * kBytesPerValue, (int)v, kBytesPerValue);
        }
        _fillPattern = [VVMetalBuffer bufferWithDevice:(id<MTLDevice>)self
                                                vulkan:_vulkan
                                                length:sizeof bytes
                                             maxLength:sizeof bytes
                                               options:MTLResourceStorageModeShared
                                                 bytes:bytes];
    }
    VVMetalBuffer *pattern = _fillPattern;
    [_fillPatternLock unlock];
    return pattern;
}

- (VVMetalVulkan *)vvVulkan
{
    return _vulkan;
}

- (VVMetalUploadChunk *)vvUploadChunk
{
    return [_uploadPool acquireChunk];
}

- (VVMetalStagingPool *)vvStagingPool
{
    return _stagingPool;
}

- (VkResult)vvSubmitRecording:(VVMetalRecording *)recording wait:(BOOL)wait
{
    const VkResult finished = [recording finish];
    if (finished != VK_SUCCESS) {
        return finished;
    }
    dispatch_semaphore_t done = wait ? dispatch_semaphore_create(0) : nil;
    __block VkResult completed = VK_SUCCESS;
    [_submitter submit:recording.commandBuffer
            completion:^(VkResult result) {
                (void)recording;  // 블록이 기록을 완료까지 붙잡는다
                completed = result;
                if (done != nil) {
                    dispatch_semaphore_signal(done);
                }
            }];
    if (!wait) {
        return VK_SUCCESS;
    }
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return completed;
}

#pragma mark - 라이브러리 (WI-13.002b, REQ-101)

// metallib을 받는 공개 메서드를 재정의해 검사(VVMetalLibraryCheck)한 뒤 Metal의 구현에 넘긴다. 선택자는 _MTLDevice가
// 구현함을 런타임 메타데이터로 확인했다(MA-47). 기본 라이브러리(번들의 default.metallib)는 Metal이 이 재정의를 거치지 않고
// 읽으므로 따로 재정의한다(MA-47에서 확인). 소스 경로(newLibraryWithSource:)는 Metal 컴파일러가 만든 결과라 검사하지
// 않는다. 파일을 읽지 못하면 검사 없이 넘겨 Metal이 자기 오류(파일 없음 등)를 돌려주게 한다.
static NSString *const kDefaultLibraryName = @"default";
static NSString *const kLibraryExtension = @"metallib";

static id rejectLibrary(NSString *what, NSString *reason, NSError **error)
{
    os_log_error(VVMetalLog(), "library %{public}@ refused before Metal: %{public}@", what, reason);
    if (error != NULL) {
        *error = VVMetalInvalidLibraryError(reason);
    }
    return nil;
}

- (id)newLibraryWithData:(dispatch_data_t)data error:(NSError **)error
{
    if (data == nil) {
        return [super newLibraryWithData:data error:error];
    }
    const void *bytes = NULL;
    size_t length = 0;
    // 연속된 바이트가 필요하다. 이미 연속이면 복사 없이 같은 메모리를 가리킨다. bytes는 map이 살아 있는 동안만 유효하므로
    // ARC가 마지막 사용 뒤 바로 해제하지 않게 precise lifetime으로 둔다.
    __attribute__((objc_precise_lifetime)) dispatch_data_t map = dispatch_data_create_map(data, &bytes, &length);
    NSString *reason = map == nil ? nil : VVMetalLibraryRejectionReason(bytes, length);
    if (reason != nil) {
        return rejectLibrary(@"(data)", reason, error);
    }
    return [super newLibraryWithData:data error:error];
}

- (NSString *)vvRejectionReasonForFileURL:(NSURL *)url
{
    NSData *contents = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL];
    return contents == nil ? nil : VVMetalLibraryRejectionReason(contents.bytes, contents.length);
}

- (id)newLibraryWithURL:(NSURL *)url error:(NSError **)error
{
    NSString *reason = url.isFileURL ? [self vvRejectionReasonForFileURL:url] : nil;
    if (reason != nil) {
        return rejectLibrary(url.lastPathComponent, reason, error);
    }
    return [super newLibraryWithURL:url error:error];
}

- (id)newLibraryWithFile:(NSString *)filepath error:(NSError **)error
{
    NSString *reason = filepath == nil ? nil : [self vvRejectionReasonForFileURL:[NSURL fileURLWithPath:filepath]];
    if (reason != nil) {
        return rejectLibrary(filepath.lastPathComponent, reason, error);
    }
    return [super newLibraryWithFile:filepath error:error];
}

- (NSString *)vvRejectionReasonForDefaultLibraryIn:(NSBundle *)bundle
{
    NSURL *url = [bundle URLForResource:kDefaultLibraryName withExtension:kLibraryExtension];
    return url == nil ? nil : [self vvRejectionReasonForFileURL:url];
}

- (id)newDefaultLibrary
{
    NSString *reason = [self vvRejectionReasonForDefaultLibraryIn:[NSBundle mainBundle]];
    if (reason != nil) {
        return rejectLibrary(@"default (main bundle)", reason, NULL);
    }
    return [super newDefaultLibrary];
}

- (id)newDefaultLibraryWithBundle:(NSBundle *)bundle error:(NSError **)error
{
    NSString *reason = bundle == nil ? nil : [self vvRejectionReasonForDefaultLibraryIn:bundle];
    if (reason != nil) {
        return rejectLibrary([@"default in " stringByAppendingString:bundle.bundlePath.lastPathComponent], reason, error);
    }
    return [super newDefaultLibraryWithBundle:bundle error:error];
}

#pragma mark - compute 파이프라인 (WI-11.007, REQ-099·101)

// 공개 만들기 메서드를 모두 재정의한다. _MTLDevice의 구현은 드라이버 컴파일러 연결(SPI)에 기대므로 부르지 않는다.
// reflection(인자 정보)은 변환기가 읽은 것으로 준다(WI-29.010). 비동기 변형은 전역 큐에서 만들고 처리기를 부른다.
- (id)newComputePipelineStateWithFunction:(id<MTLFunction>)function error:(NSError **)error
{
    return [VVMetalComputePipeline pipelineWithDevice:(id<MTLDevice>)self
                                               vulkan:_vulkan
                                             function:function
                                      linkedFunctions:nil
                                                label:nil
                                      maxTotalThreads:0
                                                error:error];
}

- (id)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                                  options:(MTLPipelineOption)options
                               reflection:(MTLAutoreleasedComputePipelineReflection *)reflection
                                    error:(NSError **)error
{
    VVMetalComputePipeline *pipeline = [self newComputePipelineStateWithFunction:function error:error];
    if (reflection != NULL) {
        *reflection = pipeline.reflection;
    }
    return pipeline;
}

- (id)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                                    options:(MTLPipelineOption)options
                                 reflection:(MTLAutoreleasedComputePipelineReflection *)reflection
                                      error:(NSError **)error
{
    VVMetalComputePipeline *pipeline = [VVMetalComputePipeline pipelineWithDevice:(id<MTLDevice>)self
                                                                           vulkan:_vulkan
                                                                         function:descriptor.computeFunction
                                                                  linkedFunctions:descriptor.linkedFunctions
                                                                            label:descriptor.label
                                                                  maxTotalThreads:descriptor.maxTotalThreadsPerThreadgroup
                                                                            error:error];
    if (reflection != NULL) {
        *reflection = pipeline.reflection;
    }
    return pipeline;
}

- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                          completionHandler:(MTLNewComputePipelineStateCompletionHandler)completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        NSError *error = nil;
        id<MTLComputePipelineState> pipeline = [self newComputePipelineStateWithFunction:function error:&error];
        completionHandler(pipeline, error);
    });
}

- (void)newComputePipelineStateWithFunction:(id<MTLFunction>)function
                                    options:(MTLPipelineOption)options
                          completionHandler:(MTLNewComputePipelineStateWithReflectionCompletionHandler)completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        NSError *error = nil;
        VVMetalComputePipeline *pipeline = [self newComputePipelineStateWithFunction:function error:&error];
        completionHandler(pipeline, pipeline.reflection, error);
    });
}

- (void)newComputePipelineStateWithDescriptor:(MTLComputePipelineDescriptor *)descriptor
                                      options:(MTLPipelineOption)options
                            completionHandler:(MTLNewComputePipelineStateWithReflectionCompletionHandler)completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        NSError *error = nil;
        VVMetalComputePipeline *pipeline = [self newComputePipelineStateWithDescriptor:descriptor
                                                                               options:options
                                                                            reflection:NULL
                                                                                 error:&error];
        completionHandler(pipeline, pipeline.reflection, error);
    });
}

#pragma mark - 명령 큐 (WI-11.005, REQ-096)

// _MTLDevice도 이 선택자들을 구현하지만(런타임 메타데이터) 그 구현이 드라이버에 기대는 부분을 모르므로 모두 재정의한다.
- (id)newCommandQueue
{
    return [VVMetalCommandQueue queueWithDevice:(id<MTLDevice>)self submitter:_submitter maxCommandBufferCount:0];
}

- (id)newCommandQueueWithMaxCommandBufferCount:(NSUInteger)maxCommandBufferCount
{
    return [VVMetalCommandQueue queueWithDevice:(id<MTLDevice>)self
                                      submitter:_submitter
                          maxCommandBufferCount:maxCommandBufferCount];
}

- (id)newCommandQueueWithDescriptor:(MTLCommandQueueDescriptor *)descriptor API_AVAILABLE(macos(15.0))
{
    return [VVMetalCommandQueue queueWithDevice:(id<MTLDevice>)self
                                      submitter:_submitter
                          maxCommandBufferCount:descriptor.maxCommandBufferCount];
}

#pragma mark - 렌더 파이프라인 (WI-15.006)

- (id)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor error:(NSError **)error
{
    return [VVMetalRenderPipeline pipelineWithDevice:(id<MTLDevice>)self vulkan:_vulkan descriptor:descriptor error:error];
}

// reflection은 정점·조각 함수의 인자 정보다(WI-29.010).
- (id)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                                   options:(MTLPipelineOption)options
                                reflection:(MTLAutoreleasedRenderPipelineReflection *)reflection
                                     error:(NSError **)error
{
    VVMetalRenderPipeline *pipeline = [self newRenderPipelineStateWithDescriptor:descriptor error:error];
    if (reflection != NULL) {
        *reflection = pipeline.reflection;
    }
    return pipeline;
}

- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                           completionHandler:(MTLNewRenderPipelineStateCompletionHandler)completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        id<MTLRenderPipelineState> pipeline = [self newRenderPipelineStateWithDescriptor:descriptor error:&error];
        completionHandler(pipeline, error);
    });
}

- (void)newRenderPipelineStateWithDescriptor:(MTLRenderPipelineDescriptor *)descriptor
                                     options:(MTLPipelineOption)options
                           completionHandler:(MTLNewRenderPipelineStateWithReflectionCompletionHandler)completionHandler
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        VVMetalRenderPipeline *pipeline = [self newRenderPipelineStateWithDescriptor:descriptor error:&error];
        completionHandler(pipeline, pipeline.reflection, error);
    });
}

#pragma mark - 텍스처 (WI-15.003)

- (id)newTextureWithDescriptor:(id)descriptor
{
    return [VVMetalTexture textureWithDevice:(id<MTLDevice>)self descriptor:descriptor];
}

- (id)newTextureWithDescriptor:(id)descriptor iosurface:(IOSurfaceRef)iosurface plane:(NSUInteger)plane
{
    if (iosurface == NULL) {
        os_log_error(VVMetalLog(), "texture (IOSurface) not created: nil surface");
        return nil;
    }
    return [VVMetalTexture textureWithDevice:(id<MTLDevice>)self descriptor:descriptor iosurface:iosurface plane:plane];
}

#pragma mark - 상태 객체 (WI-15.002)

- (id)newDepthStencilStateWithDescriptor:(id)descriptor
{
    return [VVMetalDepthStencilState depthStencilWithDevice:(id<MTLDevice>)self descriptor:descriptor];
}

- (id)newSamplerStateWithDescriptor:(id)descriptor
{
    return [VVMetalSamplerState samplerWithDevice:(id<MTLDevice>)self vulkan:_vulkan descriptor:descriptor];
}

#pragma mark - 만들기 (아직 nil)

- (id)newFence
{
    return [[VVMetalFence alloc] initWithDevice:(id<MTLDevice>)self];
}

// 자동 배치 힙(WI-29.004). macOS 26 QuartzCore가 WindowServer 시작 때 만든다(MA-128).
- (id)newHeapWithDescriptor:(id)descriptor
{
    return [VVMetalHeap heapWithDevice:(id<MTLDevice>)self descriptor:descriptor];
}


// 비공개 이름(maxCount:)도 같은 뜻으로 받는다(WI-32.003).
- (id)newIndirectCommandBufferWithDescriptor:(id)descriptor maxCount:(NSUInteger)maxCount options:(MTLResourceOptions)options
{
    return [self newIndirectCommandBufferWithDescriptor:descriptor maxCommandCount:maxCount options:options];
}

// argument buffer 하나에 넣을 수 있는 샘플러 수. VVMetalResourceHeap의 샘플러 자리(2048)보다 작게 답한다.
- (NSUInteger)maxArgumentBufferSamplerCount
{
    return _vulkan.features.argumentBuffers ? 1024 : 0;
}

// argument encoder(WI-30.010). 함수에서 만드는 길은 VVMetalInstallArgumentEncoderHook이 잇는다.
- (id)newArgumentEncoderWithArguments:(NSArray<MTLArgumentDescriptor *> *)arguments
{
    return [VVMetalArgumentEncoder encoderWithDevice:(id<MTLDevice>)self arguments:arguments];
}

- (id)newIndirectArgumentBufferLayoutWithStructType:(id)structType
{
    return nil;
}

- (id)newIndirectComputeCommandEncoderWithBuffer:(id)buffer
{
    return nil;
}

- (id)newIndirectRenderCommandEncoderWithBuffer:(id)buffer
{
    return nil;
}

- (id)newIntersectionFunctionTableWithDescriptor:(id)descriptor
{
    return nil;
}

- (id)newVisibleFunctionTableWithDescriptor:(id)descriptor
{
    return nil;
}

// 인자 3번째는 deallocator 블록이다(인코딩 @?). 블록 서명은 확인하지 않았으므로 객체로 받는다.
- (id)newTiledTextureWithBytesNoCopy:(void *)bytes
                              length:(NSUInteger)length
                         deallocator:(id)deallocator
                          descriptor:(id)descriptor
                              offset:(NSUInteger)offset
                         bytesPerRow:(NSUInteger)bytesPerRow
{
    return nil;
}

- (id)newTiledTextureWithBytesNoCopy:(void *)bytes
                              length:(NSUInteger)length
                          descriptor:(id)descriptor
                              offset:(NSUInteger)offset
                         bytesPerRow:(NSUInteger)bytesPerRow
{
    return nil;
}

@end
