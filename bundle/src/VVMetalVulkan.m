// Vulkan 백엔드 (WI-11.003, METAL-DESIGN §3.4).
//
// Vulkan 로더를 거치지 않고 ICD의 vk_icdGetInstanceProcAddr를 직접 쓴다. 로더를 쓰면 사용자 환경의 다른 ICD·레이어 설정
// (VK_DRIVER_FILES 등)이 Metal 장치에 섞이기 때문이다. ICD 인터페이스 버전은 vk_icdNegotiateLoaderICDInterfaceVersion으로
// 맞춘다(Vulkan loader-ICD 인터페이스, 공개 문서 LoaderDriverInterface).
#import "VVMetalVulkan.h"

#import <os/lock.h>

#import "VVMetalResourceHeap.h"
#import "VVMetalValidation.h"

#import "VVMetalBuffer.h"

#import "VVMetalPolicy.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <string.h>
#include <time.h>

// 번들 안의 ICD 위치(scripts/build-bundle.sh가 넣는다).
static NSString *const kICDRelativePath = @"Contents/Frameworks/libvulkan_virtio.dylib";
// Metal 명령 큐가 timeline semaphore로 완료를 기다리므로(METAL-DESIGN §3.3) Vulkan 1.2가 필요하다.
static const uint32_t kRequiredApiVersion = VK_API_VERSION_1_2;
// loader-ICD 인터페이스에서 우리가 다룰 수 있는 최고 버전. ICD가 더 낮은 값으로 낮춰 답한다.
static const uint32_t kLoaderICDInterfaceVersion = 7;
// 이 버전 미만이면 vk_icdGetInstanceProcAddr로 모든 함수를 찾을 수 없다(LoaderDriverInterface).
static const uint32_t kMinimumICDInterfaceVersion = 5;
// Metal 쪽 상한. 이보다 큰 Vulkan 값이 있어도 MTLDevice 관례값을 넘지 않게 한다.
static const uint32_t kMetalMaxTotalThreads = 1024;
static const uint32_t kMetalMaxComputeBuffers = 31;
static const uint32_t kMetalMinConstantBufferAlignment = 256;
// Metal 코드가 흔히 가정하는 SIMD 폭(WI-27.003, METAL-DESIGN §5.9). 장치가 compute subgroup 크기를 고정할 수 있으면 이 값으로 둔다.
static const uint32_t kMetalSimdWidth = 32;

typedef VkResult (*PFN_NegotiateICDInterface)(uint32_t *version);

// 장치에 VK_EXT_calibrated_timestamps가 있고 장치 시간 영역을 읽을 수 있는지(WI-32.002, MA-165)
static BOOL supportsDeviceTimeDomain(PFN_vkGetInstanceProcAddr getProc, VkInstance instance, VkPhysicalDevice device)
{
    PFN_vkEnumerateDeviceExtensionProperties enumerate =
        (PFN_vkEnumerateDeviceExtensionProperties)getProc(instance, "vkEnumerateDeviceExtensionProperties");
    PFN_vkGetPhysicalDeviceCalibrateableTimeDomainsEXT getDomains =
        (PFN_vkGetPhysicalDeviceCalibrateableTimeDomainsEXT)getProc(instance, "vkGetPhysicalDeviceCalibrateableTimeDomainsEXT");
    if (enumerate == NULL || getDomains == NULL) {
        return NO;
    }
    uint32_t count = 0;
    if (enumerate(device, NULL, &count, NULL) != VK_SUCCESS || count == 0) {
        return NO;
    }
    VkExtensionProperties *extensions = calloc(count, sizeof(*extensions));
    if (extensions == NULL) {
        return NO;
    }
    BOOL present = NO;
    if (enumerate(device, NULL, &count, extensions) == VK_SUCCESS) {
        for (uint32_t i = 0; i < count && !present; i++) {
            present = strcmp(extensions[i].extensionName, VK_EXT_CALIBRATED_TIMESTAMPS_EXTENSION_NAME) == 0;
        }
    }
    free(extensions);
    if (!present) {
        return NO;
    }
    uint32_t domainCount = 0;
    VkTimeDomainEXT domains[8];
    domainCount = sizeof domains / sizeof domains[0];
    const VkResult result = getDomains(device, &domainCount, domains);
    if (result != VK_SUCCESS && result != VK_INCOMPLETE) {
        return NO;
    }
    for (uint32_t i = 0; i < domainCount; i++) {
        if (domains[i] == VK_TIME_DOMAIN_DEVICE_EXT) {
            return YES;
        }
    }
    return NO;
}

