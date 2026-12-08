// Vulkan 로더를 거쳐 Venus 장치에서 compute, 오프스크린 렌더링, 긴 GPU 작업을 확인한다 (WI-8.003, AC-13).
// 사용법: vk_check [compute|render|long [초]|lost [초]|perf|all]   (기본 all, long·lost는 기본 4초)
//   lost  긴 작업 뒤 호스트에 직접 묻는 호출(VN_PERF=no_query_feedback일 때 vkGetQueryPoolResults)과
//         다음 작업의 결과로 호스트가 장치 손실을 알리는지 본다 (WI-8.004, T-15)
//   perf  빈 제출 처리량, fence 왕복, 메모리 할당·매핑·해제, compute 시간을 잰다 (WI-8.004)
// 장치는 이름에 "Venus"와 "RADV"가 들어간 것을 고른다. 없으면 실패다.
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <vulkan/vulkan.h>

#include "compute.comp.h"
#include "triangle.frag.h"
#include "triangle.vert.h"

enum { kComputeCount = 1 << 20, kGroup = 64, kSize = 256, kComputeRounds = 4 };

static int gChecks, gFailures;
static VkPhysicalDevice gPhysical;
static VkDevice gDevice;
static VkQueue gQueue;
static uint32_t gFamily;
static VkCommandPool gPool;

static int check(int condition, const char *what, long value)
{
    ++gChecks;
    if (!condition) {
        ++gFailures;
        printf("FAIL %s (%ld)\n", what, value);
    }
    return condition;
}
#define VK(call) check((call) == VK_SUCCESS, #call, 0)

static double seconds(void)
{
    return (double)clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1e9;
}

static uint32_t memoryType(uint32_t bits, VkMemoryPropertyFlags wanted)
{
    VkPhysicalDeviceMemoryProperties props;
    vkGetPhysicalDeviceMemoryProperties(gPhysical, &props);
    for (uint32_t i = 0; i < props.memoryTypeCount; ++i) {
        if ((bits & (1u << i)) != 0 && (props.memoryTypes[i].propertyFlags & wanted) == wanted) {
            return i;
        }
    }
    return UINT32_MAX;
}

typedef struct Buffer {
    VkBuffer buffer;
    VkDeviceMemory memory;
    void *mapped;
} Buffer;

static Buffer makeBuffer(VkDeviceSize size, VkBufferUsageFlags usage)
{
    Buffer b = {0};
    const VkBufferCreateInfo info = {.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO, .size = size, .usage = usage};
    VK(vkCreateBuffer(gDevice, &info, NULL, &b.buffer));
    VkMemoryRequirements needs;
    vkGetBufferMemoryRequirements(gDevice, b.buffer, &needs);
    const VkMemoryAllocateInfo allocate = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = needs.size,
        .memoryTypeIndex = memoryType(needs.memoryTypeBits,
                                      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)};
    VK(vkAllocateMemory(gDevice, &allocate, NULL, &b.memory));
    VK(vkBindBufferMemory(gDevice, b.buffer, b.memory, 0));
    VK(vkMapMemory(gDevice, b.memory, 0, VK_WHOLE_SIZE, 0, &b.mapped));
    return b;
}

static void freeBuffer(Buffer *b)
{
    vkUnmapMemory(gDevice, b->memory);
    vkDestroyBuffer(gDevice, b->buffer, NULL);
    vkFreeMemory(gDevice, b->memory, NULL);
}

static VkShaderModule makeShader(const uint32_t *code, size_t bytes)
{
    const VkShaderModuleCreateInfo info = {.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO, .codeSize = bytes,
                                           .pCode = code};
    VkShaderModule module = VK_NULL_HANDLE;
    VK(vkCreateShaderModule(gDevice, &info, NULL, &module));
    return module;
}

static VkCommandBuffer beginCommands(void)
{
    const VkCommandBufferAllocateInfo info = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                                              .commandPool = gPool, .commandBufferCount = 1};
    VkCommandBuffer command = VK_NULL_HANDLE;
    VK(vkAllocateCommandBuffers(gDevice, &info, &command));
    const VkCommandBufferBeginInfo begin = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
                                            .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT};
    VK(vkBeginCommandBuffer(command, &begin));
    return command;
}

