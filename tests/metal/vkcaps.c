// Venus 장치의 compute 관련 기능 조회 (WI-27.001, REQ-120).
// 변환기에 원자 연산·SIMD 그룹 함수를 넣기 전에 장치가 무엇을 지원하는지 확인한다. 읽기만 하고 장치에 일을 보내지 않는다.
//   VK_DRIVER_FILES=<mesa-venus>/out/release/virtio_icd.json build/metal-tools/vkcaps
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <vulkan/vulkan.h>

#define YES_NO(value) ((value) ? "yes" : "no")

static void printSubgroupOps(VkSubgroupFeatureFlags ops)
{
    static const struct { VkSubgroupFeatureFlagBits bit; const char *name; } kOps[] = {
        {VK_SUBGROUP_FEATURE_BASIC_BIT, "basic"},
        {VK_SUBGROUP_FEATURE_VOTE_BIT, "vote"},
        {VK_SUBGROUP_FEATURE_ARITHMETIC_BIT, "arithmetic"},
        {VK_SUBGROUP_FEATURE_BALLOT_BIT, "ballot"},
        {VK_SUBGROUP_FEATURE_SHUFFLE_BIT, "shuffle"},
        {VK_SUBGROUP_FEATURE_SHUFFLE_RELATIVE_BIT, "shuffle_relative"},
        {VK_SUBGROUP_FEATURE_CLUSTERED_BIT, "clustered"},
        {VK_SUBGROUP_FEATURE_QUAD_BIT, "quad"},
    };
    for (size_t i = 0; i < sizeof(kOps) / sizeof(kOps[0]); ++i) {
        printf(" %s=%s", kOps[i].name, YES_NO(ops & kOps[i].bit));
    }
}

static int hasExtension(const VkExtensionProperties *list, uint32_t count, const char *name)
{
    for (uint32_t i = 0; i < count; ++i) {
        if (strcmp(list[i].extensionName, name) == 0) {
            return 1;
        }
    }
    return 0;
}