// argument buffer에 필요한 기능이 모두 있는지(WI-30.010, METAL-DESIGN §5.11)
static BOOL supportsArgumentBuffers(const VkPhysicalDeviceVulkan12Features *f)
{
    return f->bufferDeviceAddress &&
           f->runtimeDescriptorArray &&
           f->descriptorBindingPartiallyBound &&
           f->descriptorBindingUpdateUnusedWhilePending &&
           f->descriptorBindingSampledImageUpdateAfterBind &&
           f->descriptorBindingStorageImageUpdateAfterBind &&
           f->descriptorBindingUniformTexelBufferUpdateAfterBind &&
           f->descriptorBindingStorageTexelBufferUpdateAfterBind &&
           f->shaderSampledImageArrayNonUniformIndexing &&
           f->shaderStorageImageArrayNonUniformIndexing &&
           f->shaderUniformTexelBufferArrayNonUniformIndexing &&
           f->shaderStorageTexelBufferArrayNonUniformIndexing;
}

@implementation VVMetalVulkan {
    PFN_vkGetInstanceProcAddr _getInstanceProcAddr;
    PFN_vkGetDeviceProcAddr _getDeviceProcAddr;
    PFN_vkDestroyInstance _destroyInstance;
    PFN_vkDestroyDevice _destroyDevice;
    PFN_vkDeviceWaitIdle _deviceWaitIdle;
    VkInstance _instance;
    VkPhysicalDevice _physicalDevice;
    VkDevice _device;
    VkQueue _queue;
    uint32_t _queueFamilyIndex;
    VVMetalVulkanLimits _limits;
    VkPhysicalDeviceMemoryProperties _memoryProperties;
    NSString *_physicalDeviceName;
    BOOL _supportsShaderInt64;
    BOOL _supportsSamplerAnisotropy;
    BOOL _supportsSamplerMirrorClampToEdge;
    BOOL _supportsGraphics;
    VVMetalVulkanFeatures _features;
    os_unfair_lock _resourceHeapLock;
    VVMetalResourceHeap *_resourceHeap;  // _resourceHeapLock
    BOOL _resourceHeapFailed;            // _resourceHeapLock
    uint32_t _instanceApiVersion;
    uint32_t _deviceApiVersion;
    PFN_vkGetPhysicalDeviceFormatProperties _getFormatProperties;
    _Atomic BOOL _deviceLost;
}

- (instancetype)initEmpty
{
    return [super init];
}

+ (instancetype)backendForBundle:(NSBundle *)bundle
{
    VVMetalVulkan *backend = [[VVMetalVulkan alloc] initEmpty];
    NSString *reason = nil;
    if (![backend openICD:[self icdPathForBundle:bundle] reason:&reason] || ![backend createInstance:&reason] ||
        ![backend choosePhysicalDevice:&reason] || ![backend createDevice:&reason]) {
        os_log_error(VVMetalLog(), "vulkan backend failed: %{public}@", reason);
        return nil;  // dealloc이 만든 데까지 해제한다
    }
    [backend computeLimits];
    os_log(VVMetalLog(), "vulkan backend ready: %{public}@ queueFamily=%u shaderInt64=%d subgroup=%u", backend->_physicalDeviceName,
           backend->_queueFamilyIndex, backend->_supportsShaderInt64, backend->_limits.threadExecutionWidth);
    return backend;
}

+ (NSString *)icdPathForBundle:(NSBundle *)bundle
{
#ifdef VV_DEBUG
    // 디버그 빌드 시험용: ICD가 없을 때 Metal 장치를 만들지 않는 경로를 확인한다.
    const char *override = getenv("VVMETAL_TEST_ICD_PATH");
    if (override != NULL) {
        return @(override);
    }
#endif
    return [bundle.bundlePath stringByAppendingPathComponent:kICDRelativePath];
}

