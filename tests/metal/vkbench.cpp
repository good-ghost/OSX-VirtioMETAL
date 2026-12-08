// vkbench: 기준 커널의 SPIR-V를 게스트의 Vulkan 로더 + Venus로 직접 실행해 시간을 잰다 (WI-13.003, NFR-023, 기록만).
//
// Metal 번들 경로(tests/metal/mtlbench.m)와 같은 작업 크기·threadgroup을 쓴다. SPIR-V는 converter/build.sh가 만든
// build/converter/spv/kernel_<이름>_metallib.spv(번들이 같은 metallib에서 만드는 것과 같은 변환). 대응은 METAL-DESIGN §5.3:
// 버퍼와 상수는 set 0 binding n의 storage buffer, threadgroup 크기는 SpecId 0·1·2, threadgroup 메모리 길이(워드)는 SpecId 100.
// 잰 값(벽시계, 밀리초):
//   create   — 셰이더 모듈 + vkCreateComputePipelines. 첫 생성(cold)과 같은 모듈의 두 번째 생성(warm)
//   first    — 미리 기록한 명령 버퍼의 첫 제출부터 완료까지
//   dispatch — 그 뒤 반복의 중앙값과 최솟값(같은 명령 버퍼를 다시 제출하고 완료를 기다림. Metal 경로는 반복마다 다시 인코딩한다)
//   batch    — 명령 버퍼 하나에 같은 dispatch kBatchDispatches개(사이에 compute→compute barrier, 번들과 같게)의 중앙값.
//              mtlbench.m의 같은 항목 설명 참고(10 ms 완료 확인 주기, VENUS-DESIGN V-05)
//
// 사용: VK_DRIVER_FILES=<virtio_icd.json> DYLD_LIBRARY_PATH=<로더 폴더> vkbench <spv 폴더> [반복 수, 기본 20]
// 종료 코드: 0 = 모두 측정·결과 일치, 1 = 불일치·실패, 2 = Vulkan 장치·파일 없음.
#include <vulkan/vulkan.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

namespace {

// 작업 크기(mtlbench.m과 같게 둔다)
constexpr uint32_t kElementCount = 1u << 22;
constexpr uint32_t kLocalSize = 256;
constexpr uint32_t kMatrixSize = 512;
constexpr uint32_t kMatrixTile = 8;
constexpr long kDefaultIterations = 20;
constexpr long kMaxIterations = 1000;
constexpr float kTolerance = 1e-3f;
constexpr int kBatchDispatches = 256;
constexpr uint64_t kWaitNanoseconds = 10ull * 1000 * 1000 * 1000;

double nowMs()
{
    using namespace std::chrono;
    return duration<double, std::milli>(steady_clock::now().time_since_epoch()).count();
}

double median(std::vector<double> &values)
{
    std::sort(values.begin(), values.end());
    const size_t n = values.size();
    return n % 2 ? values[n / 2] : (values[n / 2 - 1] + values[n / 2]) / 2;
}

// mtlbench.m의 입력과 같은 생성기
std::vector<float> randomFloats(uint32_t count, uint32_t seed)
{
    std::vector<float> values(count);
    uint32_t state = seed;
    for (float &v : values) {
        state = state * 1664525u + 1013904223u;
        v = static_cast<float>((state >> 8) % 2001) / 1000.0f - 1.0f;
    }
    return values;
}

std::vector<uint32_t> randomSmallIntegers(uint32_t count, uint32_t seed)
{
    std::vector<uint32_t> values(count);
    uint32_t state = seed;
    for (uint32_t &v : values) {
        state = state * 1664525u + 1013904223u;
        const float unit = static_cast<float>((state >> 8) % 2001) / 1000.0f - 1.0f;
        v = static_cast<uint32_t>((unit + 1.0f) * 500.0f);
    }
    return values;
}

struct Vulkan {
    VkInstance instance = VK_NULL_HANDLE;
    VkPhysicalDevice physical = VK_NULL_HANDLE;
    VkDevice device = VK_NULL_HANDLE;
    VkQueue queue = VK_NULL_HANDLE;
    uint32_t family = 0;
    VkPhysicalDeviceMemoryProperties memory{};
    std::string name;

