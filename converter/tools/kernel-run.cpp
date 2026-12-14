// 변환한 기준 커널을 리눅스 호스트의 Vulkan 장치에서 실행해 CPU 기준값과 비교한다 (P12, WI-12.005·12.006).
//
// 왜: spirv-val은 형식만 검증한다. 호스트의 RADV는 VM의 Venus가 실제로 명령을 넘기는 드라이버라, 여기서 결과가 맞으면
// 변환의 의미가 맞다는 강한 근거가 된다. 번들에서의 실행(WI-11.007·P13)을 대신하지는 않는다.
// 대응은 METAL-DESIGN §5.3: 버퍼는 set 0 binding n의 storage buffer, threadgroup 크기는 SpecId 0·1·2,
// [[threadgroup(n)]] 길이(워드)는 SpecId 100+n.
//
// 사용: kernel-run <spv 폴더>   (converter/build.sh가 만든 build/converter/spv/kernel_*.spv, control_*.spv, gap_*.spv, call_*.spv, local_*.spv,
//       atomic_*.spv, simd_*.spv, narrow_*.spv)
// 종료 코드: 0 = 모든 비교 통과, 1 = 불일치, 2 = Vulkan 장치 없음·파일 없음.
#include <vulkan/vulkan.h>

#include "../tests/fixtures/control_reference.h"
#include "../tests/fixtures/gap_reference.h"
#include "../tests/fixtures/call_reference.h"
#include "../tests/fixtures/local_reference.h"
#include "../tests/fixtures/atomic_reference.h"
#include "../tests/fixtures/simd_reference.h"
#include "../tests/fixtures/narrow_reference.h"
#include "../tests/fixtures/grid_reference.h"
#include "../tests/fixtures/pointer_reference.h"
#include "../../bundle/src/VVMetalGridSplit.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <functional>
#include <string>
#include <vector>

namespace {

int gChecks = 0;
int gFailures = 0;

void check(bool condition, const std::string &what)
{
    ++gChecks;
    if (!condition) {
        ++gFailures;
        std::printf("FAIL %s\n", what.c_str());
    }
}

// 재현할 수 있는 입력용 선형 합동 생성기
struct Random {
    uint64_t state;
    uint32_t next()
    {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        return static_cast<uint32_t>(state >> 33);
    }
    float unit() { return static_cast<float>(next() % 2001) / 1000.0f - 1.0f; }
};

struct Vulkan {
    VkInstance instance = VK_NULL_HANDLE;
    VkPhysicalDevice physical = VK_NULL_HANDLE;
    VkDevice device = VK_NULL_HANDLE;
    VkQueue queue = VK_NULL_HANDLE;
    uint32_t family = 0;
    VkPhysicalDeviceMemoryProperties memory{};
    std::string name;
    // 0이 아니면 다음 dispatch의 compute subgroup 크기를 이 값으로 고정한다(SIMD 커널, WI-27.003. 번들과 같게 32)
    uint32_t requiredSubgroupSize = 0;
    bool subgroupSizeControl = false;