- (BOOL)openICD:(NSString *)path reason:(NSString **)reason
{
    // 관찰 기록이 켜졌으면(시험용, WI-14.004) Mesa Venus의 초기화 진단을 파일로 남긴다. WindowServer처럼 표준 오류를 볼 수
    // 없는 프로세스에서 장치를 찾지 못한 이유를 알기 위해서다. 이미 정해진 값은 덮어쓰지 않는다.
    if (VVMetalObservationRequested()) {
        char logPath[64];
        snprintf(logPath, sizeof logPath, "/tmp/vvmetal-mesa-%d.log", getpid());
        setenv("VN_DEBUG", "init", 0);
        setenv("MESA_LOG_FILE", logPath, 0);
        os_log(VVMetalLog(), "observe: mesa diagnostics in %{public}s", logPath);
    }
    // WindowServer 샌드박스는 VirtioGpuRender의 user client를 막는다(MA-53). WindowServer로 허용됐으면 Mesa가 같은 Venus
    // 연결을 Metal 가속기 서비스로 열게 한다(WI-14.008, mesa/src/vn_renderer_vvideo.c VN_VVIDEO_SERVICE).
    if (VVMetalAllowedAsWindowServer()) {
        setenv("VN_VVIDEO_SERVICE", "accelerator", 1);
        os_log(VVMetalLog(), "windowserver: venus through the accelerator service");
    }
    // dlclose는 하지 않는다. ICD가 만든 스레드·atexit 처리기가 남을 수 있어, 한 번 연 ICD는 프로세스 끝까지 둔다.
    void *handle = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (handle == NULL) {
        *reason = [NSString stringWithFormat:@"ICD open failed: %s", dlerror()];
        return NO;
    }
    PFN_NegotiateICDInterface negotiate = (PFN_NegotiateICDInterface)dlsym(handle, "vk_icdNegotiateLoaderICDInterfaceVersion");
    _getInstanceProcAddr = (PFN_vkGetInstanceProcAddr)dlsym(handle, "vk_icdGetInstanceProcAddr");
    if (negotiate == NULL || _getInstanceProcAddr == NULL) {
        *reason = @"ICD entry points missing";
        return NO;
    }
    uint32_t version = kLoaderICDInterfaceVersion;
    if (negotiate(&version) != VK_SUCCESS || version < kMinimumICDInterfaceVersion) {
        *reason = [NSString stringWithFormat:@"ICD interface version %u unsupported", version];
        return NO;
    }
    return YES;
}

- (BOOL)createInstance:(NSString **)reason
{
    PFN_vkCreateInstance createInstance = (PFN_vkCreateInstance)_getInstanceProcAddr(VK_NULL_HANDLE, "vkCreateInstance");
    if (createInstance == NULL) {
        *reason = @"vkCreateInstance missing";
        return NO;
    }
    // 동적 렌더링(WI-15.006)은 Vulkan 1.3 핵심 기능이라, 인스턴스가 지원하면 1.3을 요청한다. 아니면 1.2(compute만).
    PFN_vkEnumerateInstanceVersion enumerateVersion =
        (PFN_vkEnumerateInstanceVersion)_getInstanceProcAddr(VK_NULL_HANDLE, "vkEnumerateInstanceVersion");
    uint32_t available = kRequiredApiVersion;
    if (enumerateVersion != NULL && enumerateVersion(&available) != VK_SUCCESS) {
        available = kRequiredApiVersion;
    }
    _instanceApiVersion = available >= VK_API_VERSION_1_3 ? VK_API_VERSION_1_3 : kRequiredApiVersion;
    const VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "VirtioMetal",
        .pEngineName = "VirtioMetal",
        .apiVersion = _instanceApiVersion,
    };
    const VkInstanceCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &app,
    };
    const VkResult result = createInstance(&info, NULL, &_instance);
    if (result != VK_SUCCESS) {
        *reason = [NSString stringWithFormat:@"vkCreateInstance %d", result];
        return NO;
    }
    _destroyInstance = (PFN_vkDestroyInstance)_getInstanceProcAddr(_instance, "vkDestroyInstance");
    _getDeviceProcAddr = (PFN_vkGetDeviceProcAddr)_getInstanceProcAddr(_instance, "vkGetDeviceProcAddr");
    if (_destroyInstance == NULL || _getDeviceProcAddr == NULL) {
        *reason = @"instance functions missing";
        return NO;
    }
    return YES;
}

