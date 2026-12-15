// argument buffer의 descriptor 배열 (WI-30.010).
#import "VVMetalResourceHeap.h"

#import <os/lock.h>

#import "VVMetalPolicy.h"

const uint32_t VVMetalHeapNoSlot = UINT32_MAX;

// 변환기의 HeapBinding과 같은 번호
enum { kSampledImage = 0, kStorageImage = 1, kSampler = 2, kUniformTexel = 3, kStorageTexel = 4, kBindingCount = 5 };
// 텍스처와 texture buffer는 번호를 함께 쓴다(한 텍스처가 한 번호). 번호 0은 비워 둔다: 0으로 채운 argument buffer가 남의 자원을
// 가리키지 않게 한다.
static const uint32_t kTextureSlots = 16384;
static const uint32_t kSamplerSlots = 2048;

@implementation VVMetalResourceHeap {
    VkDevice _device;
    VkDescriptorPool _pool;
    PFN_vkUpdateDescriptorSets _update;
    PFN_vkDestroyDescriptorPool _destroyPool;
    PFN_vkDestroyDescriptorSetLayout _destroyLayout;
    os_unfair_lock _lock;
    NSMutableIndexSet *_freeTextures;
    NSMutableIndexSet *_freeSamplers;
}

- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = vulkan.device;
    _lock = OS_UNFAIR_LOCK_INIT;
    _update = (PFN_vkUpdateDescriptorSets)[vulkan deviceProcAddr:"vkUpdateDescriptorSets"];
    _destroyPool = (PFN_vkDestroyDescriptorPool)[vulkan deviceProcAddr:"vkDestroyDescriptorPool"];
    _destroyLayout = (PFN_vkDestroyDescriptorSetLayout)[vulkan deviceProcAddr:"vkDestroyDescriptorSetLayout"];
    const VkDescriptorType types[kBindingCount] = {VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, VK_DESCRIPTOR_TYPE_STORAGE_IMAGE, VK_DESCRIPTOR_TYPE_SAMPLER,
                                                   VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER, VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER};
    VkDescriptorSetLayoutBinding bindings[kBindingCount];
    VkDescriptorBindingFlags flags[kBindingCount];
    VkDescriptorPoolSize sizes[kBindingCount];
    for (uint32_t i = 0; i < kBindingCount; i++) {
        const uint32_t count = i == kSampler ? kSamplerSlots : kTextureSlots;
        bindings[i] = (VkDescriptorSetLayoutBinding){.binding = i, .descriptorType = types[i], .descriptorCount = count, .stageFlags = VK_SHADER_STAGE_ALL};
        // 쓰지 않는 번호는 비워 두고, 묶은 뒤에도 다른 번호를 고칠 수 있게 한다
        flags[i] = VK_DESCRIPTOR_BINDING_PARTIALLY_BOUND_BIT | VK_DESCRIPTOR_BINDING_UPDATE_AFTER_BIND_BIT |
                   VK_DESCRIPTOR_BINDING_UPDATE_UNUSED_WHILE_PENDING_BIT;
        sizes[i] = (VkDescriptorPoolSize){types[i], count};
    }
    const VkDescriptorSetLayoutBindingFlagsCreateInfo flagsInfo = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO, .bindingCount = kBindingCount, .pBindingFlags = flags};
    const VkDescriptorSetLayoutCreateInfo layoutInfo = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .pNext = &flagsInfo,
        .flags = VK_DESCRIPTOR_SET_LAYOUT_CREATE_UPDATE_AFTER_BIND_POOL_BIT,
        .bindingCount = kBindingCount,
        .pBindings = bindings,
    };
    const VkDescriptorSetLayoutCreateInfo emptyInfo = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO};
    const VkDescriptorPoolCreateInfo poolInfo = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .flags = VK_DESCRIPTOR_POOL_CREATE_UPDATE_AFTER_BIND_BIT,
        .maxSets = 1,
        .poolSizeCount = kBindingCount,
        .pPoolSizes = sizes,
    };
    PFN_vkCreateDescriptorSetLayout createLayout = (PFN_vkCreateDescriptorSetLayout)[vulkan deviceProcAddr:"vkCreateDescriptorSetLayout"];
    VkResult result = createLayout(_device, &layoutInfo, NULL, &_layout);
    if (result == VK_SUCCESS) {
        result = createLayout(_device, &emptyInfo, NULL, &_emptyLayout);
    }
    if (result == VK_SUCCESS) {
        result = ((PFN_vkCreateDescriptorPool)[vulkan deviceProcAddr:"vkCreateDescriptorPool"])(_device, &poolInfo, NULL, &_pool);
    }
    if (result == VK_SUCCESS) {
        const VkDescriptorSetAllocateInfo allocate = {.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
                                                      .descriptorPool = _pool,
                                                      .descriptorSetCount = 1,
                                                      .pSetLayouts = &_layout};
        result = ((PFN_vkAllocateDescriptorSets)[vulkan deviceProcAddr:"vkAllocateDescriptorSets"])(_device, &allocate, &_descriptorSet);
    }
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "argument buffer descriptor arrays not created (%d)", result);
        [self destroy];
        return nil;
    }
    _freeTextures = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(1, kTextureSlots - 1)];
    _freeSamplers = [NSMutableIndexSet indexSetWithIndexesInRange:NSMakeRange(1, kSamplerSlots - 1)];
    return self;
}

