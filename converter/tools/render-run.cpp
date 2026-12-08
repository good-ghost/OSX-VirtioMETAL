// 변환한 정점·조각·계산 셰이더를 리눅스 호스트의 Vulkan 장치에서 화면 밖에 그려 기준 픽셀과 비교한다
// (WI-15.004, 텍스처·샘플러·수학·미분·discard는 WI-15.005).
//
// 왜: spirv-val은 형식만 검증한다. 호스트의 RADV는 VM의 Venus가 실제로 명령을 넘기는 드라이버라, 여기서 그림이 맞으면
// 단계 입출력 대응(METAL-DESIGN §5.5)의 의미가 맞다는 강한 근거가 된다. 번들의 렌더 파이프라인(WI-15.006)을 대신하지는 않는다.
// 파이프라인은 번들이 쓸 방식과 같게 만든다:
//   - 버퍼: 정점 단계 set 0, 조각 단계 set 1의 binding n(storage buffer). 텍스처 n은 binding 32+n, 샘플러 n은
//     160+n, 셰이더 안 상수 샘플러 k는 176+k(METAL-DESIGN §5.6). 계산 단계는 set 0
//   - 뷰포트: 높이를 음수로(y = 높이, height = -높이) 두어 Metal의 정규화 좌표(y 위쪽이 +1)를 그대로 쓴다
//   - 앞면 감기: Metal의 frontFacingWinding을 그대로 옮긴다(음수 높이 뷰포트에서 감기 방향이 Metal과 같아짐)
//
// 사용: render-run <spv 폴더>   (converter/build.sh가 만든 build/converter/spv/render_*.spv)
// 종료 코드: 0 = 모든 비교 통과, 1 = 불일치, 2 = Vulkan 장치 없음·파일 없음.
#include <vulkan/vulkan.h>

#include <array>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <functional>
#include <optional>
#include <string>
#include <vector>