// 첫 번째 GPU 형식 물리 장치를 고른다. Venus는 호스트의 CPU 렌더러(llvmpipe)도 장치로 보여 주므로 CPU 형식은 뺀다.
// API 1.2와 compute 큐, timeline semaphore가 있어야 한다.
- (BOOL)choosePhysicalDevice:(NSString **)reason
{
    PFN_vkEnumeratePhysicalDevices enumerate =
        (PFN_vkEnumeratePhysicalDevices)_getInstanceProcAddr(_instance, "vkEnumeratePhysicalDevices");
    PFN_vkGetPhysicalDeviceProperties getProperties =
        (PFN_vkGetPhysicalDeviceProperties)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceProperties");
    PFN_vkGetPhysicalDeviceQueueFamilyProperties getQueues = (PFN_vkGetPhysicalDeviceQueueFamilyProperties)_getInstanceProcAddr(
        _instance, "vkGetPhysicalDeviceQueueFamilyProperties");
    PFN_vkGetPhysicalDeviceFeatures2 getFeatures2 =
        (PFN_vkGetPhysicalDeviceFeatures2)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceFeatures2");
    PFN_vkGetPhysicalDeviceProperties2 getProperties2 =
        (PFN_vkGetPhysicalDeviceProperties2)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceProperties2");
    if (enumerate == NULL || getProperties == NULL || getQueues == NULL || getFeatures2 == NULL || getProperties2 == NULL) {
        *reason = @"physical device functions missing";
        return NO;
    }
    uint32_t count = 0;
    const VkResult enumerated = enumerate(_instance, &count, NULL);
    if (enumerated != VK_SUCCESS || count == 0) {
        *reason = [NSString stringWithFormat:@"no physical device (vkEnumeratePhysicalDevices %d, count %u)", enumerated, count];
        return NO;
    }
    VkPhysicalDevice devices[count];
    if (enumerate(_instance, &count, devices) != VK_SUCCESS) {
        *reason = @"vkEnumeratePhysicalDevices failed";
        return NO;
    }
    for (uint32_t i = 0; i < count; i++) {
        VkPhysicalDeviceProperties properties;
        getProperties(devices[i], &properties);
        if (properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU || properties.apiVersion < kRequiredApiVersion) {
            continue;
        }
        const BOOL api13 = properties.apiVersion >= VK_API_VERSION_1_3 && _instanceApiVersion >= VK_API_VERSION_1_3;
        VkPhysicalDeviceVulkan13Features features13 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
        VkPhysicalDeviceVulkan12Features features12 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
                                                       .pNext = api13 ? &features13 : NULL};
        VkPhysicalDeviceVulkan11Features features11 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
                                                       .pNext = &features12};
        VkPhysicalDeviceFeatures2 features = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &features11};
        getFeatures2(devices[i], &features);
        if (!features12.timelineSemaphore) {
            continue;
        }
        uint32_t familyCount = 0;
        getQueues(devices[i], &familyCount, NULL);
        VkQueueFamilyProperties families[familyCount > 0 ? familyCount : 1];
        getQueues(devices[i], &familyCount, families);
        // 텍스처 blit·렌더(WI-15.003·15.006)에 그래픽 큐가 필요하므로 그래픽+compute 패밀리를 먼저 찾고, 없으면 compute만.
        uint32_t chosen = UINT32_MAX;
        for (uint32_t f = 0; f < familyCount && chosen == UINT32_MAX; f++) {
            const VkQueueFlags flags = families[f].queueFlags;
            if ((flags & VK_QUEUE_COMPUTE_BIT) != 0 && (flags & VK_QUEUE_GRAPHICS_BIT) != 0 && families[f].queueCount > 0) {
                chosen = f;
            }
        }
        for (uint32_t f = 0; f < familyCount && chosen == UINT32_MAX; f++) {
            if ((families[f].queueFlags & VK_QUEUE_COMPUTE_BIT) != 0 && families[f].queueCount > 0) {
                chosen = f;
            }
        }
        if (chosen != UINT32_MAX) {
            // SIMD 폭 32 고정이 되는지(WI-27.003): 1.3 subgroupSizeControl, 32가 [min, max]에 들고 compute 단계에서 지정 가능
            uint32_t computeSubgroupSize = 0;
            if (api13 && features13.subgroupSizeControl) {
                VkPhysicalDeviceVulkan13Properties properties13 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES};
                VkPhysicalDeviceProperties2 properties2 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
                                                           .pNext = &properties13};
                getProperties2(devices[i], &properties2);
                if (properties13.minSubgroupSize <= kMetalSimdWidth && properties13.maxSubgroupSize >= kMetalSimdWidth &&
                    (properties13.requiredSubgroupSizeStages & VK_SHADER_STAGE_COMPUTE_BIT) != 0) {
                    computeSubgroupSize = kMetalSimdWidth;
                }
            }
            VkPhysicalDeviceVulkan12Properties properties12 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES};
            VkPhysicalDeviceProperties2 resolveProperties = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &properties12};
            getProperties2(devices[i], &resolveProperties);
            const VkPhysicalDeviceLimits *sampleLimits = &properties.limits;
            _physicalDevice = devices[i];
            _queueFamilyIndex = chosen;
            _supportsGraphics = (families[chosen].queueFlags & VK_QUEUE_GRAPHICS_BIT) != 0;
            _physicalDeviceName = @(properties.deviceName);
            _supportsShaderInt64 = features.features.shaderInt64;
            _supportsSamplerAnisotropy = features.features.samplerAnisotropy;
            _supportsSamplerMirrorClampToEdge = features12.samplerMirrorClampToEdge;
            _deviceApiVersion = properties.apiVersion;
            _features = (VVMetalVulkanFeatures){
                .rendering = _supportsGraphics && api13 && features13.dynamicRendering,
                .shaderFloat16 = features12.shaderFloat16,
                .shaderInt8 = features12.shaderInt8,
                .shaderInt16 = features.features.shaderInt16,
                .shaderDrawParameters = features11.shaderDrawParameters,
                .demoteToHelperInvocation = api13 && features13.shaderDemoteToHelperInvocation,
                .storageImageReadWithoutFormat = features.features.shaderStorageImageReadWithoutFormat,
                .storageImageWriteWithoutFormat = features.features.shaderStorageImageWriteWithoutFormat,
                .shaderResourceMinLod = features.features.shaderResourceMinLod,
                .independentBlend = features.features.independentBlend,
                .sampleRateShading = features.features.sampleRateShading,
                .drawIndirectFirstInstance = features.features.drawIndirectFirstInstance,
                .depthBiasClamp = features.features.depthBiasClamp,
                // 검증 레이어는 BC 블록 크기를 supportsFamily:로 정하는데 우리 답은 모두 NO라(Q-34) 0으로 나누다 죽는다(MA-147)
                .textureCompressionBC = features.features.textureCompressionBC && !VVMetalValidationEnabled(),
                .imageCubeArray = features.features.imageCubeArray,
                .depthClamp = features.features.depthClamp,
                .fillModeNonSolid = features.features.fillModeNonSolid,
                .alphaToOne = features.features.alphaToOne,
                .occlusionQueryPrecise = features.features.occlusionQueryPrecise,
                .sampleCounts = sampleLimits->framebufferColorSampleCounts & sampleLimits->framebufferDepthSampleCounts &
                                sampleLimits->framebufferStencilSampleCounts & sampleLimits->sampledImageColorSampleCounts &
                                sampleLimits->sampledImageDepthSampleCounts,
                .depthResolveModes = properties12.supportedDepthResolveModes,
                .stencilResolveModes = properties12.supportedStencilResolveModes,
                .independentResolve = properties12.independentResolve,
                .argumentBuffers = supportsArgumentBuffers(&features12) && features.features.shaderInt64,
                .computeSubgroupSize = computeSubgroupSize,
                .subgroupExtendedTypes = features12.shaderSubgroupExtendedTypes,
                .timestamps = properties.limits.timestampComputeAndGraphics && families[chosen].timestampValidBits > 0,
                .timestampPeriod = properties.limits.timestampPeriod,
                .hostQueryReset = features12.hostQueryReset,
                .calibratedTimestamps = supportsDeviceTimeDomain(_getInstanceProcAddr, _instance, devices[i]),
                .multiViewport = features.features.multiViewport,
                .maxViewports = features.features.multiViewport ? properties.limits.maxViewports : 1,
                .shaderOutputLayer = features12.shaderOutputLayer,
                .shaderOutputViewportIndex = features12.shaderOutputViewportIndex,
                .maxFramebufferLayers = properties.limits.maxFramebufferLayers,
                .tessellation = features.features.tessellationShader,
                .maxTessellationLevel = features.features.tessellationShader ? properties.limits.maxTessellationGenerationLevel : 0,
                .maxPatchVertices = features.features.tessellationShader ? properties.limits.maxTessellationPatchSize : 0,
            };
            return YES;
        }
    }
    *reason = [NSString stringWithFormat:@"no GPU device with Vulkan 1.2, timeline semaphore and compute queue (%u devices)", count];
    return NO;
}