- (uint32_t)takeFrom:(NSMutableIndexSet *)slots what:(const char *)what
{
    const NSUInteger slot = slots.firstIndex;
    if (slot == NSNotFound) {
        os_log_error(VVMetalLog(), "argument buffer: no free %{public}s slot", what);
        return VVMetalHeapNoSlot;
    }
    [slots removeIndex:slot];
    return (uint32_t)slot;
}

- (VkWriteDescriptorSet)writeTo:(uint32_t)binding slot:(uint32_t)slot type:(VkDescriptorType)type
{
    return (VkWriteDescriptorSet){.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                                  .dstSet = _descriptorSet,
                                  .dstBinding = binding,
                                  .dstArrayElement = slot,
                                  .descriptorCount = 1,
                                  .descriptorType = type};
}

- (uint32_t)addImage:(VkImageView)sampled storage:(VkImageView)storage
{
    os_unfair_lock_lock(&_lock);  // vkUpdateDescriptorSets는 같은 set에 동시에 부를 수 없다
    const uint32_t slot = [self takeFrom:_freeTextures what:"texture"];
    if (slot != VVMetalHeapNoSlot) {
        const VkDescriptorImageInfo infos[2] = {{VK_NULL_HANDLE, sampled, VK_IMAGE_LAYOUT_GENERAL}, {VK_NULL_HANDLE, storage, VK_IMAGE_LAYOUT_GENERAL}};
        VkWriteDescriptorSet writes[2];
        uint32_t count = 0;
        if (sampled != VK_NULL_HANDLE) {
            writes[count] = [self writeTo:kSampledImage slot:slot type:VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE];
            writes[count++].pImageInfo = &infos[0];
        }
        if (storage != VK_NULL_HANDLE) {
            writes[count] = [self writeTo:kStorageImage slot:slot type:VK_DESCRIPTOR_TYPE_STORAGE_IMAGE];
            writes[count++].pImageInfo = &infos[1];
        }
        _update(_device, count, writes, 0, NULL);
    }
    os_unfair_lock_unlock(&_lock);
    return slot;
}

- (uint32_t)addTexelBuffer:(VkBufferView)view storage:(BOOL)storage
{
    os_unfair_lock_lock(&_lock);
    const uint32_t slot = [self takeFrom:_freeTextures what:"texture"];
    if (slot != VVMetalHeapNoSlot) {
        VkWriteDescriptorSet writes[2] = {[self writeTo:kUniformTexel slot:slot type:VK_DESCRIPTOR_TYPE_UNIFORM_TEXEL_BUFFER],
                                          [self writeTo:kStorageTexel slot:slot type:VK_DESCRIPTOR_TYPE_STORAGE_TEXEL_BUFFER]};
        writes[0].pTexelBufferView = writes[1].pTexelBufferView = &view;
        _update(_device, storage ? 2 : 1, writes, 0, NULL);
    }
    os_unfair_lock_unlock(&_lock);
    return slot;
}

- (uint32_t)addSampler:(VkSampler)sampler
{
    os_unfair_lock_lock(&_lock);
    const uint32_t slot = [self takeFrom:_freeSamplers what:"sampler"];
    if (slot != VVMetalHeapNoSlot) {
        const VkDescriptorImageInfo info = {sampler, VK_NULL_HANDLE, VK_IMAGE_LAYOUT_UNDEFINED};
        VkWriteDescriptorSet write = [self writeTo:kSampler slot:slot type:VK_DESCRIPTOR_TYPE_SAMPLER];
        write.pImageInfo = &info;
        _update(_device, 1, &write, 0, NULL);
    }
    os_unfair_lock_unlock(&_lock);
    return slot;
}

- (void)removeTexture:(uint32_t)slot
{
    os_unfair_lock_lock(&_lock);
    [_freeTextures addIndex:slot];
    os_unfair_lock_unlock(&_lock);
}

- (void)removeSampler:(uint32_t)slot
{
    os_unfair_lock_lock(&_lock);
    [_freeSamplers addIndex:slot];
    os_unfair_lock_unlock(&_lock);
}

// vulkan의 dealloc이 장치를 지우기 전에 부른다(그때는 약한 참조가 이미 비어 있어 함수를 미리 얻어 둔다)
- (void)destroy
{
    if (_pool != VK_NULL_HANDLE) {
        _destroyPool(_device, _pool, NULL);
    }
    if (_layout != VK_NULL_HANDLE) {
        _destroyLayout(_device, _layout, NULL);
    }
    if (_emptyLayout != VK_NULL_HANDLE) {
        _destroyLayout(_device, _emptyLayout, NULL);
    }
    _pool = VK_NULL_HANDLE;
    _layout = _emptyLayout = VK_NULL_HANDLE;
}

@end