// 제출하고 끝날 때까지 기다린 시간(초)을 돌려준다
static double submitAndWait(VkCommandBuffer command)
{
    VK(vkEndCommandBuffer(command));
    const VkFenceCreateInfo fenceInfo = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VkFence fence = VK_NULL_HANDLE;
    VK(vkCreateFence(gDevice, &fenceInfo, NULL, &fence));
    const VkSubmitInfo submit = {.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1,
                                 .pCommandBuffers = &command};
    const double started = seconds();
    VK(vkQueueSubmit(gQueue, 1, &submit, fence));
    const VkResult r = vkWaitForFences(gDevice, 1, &fence, VK_TRUE, 60ull * 1000000000ull);
    const double took = seconds() - started;
    check(r == VK_SUCCESS, "vkWaitForFences", r);
    vkDestroyFence(gDevice, fence, NULL);
    vkFreeCommandBuffers(gDevice, gPool, 1, &command);
    return took;
}

static uint32_t expected(uint32_t i, uint32_t seed, uint32_t loops)
{
    uint32_t x = i * 2654435761u ^ seed;
    for (uint32_t n = 0; n < loops; ++n) {
        x ^= x << 13;
        x ^= x >> 17;
        x ^= x << 5;
    }
    const float f = (float)(i & 1023u) * 0.5f + 1.0f;
    return x + (uint32_t)(f * f);
}

typedef struct Push {
    uint32_t seed, count, loops;
} Push;

// count개를 loops번 돌려 계산하고, step 간격으로 CPU와 비교한다. 걸린 시간(초)을 돌려준다.
static double runCompute(uint32_t count, uint32_t seed, uint32_t loops, uint32_t step, uint64_t *wrongOut)
{
    Buffer out = makeBuffer((VkDeviceSize)count * 4, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
    memset(out.mapped, 0, (size_t)count * 4);
    const VkDescriptorSetLayoutBinding binding = {.binding = 0, .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                                                  .descriptorCount = 1, .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT};
    const VkDescriptorSetLayoutCreateInfo layoutInfo = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
                                                        .bindingCount = 1, .pBindings = &binding};
    VkDescriptorSetLayout setLayout = VK_NULL_HANDLE;
    VK(vkCreateDescriptorSetLayout(gDevice, &layoutInfo, NULL, &setLayout));
    const VkPushConstantRange range = {.stageFlags = VK_SHADER_STAGE_COMPUTE_BIT, .size = sizeof(Push)};
    const VkPipelineLayoutCreateInfo pipelineLayoutInfo = {.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
                                                           .setLayoutCount = 1, .pSetLayouts = &setLayout,
                                                           .pushConstantRangeCount = 1, .pPushConstantRanges = &range};
    VkPipelineLayout pipelineLayout = VK_NULL_HANDLE;
    VK(vkCreatePipelineLayout(gDevice, &pipelineLayoutInfo, NULL, &pipelineLayout));
    VkShaderModule shader = makeShader(compute_comp, sizeof(compute_comp));
    const VkComputePipelineCreateInfo pipelineInfo = {
        .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .stage = {.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_COMPUTE_BIT,
                  .module = shader, .pName = "main"},
        .layout = pipelineLayout};
    VkPipeline pipeline = VK_NULL_HANDLE;
    VK(vkCreateComputePipelines(gDevice, VK_NULL_HANDLE, 1, &pipelineInfo, NULL, &pipeline));
    const VkDescriptorPoolSize poolSize = {.type = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, .descriptorCount = 1};
    const VkDescriptorPoolCreateInfo poolInfo = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO, .maxSets = 1,
                                                 .poolSizeCount = 1, .pPoolSizes = &poolSize};
    VkDescriptorPool descriptorPool = VK_NULL_HANDLE;
    VK(vkCreateDescriptorPool(gDevice, &poolInfo, NULL, &descriptorPool));
    const VkDescriptorSetAllocateInfo setInfo = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
                                                 .descriptorPool = descriptorPool, .descriptorSetCount = 1,
                                                 .pSetLayouts = &setLayout};
    VkDescriptorSet set = VK_NULL_HANDLE;
    VK(vkAllocateDescriptorSets(gDevice, &setInfo, &set));
    const VkDescriptorBufferInfo bufferInfo = {.buffer = out.buffer, .range = VK_WHOLE_SIZE};
    const VkWriteDescriptorSet write = {.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET, .dstSet = set,
                                        .descriptorCount = 1, .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                                        .pBufferInfo = &bufferInfo};
    vkUpdateDescriptorSets(gDevice, 1, &write, 0, NULL);

    VkCommandBuffer command = beginCommands();
    vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipeline);
    vkCmdBindDescriptorSets(command, VK_PIPELINE_BIND_POINT_COMPUTE, pipelineLayout, 0, 1, &set, 0, NULL);
    const Push push = {seed, count, loops};
    vkCmdPushConstants(command, pipelineLayout, VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof(push), &push);
    vkCmdDispatch(command, (count + kGroup - 1) / kGroup, 1, 1);
    const VkMemoryBarrier barrier = {.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
                                     .srcAccessMask = VK_ACCESS_SHADER_WRITE_BIT,
                                     .dstAccessMask = VK_ACCESS_HOST_READ_BIT};
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0,
                         NULL, 0, NULL);
    const double took = submitAndWait(command);

    uint64_t wrong = 0;
    const volatile uint32_t *values = out.mapped;
    for (uint32_t i = 0; i < count; i += step) {
        wrong += values[i] != expected(i, seed, loops);
    }
    *wrongOut = wrong;
    vkDestroyPipeline(gDevice, pipeline, NULL);
    vkDestroyShaderModule(gDevice, shader, NULL);
    vkDestroyDescriptorPool(gDevice, descriptorPool, NULL);
    vkDestroyPipelineLayout(gDevice, pipelineLayout, NULL);
    vkDestroyDescriptorSetLayout(gDevice, setLayout, NULL);
    freeBuffer(&out);
    return took;
}