    bool init()
    {
        VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
        app.apiVersion = VK_API_VERSION_1_2;
        VkInstanceCreateInfo info{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
        info.pApplicationInfo = &app;
        if (vkCreateInstance(&info, nullptr, &instance) != VK_SUCCESS) {
            return false;
        }
        uint32_t count = 0;
        vkEnumeratePhysicalDevices(instance, &count, nullptr);
        std::vector<VkPhysicalDevice> devices(count);
        vkEnumeratePhysicalDevices(instance, &count, devices.data());
        for (VkPhysicalDevice candidate : devices) {
            uint32_t families = 0;
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &families, nullptr);
            std::vector<VkQueueFamilyProperties> list(families);
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &families, list.data());
            for (uint32_t f = 0; f < families; ++f) {
                if ((list[f].queueFlags & VK_QUEUE_COMPUTE_BIT) != 0) {
                    VkPhysicalDeviceProperties properties;
                    vkGetPhysicalDeviceProperties(candidate, &properties);
                    physical = candidate;
                    family = f;
                    name = properties.deviceName;
                    break;
                }
            }
            if (physical != VK_NULL_HANDLE) {
                break;
            }
        }
        if (physical == VK_NULL_HANDLE) {
            return false;
        }
        vkGetPhysicalDeviceMemoryProperties(physical, &memory);
        const float priority = 1.0f;
        VkDeviceQueueCreateInfo queueInfo{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
        queueInfo.queueFamilyIndex = family;
        queueInfo.queueCount = 1;
        queueInfo.pQueuePriorities = &priority;
        VkDeviceCreateInfo deviceInfo{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
        deviceInfo.queueCreateInfoCount = 1;
        deviceInfo.pQueueCreateInfos = &queueInfo;
        if (vkCreateDevice(physical, &deviceInfo, nullptr, &device) != VK_SUCCESS) {
            return false;
        }
        vkGetDeviceQueue(device, family, 0, &queue);
        return true;
    }

    ~Vulkan()
    {
        if (device != VK_NULL_HANDLE) {
            vkDestroyDevice(device, nullptr);
        }
        if (instance != VK_NULL_HANDLE) {
            vkDestroyInstance(instance, nullptr);
        }
    }
};

struct Buffer {
    VkBuffer buffer = VK_NULL_HANDLE;
    VkDeviceMemory memory = VK_NULL_HANDLE;
    void *mapped = nullptr;
};

bool makeBuffer(Vulkan &vk, const void *data, VkDeviceSize size, Buffer &b)
{
    VkBufferCreateInfo info{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    info.size = size;
    info.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    if (vkCreateBuffer(vk.device, &info, nullptr, &b.buffer) != VK_SUCCESS) {
        return false;
    }
    VkMemoryRequirements requirements;
    vkGetBufferMemoryRequirements(vk.device, b.buffer, &requirements);
    const VkMemoryPropertyFlags wanted = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    uint32_t type = 0;
    while (type < vk.memory.memoryTypeCount &&
           ((requirements.memoryTypeBits & (1u << type)) == 0 || (vk.memory.memoryTypes[type].propertyFlags & wanted) != wanted)) {
        ++type;
    }
    VkMemoryAllocateInfo allocate{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    allocate.allocationSize = requirements.size;
    allocate.memoryTypeIndex = type;
    if (type == vk.memory.memoryTypeCount || vkAllocateMemory(vk.device, &allocate, nullptr, &b.memory) != VK_SUCCESS ||
        vkBindBufferMemory(vk.device, b.buffer, b.memory, 0) != VK_SUCCESS ||
        vkMapMemory(vk.device, b.memory, 0, VK_WHOLE_SIZE, 0, &b.mapped) != VK_SUCCESS) {
        return false;
    }
    if (data != nullptr) {
        std::memcpy(b.mapped, data, size);
    }
    return true;
}

void freeBuffer(Vulkan &vk, Buffer &b)
{
    if (b.mapped != nullptr) {
        vkUnmapMemory(vk.device, b.memory);
    }
    vkDestroyBuffer(vk.device, b.buffer, nullptr);
    vkFreeMemory(vk.device, b.memory, nullptr);
}

// 커널 하나의 작업. inputs의 순서가 binding 번호이고 output은 그 뒤, constants는 마지막 binding이다.
struct Workload {
    std::string name;
    std::vector<std::vector<uint8_t>> inputs;
    size_t outputLength = 0;
    std::vector<uint8_t> constants;
    std::vector<uint8_t> expect;
    bool isInteger = false;
    uint32_t localX = 0, localY = 0, threadgroupWords = 0, groupsX = 0, groupsY = 0;
};

template <typename T> std::vector<uint8_t> bytesOf(const std::vector<T> &values)
{
    std::vector<uint8_t> bytes(values.size() * sizeof(T));
    std::memcpy(bytes.data(), values.data(), bytes.size());
    return bytes;
}

std::vector<Workload> workloads()
{
    std::vector<Workload> list;
    {
        const std::vector<float> a = randomFloats(kElementCount, 1), b = randomFloats(kElementCount, 2);
        std::vector<float> out(kElementCount);
        for (uint32_t i = 0; i < kElementCount; ++i) {
            out[i] = a[i] + b[i];
        }
        Workload w{"add_arrays", {bytesOf(a), bytesOf(b)}, out.size() * 4, bytesOf(std::vector<uint32_t>{kElementCount}),
                   bytesOf(out), false, kLocalSize, 1, 1, kElementCount / kLocalSize, 1};
        list.push_back(std::move(w));
    }
    {
        const uint32_t n = kMatrixSize;
        const std::vector<float> a = randomFloats(n * n, 3), b = randomFloats(n * n, 4);
        std::vector<float> c(n * n);
        for (uint32_t r = 0; r < n; ++r) {
            for (uint32_t col = 0; col < n; ++col) {
                float sum = 0;
                for (uint32_t k = 0; k < n; ++k) {
                    sum += a[r * n + k] * b[k * n + col];
                }
                c[r * n + col] = sum;
            }
        }
        Workload w{"matmul", {bytesOf(a), bytesOf(b)}, c.size() * 4, bytesOf(std::vector<uint32_t>{n, n, n}), bytesOf(c), false,
                   kMatrixTile, kMatrixTile, 1, n / kMatrixTile, n / kMatrixTile};
        list.push_back(std::move(w));
    }
    {
        const std::vector<uint32_t> in = randomSmallIntegers(kElementCount, 5);
        std::vector<uint32_t> out(kElementCount);
        for (uint32_t i = 0; i < kElementCount; ++i) {
            out[i] = in[i] + (i % kLocalSize != 0 ? out[i - 1] : 0);
        }
        Workload w{"prefix_sum", {bytesOf(in)}, out.size() * 4, bytesOf(std::vector<uint32_t>{kElementCount}), bytesOf(out), true,
                   kLocalSize, 1, kLocalSize, kElementCount / kLocalSize, 1};
        list.push_back(std::move(w));
    }
    {
        const std::vector<float> in = randomFloats(kElementCount, 6);
        std::vector<float> out(kElementCount / kLocalSize, 0.0f);
        for (uint32_t i = 0; i < kElementCount; ++i) {
            out[i / kLocalSize] += in[i];
        }
        Workload w{"reduce_sum", {bytesOf(in)}, out.size() * 4, bytesOf(std::vector<uint32_t>{kElementCount}), bytesOf(out), false,
                   kLocalSize, 1, kLocalSize, kElementCount / kLocalSize, 1};
        list.push_back(std::move(w));
    }
    return list;
}

bool matches(const Workload &w, const void *gpu)
{
    const size_t count = w.outputLength / 4;
    for (size_t i = 0; i < count; ++i) {
        if (w.isInteger) {
            if (static_cast<const uint32_t *>(gpu)[i] != reinterpret_cast<const uint32_t *>(w.expect.data())[i]) {
                return false;
            }
        } else {
            const float a = static_cast<const float *>(gpu)[i], b = reinterpret_cast<const float *>(w.expect.data())[i];
            if (std::fabs(a - b) > kTolerance * std::max(1.0f, std::fabs(b))) {
                return false;
            }
        }
    }
    return true;
}

std::vector<uint32_t> readSpirv(const std::string &path)
{
    std::ifstream in(path, std::ios::binary);
    std::vector<char> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    std::vector<uint32_t> words(bytes.size() / 4);
    std::memcpy(words.data(), bytes.data(), words.size() * 4);
    return words;
}

// 파이프라인과 그에 딸린 객체. 만드는 시간을 재려고 셰이더 모듈부터 함께 만든다.
struct Pipeline {
    VkShaderModule module = VK_NULL_HANDLE;
    VkDescriptorSetLayout setLayout = VK_NULL_HANDLE;
    VkPipelineLayout layout = VK_NULL_HANDLE;
    VkPipeline pipeline = VK_NULL_HANDLE;

    void destroy(VkDevice device)
    {
        vkDestroyPipeline(device, pipeline, nullptr);
        vkDestroyPipelineLayout(device, layout, nullptr);
        vkDestroyDescriptorSetLayout(device, setLayout, nullptr);
        vkDestroyShaderModule(device, module, nullptr);
    }
};

bool createPipeline(Vulkan &vk, const std::vector<uint32_t> &spirv, const Workload &w, uint32_t bindingCount, Pipeline &p)
{
    VkShaderModuleCreateInfo moduleInfo{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
    moduleInfo.codeSize = spirv.size() * 4;
    moduleInfo.pCode = spirv.data();
    if (vkCreateShaderModule(vk.device, &moduleInfo, nullptr, &p.module) != VK_SUCCESS) {
        return false;
    }
    std::vector<VkDescriptorSetLayoutBinding> bindings(bindingCount);
    for (uint32_t i = 0; i < bindingCount; ++i) {
        bindings[i] = {i, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr};
    }
    VkDescriptorSetLayoutCreateInfo layoutInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
    layoutInfo.bindingCount = bindingCount;
    layoutInfo.pBindings = bindings.data();
    VkPipelineLayoutCreateInfo pipelineLayoutInfo{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
    pipelineLayoutInfo.setLayoutCount = 1;
    pipelineLayoutInfo.pSetLayouts = &p.setLayout;
    if (vkCreateDescriptorSetLayout(vk.device, &layoutInfo, nullptr, &p.setLayout) != VK_SUCCESS ||
        vkCreatePipelineLayout(vk.device, &pipelineLayoutInfo, nullptr, &p.layout) != VK_SUCCESS) {
        return false;
    }
    const uint32_t specValues[4] = {w.localX, w.localY, 1, w.threadgroupWords};
    const VkSpecializationMapEntry entries[4] = {{0, 0, 4}, {1, 4, 4}, {2, 8, 4}, {100, 12, 4}};
    const VkSpecializationInfo spec{4, entries, sizeof specValues, specValues};
    VkComputePipelineCreateInfo pipelineInfo{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
    pipelineInfo.stage = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_COMPUTE_BIT, p.module,
                          "main", &spec};
    pipelineInfo.layout = p.layout;
    return vkCreateComputePipelines(vk.device, VK_NULL_HANDLE, 1, &pipelineInfo, nullptr, &p.pipeline) == VK_SUCCESS;
}

bool submitAndWait(Vulkan &vk, VkCommandBuffer command, VkFence fence)
{
    VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
    submit.commandBufferCount = 1;
    submit.pCommandBuffers = &command;
    return vkResetFences(vk.device, 1, &fence) == VK_SUCCESS && vkQueueSubmit(vk.queue, 1, &submit, fence) == VK_SUCCESS &&
           vkWaitForFences(vk.device, 1, &fence, VK_TRUE, kWaitNanoseconds) == VK_SUCCESS;
}

bool benchKernel(Vulkan &vk, const std::string &spvDir, const Workload &w, long iterations)
{
    const std::vector<uint32_t> spirv = readSpirv(spvDir + "/kernel_" + w.name + "_metallib.spv");
    if (spirv.empty()) {
        std::printf("FAIL vulkan %s: SPIR-V not found in %s\n", w.name.c_str(), spvDir.c_str());
        return false;
    }
    // binding: 입력들, 결과, 상수
    std::vector<Buffer> buffers(w.inputs.size() + 2);
    bool ok = true;
    for (size_t i = 0; i < w.inputs.size(); ++i) {
        ok = ok && makeBuffer(vk, w.inputs[i].data(), w.inputs[i].size(), buffers[i]);
    }
    ok = ok && makeBuffer(vk, nullptr, w.outputLength, buffers[w.inputs.size()]) &&
         makeBuffer(vk, w.constants.data(), w.constants.size(), buffers[w.inputs.size() + 1]);
    const uint32_t bindingCount = static_cast<uint32_t>(buffers.size());

    Pipeline cold, warm;
    double start = nowMs();
    ok = ok && createPipeline(vk, spirv, w, bindingCount, cold);
    const double coldCreate = nowMs() - start;
    start = nowMs();
    ok = ok && createPipeline(vk, spirv, w, bindingCount, warm);
    const double warmCreate = nowMs() - start;

    VkDescriptorPoolSize poolSize{VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, bindingCount};
    VkDescriptorPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO};
    poolInfo.maxSets = 1;
    poolInfo.poolSizeCount = 1;
    poolInfo.pPoolSizes = &poolSize;
    VkDescriptorPool pool = VK_NULL_HANDLE;
    VkDescriptorSet set = VK_NULL_HANDLE;
    VkCommandPool commandPool = VK_NULL_HANDLE;
    VkCommandBuffer command = VK_NULL_HANDLE, batch = VK_NULL_HANDLE;
    VkFence fence = VK_NULL_HANDLE;
    if (ok) {
        VkDescriptorSetAllocateInfo setInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
        setInfo.descriptorSetCount = 1;
        setInfo.pSetLayouts = &cold.setLayout;
        ok = vkCreateDescriptorPool(vk.device, &poolInfo, nullptr, &pool) == VK_SUCCESS;
        setInfo.descriptorPool = pool;
        ok = ok && vkAllocateDescriptorSets(vk.device, &setInfo, &set) == VK_SUCCESS;
    }
    if (ok) {
        std::vector<VkDescriptorBufferInfo> infos(bindingCount);
        std::vector<VkWriteDescriptorSet> writes(bindingCount);
        for (uint32_t i = 0; i < bindingCount; ++i) {
            infos[i] = {buffers[i].buffer, 0, VK_WHOLE_SIZE};
            writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, set, i, 0, 1, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, nullptr,
                         &infos[i], nullptr};
        }
        vkUpdateDescriptorSets(vk.device, bindingCount, writes.data(), 0, nullptr);
        VkCommandPoolCreateInfo commandPoolInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
        commandPoolInfo.queueFamilyIndex = vk.family;
        VkCommandBufferAllocateInfo commandInfo{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
        commandInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
        commandInfo.commandBufferCount = 2;
        VkFenceCreateInfo fenceInfo{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
        ok = vkCreateCommandPool(vk.device, &commandPoolInfo, nullptr, &commandPool) == VK_SUCCESS;
        commandInfo.commandPool = commandPool;
        VkCommandBuffer commands[2] = {VK_NULL_HANDLE, VK_NULL_HANDLE};
        ok = ok && vkAllocateCommandBuffers(vk.device, &commandInfo, commands) == VK_SUCCESS &&
             vkCreateFence(vk.device, &fenceInfo, nullptr, &fence) == VK_SUCCESS;
        command = commands[0];
        batch = commands[1];
    }
    for (VkCommandBuffer target : {command, batch}) {
        if (!ok) {
            break;
        }
        const int dispatches = target == command ? 1 : kBatchDispatches;
        VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
        vkBeginCommandBuffer(target, &begin);
        vkCmdBindPipeline(target, VK_PIPELINE_BIND_POINT_COMPUTE, cold.pipeline);
        vkCmdBindDescriptorSets(target, VK_PIPELINE_BIND_POINT_COMPUTE, cold.layout, 0, 1, &set, 0, nullptr);
        for (int d = 0; d < dispatches; ++d) {
            if (d > 0) {
                VkMemoryBarrier between{VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_SHADER_WRITE_BIT,
                                        VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT};
                vkCmdPipelineBarrier(target, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, 0, 1, &between,
                                     0, nullptr, 0, nullptr);
            }
            vkCmdDispatch(target, w.groupsX, w.groupsY, 1);
        }
        VkMemoryBarrier barrier{VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_SHADER_WRITE_BIT, VK_ACCESS_HOST_READ_BIT};
        vkCmdPipelineBarrier(target, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0, nullptr, 0,
                             nullptr);
        ok = vkEndCommandBuffer(target) == VK_SUCCESS;
    }
    double first = 0;
    std::vector<double> samples;
    if (ok) {
        start = nowMs();
        ok = submitAndWait(vk, command, fence);
        first = nowMs() - start;
        ok = ok && matches(w, buffers[w.inputs.size()].mapped);
    }
    for (long i = 0; ok && i < iterations; ++i) {
        start = nowMs();
        ok = submitAndWait(vk, command, fence);
        samples.push_back(nowMs() - start);
    }
    const double dispatchMedian = ok ? median(samples) : 0;
    const double dispatchMin = ok ? samples.front() : 0;
    std::vector<double> batchSamples;
    for (long i = 0; ok && i < iterations; ++i) {
        start = nowMs();
        ok = submitAndWait(vk, batch, fence);
        batchSamples.push_back(nowMs() - start);
    }
    if (ok) {
        const double batchMedian = median(batchSamples);
        std::printf("vulkan %-10s create cold=%.2f warm=%.2f ms, first dispatch=%.2f ms, dispatch median=%.3f min=%.3f ms, "
                    "batch(%d) median=%.3f ms, per extra dispatch=%.3f ms\n",
                    w.name.c_str(), coldCreate, warmCreate, first, dispatchMedian, dispatchMin, kBatchDispatches, batchMedian,
                    (batchMedian - dispatchMedian) / (kBatchDispatches - 1));
    } else {
        std::printf("FAIL vulkan %s: creation, submission or result differs from the CPU\n", w.name.c_str());
    }
    if (fence != VK_NULL_HANDLE) {
        vkDestroyFence(vk.device, fence, nullptr);
    }
    if (commandPool != VK_NULL_HANDLE) {
        vkDestroyCommandPool(vk.device, commandPool, nullptr);
    }
    if (pool != VK_NULL_HANDLE) {
        vkDestroyDescriptorPool(vk.device, pool, nullptr);
    }
    cold.destroy(vk.device);
    warm.destroy(vk.device);
    for (Buffer &buffer : buffers) {
        freeBuffer(vk, buffer);
    }
    return ok;
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc < 2 || argc > 3) {
        std::fprintf(stderr, "사용: vkbench <spv 폴더> [반복 수]\n");
        return 2;
    }
    const long iterations = argc == 3 ? std::strtol(argv[2], nullptr, 10) : kDefaultIterations;
    if (iterations < 1 || iterations > kMaxIterations) {
        std::fprintf(stderr, "반복 수는 1~%ld입니다\n", kMaxIterations);
        return 2;
    }
    Vulkan vk;
    if (!vk.init()) {
        std::fprintf(stderr, "Vulkan 장치를 만들지 못했습니다\n");
        return 2;
    }
    std::printf("device: %s\n", vk.name.c_str());
    std::printf("sizes: elements=%u local=%u matmul=%ux%ux%u tile=%ux%u, iterations=%ld\n", kElementCount, kLocalSize, kMatrixSize,
                kMatrixSize, kMatrixSize, kMatrixTile, kMatrixTile, iterations);
    int failures = 0;
    for (const Workload &w : workloads()) {
        failures += benchKernel(vk, argv[1], w, iterations) ? 0 : 1;
    }
    std::printf("failures=%d\n", failures);
    return failures == 0 ? 0 : 1;
}
