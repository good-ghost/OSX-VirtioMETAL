// 로더 없이 Venus 드라이버를 직접 불러 장치까지 확인하는 시험 (WI-8.002).
// 사용법: vn_smoke <libvulkan_virtio.dylib> [반복 횟수, 기본 1]
// 회차마다 인스턴스와 장치를 만들고, GPU가 채운 버퍼를 CPU로 읽어 확인한 뒤 모두 없앤다.
#include <dlfcn.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define VK_NO_PROTOTYPES
#include <vulkan/vulkan.h>

enum { kBufferBytes = 1024 * 1024, kFenceRounds = 50, kFillRounds = 16, kTimelineSteps = 8 };

static PFN_vkGetInstanceProcAddr gGet;
static int gChecks, gFailures;

static int check(int condition, const char *what, int result)
{
    ++gChecks;
    if (!condition) {
        ++gFailures;
        printf("FAIL %s (%d)\n", what, result);
    }
    return condition;
}

static double milliseconds(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e6;
}

#define LOAD(instance, name) PFN_##name name = (PFN_##name)gGet(instance, #name)

static void printDevice(VkInstance instance, VkPhysicalDevice physical)
{
    LOAD(instance, vkGetPhysicalDeviceProperties2);
    LOAD(instance, vkGetPhysicalDeviceMemoryProperties);
    LOAD(instance, vkEnumerateDeviceExtensionProperties);
    VkPhysicalDeviceDriverProperties driver = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
    VkPhysicalDeviceProperties2 props = {.sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &driver};
    vkGetPhysicalDeviceProperties2(physical, &props);
    const uint32_t version = props.properties.apiVersion;
    printf("device: %s\n  vulkan %u.%u.%u vendor=0x%x device=0x%x type=%d\n  driver: %s / %s\n",
           props.properties.deviceName, VK_API_VERSION_MAJOR(version), VK_API_VERSION_MINOR(version),
           VK_API_VERSION_PATCH(version), props.properties.vendorID, props.properties.deviceID,
           props.properties.deviceType, driver.driverName, driver.driverInfo);
    VkPhysicalDeviceMemoryProperties memory;
    vkGetPhysicalDeviceMemoryProperties(physical, &memory);
    for (uint32_t i = 0; i < memory.memoryTypeCount; ++i) {
        const VkMemoryPropertyFlags flags = memory.memoryTypes[i].propertyFlags;
        printf("  memory type %u heap %u flags 0x%x%s\n", i, memory.memoryTypes[i].heapIndex, flags,
               (flags & VK_MEMORY_PROPERTY_HOST_CACHED_BIT) != 0 ? " CACHED" : "");
        check((flags & VK_MEMORY_PROPERTY_HOST_CACHED_BIT) == 0, "no HOST_CACHED", (int)i);
    }
    uint32_t count = 0;
    vkEnumerateDeviceExtensionProperties(physical, NULL, &count, NULL);
    VkExtensionProperties *extensions = calloc(count, sizeof(*extensions));
    vkEnumerateDeviceExtensionProperties(physical, NULL, &count, extensions);
    printf("  %u device extensions\n", count);
    for (uint32_t i = 0; i < count; ++i) {
        const char *name = extensions[i].extensionName;
        check(strcmp(name, "VK_KHR_external_memory_fd") != 0 && strcmp(name, "VK_EXT_map_memory_placed") != 0 &&
                  strcmp(name, "VK_EXT_external_memory_dma_buf") != 0 && strcmp(name, "VK_EXT_physical_device_drm") != 0,
              name, 0);
    }
    free(extensions);
}