- (BOOL)createDevice:(NSString **)reason
{
    PFN_vkCreateDevice createDevice = (PFN_vkCreateDevice)_getInstanceProcAddr(_instance, "vkCreateDevice");
    if (createDevice == NULL) {
        *reason = @"vkCreateDevice missing";
        return NO;
    }
    const float priority = 1.0f;
    const VkDeviceQueueCreateInfo queueInfo = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = _queueFamilyIndex,
        .queueCount = 1,
        .pQueuePriorities = &priority,
    };
    // 렌더링·변환 결과의 기능(WI-15.006, METAL-DESIGN §5.6): 지원하는 것만 켠다. 1.3 구조체는 장치가 1.3일 때만 붙인다.
    const BOOL api13 = _deviceApiVersion >= VK_API_VERSION_1_3 && _instanceApiVersion >= VK_API_VERSION_1_3;
    const VkPhysicalDeviceVulkan13Features features13 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
        .dynamicRendering = _features.rendering,
        .shaderDemoteToHelperInvocation = _features.demoteToHelperInvocation,
        .subgroupSizeControl = _features.computeSubgroupSize != 0,  // SIMD 폭 32 고정(WI-27.003)
    };
    const VkPhysicalDeviceVulkan12Features features12 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES,
        .pNext = api13 ? (void *)&features13 : NULL,
        .timelineSemaphore = VK_TRUE,
        .samplerMirrorClampToEdge = _supportsSamplerMirrorClampToEdge,  // MTLSamplerAddressModeMirrorClampToEdge(WI-15.002)
        .hostQueryReset = _features.hostQueryReset,  // 카운터 샘플 버퍼를 만들 때 초기화(WI-32.002)
        .shaderOutputLayer = _features.shaderOutputLayer,                  // 정점 함수의 층 번호(WI-32.006)
        .shaderOutputViewportIndex = _features.shaderOutputViewportIndex,  // 정점 함수의 뷰포트 번호(WI-32.006)
        .shaderFloat16 = _features.shaderFloat16,
        .shaderInt8 = _features.shaderInt8,
        .shaderSubgroupExtendedTypes = _features.subgroupExtendedTypes,  // half·short의 SIMD 함수(WI-27.003)
        // argument buffer(WI-30.010)
        .bufferDeviceAddress = _features.argumentBuffers,
        .runtimeDescriptorArray = _features.argumentBuffers,
        .descriptorBindingPartiallyBound = _features.argumentBuffers,
        .descriptorBindingUpdateUnusedWhilePending = _features.argumentBuffers,
        .descriptorBindingSampledImageUpdateAfterBind = _features.argumentBuffers,
        .descriptorBindingStorageImageUpdateAfterBind = _features.argumentBuffers,
        .descriptorBindingUniformTexelBufferUpdateAfterBind = _features.argumentBuffers,
        .descriptorBindingStorageTexelBufferUpdateAfterBind = _features.argumentBuffers,
        .shaderSampledImageArrayNonUniformIndexing = _features.argumentBuffers,
        .shaderStorageImageArrayNonUniformIndexing = _features.argumentBuffers,
        .shaderUniformTexelBufferArrayNonUniformIndexing = _features.argumentBuffers,
        .shaderStorageTexelBufferArrayNonUniformIndexing = _features.argumentBuffers,
    };
    const VkPhysicalDeviceVulkan11Features features11 = {
        .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES,
        .pNext = (void *)&features12,
        .shaderDrawParameters = _features.shaderDrawParameters,
    };
    // 변환 결과의 64비트 정수(첨자 i64, METAL-DESIGN §5.3, WI-11.007), 이방성 필터링(WI-15.002)
    const VkPhysicalDeviceFeatures features = {
        .shaderInt64 = _supportsShaderInt64,
        .samplerAnisotropy = _supportsSamplerAnisotropy,
        .shaderInt16 = _features.shaderInt16,
        .shaderStorageImageReadWithoutFormat = _features.storageImageReadWithoutFormat,
        .shaderStorageImageWriteWithoutFormat = _features.storageImageWriteWithoutFormat,
        .shaderResourceMinLod = _features.shaderResourceMinLod,
        .independentBlend = _features.independentBlend,
        .sampleRateShading = _features.sampleRateShading,
        .drawIndirectFirstInstance = _features.drawIndirectFirstInstance,
        .depthBiasClamp = _features.depthBiasClamp,
        .textureCompressionBC = _features.textureCompressionBC,
        .imageCubeArray = _features.imageCubeArray,
        .depthClamp = _features.depthClamp,
        .fillModeNonSolid = _features.fillModeNonSolid,
        .alphaToOne = _features.alphaToOne,
        .occlusionQueryPrecise = _features.occlusionQueryPrecise,
        .multiViewport = _features.multiViewport,  // 뷰포트 여러 개(WI-32.006)
        .tessellationShader = _features.tessellation,  // drawPatches(WI-32.006)
    };
    // CPU·GPU 시각 맞추기(WI-32.002): 장치 시간 영역이 있을 때만 켠다
    const char *const extensions[] = {VK_EXT_CALIBRATED_TIMESTAMPS_EXTENSION_NAME};
    const VkDeviceCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .pNext = &features11,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &queueInfo,
        .enabledExtensionCount = _features.calibratedTimestamps ? 1 : 0,
        .ppEnabledExtensionNames = _features.calibratedTimestamps ? extensions : NULL,
        .pEnabledFeatures = &features,
    };
    const VkResult result = createDevice(_physicalDevice, &info, NULL, &_device);
    if (result != VK_SUCCESS) {
        *reason = [NSString stringWithFormat:@"vkCreateDevice %d", result];
        return NO;
    }
    _destroyDevice = (PFN_vkDestroyDevice)_getDeviceProcAddr(_device, "vkDestroyDevice");
    _deviceWaitIdle = (PFN_vkDeviceWaitIdle)_getDeviceProcAddr(_device, "vkDeviceWaitIdle");
    PFN_vkGetDeviceQueue getQueue = (PFN_vkGetDeviceQueue)_getDeviceProcAddr(_device, "vkGetDeviceQueue");
    if (_destroyDevice == NULL || _deviceWaitIdle == NULL || getQueue == NULL) {
        *reason = @"device functions missing";
        return NO;
    }
    getQueue(_device, _queueFamilyIndex, 0, &_queue);
    return YES;
}