namespace {

constexpr uint32_t kSize = 64;
constexpr VkFormat kColorFormat = VK_FORMAT_R8G8B8A8_UNORM;
// 정규화 실수 → 8비트 변환은 가장 가까운 값으로 반올림하고 구현마다 1 차이가 날 수 있다. 보간은 2까지 허용한다.
constexpr int kTolerance = 2;
// 삼각형 경계에서 이 거리(픽셀)보다 가까운 픽셀은 판정하지 않는다(덮음 규칙·정밀도 차이)
constexpr float kEdgeMargin = 0.75f;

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
        app.apiVersion = VK_API_VERSION_1_3;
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
            if (properties.deviceType == VK_PHYSICAL_DEVICE_TYPE_CPU || properties.apiVersion < VK_API_VERSION_1_3) {
                continue;  // VM의 Venus와 같게 GPU만 쓴다
            }
            uint32_t families = 0;
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &families, nullptr);
            std::vector<VkQueueFamilyProperties> list(families);
            vkGetPhysicalDeviceQueueFamilyProperties(candidate, &families, list.data());
            for (uint32_t f = 0; f < families && physical == VK_NULL_HANDLE; ++f) {
                if ((list[f].queueFlags & VK_QUEUE_GRAPHICS_BIT) != 0) {
                    physical = candidate;
                    family = f;
                    name = properties.deviceName;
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
        // 변환 결과가 쓰는 기능(METAL-DESIGN §5.6): half·8/16비트 정수, discard(demote), 형식 없는 storage image
        VkPhysicalDeviceVulkan13Features features13{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
        features13.dynamicRendering = VK_TRUE;
        features13.shaderDemoteToHelperInvocation = VK_TRUE;
        VkPhysicalDeviceVulkan12Features features12{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES, &features13};
        features12.shaderFloat16 = VK_TRUE;
        features12.shaderInt8 = VK_TRUE;
        VkPhysicalDeviceFeatures2 features{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, &features12};
        features.features.shaderInt64 = VK_TRUE;  // 변환 결과는 getelementptr 첨자 때문에 Int64를 쓴다
        features.features.shaderInt16 = VK_TRUE;
        features.features.shaderStorageImageReadWithoutFormat = VK_TRUE;
        features.features.shaderStorageImageWriteWithoutFormat = VK_TRUE;
        VkDeviceCreateInfo deviceInfo{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, &features};
        deviceInfo.queueCreateInfoCount = 1;
        deviceInfo.pQueueCreateInfos = &queueInfo;
        if (vkCreateDevice(physical, &deviceInfo, nullptr, &device) != VK_SUCCESS) {
            return false;
        }
        vkGetDeviceQueue(device, family, 0, &queue);
        return true;
    }

    uint32_t memoryType(uint32_t allowed, VkMemoryPropertyFlags wanted) const
    {
        for (uint32_t type = 0; type < memory.memoryTypeCount; ++type) {
            if ((allowed & (1u << type)) != 0 && (memory.memoryTypes[type].propertyFlags & wanted) == wanted) {
                return type;
            }
        }
        return UINT32_MAX;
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

Buffer makeBuffer(Vulkan &vk, const void *data, VkDeviceSize size, VkBufferUsageFlags usage)
{
    Buffer b;
    VkBufferCreateInfo info{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    info.size = size;
    info.usage = usage;
    vkCreateBuffer(vk.device, &info, nullptr, &b.buffer);
    VkMemoryRequirements requirements;
    vkGetBufferMemoryRequirements(vk.device, b.buffer, &requirements);
    VkMemoryAllocateInfo allocate{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    allocate.allocationSize = requirements.size;
    allocate.memoryTypeIndex =
        vk.memoryType(requirements.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    vkAllocateMemory(vk.device, &allocate, nullptr, &b.memory);
    vkBindBufferMemory(vk.device, b.buffer, b.memory, 0);
    vkMapMemory(vk.device, b.memory, 0, VK_WHOLE_SIZE, 0, &b.mapped);
    if (data != nullptr) {
        std::memcpy(b.mapped, data, size);
    } else {
        std::memset(b.mapped, 0, size);
    }
    return b;
}

void freeBuffer(Vulkan &vk, Buffer &b)
{
    vkUnmapMemory(vk.device, b.memory);
    vkDestroyBuffer(vk.device, b.buffer, nullptr);
    vkFreeMemory(vk.device, b.memory, nullptr);
}

struct Image {
    VkImage image = VK_NULL_HANDLE;
    VkDeviceMemory memory = VK_NULL_HANDLE;
    VkImageView view = VK_NULL_HANDLE;
};

Image makeImage(Vulkan &vk)
{
    Image img;
    VkImageCreateInfo info{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
    info.imageType = VK_IMAGE_TYPE_2D;
    info.format = kColorFormat;
    info.extent = {kSize, kSize, 1};
    info.mipLevels = 1;
    info.arrayLayers = 1;
    info.samples = VK_SAMPLE_COUNT_1_BIT;
    info.tiling = VK_IMAGE_TILING_OPTIMAL;
    info.usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    vkCreateImage(vk.device, &info, nullptr, &img.image);
    VkMemoryRequirements requirements;
    vkGetImageMemoryRequirements(vk.device, img.image, &requirements);
    VkMemoryAllocateInfo allocate{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    allocate.allocationSize = requirements.size;
    allocate.memoryTypeIndex = vk.memoryType(requirements.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    vkAllocateMemory(vk.device, &allocate, nullptr, &img.memory);
    vkBindImageMemory(vk.device, img.image, img.memory, 0);
    VkImageViewCreateInfo viewInfo{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
    viewInfo.image = img.image;
    viewInfo.viewType = VK_IMAGE_VIEW_TYPE_2D;
    viewInfo.format = kColorFormat;
    viewInfo.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1};
    vkCreateImageView(vk.device, &viewInfo, nullptr, &img.view);
    return img;
}

void freeImage(Vulkan &vk, Image &img)
{
    vkDestroyImageView(vk.device, img.view, nullptr);
    vkDestroyImage(vk.device, img.image, nullptr);
    vkFreeMemory(vk.device, img.memory, nullptr);
}

std::vector<uint32_t> readSpirv(const std::string &path)
{
    std::ifstream in(path, std::ios::binary);
    std::vector<char> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    std::vector<uint32_t> words(bytes.size() / 4);
    std::memcpy(words.data(), bytes.data(), words.size() * 4);
    return words;
}

// 텍스처 하나(1D 배열 또는 2D). storage면 storage image로, 아니면 sampled image로 묶는다. 레이아웃은 GENERAL.
struct TextureSpec {
    uint32_t set = 1;
    uint32_t binding = 32;
    VkFormat format = VK_FORMAT_R8G8B8A8_UNORM;
    uint32_t width = 1;
    uint32_t height = 1;
    uint32_t layers = 1;
    VkImageViewType viewType = VK_IMAGE_VIEW_TYPE_2D;
    std::vector<uint8_t> data;  // 위 줄부터, 층마다 이어서
    bool storage = false;
};

struct SamplerSpec {
    uint32_t set = 1;
    uint32_t binding = 160;
    VkFilter filter = VK_FILTER_NEAREST;
    VkSamplerAddressMode address = VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
};

// 장면 하나. 버퍼 목록의 순서가 그 단계 set의 binding 번호다.
struct Scene {
    std::string name;
    std::string vertexShader;
    std::string fragmentShader;
    std::vector<std::vector<uint8_t>> vertexBuffers;    // set 0
    std::vector<std::vector<uint8_t>> fragmentBuffers;  // set 1
    // [[stage_in]] 정점 속성: binding 0의 stride와 (location, format, offset)
    std::vector<uint8_t> vertexAttributeData;
    uint32_t vertexStride = 0;
    std::vector<VkVertexInputAttributeDescription> attributes;
    uint32_t vertexCount = 3;
    VkPrimitiveTopology topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST;  // 점 그리기(WI-16.003)
    uint32_t instanceCount = 1;
    uint32_t attachments = 1;
    VkFrontFace frontFace = VK_FRONT_FACE_CLOCKWISE;  // Metal 기본 MTLWindingClockwise
    std::vector<struct TextureSpec> textures;
    std::vector<struct SamplerSpec> samplers;
    // 계산 장면(computeShader가 있으면 정점·조각 대신): groups개 그룹(크기 1)을 실행하고 readbackTexture를 읽는다
    std::string computeShader;
    uint32_t groupsX = 0;
    uint32_t groupsY = 0;
    size_t readbackTexture = 0;
};

using Pixels = std::vector<std::array<uint8_t, 4>>;

std::vector<uint8_t> bytesOf(const void *data, size_t size)
{
    const auto *p = static_cast<const uint8_t *>(data);
    return std::vector<uint8_t>(p, p + size);
}

struct LayoutEntry {
    uint32_t binding;
    VkDescriptorType type;
};

// 장면의 버퍼·텍스처·샘플러를 set별 binding 목록으로 모은다(set 0·1).
std::array<std::vector<LayoutEntry>, 2> layoutEntries(const Scene &scene)
{
    std::array<std::vector<LayoutEntry>, 2> sets;
    const std::vector<std::vector<uint8_t>> *stageBuffers[2] = {&scene.vertexBuffers, &scene.fragmentBuffers};
    for (int s = 0; s < 2; ++s) {
        for (uint32_t i = 0; i < stageBuffers[s]->size(); ++i) {
            sets[s].push_back({i, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER});
        }
    }
    for (const TextureSpec &t : scene.textures) {
        sets[t.set].push_back({t.binding, t.storage ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE});
    }
    for (const SamplerSpec &s : scene.samplers) {
        sets[s.set].push_back({s.binding, VK_DESCRIPTOR_TYPE_SAMPLER});
    }
    return sets;
}

VkDescriptorSetLayout makeSetLayout(Vulkan &vk, const std::vector<LayoutEntry> &entries, VkShaderStageFlags stages)
{
    std::vector<VkDescriptorSetLayoutBinding> bindings;
    for (const LayoutEntry &e : entries) {
        bindings.push_back({e.binding, e.type, 1, stages, nullptr});
    }
    VkDescriptorSetLayoutCreateInfo info{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
    info.bindingCount = static_cast<uint32_t>(bindings.size());
    info.pBindings = bindings.data();
    VkDescriptorSetLayout layout;
    vkCreateDescriptorSetLayout(vk.device, &info, nullptr, &layout);
    return layout;
}

struct Texture {
    Image image;
    Buffer staging;
};

uint32_t bytesPerTexel(VkFormat format)
{
    return format == VK_FORMAT_R16G16B16A16_SFLOAT ? 8 : 4;
}

Texture makeTexture(Vulkan &vk, const TextureSpec &spec)
{
    Texture t;
    VkImageCreateInfo info{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
    // 3D 텍스처(WI-17.003)는 layers를 깊이로 쓴다(배열 층은 1).
    const bool volume = spec.viewType == VK_IMAGE_VIEW_TYPE_3D;
    info.imageType = spec.viewType == VK_IMAGE_VIEW_TYPE_1D_ARRAY ? VK_IMAGE_TYPE_1D : volume ? VK_IMAGE_TYPE_3D : VK_IMAGE_TYPE_2D;
    info.format = spec.format;
    info.extent = {spec.width, spec.height, volume ? spec.layers : 1};
    info.mipLevels = 1;
    info.arrayLayers = volume ? 1 : spec.layers;
    info.samples = VK_SAMPLE_COUNT_1_BIT;
    info.tiling = VK_IMAGE_TILING_OPTIMAL;
    info.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
                 (spec.storage ? VK_IMAGE_USAGE_STORAGE_BIT : VK_IMAGE_USAGE_SAMPLED_BIT);
    vkCreateImage(vk.device, &info, nullptr, &t.image.image);
    VkMemoryRequirements requirements;
    vkGetImageMemoryRequirements(vk.device, t.image.image, &requirements);
    VkMemoryAllocateInfo allocate{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    allocate.allocationSize = requirements.size;
    allocate.memoryTypeIndex = vk.memoryType(requirements.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    vkAllocateMemory(vk.device, &allocate, nullptr, &t.image.memory);
    vkBindImageMemory(vk.device, t.image.image, t.image.memory, 0);
    VkImageViewCreateInfo viewInfo{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
    viewInfo.image = t.image.image;
    viewInfo.viewType = spec.viewType;
    viewInfo.format = spec.format;
    viewInfo.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, volume ? 1 : spec.layers};
    vkCreateImageView(vk.device, &viewInfo, nullptr, &t.image.view);
    const size_t size = static_cast<size_t>(spec.width) * spec.height * spec.layers * bytesPerTexel(spec.format);
    t.staging = makeBuffer(vk, spec.data.empty() ? nullptr : spec.data.data(), size,
                           VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT);
    return t;
}

// 텍스처 내용을 올리고 GENERAL 레이아웃으로 둔다(번들도 모든 이미지를 GENERAL로 쓴다, METAL-DESIGN §10.4).
void recordUpload(VkCommandBuffer command, const TextureSpec &spec, const Texture &t)
{
    VkImageMemoryBarrier toTransfer{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, nullptr, 0, VK_ACCESS_TRANSFER_WRITE_BIT,
                                    VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_GENERAL, VK_QUEUE_FAMILY_IGNORED, VK_QUEUE_FAMILY_IGNORED,
                                    t.image.image, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, spec.viewType == VK_IMAGE_VIEW_TYPE_3D ? 1 : spec.layers}};
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr, 0, nullptr, 1,
                         &toTransfer);
    const bool volume = spec.viewType == VK_IMAGE_VIEW_TYPE_3D;
    const VkBufferImageCopy copy{0, 0, 0, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, volume ? 1 : spec.layers}, {0, 0, 0},
                                 {spec.width, spec.height, volume ? spec.layers : 1}};
    vkCmdCopyBufferToImage(command, t.staging.buffer, t.image.image, VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
    VkMemoryBarrier toShader{VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_TRANSFER_WRITE_BIT,
                             VK_ACCESS_SHADER_READ_BIT | VK_ACCESS_SHADER_WRITE_BIT};
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 1, &toShader, 0, nullptr, 0,
                         nullptr);
}

VkShaderModule loadModule(Vulkan &vk, const std::string &path)
{
    const std::vector<uint32_t> code = readSpirv(path);
    if (code.empty()) {
        std::printf("missing %s\n", path.c_str());
        return VK_NULL_HANDLE;
    }
    VkShaderModuleCreateInfo info{VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO};
    info.codeSize = code.size() * 4;
    info.pCode = code.data();
    VkShaderModule module = VK_NULL_HANDLE;
    vkCreateShaderModule(vk.device, &info, nullptr, &module);
    return module;
}

// 장면을 그리고(또는 계산을 실행하고) 첨부마다 픽셀(RGBA8, 위 줄부터)을 읽는다. 계산 장면은 readbackTexture를 읽는다.
// 실패하면 nullopt.
std::optional<std::vector<Pixels>> render(Vulkan &vk, const std::string &folder, const Scene &scene)
{
    const bool compute = !scene.computeShader.empty();
    std::vector<VkShaderModule> modules;
    if (compute) {
        modules.push_back(loadModule(vk, folder + "/" + scene.computeShader));
    } else {
        modules.push_back(loadModule(vk, folder + "/" + scene.vertexShader));
        modules.push_back(loadModule(vk, folder + "/" + scene.fragmentShader));
    }
    for (VkShaderModule module : modules) {
        if (module == VK_NULL_HANDLE) {
            return std::nullopt;
        }
    }
    const std::array<std::vector<LayoutEntry>, 2> entries = layoutEntries(scene);
    const VkShaderStageFlags stages[2] = {compute ? VK_SHADER_STAGE_COMPUTE_BIT : VK_SHADER_STAGE_VERTEX_BIT,
                                          VK_SHADER_STAGE_FRAGMENT_BIT};
    const VkDescriptorSetLayout setLayouts[2] = {makeSetLayout(vk, entries[0], stages[0]), makeSetLayout(vk, entries[1], stages[1])};
    VkPipelineLayoutCreateInfo layoutInfo{VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
    layoutInfo.setLayoutCount = 2;
    layoutInfo.pSetLayouts = setLayouts;
    VkPipelineLayout pipelineLayout;
    vkCreatePipelineLayout(vk.device, &layoutInfo, nullptr, &pipelineLayout);

    VkPipeline pipeline = VK_NULL_HANDLE;
    VkResult created = VK_SUCCESS;
    const VkViewport viewport{0.0f, static_cast<float>(kSize), static_cast<float>(kSize), -static_cast<float>(kSize), 0.0f, 1.0f};
    const VkRect2D scissor{{0, 0}, {kSize, kSize}};
    if (compute) {
        VkComputePipelineCreateInfo info{VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO};
        info.stage = {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_COMPUTE_BIT, modules[0], "main",
                      nullptr};
        info.layout = pipelineLayout;
        created = vkCreateComputePipelines(vk.device, VK_NULL_HANDLE, 1, &info, nullptr, &pipeline);
    } else {
        const VkPipelineShaderStageCreateInfo shaderStages[2] = {
            {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_VERTEX_BIT, modules[0], "main", nullptr},
            {VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, nullptr, 0, VK_SHADER_STAGE_FRAGMENT_BIT, modules[1], "main", nullptr},
        };
        const VkVertexInputBindingDescription binding{0, scene.vertexStride, VK_VERTEX_INPUT_RATE_VERTEX};
        VkPipelineVertexInputStateCreateInfo vertexInput{VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
        if (!scene.attributes.empty()) {
            vertexInput.vertexBindingDescriptionCount = 1;
            vertexInput.pVertexBindingDescriptions = &binding;
            vertexInput.vertexAttributeDescriptionCount = static_cast<uint32_t>(scene.attributes.size());
            vertexInput.pVertexAttributeDescriptions = scene.attributes.data();
        }
        VkPipelineInputAssemblyStateCreateInfo assembly{VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO};
        assembly.topology = scene.topology;
        // 음수 높이 뷰포트: Metal 정규화 좌표의 y +1(위)이 첨부의 첫 줄이 된다(Vulkan 1.1 핵심, VK_KHR_maintenance1)
        VkPipelineViewportStateCreateInfo viewportState{VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO};
        viewportState.viewportCount = 1;
        viewportState.pViewports = &viewport;
        viewportState.scissorCount = 1;
        viewportState.pScissors = &scissor;
        VkPipelineRasterizationStateCreateInfo raster{VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO};
        raster.polygonMode = VK_POLYGON_MODE_FILL;
        raster.cullMode = VK_CULL_MODE_NONE;
        raster.frontFace = scene.frontFace;
        raster.lineWidth = 1.0f;
        VkPipelineMultisampleStateCreateInfo multisample{VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO};
        multisample.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;
        std::vector<VkPipelineColorBlendAttachmentState> blends(scene.attachments);
        for (auto &blend : blends) {
            blend = {};
            blend.colorWriteMask =
                VK_COLOR_COMPONENT_R_BIT | VK_COLOR_COMPONENT_G_BIT | VK_COLOR_COMPONENT_B_BIT | VK_COLOR_COMPONENT_A_BIT;
        }
        VkPipelineColorBlendStateCreateInfo blend{VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO};
        blend.attachmentCount = scene.attachments;
        blend.pAttachments = blends.data();
        const std::vector<VkFormat> formats(scene.attachments, kColorFormat);
        VkPipelineRenderingCreateInfo rendering{VK_STRUCTURE_TYPE_PIPELINE_RENDERING_CREATE_INFO};
        rendering.colorAttachmentCount = scene.attachments;
        rendering.pColorAttachmentFormats = formats.data();
        VkGraphicsPipelineCreateInfo pipelineInfo{VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO, &rendering};
        pipelineInfo.stageCount = 2;
        pipelineInfo.pStages = shaderStages;
        pipelineInfo.pVertexInputState = &vertexInput;
        pipelineInfo.pInputAssemblyState = &assembly;
        pipelineInfo.pViewportState = &viewportState;
        pipelineInfo.pRasterizationState = &raster;
        pipelineInfo.pMultisampleState = &multisample;
        pipelineInfo.pColorBlendState = &blend;
        pipelineInfo.layout = pipelineLayout;
        created = vkCreateGraphicsPipelines(vk.device, VK_NULL_HANDLE, 1, &pipelineInfo, nullptr, &pipeline);
    }
    if (created != VK_SUCCESS) {
        std::printf("%s: pipeline creation %d\n", scene.name.c_str(), created);
        return std::nullopt;
    }

    // descriptor: 버퍼, 텍스처, 샘플러
    const VkDescriptorPoolSize poolSizes[] = {{VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 16},
                                              {VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, 16},
                                              {VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, 16},
                                              {VK_DESCRIPTOR_TYPE_SAMPLER, 16}};
    VkDescriptorPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO};
    poolInfo.maxSets = 2;
    poolInfo.poolSizeCount = 4;
    poolInfo.pPoolSizes = poolSizes;
    VkDescriptorPool pool;
    vkCreateDescriptorPool(vk.device, &poolInfo, nullptr, &pool);
    VkDescriptorSetAllocateInfo setInfo{VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO};
    setInfo.descriptorPool = pool;
    setInfo.descriptorSetCount = 2;
    setInfo.pSetLayouts = setLayouts;
    VkDescriptorSet sets[2];
    vkAllocateDescriptorSets(vk.device, &setInfo, sets);
    std::vector<Buffer> buffers;
    std::vector<Texture> textures;
    std::vector<VkSampler> samplers;
    std::vector<VkDescriptorBufferInfo> bufferInfos;
    std::vector<VkDescriptorImageInfo> imageInfos;
    bufferInfos.reserve(32);
    imageInfos.reserve(32);
    std::vector<VkWriteDescriptorSet> writes;
    const std::vector<std::vector<uint8_t>> *stageBuffers[2] = {&scene.vertexBuffers, &scene.fragmentBuffers};
    for (int s = 0; s < 2; ++s) {
        for (uint32_t i = 0; i < stageBuffers[s]->size(); ++i) {
            const std::vector<uint8_t> &data = (*stageBuffers[s])[i];
            buffers.push_back(makeBuffer(vk, data.data(), data.size(), VK_BUFFER_USAGE_STORAGE_BUFFER_BIT));
            bufferInfos.push_back({buffers.back().buffer, 0, VK_WHOLE_SIZE});
            writes.push_back({VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, sets[s], i, 0, 1, VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                              nullptr, &bufferInfos.back(), nullptr});
        }
    }
    for (const TextureSpec &spec : scene.textures) {
        textures.push_back(makeTexture(vk, spec));
        imageInfos.push_back({VK_NULL_HANDLE, textures.back().image.view, VK_IMAGE_LAYOUT_GENERAL});
        writes.push_back({VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, sets[spec.set], spec.binding, 0, 1,
                          spec.storage ? VK_DESCRIPTOR_TYPE_STORAGE_IMAGE : VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, &imageInfos.back(), nullptr,
                          nullptr});
    }
    for (const SamplerSpec &spec : scene.samplers) {
        VkSamplerCreateInfo info{VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO};
        info.magFilter = info.minFilter = spec.filter;
        info.mipmapMode = VK_SAMPLER_MIPMAP_MODE_NEAREST;
        info.addressModeU = info.addressModeV = info.addressModeW = spec.address;
        info.maxLod = 0.25f;  // 밉맵 없음(Metal notMipmapped와 같게 0단계만)
        VkSampler sampler;
        vkCreateSampler(vk.device, &info, nullptr, &sampler);
        samplers.push_back(sampler);
        imageInfos.push_back({sampler, VK_NULL_HANDLE, VK_IMAGE_LAYOUT_UNDEFINED});
        writes.push_back({VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, nullptr, sets[spec.set], spec.binding, 0, 1, VK_DESCRIPTOR_TYPE_SAMPLER,
                          &imageInfos.back(), nullptr, nullptr});
    }
    vkUpdateDescriptorSets(vk.device, static_cast<uint32_t>(writes.size()), writes.data(), 0, nullptr);
    std::optional<Buffer> attributeBuffer;
    if (!scene.vertexAttributeData.empty()) {
        attributeBuffer = makeBuffer(vk, scene.vertexAttributeData.data(), scene.vertexAttributeData.size(),
                                     VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
    }

    std::vector<Image> images;
    std::vector<Buffer> readbacks;
    const uint32_t outputs = compute ? 1 : scene.attachments;
    for (uint32_t a = 0; a < outputs; ++a) {
        if (!compute) {
            images.push_back(makeImage(vk));
        }
        readbacks.push_back(makeBuffer(vk, nullptr, kSize * kSize * 4, VK_BUFFER_USAGE_TRANSFER_DST_BIT));
    }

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
    for (size_t i = 0; i < textures.size(); ++i) {
        recordUpload(command, scene.textures[i], textures[i]);
    }
    if (compute) {
        vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
        vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipelineLayout, 0, 2, sets, 0, nullptr);
        vkCmdDispatch(command, scene.groupsX, scene.groupsY, 1);
        VkMemoryBarrier toTransfer{VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_SHADER_WRITE_BIT, VK_ACCESS_TRANSFER_READ_BIT};
        vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &toTransfer, 0,
                             nullptr, 0, nullptr);
        const TextureSpec &spec = scene.textures.at(scene.readbackTexture);
        const VkBufferImageCopy copy{0, 0, 0, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1}, {0, 0, 0}, {spec.width, spec.height, 1}};
        vkCmdCopyImageToBuffer(command, textures.at(scene.readbackTexture).image.image, VK_IMAGE_LAYOUT_GENERAL, readbacks[0].buffer, 1,
                               &copy);
    } else {
        std::vector<VkImageMemoryBarrier> toAttachment;
        for (const Image &img : images) {
            toAttachment.push_back({VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER, nullptr, 0, VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
                                    VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL, VK_QUEUE_FAMILY_IGNORED,
                                    VK_QUEUE_FAMILY_IGNORED, img.image, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1}});
        }
        vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, 0, 0, nullptr,
                             0, nullptr, static_cast<uint32_t>(toAttachment.size()), toAttachment.data());
        std::vector<VkRenderingAttachmentInfo> colorAttachments;
        for (const Image &img : images) {
            VkRenderingAttachmentInfo attachment{VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
            attachment.imageView = img.view;
            attachment.imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
            attachment.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
            attachment.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
            attachment.clearValue.color = {{0.0f, 0.0f, 0.0f, 0.0f}};
            colorAttachments.push_back(attachment);
        }
        VkRenderingInfo renderingInfo{VK_STRUCTURE_TYPE_RENDERING_INFO};
        renderingInfo.renderArea = scissor;
        renderingInfo.layerCount = 1;
        renderingInfo.colorAttachmentCount = static_cast<uint32_t>(colorAttachments.size());
        renderingInfo.pColorAttachments = colorAttachments.data();
        vkCmdBeginRendering(command, &renderingInfo);
        vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
        vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipelineLayout, 0, 2, sets, 0, nullptr);
        if (attributeBuffer) {
            const VkDeviceSize offset = 0;
            vkCmdBindVertexBuffers(command, 0, 1, &attributeBuffer->buffer, &offset);
        }
        vkCmdDraw(command, scene.vertexCount, scene.instanceCount, 0, 0);
        vkCmdEndRendering(command);
        for (uint32_t a = 0; a < scene.attachments; ++a) {
            VkImageMemoryBarrier toTransfer{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                                            nullptr,
                                            VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
                                            VK_ACCESS_TRANSFER_READ_BIT,
                                            VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
                                            VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                                            VK_QUEUE_FAMILY_IGNORED,
                                            VK_QUEUE_FAMILY_IGNORED,
                                            images[a].image,
                                            {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1}};
            vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, nullptr,
                                 0, nullptr, 1, &toTransfer);
            const VkBufferImageCopy copy{0, 0, 0, {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1}, {0, 0, 0}, {kSize, kSize, 1}};
            vkCmdCopyImageToBuffer(command, images[a].image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, readbacks[a].buffer, 1, &copy);
        }
    }
    VkMemoryBarrier toHost{VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_HOST_READ_BIT};
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &toHost, 0, nullptr, 0, nullptr);
    vkEndCommandBuffer(command);
    VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
    submit.commandBufferCount = 1;
    submit.pCommandBuffers = &command;
    const bool ok = vkQueueSubmit(vk.queue, 1, &submit, VK_NULL_HANDLE) == VK_SUCCESS && vkQueueWaitIdle(vk.queue) == VK_SUCCESS;

    std::vector<Pixels> result;
    for (Buffer &readback : readbacks) {
        Pixels pixels(kSize * kSize);
        std::memcpy(pixels.data(), readback.mapped, kSize * kSize * 4);
        result.push_back(pixels);
        freeBuffer(vk, readback);
    }
    for (Image &img : images) {
        freeImage(vk, img);
    }
    for (Texture &t : textures) {
        freeImage(vk, t.image);
        freeBuffer(vk, t.staging);
    }
    for (VkSampler sampler : samplers) {
        vkDestroySampler(vk.device, sampler, nullptr);
    }
    for (Buffer &b : buffers) {
        freeBuffer(vk, b);
    }
    if (attributeBuffer) {
        freeBuffer(vk, *attributeBuffer);
    }
    vkDestroyCommandPool(vk.device, commandPool, nullptr);
    vkDestroyDescriptorPool(vk.device, pool, nullptr);
    vkDestroyPipeline(vk.device, pipeline, nullptr);
    vkDestroyPipelineLayout(vk.device, pipelineLayout, nullptr);
    for (VkDescriptorSetLayout layout : setLayouts) {
        vkDestroyDescriptorSetLayout(vk.device, layout, nullptr);
    }
    for (VkShaderModule module : modules) {
        vkDestroyShaderModule(vk.device, module, nullptr);
    }
    if (!ok) {
        std::printf("%s: queue submit failed\n", scene.name.c_str());
        return std::nullopt;
    }
    return result;
}

// ---------------------------------------------------------------- 기준값

struct Vec2 {
    float x, y;
};

// 정규화 좌표 → 픽셀 좌표(음수 높이 뷰포트: y +1이 첫 줄)
Vec2 toPixels(Vec2 ndc)
{
    return {(ndc.x + 1.0f) * 0.5f * kSize, (1.0f - ndc.y) * 0.5f * kSize};
}

enum class Coverage { Inside, Outside, Edge };

// 픽셀 중심의 삼각형 안팎과 무게중심 좌표. 경계 가까이는 Edge(판정 안 함).
Coverage cover(const Vec2 (&ndc)[3], uint32_t px, uint32_t py, float (&weights)[3])
{
    const Vec2 p{px + 0.5f, py + 0.5f};
    Vec2 v[3];
    for (int i = 0; i < 3; ++i) {
        v[i] = toPixels(ndc[i]);
    }
    const float area = (v[1].x - v[0].x) * (v[2].y - v[0].y) - (v[2].x - v[0].x) * (v[1].y - v[0].y);
    bool edge = false;
    for (int i = 0; i < 3; ++i) {
        const Vec2 a = v[(i + 1) % 3], b = v[(i + 2) % 3];
        const float e = ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) / area;  // 꼭짓점 i의 무게
        weights[i] = e;
        const float length = std::hypot(b.x - a.x, b.y - a.y);
        const float distance = e * std::fabs(area) / length;  // 변까지의 픽셀 거리(안쪽 양수)
        if (distance < -kEdgeMargin) {
            return Coverage::Outside;
        }
        if (distance < kEdgeMargin) {
            edge = true;
        }
    }
    return edge ? Coverage::Edge : Coverage::Inside;
}

uint8_t unorm(float value)
{
    return static_cast<uint8_t>(std::lround(std::fmin(std::fmax(value, 0.0f), 1.0f) * 255.0f));
}

// 기대값을 돌려주는 함수. nullopt면 그 픽셀은 판정하지 않는다.
using Expect = std::function<std::optional<std::array<uint8_t, 4>>(uint32_t, uint32_t)>;

void compare(const std::string &what, const Pixels &pixels, const Expect &expect, int tolerance = kTolerance)
{
    long compared = 0;
    long mismatches = 0;
    for (uint32_t y = 0; y < kSize; ++y) {
        for (uint32_t x = 0; x < kSize; ++x) {
            const std::optional<std::array<uint8_t, 4>> want = expect(x, y);
            if (!want) {
                continue;
            }
            ++compared;
            const std::array<uint8_t, 4> &got = pixels[y * kSize + x];
            bool same = true;
            for (int c = 0; c < 4; ++c) {
                same = same && std::abs(static_cast<int>(got[c]) - static_cast<int>((*want)[c])) <= tolerance;
            }
            if (!same && mismatches++ < 3) {
                std::printf("  %s (%u,%u): got %u %u %u %u want %u %u %u %u\n", what.c_str(), x, y, got[0], got[1], got[2], got[3],
                            (*want)[0], (*want)[1], (*want)[2], (*want)[3]);
            }
        }
    }
    std::printf("  %s: %ld pixels compared, %ld mismatches\n", what.c_str(), compared, mismatches);
    check(mismatches == 0 && compared > kSize * kSize / 8, what);
}

const std::array<uint8_t, 4> kClear = {0, 0, 0, 0};

// buffer_vertex의 Vertex { float2 position; float4 color; } (MA-61: 크기 32, color 오프셋 16)
struct Vertex {
    float position[2];
    float pad[2];
    float color[4];
};

const Vertex kTriangle[3] = {
    {{-0.8f, -0.8f}, {0, 0}, {1.0f, 0.0f, 0.0f, 1.0f}},
    {{0.8f, -0.8f}, {0, 0}, {0.0f, 1.0f, 0.0f, 1.0f}},
    {{-0.8f, 0.8f}, {0, 0}, {0.0f, 0.0f, 1.0f, 1.0f}},
};

Expect interpolatedColors(Vec2 offset)
{
    return [offset](uint32_t x, uint32_t y) -> std::optional<std::array<uint8_t, 4>> {
        Vec2 ndc[3];
        for (int i = 0; i < 3; ++i) {
            ndc[i] = {kTriangle[i].position[0] + offset.x, kTriangle[i].position[1] + offset.y};
        }
        float w[3];
        switch (cover(ndc, x, y, w)) {
        case Coverage::Outside: return kClear;
        case Coverage::Edge: return std::nullopt;
        case Coverage::Inside: break;
        }
        std::array<uint8_t, 4> out{};
        for (int c = 0; c < 4; ++c) {
            out[c] = unorm(w[0] * kTriangle[0].color[c] + w[1] * kTriangle[1].color[c] + w[2] * kTriangle[2].color[c]);
        }
        return out;
    };
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc != 2) {
        std::fprintf(stderr, "usage: render-run <spv folder>\n");
        return 2;
    }
    const std::string folder = argv[1];
    Vulkan vk;
    if (!vk.init()) {
        std::fprintf(stderr, "no Vulkan 1.3 GPU with a graphics queue\n");
        return 2;
    }
    std::printf("device: %s\n", vk.name.c_str());

    // 1. 단색: vertex_id로 만든 화면 전체 삼각형, 모든 픽셀이 (0.25, 0.5, 0.75, 1)
    {
        Scene scene{"solid", "render_solid_vertex.spv", "render_solid_fragment.spv"};
        if (const auto pixels = render(vk, folder, scene)) {
            const std::array<uint8_t, 4> want = {unorm(0.25f), unorm(0.5f), unorm(0.75f), 255};
            compare("solid", (*pixels)[0], [&](uint32_t, uint32_t) { return std::optional(want); });
        } else {
            check(false, "solid rendered");
        }
    }

    const Vec2 offset{0.1f, 0.05f};
    // 2. 정점 버퍼(장치 버퍼 vertex_id로 읽기) + 상수 버퍼 오프셋, 색 보간
    {
        Scene scene{"buffer", "render_buffer_vertex.spv", "render_color_fragment.spv"};
        scene.vertexBuffers = {bytesOf(kTriangle, sizeof kTriangle), bytesOf(&offset, sizeof offset)};
        if (const auto pixels = render(vk, folder, scene)) {
            compare("vertex buffer + interpolated color", (*pixels)[0], interpolatedColors(offset));
        } else {
            check(false, "buffer rendered");
        }
    }

    // 3. 인스턴스 2개, flat(첫 정점의 id)·center_no_perspective 보간. 인스턴스 1은 x로 0.5 옮겨져 위에 그려진다.
    {
        Scene scene{"flat", "render_buffer_vertex.spv", "render_flat_fragment.spv"};
        const Vec2 zero{0.0f, 0.0f};
        scene.vertexBuffers = {bytesOf(kTriangle, sizeof kTriangle), bytesOf(&zero, sizeof zero)};
        scene.instanceCount = 2;
        if (const auto pixels = render(vk, folder, scene)) {
            compare("instances, flat id and no-perspective coord", (*pixels)[0],
                    [](uint32_t x, uint32_t y) -> std::optional<std::array<uint8_t, 4>> {
                        for (int instance = 1; instance >= 0; --instance) {
                            Vec2 ndc[3];
                            for (int i = 0; i < 3; ++i) {
                                ndc[i] = {kTriangle[i].position[0] + 0.5f * instance, kTriangle[i].position[1]};
                            }
                            float w[3];
                            const Coverage coverage = cover(ndc, x, y, w);
                            if (coverage == Coverage::Edge) {
                                return std::nullopt;
                            }
                            if (coverage == Coverage::Inside) {
                                // id = vid + iid * 3, flat은 첫 정점(vid 0)의 값(Vulkan 기본 provoking vertex)
                                const float id = static_cast<float>(instance * 3);
                                float coord[2] = {0, 0};
                                for (int i = 0; i < 3; ++i) {
                                    coord[0] += w[i] * kTriangle[i].position[0];
                                    coord[1] += w[i] * kTriangle[i].position[1];
                                }
                                return std::array<uint8_t, 4>{unorm(id * 0.25f), unorm(coord[0] * 0.5f + 0.5f),
                                                              unorm(coord[1] * 0.5f + 0.5f), 255};
                            }
                        }
                        return kClear;
                    });
        } else {
            check(false, "flat rendered");
        }
    }

    // 4. [[stage_in]] 정점 속성: binding 0 stride 32, attribute 0 float2 @0, attribute 1 float4 @16
    {
        Scene scene{"attribute", "render_attribute_vertex.spv", "render_color_fragment.spv"};
        scene.vertexAttributeData = bytesOf(kTriangle, sizeof kTriangle);
        scene.vertexStride = sizeof(Vertex);
        scene.attributes = {{0, 0, VK_FORMAT_R32G32_SFLOAT, 0}, {1, 0, VK_FORMAT_R32G32B32A32_SFLOAT, 16}};
        if (const auto pixels = render(vk, folder, scene)) {
            compare("stage_in attributes + interpolated color", (*pixels)[0], interpolatedColors({0.0f, 0.0f}));
        } else {
            check(false, "attribute rendered");
        }
    }

    // 5. 조각 내장 변수(position, front_facing), 조각 단계 버퍼, 색 출력 2개.
    // 화면 전체 삼각형 (-1,-1) (3,-1) (-1,3)은 Metal 좌표(y 위)에서 반시계라 Metal 기본(시계 방향이 앞면)에서는 뒷면이다.
    for (const VkFrontFace face : {VK_FRONT_FACE_CLOCKWISE, VK_FRONT_FACE_COUNTER_CLOCKWISE}) {
        const bool front = face == VK_FRONT_FACE_COUNTER_CLOCKWISE;
        Scene scene{"builtin", "render_solid_vertex.spv", "render_builtin_fragment.spv"};
        const float tint[4] = {0.2f, 0.4f, 0.6f, 0.8f};
        scene.fragmentBuffers = {bytesOf(tint, sizeof tint)};
        scene.attachments = 2;
        scene.frontFace = face;
        const std::string label = std::string(front ? "counter-clockwise" : "clockwise") + " front face";
        if (const auto pixels = render(vk, folder, scene)) {
            compare("position and front_facing (" + label + ")", (*pixels)[0], [front](uint32_t x, uint32_t y) {
                return std::optional(std::array<uint8_t, 4>{unorm((x + 0.5f) / 64.0f), unorm((y + 0.5f) / 64.0f),
                                                            static_cast<uint8_t>(front ? 255 : 0), 255});
            });
            compare("second color output from a fragment buffer (" + label + ")", (*pixels)[1], [&](uint32_t, uint32_t) {
                return std::optional(std::array<uint8_t, 4>{unorm(tint[0]), unorm(tint[1]), unorm(tint[2]), unorm(tint[3])});
            });
        } else {
            check(false, "builtin rendered");
        }
    }

    // ---------------------------------------------------------------- WI-15.005: 텍스처·샘플러·수학·미분·discard
    const uint32_t kTextureBinding = 32, kSamplerBinding = 160, kConstantSamplerBinding = 176;
    const auto quad = [](const std::string &name, const std::string &fragment) {
        Scene scene{name, "texture_quad_vertex.spv", "texture_" + fragment + ".spv"};
        return scene;
    };
    const auto rgba8 = [](uint32_t width, uint32_t height, uint32_t layers, const std::function<std::array<uint8_t, 4>(uint32_t, uint32_t, uint32_t)> &texel) {
        std::vector<uint8_t> data;
        for (uint32_t l = 0; l < layers; ++l) {
            for (uint32_t y = 0; y < height; ++y) {
                for (uint32_t x = 0; x < width; ++x) {
                    const std::array<uint8_t, 4> t = texel(x, y, l);
                    data.insert(data.end(), t.begin(), t.end());
                }
            }
        }
        return data;
    };
    const auto grid = [](uint32_t x, uint32_t y, uint32_t) {
        return std::array<uint8_t, 4>{static_cast<uint8_t>(x * 64), static_cast<uint8_t>(y * 64), static_cast<uint8_t>((x + y) * 32), 255};
    };
    const auto pixelUv = [](uint32_t p) { return (p + 0.5f) / static_cast<float>(kSize); };

    // 1. 샘플러 인자(최근접·가장자리 고정)로 4×4 텍스처 표본: 픽셀마다 floor(uv × 4)의 텍셀
    {
        Scene scene = quad("sample", "sample_fragment");
        scene.textures.push_back({1, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_UNORM, 4, 4, 1, VK_IMAGE_VIEW_TYPE_2D, rgba8(4, 4, 1, grid)});
        scene.samplers.push_back({1, kSamplerBinding + 0, VK_FILTER_NEAREST, VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("sample with a sampler argument", (*pixels)[0], [&](uint32_t x, uint32_t y) { return std::optional(grid(x / 16, y / 16, 0)); });
        } else {
            check(false, "sample rendered");
        }
    }
    // 2. 상수 샘플러(최근접·가장자리 고정, 셰이더 안 0번 → binding 176), level(0), 오프셋 (1, 0)
    {
        Scene scene = quad("constant sampler", "constant_sampler_fragment");
        scene.textures.push_back({1, kTextureBinding + 1, VK_FORMAT_R8G8B8A8_UNORM, 4, 4, 1, VK_IMAGE_VIEW_TYPE_2D, rgba8(4, 4, 1, grid)});
        scene.samplers.push_back({1, kConstantSamplerBinding + 0, VK_FILTER_NEAREST, VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("constexpr sampler with level and offset", (*pixels)[0],
                    [&](uint32_t x, uint32_t y) { return std::optional(grid(std::min(x / 16 + 1, 3u), y / 16, 0)); });
        } else {
            check(false, "constant sampler rendered");
        }
    }
    // 3. half 텍스처(RGBA16F 2×2), 상수 샘플러(선형·반복), uv × 2: 쌍선형 보간을 CPU로 계산
    {
        const float texels[4][4] = {{0, 0, 0, 1}, {1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}};
        std::vector<uint8_t> data;
        for (const auto &texel : texels) {
            for (float c : texel) {
                const uint16_t h = c == 0.0f ? 0 : 0x3C00;  // 0 또는 1의 half
                data.push_back(static_cast<uint8_t>(h & 0xFF));
                data.push_back(static_cast<uint8_t>(h >> 8));
            }
        }
        Scene scene = quad("half", "half_fragment");
        scene.textures.push_back({1, kTextureBinding + 0, VK_FORMAT_R16G16B16A16_SFLOAT, 2, 2, 1, VK_IMAGE_VIEW_TYPE_2D, data});
        scene.samplers.push_back({1, kConstantSamplerBinding + 0, VK_FILTER_LINEAR, VK_SAMPLER_ADDRESS_MODE_REPEAT});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("half texture with a linear repeat constexpr sampler", (*pixels)[0], [&](uint32_t x, uint32_t y) {
                const float u = pixelUv(x) * 2.0f * 2.0f - 0.5f, v = pixelUv(y) * 2.0f * 2.0f - 0.5f;
                const float fu = std::floor(u), fv = std::floor(v);
                const float wu = u - fu, wv = v - fv;
                std::array<uint8_t, 4> out{};
                for (int c = 0; c < 4; ++c) {
                    float sum = 0.0f;
                    for (int dy = 0; dy < 2; ++dy) {
                        for (int dx = 0; dx < 2; ++dx) {
                            const int tx = ((static_cast<int>(fu) + dx) % 2 + 2) % 2, ty = ((static_cast<int>(fv) + dy) % 2 + 2) % 2;
                            sum += texels[ty * 2 + tx][c] * (dx ? wu : 1 - wu) * (dy ? wv : 1 - wv);
                        }
                    }
                    out[c] = unorm(sum);
                }
                return std::optional(out);
            }, 3);  // 필터 가중치의 고정소수점 정밀도(8비트) 차이
        } else {
            check(false, "half rendered");
        }
    }
    // 4. 읽기(정수 좌표) + 크기 조회: 8×8 텍스처의 (px × 8 / 64, py × 8 / 64)
    {
        const auto texel = [](uint32_t x, uint32_t y, uint32_t) {
            return std::array<uint8_t, 4>{static_cast<uint8_t>(x * 32), static_cast<uint8_t>(y * 32), 128, 255};
        };
        Scene scene = quad("read", "read_fragment");
        scene.textures.push_back({1, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_UNORM, 8, 8, 1, VK_IMAGE_VIEW_TYPE_2D, rgba8(8, 8, 1, texel)});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("read with integer coordinates and size queries", (*pixels)[0],
                    [&](uint32_t x, uint32_t y) { return std::optional(texel(x / 8, y / 8, 0)); });
        } else {
            check(false, "read rendered");
        }
    }
    // 5. 1D 배열 표본(배열 번호 1)
    {
        const auto texel = [](uint32_t x, uint32_t, uint32_t layer) {
            return std::array<uint8_t, 4>{static_cast<uint8_t>(x * 64), static_cast<uint8_t>(layer * 200), 50, 255};
        };
        Scene scene = quad("array", "array_fragment");
        scene.textures.push_back({1, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_UNORM, 4, 1, 2, VK_IMAGE_VIEW_TYPE_1D_ARRAY, rgba8(4, 1, 2, texel)});
        scene.samplers.push_back({1, kSamplerBinding + 0, VK_FILTER_NEAREST, VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("1D array sample", (*pixels)[0], [&](uint32_t x, uint32_t) { return std::optional(texel(x / 16, 0, 1)); });
        } else {
            check(false, "array rendered");
        }
    }
    // 6~8. 수학 내장 함수
    const auto math = [&](const std::string &fragment, const std::function<std::optional<std::array<float, 4>>(float, float)> &f) {
        Scene scene = quad(fragment, fragment);
        if (const auto pixels = render(vk, folder, scene)) {
            compare(fragment, (*pixels)[0], [&](uint32_t x, uint32_t y) -> std::optional<std::array<uint8_t, 4>> {
                const std::optional<std::array<float, 4>> v = f(pixelUv(x), pixelUv(y));
                if (!v) {
                    return std::nullopt;
                }
                return std::array<uint8_t, 4>{unorm((*v)[0]), unorm((*v)[1]), unorm((*v)[2]), unorm((*v)[3])};
            });
        } else {
            check(false, fragment + " rendered");
        }
    };
    math("math1_fragment", [](float a, float b) {
        return std::optional(std::array<float, 4>{std::fmin(std::fmax(a * 2 - 0.5f, 0.0f), 1.0f), std::pow(a, 2.2f), std::sqrt(a),
                                                  0.5f / std::sqrt(b + 1)});
    });
    math("math2_fragment", [](float a, float b) -> std::optional<std::array<float, 4>> {
        const float f = a * 3.7f - std::floor(a * 3.7f);
        if (f < 0.02f || f > 0.98f) {
            return std::nullopt;  // fract가 0과 1 사이를 건너뛰는 곳은 실수 오차로 갈릴 수 있다
        }
        return std::array<float, 4>{a + (b - a) * 0.25f, f, std::fabs(a - b), std::fmin(std::fmax(a, 0.2f), 0.6f)};
    });
    math("math3_fragment", [](float a, float b) {
        return std::optional(std::array<float, 4>{a * 0.2f + b * 0.3f + 0.1f, std::fmin(a, b), a > 0.5f ? 1.0f : 0.0f, std::fmax(a, b)});
    });
    // 9. 미분: uv가 픽셀마다 1/64씩 바뀐다 → (1, 1, 0.5, 1)
    math("derivative_fragment", [](float, float) { return std::optional(std::array<float, 4>{1.0f, 1.0f, 0.5f, 1.0f}); });
    // 10. discard: 왼쪽 절반은 지운 색 그대로
    {
        Scene scene = quad("discard", "discard_fragment_test");
        if (const auto pixels = render(vk, folder, scene)) {
            compare("discard_fragment", (*pixels)[0], [&](uint32_t x, uint32_t) {
                return std::optional(x < 32 ? kClear : std::array<uint8_t, 4>{255, unorm(0.5f), unorm(0.25f), 255});
            });
        } else {
            check(false, "discard rendered");
        }
    }
    // 11. bool 벡터 변환과 any·all
    math("bool_fragment", [](float a, float b) {
        const bool x = a > 0.5f, y = b > 0.5f;
        return std::optional(std::array<float, 4>{x ? 0.5f : 0.0f, y ? 0.5f : 0.0f, 0.5f, (x || y) && !(x && y) ? 1.0f : 0.0f});
    });
    // 12. 계산 단계: 읽기·쓰기 텍스처(× 0.5)와 쓰기 텍스처(gid), 8×8 그룹
    for (size_t readback = 0; readback < 2; ++readback) {
        const auto initial = [](uint32_t x, uint32_t y, uint32_t) {
            return std::array<uint8_t, 4>{static_cast<uint8_t>(x * 32), static_cast<uint8_t>(y * 32), 100, 200};
        };
        Scene scene{"texture kernel"};
        scene.computeShader = "texture_texture_kernel.spv";
        scene.groupsX = scene.groupsY = 8;
        scene.textures.push_back({0, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_UNORM, 8, 8, 1, VK_IMAGE_VIEW_TYPE_2D, rgba8(8, 8, 1, initial), true});
        scene.textures.push_back({0, kTextureBinding + 1, VK_FORMAT_R8G8B8A8_UNORM, 8, 8, 1, VK_IMAGE_VIEW_TYPE_2D, {}, true});
        scene.readbackTexture = readback;
        if (const auto pixels = render(vk, folder, scene)) {
            long mismatches = 0;
            for (uint32_t y = 0; y < 8; ++y) {
                for (uint32_t x = 0; x < 8; ++x) {
                    const std::array<uint8_t, 4> got = (*pixels)[0][y * 8 + x];
                    std::array<uint8_t, 4> want{};
                    if (readback == 0) {
                        const std::array<uint8_t, 4> t = initial(x, y, 0);
                        for (int c = 0; c < 4; ++c) {
                            want[c] = unorm(t[c] / 255.0f * 0.5f);
                        }
                    } else {
                        want = {static_cast<uint8_t>(x), static_cast<uint8_t>(y), 0, 255};
                    }
                    for (int c = 0; c < 4; ++c) {
                        if (std::abs(got[c] - want[c]) > 1) {
                            if (mismatches++ < 3) {
                                std::printf("  kernel texture %zu (%u,%u): got %u %u %u %u want %u %u %u %u\n", readback, x, y, got[0], got[1],
                                            got[2], got[3], want[0], want[1], want[2], want[3]);
                            }
                            break;
                        }
                    }
                }
            }
            std::printf("  compute %s texture: 64 texels compared, %ld mismatches\n", readback == 0 ? "read_write" : "write (half)", mismatches);
            check(mismatches == 0, std::string("compute ") + (readback == 0 ? "read_write" : "write") + " texture");
        } else {
            check(false, "texture kernel ran");
        }
    }

    // 13~15. 작은 빈틈(WI-16.003, fixtures/gap.metal)
    // 13. uint 텍스처(8×8, RGBA8_UINT)를 픽셀 위치로 읽어 8배로 그린다: 색 = 텍셀 / 255
    {
        const auto texel = [](uint32_t x, uint32_t y, uint32_t) {
            return std::array<uint8_t, 4>{static_cast<uint8_t>(x * 30 + 7), static_cast<uint8_t>(y * 30 + 3),
                                          static_cast<uint8_t>((x ^ y) * 17), 255};
        };
        Scene scene{"uint texture", "render_solid_vertex.spv", "gap_uint_texture_fragment.spv"};
        scene.textures.push_back({1, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_UINT, 8, 8, 1, VK_IMAGE_VIEW_TYPE_2D, rgba8(8, 8, 1, texel)});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("uint texture read", (*pixels)[0], [&](uint32_t x, uint32_t y) { return std::optional(texel(x / 8, y / 8, 0)); });
        } else {
            check(false, "uint texture rendered");
        }
    }
    // 14. int 읽기·쓰기 텍스처(8×8, RGBA8_SINT): 값 - 50(음수 포함)
    {
        const auto initial = [](uint32_t x, uint32_t y, uint32_t) {
            return std::array<uint8_t, 4>{static_cast<uint8_t>(x * 15), static_cast<uint8_t>(y * 15), 60, 120};
        };
        Scene scene{"int texture"};
        scene.computeShader = "gap_int_texture.spv";
        scene.groupsX = scene.groupsY = 8;
        scene.textures.push_back({0, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_SINT, 8, 8, 1, VK_IMAGE_VIEW_TYPE_2D, rgba8(8, 8, 1, initial), true});
        if (const auto pixels = render(vk, folder, scene)) {
            long mismatches = 0;
            for (uint32_t y = 0; y < 8; ++y) {
                for (uint32_t x = 0; x < 8; ++x) {
                    const std::array<uint8_t, 4> t = initial(x, y, 0);
                    for (int c = 0; c < 4; ++c) {
                        const uint8_t want = static_cast<uint8_t>(static_cast<int8_t>(static_cast<int>(t[c]) - 50));
                        mismatches += (*pixels)[0][y * 8 + x][c] == want ? 0 : 1;
                    }
                }
            }
            std::printf("  compute int texture: 64 texels compared, %ld mismatching channels\n", mismatches);
            check(mismatches == 0, "compute int read_write texture");
        } else {
            check(false, "int texture kernel ran");
        }
    }
    // 16. 함수 호출 인라인(WI-17.001, fixtures/call.metal): noinline 함수에 텍스처·샘플러를 넘겨 표본. 빨강 > 0.5면 색 × 0.5,
    //     아니면 (g, b, r, 1)
    {
        Scene scene{"call texture", "texture_quad_vertex.spv", "call_texture_fragment.spv"};
        scene.textures.push_back({1, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_UNORM, 4, 4, 1, VK_IMAGE_VIEW_TYPE_2D, rgba8(4, 4, 1, grid)});
        scene.samplers.push_back({1, kSamplerBinding + 0, VK_FILTER_NEAREST, VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("texture and sampler passed to a noinline function", (*pixels)[0], [&](uint32_t x, uint32_t y) {
                const std::array<uint8_t, 4> t = grid(x / 16, y / 16, 0);
                if (t[0] / 255.0f > 0.5f) {
                    return std::optional(std::array<uint8_t, 4>{unorm(t[0] / 255.0f * 0.5f), unorm(t[1] / 255.0f * 0.5f),
                                                                unorm(t[2] / 255.0f * 0.5f), unorm(t[3] / 255.0f * 0.5f)});
                }
                return std::optional(std::array<uint8_t, 4>{t[1], t[2], t[0], 255});
            });
        } else {
            check(false, "call texture rendered");
        }
    }
    // 17. 텍스처 표본 보강(WI-17.003, fixtures/sample.metal): 4×4×4 3D 텍스처를 (uv, 0.6)에서 최근접 표본 → z 층 2의 텍셀
    {
        const auto volumeTexel = [](uint32_t x, uint32_t y, uint32_t z) {
            return std::array<uint8_t, 4>{static_cast<uint8_t>(x * 60 + 10), static_cast<uint8_t>(y * 60 + 5), static_cast<uint8_t>(z * 80),
                                          255};
        };
        Scene scene{"3d texture", "texture_quad_vertex.spv", "sample_3d_fragment.spv"};
        scene.textures.push_back({1, kTextureBinding + 0, VK_FORMAT_R8G8B8A8_UNORM, 4, 4, 4, VK_IMAGE_VIEW_TYPE_3D, rgba8(4, 4, 4, volumeTexel)});
        scene.samplers.push_back({1, kSamplerBinding + 0, VK_FILTER_NEAREST, VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE});
        if (const auto pixels = render(vk, folder, scene)) {
            compare("3d texture sample", (*pixels)[0], [&](uint32_t x, uint32_t y) { return std::optional(volumeTexel(x / 16, y / 16, 2)); });
        } else {
            check(false, "3d texture rendered");
        }
    }
    // 18. fmax3·fmin3·fmedian3(WI-17.003): (max, min, median of uv.x, uv.y, 0.4)
    {
        Scene scene{"minmax3", "texture_quad_vertex.spv", "sample_minmax3_fragment.spv"};
        if (const auto pixels = render(vk, folder, scene)) {
            compare("fmax3, fmin3 and fmedian3", (*pixels)[0], [&](uint32_t x, uint32_t y) {
                const float a = pixelUv(x), b = pixelUv(y), c = 0.4f;
                const float high = std::max(std::max(a, b), c), low = std::min(std::min(a, b), c);
                const float median = std::max(std::min(a, b), std::min(std::max(a, b), c));
                return std::optional(std::array<uint8_t, 4>{unorm(high), unorm(low), unorm(median), 255});
            });
        } else {
            check(false, "minmax3 rendered");
        }
    }
    // 19. half 값의 미분(WI-17.003): uv.x는 x로만, uv.y는 y로만 픽셀마다 1/64씩 바뀌므로 fwidth(half2(uv)) × 16 = (0.25, 0.25),
    //     파랑 = (x + 0.5) / 64. uv를 half로 반올림하므로
    //     픽셀 사이 차이가 half 정밀도만큼 흔들린다(1에 가까울 때 2^-11): 허용 오차 8단계.
    {
        Scene scene{"half derivative", "texture_quad_vertex.spv", "sample_half_derivative_fragment.spv"};
        if (const auto pixels = render(vk, folder, scene)) {
            compare("half derivative", (*pixels)[0], [&](uint32_t x, uint32_t) {
                return std::optional(std::array<uint8_t, 4>{unorm(0.25f), unorm(0.25f), unorm(pixelUv(x)), 255});
            }, 8);
        } else {
            check(false, "half derivative rendered");
        }
    }
    // 15. 점 4개(ushort vertex_id, 크기 16): 점 안의 픽셀 = (point_coord.x, point_coord.y, 0.5, 1), 밖은 지운 색
    {
        Scene scene{"points", "gap_point_vertex.spv", "gap_point_fragment.spv"};
        scene.vertexCount = 4;
        scene.topology = VK_PRIMITIVE_TOPOLOGY_POINT_LIST;
        if (const auto pixels = render(vk, folder, scene)) {
            compare("points with point_size and point_coord", (*pixels)[0], [](uint32_t x, uint32_t y) {
                const uint32_t cx = x < 32 ? 16 : 48;
                const uint32_t cy = y < 32 ? 16 : 48;
                if (x < cx - 8 || x >= cx + 8 || y < cy - 8 || y >= cy + 8) {
                    return std::optional(kClear);
                }
                const float u = (static_cast<float>(x) + 0.5f - static_cast<float>(cx - 8)) / 16.0f;
                const float v = (static_cast<float>(y) + 0.5f - static_cast<float>(cy - 8)) / 16.0f;
                return std::optional(std::array<uint8_t, 4>{unorm(u), unorm(v), unorm(0.5f), 255});
            });
        } else {
            check(false, "points rendered");
        }
    }

    std::printf("checks=%d failures=%d\n", gChecks, gFailures);
    return gFailures == 0 ? 0 : 1;
}