static void runQueue(VkInstance instance, VkPhysicalDevice physical, VkDevice device, uint32_t family, int verbose)
{
    LOAD(instance, vkGetDeviceProcAddr);
    LOAD(instance, vkGetPhysicalDeviceMemoryProperties);
#define DEVICE(name) PFN_##name name = (PFN_##name)vkGetDeviceProcAddr(device, #name)
    DEVICE(vkGetDeviceQueue);
    DEVICE(vkCreateBuffer);
    DEVICE(vkDestroyBuffer);
    DEVICE(vkGetBufferMemoryRequirements);
    DEVICE(vkAllocateMemory);
    DEVICE(vkFreeMemory);
    DEVICE(vkBindBufferMemory);
    DEVICE(vkMapMemory);
    DEVICE(vkUnmapMemory);
    DEVICE(vkCreateCommandPool);
    DEVICE(vkDestroyCommandPool);
    DEVICE(vkAllocateCommandBuffers);
    DEVICE(vkBeginCommandBuffer);
    DEVICE(vkEndCommandBuffer);
    DEVICE(vkCmdFillBuffer);
    DEVICE(vkCmdPipelineBarrier);
    DEVICE(vkCreateFence);
    DEVICE(vkDestroyFence);
    DEVICE(vkResetFences);
    DEVICE(vkGetFenceStatus);
    DEVICE(vkWaitForFences);
    DEVICE(vkQueueSubmit);
    DEVICE(vkDeviceWaitIdle);
    DEVICE(vkCreateSemaphore);
    DEVICE(vkDestroySemaphore);
    DEVICE(vkWaitSemaphores);
    DEVICE(vkSignalSemaphore);
    DEVICE(vkGetSemaphoreCounterValue);

    VkQueue queue;
    vkGetDeviceQueue(device, family, 0, &queue);
    const VkBufferCreateInfo bufferInfo = {.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = kBufferBytes,
                                           .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT};
    VkBuffer buffer = VK_NULL_HANDLE;
    VkResult r = vkCreateBuffer(device, &bufferInfo, NULL, &buffer);
    if (!check(r == VK_SUCCESS, "vkCreateBuffer", r)) {
        return;
    }
    VkMemoryRequirements needs;
    vkGetBufferMemoryRequirements(device, buffer, &needs);
    VkPhysicalDeviceMemoryProperties types;
    vkGetPhysicalDeviceMemoryProperties(physical, &types);
    uint32_t type = UINT32_MAX;
    const VkMemoryPropertyFlags wanted = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    for (uint32_t i = 0; i < types.memoryTypeCount && type == UINT32_MAX; ++i) {
        if ((needs.memoryTypeBits & (1u << i)) != 0 && (types.memoryTypes[i].propertyFlags & wanted) == wanted) {
            type = i;
        }
    }
    const VkMemoryAllocateInfo allocate = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                                           .allocationSize = needs.size, .memoryTypeIndex = type};
    VkDeviceMemory memory = VK_NULL_HANDLE;
    r = vkAllocateMemory(device, &allocate, NULL, &memory);
    if (!check(type != UINT32_MAX && r == VK_SUCCESS, "vkAllocateMemory", r)) {
        vkDestroyBuffer(device, buffer, NULL);
        return;
    }
    r = vkBindBufferMemory(device, buffer, memory, 0);
    check(r == VK_SUCCESS, "vkBindBufferMemory", r);
    void *mapped = NULL;
    r = vkMapMemory(device, memory, 0, VK_WHOLE_SIZE, 0, &mapped);
    check(r == VK_SUCCESS && mapped != NULL, "vkMapMemory", r);

    const VkCommandPoolCreateInfo poolInfo = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                                              .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
                                              .queueFamilyIndex = family};
    VkCommandPool pool = VK_NULL_HANDLE;
    r = vkCreateCommandPool(device, &poolInfo, NULL, &pool);
    check(r == VK_SUCCESS, "vkCreateCommandPool", r);
    const VkCommandBufferAllocateInfo commandInfo = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                                                     .commandPool = pool, .commandBufferCount = 1};
    VkCommandBuffer command = VK_NULL_HANDLE;
    r = vkAllocateCommandBuffers(device, &commandInfo, &command);
    check(r == VK_SUCCESS, "vkAllocateCommandBuffers", r);
    const VkFenceCreateInfo fenceInfo = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VkFence fence = VK_NULL_HANDLE;
    r = vkCreateFence(device, &fenceInfo, NULL, &fence);
    check(r == VK_SUCCESS, "vkCreateFence", r);

    // GPU가 쓴 값을 CPU가 읽는다 (호스트가 쓴 내용과의 일관성, V-03)
    const VkCommandBufferBeginInfo begin = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
    const VkMemoryBarrier barrier = {.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
                                     .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
                                     .dstAccessMask = VK_ACCESS_HOST_READ_BIT};
    const VkSubmitInfo submit = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1,
                                 .pCommandBuffers = &command};
    uint64_t wrong = 0;
    for (uint32_t round = 0; mapped != NULL && round < kFillRounds; ++round) {
        const uint32_t pattern = 0x9E3779B9u * (round + 1);
        memset(mapped, 0xA5, kBufferBytes);  // 이전 내용이 남아 있으면 알 수 있게 CPU가 먼저 쓴다
        vkBeginCommandBuffer(command, &begin);
        vkCmdFillBuffer(command, buffer, 0, kBufferBytes, pattern);
        vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0,
                             NULL, 0, NULL);
        vkEndCommandBuffer(command);
        r = vkQueueSubmit(queue, 1, &submit, fence);
        check(r == VK_SUCCESS, "vkQueueSubmit", r);
        r = vkWaitForFences(device, 1, &fence, VK_TRUE, 10000000000ull);
        check(r == VK_SUCCESS, "vkWaitForFences", r);
        r = vkGetFenceStatus(device, fence);
        check(r == VK_SUCCESS, "vkGetFenceStatus", r);
        vkResetFences(device, 1, &fence);
        const volatile uint32_t *words = mapped;
        for (uint32_t i = 0; i < kBufferBytes / sizeof(uint32_t); i += 16) {  // 캐시 줄마다 하나
            wrong += words[i] != pattern;
        }
    }
    check(wrong == 0, "filled content", (int)wrong);

    double worst = 0;
    const double started = milliseconds();
    for (int i = 0; i < kFenceRounds; ++i) {
        const double one = milliseconds();
        r = vkQueueSubmit(queue, 0, NULL, fence);
        check(r == VK_SUCCESS, "empty submit", r);
        r = vkWaitForFences(device, 1, &fence, VK_TRUE, 10000000000ull);
        check(r == VK_SUCCESS, "empty wait", r);
        vkResetFences(device, 1, &fence);
        const double took = milliseconds() - one;
        worst = took > worst ? took : worst;
    }
    if (verbose) {
        printf("  fence round trip avg %.2f ms max %.2f ms\n", (milliseconds() - started) / kFenceRounds, worst);
    }

    const VkSemaphoreTypeCreateInfo timeline = {.sType = VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO,
                                                .semaphoreType = VK_SEMAPHORE_TYPE_TIMELINE};
    const VkSemaphoreCreateInfo semaphoreInfo = {.sType = VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, .pNext = &timeline};
    VkSemaphore semaphore = VK_NULL_HANDLE;
    r = vkCreateSemaphore(device, &semaphoreInfo, NULL, &semaphore);
    check(r == VK_SUCCESS, "timeline semaphore", r);
    uint64_t value = 0;
    for (uint64_t step = 1; step <= kTimelineSteps; ++step) {
        const VkTimelineSemaphoreSubmitInfo values = {.sType = VK_STRUCTURE_TYPE_TIMELINE_SEMAPHORE_SUBMIT_INFO,
                                                      .signalSemaphoreValueCount = 1, .pSignalSemaphoreValues = &step};
        const VkSubmitInfo signal = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .pNext = &values,
                                     .signalSemaphoreCount = 1, .pSignalSemaphores = &semaphore};
        r = vkQueueSubmit(queue, 1, &signal, VK_NULL_HANDLE);
        check(r == VK_SUCCESS, "timeline submit", r);
    }
    const uint64_t last = kTimelineSteps;
    VkSemaphoreWaitInfo wait = {.sType = VK_STRUCTURE_TYPE_SEMAPHORE_WAIT_INFO, .semaphoreCount = 1,
                                .pSemaphores = &semaphore, .pValues = &last};
    r = vkWaitSemaphores(device, &wait, 10000000000ull);
    check(r == VK_SUCCESS, "timeline wait", r);
    r = vkGetSemaphoreCounterValue(device, semaphore, &value);
    check(r == VK_SUCCESS && value == last, "timeline value", (int)value);
    const VkSemaphoreSignalInfo cpuSignal = {.sType = VK_STRUCTURE_TYPE_SEMAPHORE_SIGNAL_INFO, .semaphore = semaphore,
                                             .value = last + 1};
    r = vkSignalSemaphore(device, &cpuSignal);
    check(r == VK_SUCCESS, "timeline CPU signal", r);
    const uint64_t next = last + 1, never = last + 2;
    wait.pValues = &next;
    r = vkWaitSemaphores(device, &wait, 1000000000ull);
    check(r == VK_SUCCESS, "timeline CPU wait", r);
    wait.pValues = &never;
    r = vkWaitSemaphores(device, &wait, 20000000ull);
    check(r == VK_TIMEOUT, "timeline timeout", r);

    r = vkDeviceWaitIdle(device);
    check(r == VK_SUCCESS, "vkDeviceWaitIdle", r);
    vkDestroySemaphore(device, semaphore, NULL);
    vkDestroyFence(device, fence, NULL);
    vkDestroyCommandPool(device, pool, NULL);
    vkUnmapMemory(device, memory);
    vkDestroyBuffer(device, buffer, NULL);
    vkFreeMemory(device, memory, NULL);
}