int main(void)
{
    const VkApplicationInfo app = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "vkcaps", .apiVersion = VK_API_VERSION_1_3};
    const VkInstanceCreateInfo instanceInfo = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app};
    VkInstance instance = VK_NULL_HANDLE;
    VkResult result = vkCreateInstance(&instanceInfo, NULL, &instance);
    if (result != VK_SUCCESS) {
        fprintf(stderr, "vkCreateInstance %d\n", result);
        return 1;
    }
    uint32_t deviceCount = 0;
    vkEnumeratePhysicalDevices(instance, &deviceCount, NULL);
    VkPhysicalDevice *devices = calloc(deviceCount ? deviceCount : 1, sizeof(*devices));
    vkEnumeratePhysicalDevices(instance, &deviceCount, devices);
    for (uint32_t d = 0; d < deviceCount; ++d) {
        VkPhysicalDeviceShaderAtomicFloatFeaturesEXT atomicFloat = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_FLOAT_FEATURES_EXT};
        VkPhysicalDeviceVulkan13Features f13 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES,
                                                .pNext = &atomicFloat};
        VkPhysicalDeviceVulkan12Features f12 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, .pNext = &f13};
        VkPhysicalDeviceVulkan11Features f11 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_FEATURES, .pNext = &f12};
        VkPhysicalDeviceFeatures2 features = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &f11};
        VkPhysicalDeviceVulkan13Properties p13 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES};
        VkPhysicalDeviceVulkan12Properties p12 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES,
                                                  .pNext = &p13};
        VkPhysicalDeviceVulkan11Properties p11 = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_1_PROPERTIES,
                                                  .pNext = &p12};
        VkPhysicalDeviceProperties2 properties = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &p11};
        vkGetPhysicalDeviceProperties2(devices[d], &properties);
        uint32_t extensionCount = 0;
        vkEnumerateDeviceExtensionProperties(devices[d], NULL, &extensionCount, NULL);
        VkExtensionProperties *extensions = calloc(extensionCount ? extensionCount : 1, sizeof(*extensions));
        vkEnumerateDeviceExtensionProperties(devices[d], NULL, &extensionCount, extensions);
        const int hasAtomicFloat = hasExtension(extensions, extensionCount, VK_EXT_SHADER_ATOMIC_FLOAT_EXTENSION_NAME);
        if (!hasAtomicFloat) {
            f13.pNext = NULL;  // 지원하지 않는 확장 구조체는 넘기지 않는다
        }
        vkGetPhysicalDeviceFeatures2(devices[d], &features);
        const uint32_t api = properties.properties.apiVersion;
        printf("device %u: %s api=%u.%u.%u\n", d, properties.properties.deviceName, VK_VERSION_MAJOR(api),
               VK_VERSION_MINOR(api), VK_VERSION_PATCH(api));
        printf("  subgroup size=%u min=%u max=%u stages=0x%x computeFullSubgroups=%s sizeControl=%s quadAllStages=%s\n",
               p11.subgroupSize, p13.minSubgroupSize, p13.maxSubgroupSize, p11.subgroupSupportedStages,
               YES_NO(f13.computeFullSubgroups), YES_NO(f13.subgroupSizeControl), YES_NO(p11.subgroupQuadOperationsInAllStages));
        printf("  subgroup ops:");
        printSubgroupOps(p11.subgroupSupportedOperations);
        printf("\n");
        printf("  int64=%s int16=%s float64=%s float16=%s int8=%s buffer8bit=%s buffer16bit=%s\n",
               YES_NO(features.features.shaderInt64), YES_NO(features.features.shaderInt16),
               YES_NO(features.features.shaderFloat64), YES_NO(f12.shaderFloat16), YES_NO(f12.shaderInt8),
               YES_NO(f12.storageBuffer8BitAccess), YES_NO(f11.storageBuffer16BitAccess));
        printf("  atomics: bufferInt64=%s sharedInt64=%s fragmentStores=%s vertexStores=%s\n",
               YES_NO(f12.shaderBufferInt64Atomics), YES_NO(f12.shaderSharedInt64Atomics),
               YES_NO(features.features.fragmentStoresAndAtomics), YES_NO(features.features.vertexPipelineStoresAndAtomics));
        // 앱 기능(WI-30.005): 압축 텍스처, 큐브 배열, 래스터, 다중 표본, argument buffer
        const VkPhysicalDeviceLimits *l = &properties.properties.limits;
        printf("  app: BC=%s cubeArray=%s depthClamp=%s fillLines=%s occlusionPrecise=%s sampleShading=%s alphaToOne=%s\n",
               YES_NO(features.features.textureCompressionBC), YES_NO(features.features.imageCubeArray),
               YES_NO(features.features.depthClamp), YES_NO(features.features.fillModeNonSolid),
               YES_NO(features.features.occlusionQueryPrecise), YES_NO(features.features.sampleRateShading),
               YES_NO(features.features.alphaToOne));
        printf("  samples: color=0x%x int=0x%x depth=0x%x stencil=0x%x sampledColor=0x%x sampledDepth=0x%x storage=0x%x "
               "depthResolve=0x%x stencilResolve=0x%x\n",
               l->framebufferColorSampleCounts, p12.framebufferIntegerColorSampleCounts, l->framebufferDepthSampleCounts,
               l->framebufferStencilSampleCounts, l->sampledImageColorSampleCounts, l->sampledImageDepthSampleCounts,
               l->storageImageSampleCounts, p12.supportedDepthResolveModes, p12.supportedStencilResolveModes);
        printf("  args: bufferDeviceAddress=%s capture=%s runtimeArray=%s partiallyBound=%s variableCount=%s updateAfterBind(image/"
               "storage/buffer)=%s/%s/%s nonUniform(image/storage)=%s/%s\n",
               YES_NO(f12.bufferDeviceAddress), YES_NO(f12.bufferDeviceAddressCaptureReplay), YES_NO(f12.runtimeDescriptorArray),
               YES_NO(f12.descriptorBindingPartiallyBound), YES_NO(f12.descriptorBindingVariableDescriptorCount),
               YES_NO(f12.descriptorBindingSampledImageUpdateAfterBind), YES_NO(f12.descriptorBindingStorageImageUpdateAfterBind),
               YES_NO(f12.descriptorBindingStorageBufferUpdateAfterBind), YES_NO(f12.shaderSampledImageArrayNonUniformIndexing),
               YES_NO(f12.shaderStorageImageArrayNonUniformIndexing));
        printf("  limits: texelBuffer=%u texelBufferAlign=%llu updateAfterBind images=%u storage=%u samplers=%u\n", l->maxTexelBufferElements,
               (unsigned long long)l->minTexelBufferOffsetAlignment, p12.maxDescriptorSetUpdateAfterBindSampledImages,
               p12.maxDescriptorSetUpdateAfterBindStorageImages, p12.maxDescriptorSetUpdateAfterBindSamplers);
        if (hasAtomicFloat) {
            printf("  atomic float: bufferAdd32=%s bufferAdd64=%s sharedAdd32=%s sharedAdd64=%s buffer32=%s shared32=%s "
                   "imageAdd32=%s\n",
                   YES_NO(atomicFloat.shaderBufferFloat32AtomicAdd), YES_NO(atomicFloat.shaderBufferFloat64AtomicAdd),
                   YES_NO(atomicFloat.shaderSharedFloat32AtomicAdd), YES_NO(atomicFloat.shaderSharedFloat64AtomicAdd),
                   YES_NO(atomicFloat.shaderBufferFloat32Atomics), YES_NO(atomicFloat.shaderSharedFloat32Atomics),
                   YES_NO(atomicFloat.shaderImageFloat32AtomicAdd));
        } else {
            printf("  atomic float: extension %s absent\n", VK_EXT_SHADER_ATOMIC_FLOAT_EXTENSION_NAME);
        }
        printf("  extensions:");
        static const char *const kInteresting[] = {
            VK_EXT_SHADER_ATOMIC_FLOAT_EXTENSION_NAME, "VK_EXT_shader_atomic_float2",
            "VK_KHR_shader_subgroup_extended_types", "VK_KHR_shader_subgroup_uniform_control_flow",
            "VK_EXT_subgroup_size_control", "VK_KHR_shader_maximal_reconvergence", "VK_KHR_shader_float_controls",
            "VK_EXT_shader_image_atomic_int64", "VK_KHR_shader_atomic_int64"};
        for (size_t i = 0; i < sizeof(kInteresting) / sizeof(kInteresting[0]); ++i) {
            printf(" %s=%s", kInteresting[i], YES_NO(hasExtension(extensions, extensionCount, kInteresting[i])));
        }
        printf("\n");
        free(extensions);
    }
    free(devices);
    vkDestroyInstance(instance, NULL);
    return 0;
}