static void testCompute(void)
{
    for (uint32_t round = 0; round < kComputeRounds; ++round) {
        uint64_t wrong = 0;
        const double took = runCompute(kComputeCount, 0x1234567u * (round + 1), 8, 1, &wrong);
        printf("compute round %u: %u values in %.1f ms, wrong %" PRIu64 "\n", round, kComputeCount, took * 1000,
               wrong);
        check(wrong == 0, "compute result", (long)wrong);
    }
}

static void testLong(double target)
{
    // 짧게 돌려 속도를 재고 target초가 되도록 반복 수를 늘린다. 결과는 일부만 비교한다(CPU가 같은 양을 하면 느리다).
    const uint32_t count = 65536;
    uint64_t wrong = 0;
    // 짧은 실행은 고정 비용이 커서 비례하지 않는다. 0.2초를 넘을 때까지 늘려 잰다.
    uint32_t loops = 20000;
    double took = runCompute(count, 7, loops, 4093, &wrong);
    while (took < 0.2 && loops < UINT32_MAX / 4) {
        loops *= 4;
        took = runCompute(count, 7, loops, 4093, &wrong);
    }
    check(wrong == 0, "calibration result", (long)wrong);
    const double scale = target / took;
    loops = (uint32_t)((double)loops * scale < UINT32_MAX ? (double)loops * scale : UINT32_MAX);
    printf("long job: calibration %.0f ms, %u loops for about %.1f s\n", took * 1000, loops, target);
    fflush(stdout);
    took = runCompute(count, 11, loops, 4093, &wrong);
    printf("long job: %.2f s, wrong %" PRIu64 "\n", took, wrong);
    check(wrong == 0, "long job result", (long)wrong);
    check(took > target * 0.3, "long job took long", (long)(took * 1000));
}

// 호스트에 직접 묻는 호출. 쿼리 결과를 기다리지 않으므로 정상이면 VK_NOT_READY, 장치를 잃었으면 VK_ERROR_DEVICE_LOST
static VkResult hostQuery(void)
{
    const VkQueryPoolCreateInfo info = {.sType = VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO,
                                        .queryType = VK_QUERY_TYPE_TIMESTAMP, .queryCount = 1};
    VkQueryPool pool = VK_NULL_HANDLE;
    VkResult r = vkCreateQueryPool(gDevice, &info, NULL, &pool);
    if (r != VK_SUCCESS) {
        return r;
    }
    uint64_t value = 0;
    r = vkGetQueryPoolResults(gDevice, pool, 0, 1, sizeof(value), &value, sizeof(value), VK_QUERY_RESULT_64_BIT);
    vkDestroyQueryPool(gDevice, pool, NULL);
    return r;
}