// Metal에 답할 값을 Vulkan 장치 속성에서 계산한다. Metal 관례 상한(kMetal*)을 넘지 않게 한다.
- (void)computeLimits
{
    PFN_vkGetPhysicalDeviceProperties2 getProperties2 =
        (PFN_vkGetPhysicalDeviceProperties2)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceProperties2");
    PFN_vkGetPhysicalDeviceMemoryProperties getMemory =
        (PFN_vkGetPhysicalDeviceMemoryProperties)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceMemoryProperties");
    VkPhysicalDeviceSubgroupProperties subgroup = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES};
    VkPhysicalDeviceMaintenance3Properties maintenance3 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_3_PROPERTIES,
                                                           .pNext = &subgroup};
    VkPhysicalDeviceProperties2 properties = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &maintenance3};
    getProperties2(_physicalDevice, &properties);
    const VkPhysicalDeviceLimits *vk = &properties.properties.limits;

    _limits.maxTotalThreadsPerThreadgroup = MIN(vk->maxComputeWorkGroupInvocations, kMetalMaxTotalThreads);
    for (int axis = 0; axis < 3; axis++) {
        _limits.maxThreadsPerThreadgroup[axis] = MIN(vk->maxComputeWorkGroupSize[axis], _limits.maxTotalThreadsPerThreadgroup);
    }
    _limits.maxThreadgroupMemory = vk->maxComputeSharedMemorySize;
    _limits.maxComputeBuffers = MIN(vk->maxPerStageDescriptorStorageBuffers, kMetalMaxComputeBuffers);
    _limits.minConstantBufferAlignment = MAX((uint32_t)vk->minUniformBufferOffsetAlignment, kMetalMinConstantBufferAlignment);
    // MTLBuffer 하나는 VkBuffer 하나(storage buffer 범위)이자 할당 하나다(METAL-DESIGN §3.3).
    _limits.maxBufferLength = MIN((uint64_t)vk->maxStorageBufferRange, (uint64_t)maintenance3.maxMemoryAllocationSize);
    // compute 파이프라인의 subgroup 크기를 고정하면 그 값이 SIMD 폭이다(WI-27.003). 아니면 장치 기본값.
    _limits.threadExecutionWidth = _features.computeSubgroupSize != 0 ? _features.computeSubgroupSize
                                   : subgroup.subgroupSize > 0         ? subgroup.subgroupSize
                                                                       : 1;
    _limits.minStorageBufferOffsetAlignment = (uint32_t)MAX(vk->minStorageBufferOffsetAlignment, (VkDeviceSize)1);
    for (int axis = 0; axis < 3; axis++) {
        _limits.maxThreadgroupsPerGrid[axis] = vk->maxComputeWorkGroupCount[axis];
    }
    _limits.maxSamplerAnisotropy = _supportsSamplerAnisotropy ? MAX(vk->maxSamplerAnisotropy, 1.0f) : 1.0f;

    getMemory(_physicalDevice, &_memoryProperties);
    const VkPhysicalDeviceMemoryProperties memory = _memoryProperties;
    for (uint32_t heap = 0; heap < memory.memoryHeapCount; heap++) {
        const VkMemoryHeap *h = &memory.memoryHeaps[heap];
        if ((h->flags & VK_MEMORY_HEAP_DEVICE_LOCAL_BIT) != 0) {
            _limits.deviceLocalMemorySize = MAX(_limits.deviceLocalMemorySize, h->size);
        } else {
            _limits.hostVisibleOnlyMemorySize += h->size;
        }
    }
}