static int runOnce(int verbose)
{
    PFN_vkCreateInstance vkCreateInstance = (PFN_vkCreateInstance)gGet(NULL, "vkCreateInstance");
    const VkApplicationInfo app = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_3};
    const VkInstanceCreateInfo info = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app};
    VkInstance instance = VK_NULL_HANDLE;
    double started = milliseconds();
    VkResult r = vkCreateInstance(&info, NULL, &instance);
    if (!check(r == VK_SUCCESS, "vkCreateInstance", r)) {
        return 1;
    }
    const double instanceMs = milliseconds() - started;
    LOAD(instance, vkEnumeratePhysicalDevices);
    LOAD(instance, vkGetPhysicalDeviceQueueFamilyProperties);
    LOAD(instance, vkCreateDevice);
    LOAD(instance, vkDestroyInstance);
    LOAD(instance, vkGetDeviceProcAddr);
    uint32_t count = 0;
    r = vkEnumeratePhysicalDevices(instance, &count, NULL);
    VkPhysicalDevice physical[8];
    count = count > 8 ? 8 : count;
    if (r == VK_SUCCESS && count != 0) {
        r = vkEnumeratePhysicalDevices(instance, &count, physical);
    }
    check((r == VK_SUCCESS || r == VK_INCOMPLETE) && count != 0, "physical devices", (int)count);
    for (uint32_t d = 0; d < count; ++d) {
        if (verbose) {
            printDevice(instance, physical[d]);
        }
        uint32_t families = 0;
        vkGetPhysicalDeviceQueueFamilyProperties(physical[d], &families, NULL);
        VkQueueFamilyProperties family[16];
        families = families > 16 ? 16 : families;
        vkGetPhysicalDeviceQueueFamilyProperties(physical[d], &families, family);
        uint32_t chosen = UINT32_MAX;
        for (uint32_t i = 0; i < families && chosen == UINT32_MAX; ++i) {
            chosen = (family[i].queueFlags & VK_QUEUE_COMPUTE_BIT) != 0 ? i : UINT32_MAX;
        }
        if (!check(chosen != UINT32_MAX, "compute queue", (int)families)) {
            continue;
        }
        const float priority = 1.0f;
        const VkDeviceQueueCreateInfo queue = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                                               .queueFamilyIndex = chosen, .queueCount = 1,
                                               .pQueuePriorities = &priority};
        VkPhysicalDeviceTimelineSemaphoreFeatures timeline = {
            .sType = VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_TIMELINE_SEMAPHORE_FEATURES, .timelineSemaphore = VK_TRUE};
        const VkDeviceCreateInfo deviceInfo = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .pNext = &timeline,
                                               .queueCreateInfoCount = 1, .pQueueCreateInfos = &queue};
        VkDevice device = VK_NULL_HANDLE;
        r = vkCreateDevice(physical[d], &deviceInfo, NULL, &device);
        if (check(r == VK_SUCCESS, "vkCreateDevice", r)) {
            runQueue(instance, physical[d], device, chosen, verbose);
            DEVICE(vkDestroyDevice);
            vkDestroyDevice(device, NULL);
        }
    }
    started = milliseconds();
    vkDestroyInstance(instance, NULL);
    if (verbose) {
        printf("instance create %.0f ms, destroy %.0f ms\n", instanceMs, milliseconds() - started);
    }
    return 0;
}

int main(int argc, char **argv)
{
    if (argc < 2) {
        fprintf(stderr, "usage: vn_smoke <libvulkan_virtio.dylib> [count]\n");
        return 2;
    }
    void *library = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (library == NULL) {
        fprintf(stderr, "dlopen: %s\n", dlerror());
        return 2;
    }
    VkResult (*negotiate)(uint32_t *) = NULL;
    *(void **)&negotiate = dlsym(library, "vk_icdNegotiateLoaderICDInterfaceVersion");
    *(void **)&gGet = dlsym(library, "vk_icdGetInstanceProcAddr");
    uint32_t interface = 5;
    if (negotiate == NULL || gGet == NULL) {
        fprintf(stderr, "not a Vulkan driver\n");
        return 2;
    }
    negotiate(&interface);
    const int count = argc > 2 ? atoi(argv[2]) : 1;
    const double started = milliseconds();
    for (int i = 0; i < count && gFailures == 0; ++i) {
        runOnce(i == 0);
    }
    printf("vn_smoke: rounds=%d checks=%d failures=%d %.1f s\n", count, gChecks, gFailures,
           (milliseconds() - started) / 1000);
    return gFailures != 0;
}