static void testLost(double target)
{
    printf("before: host query %d\n", hostQuery());
    testLong(target);
    printf("after long job: host query %d\n", hostQuery());
    uint64_t wrong = 0;
    const double took = runCompute(kComputeCount, 99, 8, 1, &wrong);
    printf("next compute: %.1f ms, wrong %" PRIu64 ", host query %d\n", took * 1000, wrong, hostQuery());
}

static void testPerf(void)
{
    enum { kSubmits = 2000, kFences = 200, kAllocs = 20 };
    const VkFenceCreateInfo fenceInfo = {.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VkFence fence = VK_NULL_HANDLE;
    VK(vkCreateFence(gDevice, &fenceInfo, NULL, &fence));
    double started = seconds();
    for (int i = 0; i < kSubmits; ++i) {
        VK(vkQueueSubmit(gQueue, 0, NULL, i + 1 == kSubmits ? fence : VK_NULL_HANDLE));
    }
    VK(vkWaitForFences(gDevice, 1, &fence, VK_TRUE, 60ull * 1000000000ull));
    const double submitUs = (seconds() - started) * 1e6 / kSubmits;
    double fenceMs[kFences];
    double sum = 0;
    for (int i = 0; i < kFences; ++i) {
        vkResetFences(gDevice, 1, &fence);
        const double one = seconds();
        VK(vkQueueSubmit(gQueue, 0, NULL, fence));
        VK(vkWaitForFences(gDevice, 1, &fence, VK_TRUE, 60ull * 1000000000ull));
        fenceMs[i] = (seconds() - one) * 1000;
        sum += fenceMs[i];
    }
    for (int i = 1; i < kFences; ++i) {  // 정렬해 중앙값과 99번째 백분위를 본다
        for (int j = i; j > 0 && fenceMs[j - 1] > fenceMs[j]; --j) {
            const double swap = fenceMs[j];
            fenceMs[j] = fenceMs[j - 1];
            fenceMs[j - 1] = swap;
        }
    }
    vkDestroyFence(gDevice, fence, NULL);
    printf("perf: empty submit %.1f us each (%d with one fence)\n", submitUs, kSubmits);
    printf("perf: fence round trip avg %.2f ms, median %.2f, p99 %.2f, max %.2f (%d)\n", sum / kFences,
           fenceMs[kFences / 2], fenceMs[kFences * 99 / 100], fenceMs[kFences - 1], kFences);
    double allocMs = 0, mapMs = 0, writeMs = 0, freeMs = 0;
    for (int i = 0; i < kAllocs; ++i) {
        double t0 = seconds();
        Buffer b = makeBuffer(4 * 1024 * 1024, VK_BUFFER_USAGE_TRANSFER_DST_BIT);
        double t1 = seconds();
        memset(b.mapped, i, 4 * 1024 * 1024);
        double t2 = seconds();
        freeBuffer(&b);
        double t3 = seconds();
        allocMs += (t1 - t0) * 1000;  // 생성·할당·연결·매핑
        writeMs += (t2 - t1) * 1000;
        freeMs += (t3 - t2) * 1000;
    }
    (void)mapMs;
    printf("perf: 4 MiB host-visible buffer create+map %.1f ms, CPU write %.2f ms, unmap+free %.1f ms (avg of %d)\n",
           allocMs / kAllocs, writeMs / kAllocs, freeMs / kAllocs, kAllocs);
    uint64_t wrong = 0;
    double best = 1e9;
    for (int i = 0; i < 5; ++i) {
        const double took = runCompute(kComputeCount, 5, 8, 1, &wrong);
        best = took < best ? took : best;
        check(wrong == 0, "perf compute", (long)wrong);
    }
    printf("perf: compute %u values (create, dispatch, wait) best %.1f ms\n", kComputeCount, best * 1000);
}

static void testRender(void)
{
    const VkFormat format = VK_FORMAT_R8G8B8A8_UNORM;
    const VkImageCreateInfo imageInfo = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, .imageType = VK_IMAGE_TYPE_2D, .format = format,
        .extent = {kSize, kSize, 1}, .mipLevels = 1, .arrayLayers = 1, .samples = VK_SAMPLE_COUNT_1_BIT,
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT};
    VkImage image = VK_NULL_HANDLE;
    VK(vkCreateImage(gDevice, &imageInfo, NULL, &image));
    VkMemoryRequirements needs;
    vkGetImageMemoryRequirements(gDevice, image, &needs);
    const VkMemoryAllocateInfo allocate = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, .allocationSize = needs.size,
        .memoryTypeIndex = memoryType(needs.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)};
    VkDeviceMemory imageMemory = VK_NULL_HANDLE;
    VK(vkAllocateMemory(gDevice, &allocate, NULL, &imageMemory));
    VK(vkBindImageMemory(gDevice, image, imageMemory, 0));
    const VkImageViewCreateInfo viewInfo = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, .image = image, .viewType = VK_IMAGE_VIEW_TYPE_2D,
        .format = format, .subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1}};
    VkImageView view = VK_NULL_HANDLE;
    VK(vkCreateImageView(gDevice, &viewInfo, NULL, &view));
    const VkAttachmentDescription attachment = {
        .format = format, .samples = VK_SAMPLE_COUNT_1_BIT, .loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR,
        .storeOp = VK_ATTACHMENT_STORE_OP_STORE, .stencilLoadOp = VK_ATTACHMENT_LOAD_OP_DONT_CARE,
        .stencilStoreOp = VK_ATTACHMENT_STORE_OP_DONT_CARE, .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
        .finalLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL};
    const VkAttachmentReference reference = {0, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL};
    const VkSubpassDescription subpass = {.pipelineBindPoint = VK_PIPELINE_BIND_POINT_GRAPHICS,
                                          .colorAttachmentCount = 1, .pColorAttachments = &reference};
    const VkSubpassDependency dependency = {
        .srcSubpass = 0, .dstSubpass = VK_SUBPASS_EXTERNAL,
        .srcStageMask = VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, .dstStageMask = VK_PIPELINE_STAGE_TRANSFER_BIT,
        .srcAccessMask = VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT, .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT};
    const VkRenderPassCreateInfo passInfo = {.sType = VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO,
                                             .attachmentCount = 1, .pAttachments = &attachment, .subpassCount = 1,
                                             .pSubpasses = &subpass, .dependencyCount = 1,
                                             .pDependencies = &dependency};
    VkRenderPass pass = VK_NULL_HANDLE;
    VK(vkCreateRenderPass(gDevice, &passInfo, NULL, &pass));
    const VkFramebufferCreateInfo framebufferInfo = {.sType = VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
                                                     .renderPass = pass, .attachmentCount = 1, .pAttachments = &view,
                                                     .width = kSize, .height = kSize, .layers = 1};
    VkFramebuffer framebuffer = VK_NULL_HANDLE;
    VK(vkCreateFramebuffer(gDevice, &framebufferInfo, NULL, &framebuffer));

    VkShaderModule vertex = makeShader(triangle_vert, sizeof(triangle_vert));
    VkShaderModule fragment = makeShader(triangle_frag, sizeof(triangle_frag));
    const VkPipelineShaderStageCreateInfo stages[] = {
        {.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_VERTEX_BIT,
         .module = vertex, .pName = "main"},
        {.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO, .stage = VK_SHADER_STAGE_FRAGMENT_BIT,
         .module = fragment, .pName = "main"}};
    const VkPipelineVertexInputStateCreateInfo vertexInput = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO};
    const VkPipelineInputAssemblyStateCreateInfo assembly = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO,
        .topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST};
    const VkViewport viewport = {0, 0, kSize, kSize, 0, 1};
    const VkRect2D scissor = {{0, 0}, {kSize, kSize}};
    const VkPipelineViewportStateCreateInfo viewportState = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO, .viewportCount = 1, .pViewports = &viewport,
        .scissorCount = 1, .pScissors = &scissor};
    const VkPipelineRasterizationStateCreateInfo raster = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO, .polygonMode = VK_POLYGON_MODE_FILL,
        .cullMode = VK_CULL_MODE_NONE, .lineWidth = 1};
    const VkPipelineMultisampleStateCreateInfo multisample = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
        .rasterizationSamples = VK_SAMPLE_COUNT_1_BIT};
    const VkPipelineColorBlendAttachmentState blendAttachment = {.colorWriteMask = 0xF};
    const VkPipelineColorBlendStateCreateInfo blend = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO, .attachmentCount = 1,
        .pAttachments = &blendAttachment};
    const VkPipelineLayoutCreateInfo layoutInfo = {.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO};
    VkPipelineLayout layout = VK_NULL_HANDLE;
    VK(vkCreatePipelineLayout(gDevice, &layoutInfo, NULL, &layout));
    const VkGraphicsPipelineCreateInfo pipelineInfo = {
        .sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO, .stageCount = 2, .pStages = stages,
        .pVertexInputState = &vertexInput, .pInputAssemblyState = &assembly, .pViewportState = &viewportState,
        .pRasterizationState = &raster, .pMultisampleState = &multisample, .pColorBlendState = &blend,
        .layout = layout, .renderPass = pass};
    VkPipeline pipeline = VK_NULL_HANDLE;
    VK(vkCreateGraphicsPipelines(gDevice, VK_NULL_HANDLE, 1, &pipelineInfo, NULL, &pipeline));

    Buffer readback = makeBuffer(kSize * kSize * 4, VK_BUFFER_USAGE_TRANSFER_DST_BIT);
    memset(readback.mapped, 0x55, kSize * kSize * 4);
    VkCommandBuffer command = beginCommands();
    const VkClearValue clear = {.color = {{0.0f, 0.0f, 1.0f, 1.0f}}};
    const VkRenderPassBeginInfo begin = {.sType = VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO, .renderPass = pass,
                                         .framebuffer = framebuffer, .renderArea = scissor, .clearValueCount = 1,
                                         .pClearValues = &clear};
    vkCmdBeginRenderPass(command, &begin, VK_SUBPASS_CONTENTS_INLINE);
    vkCmdBindPipeline(command, VK_PIPELINE_BIND_POINT_GRAPHICS, pipeline);
    vkCmdDraw(command, 3, 1, 0, 0);
    vkCmdEndRenderPass(command);
    const VkBufferImageCopy copy = {.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1},
                                    .imageExtent = {kSize, kSize, 1}};
    vkCmdCopyImageToBuffer(command, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, readback.buffer, 1, &copy);
    const VkMemoryBarrier barrier = {.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
                                     .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
                                     .dstAccessMask = VK_ACCESS_HOST_READ_BIT};
    vkCmdPipelineBarrier(command, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0, NULL,
                         0, NULL);
    const double took = submitAndWait(command);

    // 화면 좌표 (x, y)의 픽셀 중심이 삼각형 안이면 빨강, 밖이면 파랑. 대각선 위의 픽셀은 규칙에 따라 갈리므로 빼고 센다.
    const volatile uint32_t *pixels = readback.mapped;
    uint32_t red = 0, blue = 0, wrong = 0;
    for (uint32_t y = 0; y < kSize; ++y) {
        for (uint32_t x = 0; x < kSize; ++x) {
            const uint32_t pixel = pixels[y * kSize + x];
            if (x + y + 1 == kSize) {
                continue;
            }
            const uint32_t want = x + y + 1 < kSize ? 0xFF0000FFu : 0xFFFF0000u;  // RGBA8 little endian
            wrong += pixel != want;
            red += pixel == 0xFF0000FFu;
            blue += pixel == 0xFFFF0000u;
        }
    }
    printf("render %ux%u: %.1f ms, red %u, blue %u, wrong %u\n", kSize, kSize, took * 1000, red, blue, wrong);
    check(wrong == 0 && red == kSize * (kSize - 1) / 2 && blue == red, "rendered pixels", (long)wrong);

    freeBuffer(&readback);
    vkDestroyPipeline(gDevice, pipeline, NULL);
    vkDestroyPipelineLayout(gDevice, layout, NULL);
    vkDestroyShaderModule(gDevice, vertex, NULL);
    vkDestroyShaderModule(gDevice, fragment, NULL);
    vkDestroyFramebuffer(gDevice, framebuffer, NULL);
    vkDestroyRenderPass(gDevice, pass, NULL);
    vkDestroyImageView(gDevice, view, NULL);
    vkDestroyImage(gDevice, image, NULL);
    vkFreeMemory(gDevice, imageMemory, NULL);
}