- (BOOL)sampleCPUTime:(uint64_t *)cpuNanoseconds gpuTime:(uint64_t *)gpuTicks
{
    if (!_features.calibratedTimestamps || self.deviceLost) {
        return NO;
    }
    PFN_vkGetCalibratedTimestampsEXT getTimestamps =
        (PFN_vkGetCalibratedTimestampsEXT)[self deviceProcAddr:"vkGetCalibratedTimestampsEXT"];
    if (getTimestamps == NULL) {
        return NO;
    }
    const VkCalibratedTimestampInfoEXT info = {.sType = VK_STRUCTURE_TYPE_CALIBRATED_TIMESTAMP_INFO_EXT,
                                               .timeDomain = VK_TIME_DOMAIN_DEVICE_EXT};
    uint64_t deviation = 0;
    const uint64_t before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const VkResult result = getTimestamps(_device, 1, &info, gpuTicks, &deviation);
    const uint64_t after = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "vkGetCalibratedTimestampsEXT %d", result);
        return NO;
    }
    *cpuNanoseconds = before + (after - before) / 2;
    return YES;
}

- (PFN_vkVoidFunction)deviceProcAddr:(const char *)name
{
    return _device != VK_NULL_HANDLE ? _getDeviceProcAddr(_device, name) : NULL;
}

- (VVMetalVulkanLimits)limits
{
    return _limits;
}

- (VkPhysicalDeviceMemoryProperties)memoryProperties
{
    return _memoryProperties;
}