    bool init()
    {
        VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
        app.apiVersion = VK_API_VERSION_1_3;  // subgroupSizeControl(WI-27.003)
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
            VkPhysicalDeviceProperties properties;
            vkGetPhysicalDeviceProperties(candidate, &properties);
            if (properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU || properties.apiVersion < VK_API_VERSION_1_2) {
                continue;  // VM의 Venus와 같게 GPU만 쓴다
            }
            uint32_t families = 0;
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &families, nullptr);
            std::vector<VkQueueFamilyProperties> list(families);
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &families, list.data());
            for (uint32_t f = 0; f < families; ++f) {
                if ((list[f].queueFlags & VK_QUEUE_COMPUTE_BIT) != 0) {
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
        VkPhysicalDeviceVulkan13Features supported13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
        VkPhysicalDeviceFeatures2 supported{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &supported13};
        vkGetPhysicalDeviceFeatures2(physical, &supported);
        subgroupSizeControl = supported13.subgroupSizeControl == VK_TRUE;
        VkPhysicalDeviceVulkan13Features enabled13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
        enabled13.subgroupSizeControl = supported13.subgroupSizeControl;
        VkPhysicalDeviceFeatures2 features{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &enabled13};
        features.features.shaderInt64 = VK_TRUE;  // 변환 결과는 getelementptr 첨자 때문에 Int64를 쓴다
        VkDeviceCreateInfo deviceInfo{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &features};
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
    VkDeviceSize size = 0;
};

Buffer makeBuffer(Vulkan &vk, const void *data, VkDeviceSize size)
{
    Buffer b;
    b.size = size;
    VkBufferCreateInfo info{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    info.size = size;
    info.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    vkCreateBuffer(vk.device, &info, nullptr, &b.buffer);
    VkMemoryRequirements requirements;
    vkGetBufferMemoryRequirements(vk.device, b.buffer, &requirements);
    const VkMemoryPropertyFlags wanted = VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    uint32_t type = 0;
    for (; type < vk.memory.memoryTypeCount; ++type) {
        if ((requirements.memoryTypeBits & (1u << type)) != 0 && (vk.memory.memoryTypes[type].propertyFlags & wanted) == wanted) {
            break;
        }
    }
    VkMemoryAllocateInfo allocate{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    allocate.allocationSize = requirements.size;
    allocate.memoryTypeIndex = type;
    vkAllocateMemory(vk.device, &allocate, nullptr, &b.memory);
    vkBindBufferMemory(vk.device, b.buffer, b.memory, 0);
    vkMapMemory(vk.device, b.memory, 0, VK_WHOLE_SIZE, 0, &b.mapped);
    if (data != nullptr) {
        std::memcpy(b.mapped, data, size);
    } else {
        std::memset(b.mapped, 0xCD, size);  // 쓰지 않은 곳을 알아보게 채움
    }
    return b;
}

void freeBuffer(Vulkan &vk, Buffer &b)
{
    vkUnmapMemory(vk.device, b.memory);
    vkDestroyBuffer(vk.device, b.buffer, nullptr);
    vkFreeMemory(vk.device, b.memory, nullptr);
}

std::vector<uint32_t> readSpirv(const std::string &path)
{
    std::ifstream in(path, std::ios::binary);
    std::vector<char> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    std::vector<uint32_t> words(bytes.size() / 4);
    std::memcpy(words.data(), bytes.data(), words.size() * 4);
    return words;
}

// 격자를 나눈 조각들을 실행한다(WI-29.010). buffers의 순서가 binding 번호다. constants가 있으면 push constant 32바이트를 준다.
bool dispatchParts(Vulkan &vk, const std::vector<uint32_t> &spirv, std::vector<Buffer> &buffers, uint32_t threadgroupWords,
                   const std::vector<VVGridPart> &parts, const uint32_t nominal[3], const uint32_t *constants)
{
    VkShaderModuleCreateInfo moduleInfo{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
    moduleInfo.codeSize = spirv.size() * 4;
    moduleInfo.pCode = spirv.data();
    VkShaderModule module;
    if (vkCreateShaderModule(vk.device, &moduleInfo, nullptr, &module) != VK_SUCCESS) {
        return false;
    }
    std::vector<VkDescriptorSetLayoutBinding> bindings(buffers.size());
    for (uint32_t i = 0; i < buffers.size(); ++i) {
        bindings[i] = {i, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 1, VK_SHADER_STAGE_COMPUTE_BIT, nullptr};
    }
    VkDescriptorSetLayoutCreateInfo layoutInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
    layoutInfo.bindingCount = static_cast<uint32_t>(bindings.size());
    layoutInfo.pBindings = bindings.data();
    VkDescriptorSetLayout setLayout;
    vkCreateDescriptorSetLayout(vk.device, &layoutInfo, nullptr, &setLayout);
    VkPipelineLayoutCreateInfo pipelineLayoutInfo{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
    pipelineLayoutInfo.setLayoutCount = 1;
    pipelineLayoutInfo.pSetLayouts = &setLayout;
    constexpr uint32_t kGridConstantsBytes = 32;
    const VkPushConstantRange range{VK_SHADER_STAGE_COMPUTE_BIT, 0, kGridConstantsBytes};
    pipelineLayoutInfo.pushConstantRangeCount = constants != nullptr ? 1 : 0;
    pipelineLayoutInfo.pPushConstantRanges = &range;
    VkPipelineLayout pipelineLayout;
    vkCreatePipelineLayout(vk.device, &pipelineLayoutInfo, nullptr, &pipelineLayout);
    std::vector<VkPipeline> pipelines;
    for (const VVGridPart &part : parts) {
        const uint32_t specValues[7] = {part.size[0], part.size[1], part.size[2], threadgroupWords, nominal[0], nominal[1], nominal[2]};
        const VkSpecializationMapEntry entries[7] = {{0, 0, 4}, {1, 4, 4}, {2, 8, 4}, {100, 12, 4}, {3, 16, 4}, {4, 20, 4}, {5, 24, 4}};
        VkSpecializationInfo spec{7, entries, sizeof specValues, specValues};
        VkComputePipelineCreateInfo pipelineInfo{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
        pipelineInfo.flags = VK_PIPELINE_CREATE_DISPATCH_BASE_BIT;
        VkPipelineShaderStageRequiredSubgroupSizeCreateInfo subgroupSize{
            VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_REQUIRED_SUBGROUP_SIZE_CREATE_INFO};
        subgroupSize.requiredSubgroupSize = vk.requiredSubgroupSize;
        const void *stageNext = vk.requiredSubgroupSize != 0 && vk.subgroupSizeControl ? &subgroupSize : nullptr;
        pipelineInfo.stage = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, stageNext, 0, VK_SHADER_STAGE_COMPUTE_BIT, module,
                              "main", &spec};
        pipelineInfo.layout = pipelineLayout;
        VkPipeline pipeline;
        if (vkCreateComputePipelines(vk.device, VK_NULL_HANDLE, 1, &pipelineInfo, nullptr, &pipeline) != VK_SUCCESS) {
            return false;
        }
        pipelines.push_back(pipeline);
    }
    VkDescriptorPoolSize poolSize{VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, static_cast<uint32_t>(buffers.size())};
    VkDescriptorPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO};
    poolInfo.maxSets = 1;
    poolInfo.poolSizeCount = 1;
    poolInfo.pPoolSizes = &poolSize;
    VkDescriptorPool pool;
    vkCreateDescriptorPool(vk.device, &poolInfo, nullptr, &pool);
    VkDescriptorSetAllocateInfo setInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
    setInfo.descriptorPool = pool;
    setInfo.descriptorSetCount = 1;
    setInfo.pSetLayouts = &setLayout;
    VkDescriptorSet set;
    vkAllocateDescriptorSets(vk.device, &setInfo, &set);
    std::vector<VkDescriptorBufferInfo> bufferInfos(buffers.size());
    std::vector<VkWriteDescriptorSet> writes(buffers.size());
    for (uint32_t i = 0; i < buffers.size(); ++i) {
        bufferInfos[i] = {buffers[i].buffer, 0, VK_WHOLE_SIZE};
        writes[i] = {VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, set, i, 0, 1, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, nullptr,
                     &bufferInfos[i], nullptr};
    }
    vkUpdateDescriptorSets(vk.device, static_cast<uint32_t>(writes.size()), writes.data(), 0, nullptr);
    VkCommandPoolCreateInfo commandPoolInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
    commandPoolInfo.queueFamilyIndex = vk.family;
    VkCommandPool commandPool;
    vkCreateCommandPool(vk.device, &commandPoolInfo, nullptr, &commandPool);
    VkCommandBufferAllocateInfo commandInfo{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
    commandInfo.commandPool = commandPool;
    commandInfo.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY;
    commandInfo.commandBufferCount = 1;
    VkCommandBuffer command;
    vkAllocateCommandBuffers(vk.device, &commandInfo, &command);
    VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
    vkBeginCommandBuffer(command, &begin);
    vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipelineLayout, 0, 1, &set, 0, nullptr);
    if (constants != nullptr) {
        vkCmdPushConstants(command, pipelineLayout, VK_SHADER_STAGE_COMPUTE_BIT, 0, kGridConstantsBytes, constants);
    }
    for (size_t i = 0; i < parts.size(); ++i) {
        const VVGridPart &part = parts[i];
        vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipelines[i]);
        vkCmdDispatchBase(command, part.base[0], part.base[1], part.base[2], part.groups[0], part.groups[1], part.groups[2]);
    }
    VkMemoryBarrier barrier{VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_SHADER_WRITE_BIT, VK_ACCESS_HOST_READ_BIT};
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0, nullptr, 0,
                         nullptr);
    vkEndCommandBuffer(command);
    VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
    submit.commandBufferCount = 1;
    submit.pCommandBuffers = &command;
    const bool ok = vkQueueSubmit(vk.queue, 1, &submit, VK_NULL_HANDLE) == VK_SUCCESS && vkQueueWaitIdle(vk.queue) == VK_SUCCESS;
    vkDestroyCommandPool(vk.device, commandPool, nullptr);
    vkDestroyDescriptorPool(vk.device, pool, nullptr);
    for (VkPipeline pipeline : pipelines) {
        vkDestroyPipeline(vk.device, pipeline, nullptr);
    }
    vkDestroyPipelineLayout(vk.device, pipelineLayout, nullptr);
    vkDestroyDescriptorSetLayout(vk.device, setLayout, nullptr);
    vkDestroyShaderModule(vk.device, module, nullptr);
    return ok;
}

// 나누어떨어지는 격자 하나. SpecId 3~5는 기본값(0)과 같은 뜻인 실제 크기다.
bool dispatch(Vulkan &vk, const std::vector<uint32_t> &spirv, std::vector<Buffer> &buffers, uint32_t localX, uint32_t localY,
              uint32_t threadgroupWords, uint32_t groupsX, uint32_t groupsY)
{
    const VVGridPart whole = {{0, 0, 0}, {groupsX, groupsY, 1}, {localX, localY, 1}};
    const uint32_t zero[3] = {0, 0, 0};
    const uint32_t constants[8] = {};
    return dispatchParts(vk, spirv, buffers, threadgroupWords, {whole}, zero, constants);
}

bool nearlyEqual(float a, float b, float tolerance)
{
    return std::fabs(a - b) <= tolerance * std::max(1.0f, std::fabs(b));
}

void runAddArrays(Vulkan &vk, const std::vector<uint32_t> &spirv, const std::string &label, uint32_t count, uint32_t local)
{
    Random random{count};
    std::vector<float> a(count), b(count);
    for (uint32_t i = 0; i < count; ++i) {
        a[i] = random.unit();
        b[i] = random.unit();
    }
    std::vector<Buffer> buffers = {makeBuffer(vk, a.data(), count * 4), makeBuffer(vk, b.data(), count * 4),
                                   makeBuffer(vk, nullptr, count * 4), makeBuffer(vk, &count, 4)};
    const uint32_t groups = (count + local - 1) / local;
    const bool ran = dispatch(vk, spirv, buffers, local, 1, 1, groups, 1);
    const float *out = static_cast<const float *>(buffers[2].mapped);
    uint32_t bad = 0;
    for (uint32_t i = 0; i < count; ++i) {
        bad += out[i] == a[i] + b[i] ? 0 : 1;  // 덧셈 하나는 CPU와 비트 단위로 같아야 한다
    }
    check(ran && bad == 0, label + " add_arrays count=" + std::to_string(count) + " local=" + std::to_string(local) +
                               " mismatches=" + std::to_string(bad));
    for (Buffer &buffer : buffers) {
        freeBuffer(vk, buffer);
    }
}

void runMatmul(Vulkan &vk, const std::vector<uint32_t> &spirv, const std::string &label, uint32_t rows, uint32_t inner,
               uint32_t columns)
{
    Random random{rows * 131u + inner * 7u + columns};
    std::vector<float> a(rows * inner), b(inner * columns), expect(rows * columns);
    for (float &v : a) {
        v = random.unit();
    }
    for (float &v : b) {
        v = random.unit();
    }
    for (uint32_t r = 0; r < rows; ++r) {
        for (uint32_t c = 0; c < columns; ++c) {
            float sum = 0;
            for (uint32_t k = 0; k < inner; ++k) {
                sum += a[r * inner + k] * b[k * columns + c];
            }
            expect[r * columns + c] = sum;
        }
    }
    const uint32_t shape[3] = {rows, inner, columns};
    std::vector<Buffer> buffers = {makeBuffer(vk, a.data(), a.size() * 4), makeBuffer(vk, b.data(), b.size() * 4),
                                   makeBuffer(vk, nullptr, expect.size() * 4), makeBuffer(vk, shape, sizeof shape)};
    constexpr uint32_t kTile = 8;
    const bool ran = dispatch(vk, spirv, buffers, kTile, kTile, 1, (columns + kTile - 1) / kTile, (rows + kTile - 1) / kTile);
    const float *c = static_cast<const float *>(buffers[2].mapped);
    uint32_t bad = 0;
    for (uint32_t i = 0; i < expect.size(); ++i) {
        bad += nearlyEqual(c[i], expect[i], 1e-4f) ? 0 : 1;  // fast-math 커널이라 합 순서가 달라질 수 있음
    }
    check(ran && bad == 0, label + " matmul " + std::to_string(rows) + "x" + std::to_string(inner) + "x" + std::to_string(columns) +
                               " mismatches=" + std::to_string(bad));
    for (Buffer &buffer : buffers) {
        freeBuffer(vk, buffer);
    }
}

void runPrefixSum(Vulkan &vk, const std::vector<uint32_t> &spirv, const std::string &label, uint32_t count, uint32_t local)
{
    Random random{count + local};
    std::vector<uint32_t> input(count), expect(count);
    for (uint32_t i = 0; i < count; ++i) {
        input[i] = random.next() % 1000;
    }
    for (uint32_t i = 0; i < count; ++i) {  // 그룹마다 포함 누적합
        expect[i] = input[i] + (i % local != 0 ? expect[i - 1] : 0);
    }
    std::vector<Buffer> buffers = {makeBuffer(vk, input.data(), count * 4), makeBuffer(vk, nullptr, count * 4),
                                   makeBuffer(vk, &count, 4)};
    const bool ran = dispatch(vk, spirv, buffers, local, 1, local, (count + local - 1) / local, 1);
    const uint32_t *out = static_cast<const uint32_t *>(buffers[1].mapped);
    uint32_t bad = 0;
    for (uint32_t i = 0; i < count; ++i) {
        bad += out[i] == expect[i] ? 0 : 1;
    }
    check(ran && bad == 0, label + " prefix_sum count=" + std::to_string(count) + " local=" + std::to_string(local) +
                               " mismatches=" + std::to_string(bad));
    for (Buffer &buffer : buffers) {
        freeBuffer(vk, buffer);
    }
}

void runReduceSum(Vulkan &vk, const std::vector<uint32_t> &spirv, const std::string &label, uint32_t count, uint32_t local)
{
    Random random{count * 3u + local};
    std::vector<float> input(count);
    for (float &v : input) {
        v = random.unit();
    }
    const uint32_t groups = (count + local - 1) / local;
    std::vector<float> expect(groups, 0.0f);
    for (uint32_t i = 0; i < count; ++i) {
        expect[i / local] += input[i];
    }
    std::vector<Buffer> buffers = {makeBuffer(vk, input.data(), count * 4), makeBuffer(vk, nullptr, groups * 4),
                                   makeBuffer(vk, &count, 4)};
    const bool ran = dispatch(vk, spirv, buffers, local, 1, local, groups, 1);
    const float *out = static_cast<const float *>(buffers[1].mapped);
    uint32_t bad = 0;
    for (uint32_t g = 0; g < groups; ++g) {
        bad += nearlyEqual(out[g], expect[g], 1e-4f) ? 0 : 1;  // 트리 합과 순차 합의 반올림 차이
    }
    check(ran && bad == 0, label + " reduce_sum count=" + std::to_string(count) + " local=" + std::to_string(local) +
                               " mismatches=" + std::to_string(bad));
    for (Buffer &buffer : buffers) {
        freeBuffer(vk, buffer);
    }
}

// 구조화 제어 흐름 시험 커널(WI-16.002, tests/fixtures/control.metal): 입력 256개, 출력 512개(0으로 시작)를 CPU 기준값과
// 비트 단위로 비교한다. threadgroup 64개 × 4.
void runControl(Vulkan &vk, const std::string &dir)
{
    int32_t input[kControlInputCount];
    controlInput(input, 20261206u);
    // macOS 13 컴파일러가 만든 switch 커널(a13_, i4·i3 선택 값, WI-28.009)도 같은 기준값과 비교한다.
    struct Run {
        int kernel;
        std::string name;
    };
    std::vector<Run> runs;
    for (int k = 0; k < kControlKernelCount; ++k) {
        runs.push_back({k, kControlKernelNames[k]});
    }
    runs.push_back({2, std::string("a13_") + kControlKernelNames[2]});
    runs.push_back({3, std::string("a13_") + kControlKernelNames[3]});
    for (const Run &run : runs) {
        const int k = run.kernel;
        const std::string &name = run.name;
        const std::vector<uint32_t> spirv = readSpirv(dir + "/" + name + ".spv");
        if (spirv.empty()) {
            check(false, name + ": missing " + name + ".spv");
            continue;
        }
        std::vector<int32_t> expect(kControlOutputCount, 0);
        controlReference(k, input, expect.data());
        const std::vector<int32_t> zero(kControlOutputCount, 0);
        std::vector<Buffer> buffers = {makeBuffer(vk, input, sizeof(input)), makeBuffer(vk, zero.data(), zero.size() * 4)};
        constexpr uint32_t kLocal = 64;
        const bool ran = dispatch(vk, spirv, buffers, kLocal, 1, 1, kControlInputCount / kLocal, 1);
        const int32_t *out = static_cast<const int32_t *>(buffers[1].mapped);
        uint32_t bad = 0;
        for (int i = 0; i < kControlOutputCount; ++i) {
            bad += out[i] == expect[i] ? 0 : 1;
        }
        check(ran && bad == 0, name + " mismatches=" + std::to_string(bad));
        for (Buffer &buffer : buffers) {
            freeBuffer(vk, buffer);
        }
    }
}

// 함수 호출 인라인(WI-17.001, tests/fixtures/call.metal)·지역 변수(WI-17.002, local.metal) 버퍼 커널: call_reference.h·
// local_reference.h의 기준값과 비트 단위로 비교한다. 입력은 둘 다 callInput.
void runCall(Vulkan &vk, const std::string &dir)
{
    int32_t input[kCallCount];
    callInput(input, 20261209u);
    const struct {
        const char *name;
        void (*reference)(const int32_t *, int32_t *);
    } cases[] = {{"call_value", callValue},         {"call_pointer", callPointer},  {"local_reference", localReference},
                 {"local_array", localArray},       {"local_struct", localStruct},
                 // 원자 연산(WI-27.002, atomic.metal): 출력은 0으로 시작하고 결과는 실행 순서와 관계없다
                 {"atomic_add_sub", atomicAddSub},  {"atomic_min_max", atomicMinMax}, {"atomic_exchange_cas", atomicExchangeCas},
                 {"atomic_counter", atomicCounter}, {"atomic_threadgroup", atomicThreadgroup},
                 {"atomic_float_add", atomicFloatAdd},
                 // SIMD 그룹·quad(WI-27.003, simd.metal): subgroup 크기 32로 실행
                 {"simd_builtin", simdBuiltin},     {"simd_reduce", simdReduce},       {"simd_bits", simdBits},
                 {"simd_scan", simdScan},           {"simd_move", simdMove},           {"simd_broadcast_fill", simdBroadcastFill},
                 {"simd_vote", simdVote},           {"simd_quad", simdQuad},           {"simd_barrier", simdBarrier},
                 // 8·16비트 쓰기(WI-27.008, narrow.metal)
                 {"narrow_bytes", narrowBytes},     {"narrow_shorts", narrowShorts},   {"narrow_vectors", narrowVectors},
                 {"narrow_local", narrowLocal},     {"narrow_threadgroup", narrowThreadgroup}};
    for (const auto &c : cases) {
        const std::vector<uint32_t> spirv = readSpirv(dir + "/" + c.name + ".spv");
        if (spirv.empty()) {
            check(false, std::string(c.name) + ": missing .spv");
            continue;
        }
        std::vector<int32_t> expect(2 * kCallCount, 0);
        c.reference(input, expect.data());
        const std::vector<int32_t> zero(2 * kCallCount, 0);
        std::vector<Buffer> buffers = {makeBuffer(vk, input, sizeof input), makeBuffer(vk, zero.data(), zero.size() * 4)};
        vk.requiredSubgroupSize = std::string(c.name).rfind("simd_", 0) == 0 ? static_cast<uint32_t>(kSimdWidth) : 0;
        const bool ran = dispatch(vk, spirv, buffers, kCallThreadgroup, 1, 1, kCallCount / kCallThreadgroup, 1);
        vk.requiredSubgroupSize = 0;
        const int32_t *out = static_cast<const int32_t *>(buffers[1].mapped);
        uint32_t bad = 0;
        for (size_t i = 0; i < expect.size(); ++i) {
            bad += out[i] == expect[i] ? 0 : 1;
        }
        check(ran && bad == 0, std::string(c.name) + " mismatches=" + std::to_string(bad));
        for (Buffer &buffer : buffers) {
            freeBuffer(vk, buffer);
        }
    }
}

// gap_pack_grid: unpack_unorm4x8(실수 허용 오차 1e-6)와 pack_snorm4x8(바이트마다 ±1), threadgroups_per_grid.
void runGapPack(Vulkan &vk, const std::string &dir)
{
    const std::vector<uint32_t> spirv = readSpirv(dir + "/gap_pack_grid.spv");
    if (spirv.empty()) {
        check(false, "gap_pack_grid: missing .spv");
        return;
    }
    uint32_t input[kGapCount];
    gapPackInput(input, 20261208u);
    std::vector<float> unpacked(4 * kGapCount);
    std::vector<uint32_t> packed(kGapCount);
    gapPackGrid(input, kGapCount / kGapThreadgroup, unpacked.data(), packed.data());
    const std::vector<uint32_t> zero(4 * kGapCount, 0);
    std::vector<Buffer> buffers = {makeBuffer(vk, input, sizeof input), makeBuffer(vk, zero.data(), zero.size() * 4),
                                   makeBuffer(vk, zero.data(), kGapCount * 4)};
    const bool ran = dispatch(vk, spirv, buffers, kGapThreadgroup, 1, 1, kGapCount / kGapThreadgroup, 1);
    const float *gotUnpacked = static_cast<const float *>(buffers[1].mapped);
    const uint32_t *gotPacked = static_cast<const uint32_t *>(buffers[2].mapped);
    uint32_t bad = 0;
    for (uint32_t i = 0; i < 4 * kGapCount; ++i) {
        bad += std::fabs(gotUnpacked[i] - unpacked[i]) <= 1e-6f ? 0 : 1;
    }
    for (uint32_t i = 0; i < kGapCount; ++i) {
        for (int c = 0; c < 4; ++c) {
            const int got = static_cast<int8_t>((gotPacked[i] >> (8 * c)) & 0xFFu);
            const int want = static_cast<int8_t>((packed[i] >> (8 * c)) & 0xFFu);
            bad += std::abs(got - want) <= 1 ? 0 : 1;
        }
    }
    check(ran && bad == 0, "gap_pack_grid mismatches=" + std::to_string(bad));
    for (Buffer &buffer : buffers) {
        freeBuffer(vk, buffer);
    }
}

// 작은 빈틈 버퍼 커널(WI-16.003, tests/fixtures/gap.metal): 정수 수학, bool 변환, thread_index_in_threadgroup(uint·ushort).
// 출력을 gap_reference.h의 기준값과 비트 단위로 비교한다. threadgroup 64개 × 4.
void runGap(Vulkan &vk, const std::string &dir)
{
    int32_t ints[kGapCount];
    float floats[kGapCount];
    gapInput(ints, floats, 20261207u);
    struct Case {
        const char *name;
        std::vector<std::vector<uint8_t>> inputs;
        size_t outputWords;
        std::vector<uint32_t> expect;
    };
    std::vector<Case> cases;
    {
        std::vector<uint32_t> expect(4 * kGapCount);
        gapIntegerMath(ints, reinterpret_cast<int32_t *>(expect.data()));
        cases.push_back({"gap_integer_math", {std::vector<uint8_t>(reinterpret_cast<uint8_t *>(ints), reinterpret_cast<uint8_t *>(ints + kGapCount))},
                         expect.size(), expect});
    }
    {
        std::vector<uint32_t> expect(kGapCount);
        gapBoolConvert(floats, ints, reinterpret_cast<int32_t *>(expect.data()));
        cases.push_back({"gap_bool_convert",
                         {std::vector<uint8_t>(reinterpret_cast<uint8_t *>(floats), reinterpret_cast<uint8_t *>(floats + kGapCount)),
                          std::vector<uint8_t>(reinterpret_cast<uint8_t *>(ints), reinterpret_cast<uint8_t *>(ints + kGapCount))},
                         expect.size(), expect});
    }
    for (const char *name : {"gap_thread_index", "gap_thread_index_short"}) {
        std::vector<uint32_t> expect(kGapCount);
        gapThreadIndex(expect.data());
        cases.push_back({name, {}, expect.size(), expect});
    }
    runGapPack(vk, dir);
    for (const Case &c : cases) {
        const std::vector<uint32_t> spirv = readSpirv(dir + "/" + c.name + ".spv");
        if (spirv.empty()) {
            check(false, std::string(c.name) + ": missing .spv");
            continue;
        }
        std::vector<Buffer> buffers;
        for (const std::vector<uint8_t> &input : c.inputs) {
            buffers.push_back(makeBuffer(vk, input.data(), input.size()));
        }
        const std::vector<uint32_t> zero(c.outputWords, 0);
        buffers.push_back(makeBuffer(vk, zero.data(), zero.size() * 4));
        const bool ran = dispatch(vk, spirv, buffers, kGapThreadgroup, 1, 1, kGapCount / kGapThreadgroup, 1);
        const uint32_t *out = static_cast<const uint32_t *>(buffers.back().mapped);
        uint32_t bad = 0;
        for (size_t i = 0; i < c.outputWords; ++i) {
            bad += out[i] == c.expect[i] ? 0 : 1;
        }
        check(ran && bad == 0, std::string(c.name) + " mismatches=" + std::to_string(bad));
        for (Buffer &buffer : buffers) {
            freeBuffer(vk, buffer);
        }
    }
}

// 격자 내장 인자(WI-29.010, tests/fixtures/grid.metal): 나누어떨어지지 않는 격자를 조각으로 실행하고 스레드마다 비교한다.
void runGrid(Vulkan &vk, const std::string &dir)
{
    const std::vector<uint32_t> spirv = readSpirv(dir + "/grid_values.spv"), narrow = readSpirv(dir + "/grid_narrow.spv");
    if (spirv.empty() || narrow.empty()) {
        check(false, "grid: missing .spv");
        return;
    }
    for (const auto &test : kGridCases) {
        const uint32_t *grid = test[0], *nominal = test[1];
        const uint32_t threads = grid[0] * grid[1] * grid[2];
        VVGridPart split[kVVGridMaxParts];
        const uint32_t count = VVSplitGrid(grid, nominal, split);
        const std::vector<VVGridPart> parts(split, split + count);
        uint32_t constants[8] = {grid[0], grid[1], grid[2], 0, 0, 0, 0, 0};
        for (int axis = 0; axis < 3; ++axis) {
            constants[4 + axis] = (grid[axis] + nominal[axis] - 1) / nominal[axis];
        }
        const std::vector<uint32_t> zero(static_cast<size_t>(threads) * kGridWords, 0);
        std::vector<Buffer> buffers = {makeBuffer(vk, zero.data(), zero.size() * 4), makeBuffer(vk, grid, 8)};
        const bool uniform = count == 1 && std::memcmp(split[0].size, nominal, sizeof split[0].size) == 0;
        const std::string label = std::to_string(grid[0]) + "x" + std::to_string(grid[1]) + "x" + std::to_string(grid[2]) +
                                  " parts=" + std::to_string(count);
        // 나누어떨어지면 push constant 0(간접 dispatch와 같은 조건)도 같은 값이어야 한다
        for (const bool known : {true, false}) {
            if (!known && !uniform) {
                continue;
            }
            std::memset(buffers[0].mapped, 0, zero.size() * 4);
            const uint32_t unknown[8] = {};
            const bool ran = dispatchParts(vk, spirv, buffers, 1, parts, nominal, known ? constants : unknown);
            const uint32_t *out = static_cast<const uint32_t *>(buffers[0].mapped);
            uint32_t bad = 0;
            for (uint32_t t = 0; t < threads; ++t) {
                uint32_t want[kGridWords];
                gridExpected(grid, nominal, t % grid[0], t / grid[0] % grid[1], t / grid[0] / grid[1], want);
                bad += std::memcmp(out + t * kGridWords, want, sizeof want) == 0 ? 0 : 1;
            }
            check(ran && bad == 0, "grid_values " + label + (known ? "" : " unknown") + " mismatches=" + std::to_string(bad));
        }
        for (Buffer &buffer : buffers) {
            freeBuffer(vk, buffer);
        }
    }
    const uint32_t grid[3] = {100, 1, 1}, nominal[3] = {16, 1, 1}, constants[8] = {100, 1, 1, 0, 7, 1, 1, 0};
    VVGridPart split[kVVGridMaxParts];
    const uint32_t count = VVSplitGrid(grid, nominal, split);
    std::vector<Buffer> buffers = {makeBuffer(vk, nullptr, grid[0] * 4)};
    const bool ran = dispatchParts(vk, narrow, buffers, 1, std::vector<VVGridPart>(split, split + count), nominal, constants);
    uint32_t bad = 0;
    for (uint32_t x = 0; x < grid[0]; ++x) {
        bad += static_cast<const uint32_t *>(buffers[0].mapped)[x] == gridNarrowExpected(grid[0], nominal[0], x) ? 0 : 1;
    }
    check(ran && bad == 0, "grid_narrow mismatches=" + std::to_string(bad));
    freeBuffer(vk, buffers[0]);
}

// 포인터 추적 등(WI-29.010b, tests/fixtures/pointer.metal): 정수 커널은 비트 단위로, 실수 커널은 허용 오차로 비교한다.
void runPointer(Vulkan &vk, const std::string &dir)
{
    constexpr uint32_t kLocal = 16;
    const auto execute = [&](const std::string &name, uint32_t seed, std::vector<uint32_t> &in, std::vector<uint32_t> &out) {
        const std::vector<uint32_t> spirv = readSpirv(dir + "/pointer_" + name + ".spv");
        if (spirv.empty()) {
            return false;
        }
        in.resize(kPointerInputs);
        pointerInput(in.data(), seed);
        out.assign(kPointerThreads * kPointerWords, 0xCDCDCDCDu);
        std::vector<Buffer> buffers = {makeBuffer(vk, in.data(), in.size() * 4), makeBuffer(vk, out.data(), out.size() * 4)};
        const bool ran = dispatch(vk, spirv, buffers, kLocal, 1, 1, kPointerThreads / kLocal, 1);
        std::memcpy(out.data(), buffers[1].mapped, out.size() * 4);
        for (Buffer &buffer : buffers) {
            freeBuffer(vk, buffer);
        }
        return ran;
    };
    std::vector<uint32_t> in, out;
    for (const uint32_t seed : {1u, 2026u, 99991u}) {
        for (const auto &kernel : kPointerKernels) {
            const bool ran = execute(kernel.name, seed, in, out);
            uint32_t bad = 0;
            for (uint32_t i = 0; ran && i < kPointerThreads; ++i) {
                uint32_t want[kPointerWords];
                kernel.expected(in.data(), i, want);
                bad += std::memcmp(out.data() + i * kPointerWords, want, sizeof want) == 0 ? 0 : 1;
            }
            check(ran && bad == 0, std::string(kernel.name) + " seed=" + std::to_string(seed) + " mismatches=" + std::to_string(bad));
        }
        const bool ran = execute("float_functions", seed, in, out);
        uint32_t bad = 0;
        for (uint32_t i = 0; ran && i < kPointerThreads; ++i) {
            float want[kPointerWords], got[kPointerWords];
            pointerFloatFunctions(in.data(), i, want);
            std::memcpy(got, out.data() + i * kPointerWords, sizeof got);
            for (uint32_t k = 0; k < kPointerWords; ++k) {
                bad += (k == 3 && !pointerFloatComparable(in.data(), i)) || std::fabs(got[k] - want[k]) <= kPointerFloatTolerance * std::max(1.0f, std::fabs(want[k])) ? 0 : 1;
            }
        }
        check(ran && bad == 0, "float_functions seed=" + std::to_string(seed) + " mismatches=" + std::to_string(bad));
    }
    const std::vector<uint32_t> linked = readSpirv(dir + "/linked_kernel.spv");
    const uint32_t scale = 5;
    std::vector<Buffer> buffers = {makeBuffer(vk, in.data(), in.size() * 4), makeBuffer(vk, nullptr, kPointerThreads * 4), makeBuffer(vk, &scale, 4)};
    const bool ran = !linked.empty() && dispatch(vk, linked, buffers, kLocal, 1, 1, kPointerThreads / kLocal, 1);
    uint32_t bad = 0;
    for (uint32_t i = 0; i < kPointerThreads; ++i) {
        bad += static_cast<const uint32_t *>(buffers[1].mapped)[i] == linkedExpected(in[i], scale, i) ? 0 : 1;
    }
    check(ran && bad == 0, "linked_kernel mismatches=" + std::to_string(bad));
    for (Buffer &buffer : buffers) {
        freeBuffer(vk, buffer);
    }
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 2) {
        std::fprintf(stderr, "usage: kernel-run <spv directory>\n");
        return 2;
    }
    Vulkan vk;
    if (!vk.init()) {
        std::fprintf(stderr, "no Vulkan 1.2 GPU with a compute queue\n");
        return 2;
    }
    std::printf("device: %s\n", vk.name.c_str());
    const std::string dir = argv[1];
    for (const char *path : {"source", "metallib"}) {
        auto load = [&](const char *kernel) { return readSpirv(dir + "/kernel_" + kernel + "_" + path + ".spv"); };
        const std::string label = path;
        const std::vector<uint32_t> add = load("add_arrays"), mat = load("matmul"), scan = load("prefix_sum"),
                                    reduce = load("reduce_sum");
        if (add.empty() || mat.empty() || scan.empty() || reduce.empty()) {
            std::fprintf(stderr, "missing kernel_*_%s.spv in %s\n", path, dir.c_str());
            return 2;
        }
        runAddArrays(vk, add, label, 1000, 64);
        runAddArrays(vk, add, label, 4096, 256);
        runMatmul(vk, mat, label, 17, 23, 31);
        runMatmul(vk, mat, label, 64, 64, 64);
        runPrefixSum(vk, scan, label, 1000, 64);
        runPrefixSum(vk, scan, label, 256, 256);
        runReduceSum(vk, reduce, label, 1000, 64);
        runReduceSum(vk, reduce, label, 4096, 128);
    }
    runControl(vk, dir);
    runGap(vk, dir);
    runGrid(vk, dir);
    runPointer(vk, dir);
    runCall(vk, dir);
    std::printf("checks=%d failures=%d\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