static int openDevice(VkInstance *instanceOut)
{
    const VkApplicationInfo app = {.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .pApplicationName = "vk_check",
                                   .apiVersion = VK_API_VERSION_1_3};
    const VkInstanceCreateInfo info = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app};
    if (!VK(vkCreateInstance(&info, NULL, instanceOut))) {
        return 0;
    }
    uint32_t count = 8;
    VkPhysicalDevice devices[8];
    VkResult r = vkEnumeratePhysicalDevices(*instanceOut, &count, devices);
    if (!check(r == VK_SUCCESS || r == VK_INCOMPLETE, "vkEnumeratePhysicalDevices", r)) {
        count = 0;  // 실패하면 count와 배열이 채워지지 않는다
    }
    for (uint32_t i = 0; i < count && gPhysical == VK_NULL_HANDLE; ++i) {
        VkPhysicalDeviceProperties props;
        vkGetPhysicalDeviceProperties(devices[i], &props);
        if (strstr(props.deviceName, "Venus") != NULL && strstr(props.deviceName, "RADV") != NULL) {
            gPhysical = devices[i];
            printf("device: %s\n", props.deviceName);
        }
    }
    if (!check(gPhysical != VK_NULL_HANDLE, "RADV Venus device", (long)count)) {
        return 0;
    }
    uint32_t families = 16;
    VkQueueFamilyProperties family[16];
    vkGetPhysicalDeviceQueueFamilyProperties(gPhysical, &families, family);
    const VkQueueFlags wanted = VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT;
    gFamily = UINT32_MAX;
    for (uint32_t i = 0; i < families && gFamily == UINT32_MAX; ++i) {
        gFamily = (family[i].queueFlags & wanted) == wanted ? i : UINT32_MAX;
    }
    if (!check(gFamily != UINT32_MAX, "graphics queue", (long)families)) {
        return 0;
    }
    const float priority = 1.0f;
    const VkDeviceQueueCreateInfo queue = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                                           .queueFamilyIndex = gFamily, .queueCount = 1,
                                           .pQueuePriorities = &priority};
    const VkDeviceCreateInfo deviceInfo = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1,
                                           .pQueueCreateInfos = &queue};
    if (!VK(vkCreateDevice(gPhysical, &deviceInfo, NULL, &gDevice))) {
        return 0;
    }
    vkGetDeviceQueue(gDevice, gFamily, 0, &gQueue);
    const VkCommandPoolCreateInfo poolInfo = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                                              .queueFamilyIndex = gFamily};
    return VK(vkCreateCommandPool(gDevice, &poolInfo, NULL, &gPool));
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);  // 중간에 죽어도 어디까지 했는지 남긴다
    const char *mode = argc > 1 ? argv[1] : "all";
    const double target = argc > 2 ? atof(argv[2]) : 4.0;
    VkInstance instance = VK_NULL_HANDLE;
    if (openDevice(&instance)) {
        if (strcmp(mode, "compute") == 0 || strcmp(mode, "all") == 0) {
            testCompute();
        }
        if (strcmp(mode, "render") == 0 || strcmp(mode, "all") == 0) {
            testRender();
        }
        if (strcmp(mode, "long") == 0 || strcmp(mode, "all") == 0) {
            testLong(target);
        }
        if (strcmp(mode, "lost") == 0) {
            testLost(target);
        }
        if (strcmp(mode, "perf") == 0) {
            testPerf();
        }
    }
    if (gDevice != VK_NULL_HANDLE) {
        vkDestroyCommandPool(gDevice, gPool, NULL);
        vkDestroyDevice(gDevice, NULL);
    }
    if (instance != VK_NULL_HANDLE) {
        vkDestroyInstance(instance, NULL);
    }
    printf("vk_check %s: checks=%d failures=%d\n", mode, gChecks, gFailures);
    return gFailures != 0;
}