- (NSString *)physicalDeviceName
{
    return _physicalDeviceName;
}

- (VkDevice)device
{
    return _device;
}

- (VkQueue)queue
{
    return _queue;
}

- (uint32_t)queueFamilyIndex
{
    return _queueFamilyIndex;
}

- (BOOL)supportsShaderInt64
{
    return _supportsShaderInt64;
}

- (BOOL)supportsSamplerAnisotropy
{
    return _supportsSamplerAnisotropy;
}

- (BOOL)supportsSamplerMirrorClampToEdge
{
    return _supportsSamplerMirrorClampToEdge;
}

- (BOOL)supportsGraphics
{
    return _supportsGraphics;
}

- (VVMetalResourceHeap *)resourceHeap
{
    if (!_features.argumentBuffers || _deviceLost) {
        return nil;
    }
    os_unfair_lock_lock(&_resourceHeapLock);
    if (_resourceHeap == nil && !_resourceHeapFailed) {
        _resourceHeap = [[VVMetalResourceHeap alloc] initWithVulkan:self];
        _resourceHeapFailed = _resourceHeap == nil;
    }
    VVMetalResourceHeap *heap = _resourceHeap;
    os_unfair_lock_unlock(&_resourceHeapLock);
    return heap;
}

- (VVMetalVulkanFeatures)features
{
    return _features;
}

- (VkFormatFeatureFlags)bufferFeaturesForFormat:(VkFormat)format
{
    if ([self optimalTilingFeaturesForFormat:VK_FORMAT_UNDEFINED] == 0 && _getFormatProperties == NULL) {
        return 0;
    }
    VkFormatProperties properties;
    _getFormatProperties(_physicalDevice, format, &properties);
    return properties.bufferFeatures;
}

- (VkFormatFeatureFlags)optimalTilingFeaturesForFormat:(VkFormat)format
{
    if (_getFormatProperties == NULL) {
        _getFormatProperties =
            (PFN_vkGetPhysicalDeviceFormatProperties)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceFormatProperties");
        if (_getFormatProperties == NULL) {
            return 0;
        }
    }
    VkFormatProperties properties;
    _getFormatProperties(_physicalDevice, format, &properties);
    return properties.optimalTilingFeatures;
}

- (VkSampleCountFlags)sampleCountsForFormat:(VkFormat)format usage:(VkImageUsageFlags)usage flags:(VkImageCreateFlags)flags
{
    PFN_vkGetPhysicalDeviceImageFormatProperties get =
        (PFN_vkGetPhysicalDeviceImageFormatProperties)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceImageFormatProperties");
    VkImageFormatProperties properties;
    if (get == NULL ||
        get(_physicalDevice, format, VK_IMAGE_TYPE_2D, VK_IMAGE_TILING_OPTIMAL, usage, flags, &properties) != VK_SUCCESS) {
        return 0;
    }
    return properties.sampleCounts;
}

- (BOOL)supports3DImageForFormat:(VkFormat)format usage:(VkImageUsageFlags)usage
{
    PFN_vkGetPhysicalDeviceImageFormatProperties get =
        (PFN_vkGetPhysicalDeviceImageFormatProperties)_getInstanceProcAddr(_instance, "vkGetPhysicalDeviceImageFormatProperties");
    VkImageFormatProperties properties;
    return get != NULL && get(_physicalDevice, format, VK_IMAGE_TYPE_3D, VK_IMAGE_TILING_OPTIMAL, usage, 0, &properties) == VK_SUCCESS;
}

- (BOOL)deviceLost
{
    return _deviceLost;
}

- (void)markDeviceLost
{
    if (!_deviceLost) {
        _deviceLost = YES;
        os_log_error(VVMetalLog(), "vulkan device lost: no further Vulkan calls, objects are left to process exit");
    }
}

// 만든 데까지 역순으로 해제한다(REQ-102). 장치 손실 중이어도 vkDeviceWaitIdle의 오류는 해제를 막지 않는다.
- (void)dealloc
{
    VVMetalBufferPoolPurge(self);  // 버퍼 메모리 풀의 이 백엔드 항목(WI-26.004). 장치 손실이면 Vulkan을 부르지 않고 버린다
    if (_deviceLost) {
        os_log_debug(VVMetalLog(), "vulkan backend released after device loss (device and instance left to process exit)");
        return;
    }
    if (_device != VK_NULL_HANDLE && _destroyDevice != NULL) {
        if (_deviceWaitIdle != NULL) {
            _deviceWaitIdle(_device);
        }
        [_resourceHeap destroy];
        _destroyDevice(_device, NULL);
    }
    if (_instance != VK_NULL_HANDLE && _destroyInstance != NULL) {
        _destroyInstance(_instance, NULL);
    }
    os_log_debug(VVMetalLog(), "vulkan backend released");
}

@end
