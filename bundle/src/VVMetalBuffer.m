// MTLBuffer 구현 (WI-11.004, REQ-095).
//
// 알려진 한계(docs/VULKAN.md §5): Venus의 host-visible 메모리는 write-combine이라 CPU 읽기가 느리고(HOST_CACHED 없음),
// 매핑한 메모리를 해제할 때 장치가 약 80~95 ms 멈춘다(T-12). 버퍼 재사용 풀은 성능 단계(NFR-023)에서 다시 본다.
#import "VVMetalBuffer.h"

#import "VVMetalPolicy.h"
#import "VVMetalRecording.h"
#import "VVMetalStaging.h"
#import "VVMetalStats.h"
#import "VVMetalTexture.h"

#include <mach/vm_page_size.h>
#include <os/lock.h>

#include <string.h>

// 버퍼는 셰이더 storage buffer이자 blit 복사의 원본·대상이다(REQ-097·099).
static const VkBufferUsageFlags kBufferUsage =
    VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | VK_BUFFER_USAGE_TRANSFER_SRC_BIT |
    VK_BUFFER_USAGE_TRANSFER_DST_BIT;

// 이 프로세스에서 살아 있는 버퍼 수(디버그 로그와 시험용). 원자적으로 센다.
static _Atomic long gLiveBuffers;

@implementation VVMetalBuffer {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    VkBuffer _buffer;
    VkDeviceMemory _memory;
    VkDeviceSize _allocatedSize;
    void *_contents;
    NSUInteger _length;
    MTLResourceOptions _options;
    NSString *_label;
    PFN_vkDestroyBuffer _destroyBuffer;
    PFN_vkFreeMemory _freeMemory;
    PFN_vkUnmapMemory _unmapMemory;
    // NoCopy 흉내(WI-20.003): 사용자 메모리와 해제 때 부를 블록. _contents는 복사본(Vulkan 매핑)이다.
    void *_userBytes;
    void (^_deallocator)(void *pointer, NSUInteger length);
    os_unfair_lock _syncLock;
    uint64_t _syncedSerial;  // 마지막으로 복사한 기록(_syncLock)
    BOOL _counted;
}

static MTLStorageMode storageModeOf(MTLResourceOptions options)
{
    return (MTLStorageMode)((options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift);
}

// Vulkan 문서의 권장 방식대로, 허용된 형식 가운데 필요한 속성을 모두 가진 첫 형식을 고른다(앞일수록 드라이버가 선호).
static BOOL findMemoryType(const VkPhysicalDeviceMemoryProperties *memory, uint32_t allowed, VkMemoryPropertyFlags required,
                           uint32_t *index)
{
    for (uint32_t i = 0; i < memory->memoryTypeCount; i++) {
        if ((allowed & (1u << i)) != 0 && (memory->memoryTypes[i].propertyFlags & required) == required) {
            *index = i;
            return YES;
        }
    }
    return NO;
}

+ (instancetype)bufferWithDevice:(id<MTLDevice>)device
                          vulkan:(VVMetalVulkan *)vulkan
                          length:(NSUInteger)length
                       maxLength:(NSUInteger)maxLength
                         options:(MTLResourceOptions)options
                           bytes:(const void *)bytes
{
    VVMetalBuffer *buffer = [self createWithDevice:device vulkan:vulkan length:length maxLength:maxLength options:options bytes:bytes];
    VVMetalCount(buffer != nil ? VVMetalCounterBuffersCreated : VVMetalCounterBufferFailures);
    return buffer;
}

+ (instancetype)createWithDevice:(id<MTLDevice>)device
                          vulkan:(VVMetalVulkan *)vulkan
                          length:(NSUInteger)length
                       maxLength:(NSUInteger)maxLength
                         options:(MTLResourceOptions)options
                           bytes:(const void *)bytes
{
    if (vulkan.deviceLost) {
        os_log_error(VVMetalLog(), "buffer refused: device lost");
        return nil;
    }
    if (length == 0 || length > maxLength) {
        os_log_error(VVMetalLog(), "buffer refused: length %lu (max %lu)", (unsigned long)length, (unsigned long)maxLength);
        return nil;
    }
    const MTLStorageMode mode = storageModeOf(options);
    if (mode != MTLStorageModeShared && mode != MTLStorageModeManaged && mode != MTLStorageModePrivate) {
        os_log_error(VVMetalLog(), "buffer refused: storage mode %lu unsupported", (unsigned long)mode);
        return nil;
    }
    if (bytes != NULL && mode == MTLStorageModePrivate) {
        os_log_error(VVMetalLog(), "buffer refused: initial bytes need CPU access, private storage has none");
        return nil;
    }
    VVMetalBuffer *buffer = [[VVMetalBuffer alloc] initWithDevice:device vulkan:vulkan length:length options:options];
    if (buffer == nil) {
        return nil;
    }
    if (![buffer allocateHostVisible:mode != MTLStorageModePrivate]) {
        buffer = nil;  // dealloc이 만든 데까지 해제한다
        // 매핑할 버퍼가 커널의 창 몫에 막혔을 수 있다(WI-24.001, MA-94). 쉬는 임시 버퍼를 내놓고 한 번만 다시 해 본다.
        if (mode == MTLStorageModePrivate || VVMetalStagingTrimAll() == 0) {
            return nil;
        }
        buffer = [[VVMetalBuffer alloc] initWithDevice:device vulkan:vulkan length:length options:options];
        if (buffer == nil || ![buffer allocateHostVisible:YES]) {
            return nil;
        }
        os_log(VVMetalLog(), "buffer: created %lu bytes after releasing idle staging buffers", (unsigned long)length);
    }
    if (bytes != NULL) {
        memcpy(buffer->_contents, bytes, length);
    }
    return buffer;
}

+ (instancetype)copiedBufferWithDevice:(id<MTLDevice>)device
                                vulkan:(VVMetalVulkan *)vulkan
                                 bytes:(void *)bytes
                                length:(NSUInteger)length
                             maxLength:(NSUInteger)maxLength
                               options:(MTLResourceOptions)options
                           deallocator:(void (^)(void *pointer, NSUInteger length))deallocator
{
    if (bytes == NULL || ((uintptr_t)bytes & (vm_page_size - 1)) != 0) {
        os_log_error(VVMetalLog(), "buffer refused: newBufferWithBytesNoCopy pointer is not page-aligned");
        VVMetalCount(VVMetalCounterBufferFailures);
        return nil;
    }
    if (storageModeOf(options) == MTLStorageModePrivate) {
        os_log_error(VVMetalLog(), "buffer refused: newBufferWithBytesNoCopy with private storage");
        VVMetalCount(VVMetalCounterBufferFailures);
        return nil;
    }
    VVMetalBuffer *buffer = [self createWithDevice:device vulkan:vulkan length:length maxLength:maxLength options:options bytes:bytes];
    VVMetalCount(buffer != nil ? VVMetalCounterBuffersCreated : VVMetalCounterBufferFailures);
    if (buffer == nil) {
        return nil;  // deallocator는 부르지 않는다(Metal도 만들지 못하면 메모리는 호출한 쪽 것)
    }
    buffer->_userBytes = bytes;
    buffer->_deallocator = [deallocator copy];
    return buffer;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device
                        vulkan:(VVMetalVulkan *)vulkan
                        length:(NSUInteger)length
                       options:(MTLResourceOptions)options
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _vulkan = vulkan;
    _length = length;
    _options = options;
    _destroyBuffer = (PFN_vkDestroyBuffer)[vulkan deviceProcAddr:"vkDestroyBuffer"];
    _freeMemory = (PFN_vkFreeMemory)[vulkan deviceProcAddr:"vkFreeMemory"];
    _unmapMemory = (PFN_vkUnmapMemory)[vulkan deviceProcAddr:"vkUnmapMemory"];
    if (_destroyBuffer == NULL || _freeMemory == NULL || _unmapMemory == NULL) {
        return nil;
    }
    gLiveBuffers++;
    _counted = YES;
    return self;
}

- (BOOL)allocateHostVisible:(BOOL)hostVisible
{
    PFN_vkCreateBuffer createBuffer = (PFN_vkCreateBuffer)[_vulkan deviceProcAddr:"vkCreateBuffer"];
    PFN_vkGetBufferMemoryRequirements getRequirements =
        (PFN_vkGetBufferMemoryRequirements)[_vulkan deviceProcAddr:"vkGetBufferMemoryRequirements"];
    PFN_vkAllocateMemory allocateMemory = (PFN_vkAllocateMemory)[_vulkan deviceProcAddr:"vkAllocateMemory"];
    PFN_vkBindBufferMemory bindMemory = (PFN_vkBindBufferMemory)[_vulkan deviceProcAddr:"vkBindBufferMemory"];
    PFN_vkMapMemory mapMemory = (PFN_vkMapMemory)[_vulkan deviceProcAddr:"vkMapMemory"];
    if (createBuffer == NULL || getRequirements == NULL || allocateMemory == NULL || bindMemory == NULL || mapMemory == NULL) {
        os_log_error(VVMetalLog(), "buffer: Vulkan functions missing");
        return NO;
    }
    const VkDevice device = _vulkan.device;
    const VkBufferCreateInfo bufferInfo = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = _length,
        .usage = kBufferUsage,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    VkResult result = createBuffer(device, &bufferInfo, NULL, &_buffer);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "buffer: vkCreateBuffer %d (length %lu)", result, (unsigned long)_length);
        return NO;
    }
    VkMemoryRequirements requirements;
    getRequirements(device, _buffer, &requirements);
    const VkMemoryPropertyFlags required = hostVisible
                                               ? (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)
                                               : VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
    const VkPhysicalDeviceMemoryProperties memory = _vulkan.memoryProperties;
    uint32_t typeIndex = 0;
    if (!findMemoryType(&memory, requirements.memoryTypeBits, required, &typeIndex)) {
        os_log_error(VVMetalLog(), "buffer: no memory type with flags 0x%x", required);
        return NO;
    }
    const VkMemoryAllocateInfo allocateInfo = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = requirements.size,
        .memoryTypeIndex = typeIndex,
    };
    result = allocateMemory(device, &allocateInfo, NULL, &_memory);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "buffer: vkAllocateMemory %d (size %llu)", result, requirements.size);
        return NO;
    }
    _allocatedSize = requirements.size;
    result = bindMemory(device, _buffer, _memory, 0);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "buffer: vkBindBufferMemory %d", result);
        return NO;
    }
    if (hostVisible) {
        result = mapMemory(device, _memory, 0, VK_WHOLE_SIZE, 0, &_contents);
        if (result != VK_SUCCESS) {
            _contents = NULL;
            os_log_error(VVMetalLog(), "buffer: vkMapMemory %d", result);
            return NO;
        }
    }
    return YES;
}

// 만든 데까지 역순으로 해제한다(REQ-102). 장치(_device, _vulkan)는 버퍼가 강하게 잡고 있어 버퍼보다 먼저 사라지지 않는다.
- (void)dealloc
{
    // 기록이 버퍼를 완료까지 붙잡으므로 여기서는 GPU가 이 버퍼를 더 읽지 않는다.
    if (_deallocator != nil) {
        _deallocator(_userBytes, _length);
    }
    const VkDevice device = _vulkan.device;
    if (_vulkan.deviceLost) {
        if (_counted) {
            gLiveBuffers--;
        }
        return;  // 장치 손실 뒤에는 Vulkan을 부르지 않는다(VVMetalVulkan.deviceLost)
    }
    if (_contents != NULL) {
        _unmapMemory(device, _memory);
    }
    if (_buffer != VK_NULL_HANDLE) {
        _destroyBuffer(device, _buffer, NULL);
    }
    if (_memory != VK_NULL_HANDLE) {
        _freeMemory(device, _memory, NULL);
    }
    if (_counted) {
        gLiveBuffers--;
    }
}

- (VkBuffer)vkBuffer
{
    return _buffer;
}

- (void)copyUserRange:(NSRange)range
{
#ifdef VV_DEBUG
    const uint64_t started = VVMetalMeasureNow();
#endif
    memcpy((uint8_t *)_contents + range.location, (const uint8_t *)_userBytes + range.location, range.length);
#ifdef VV_DEBUG
    VVMetalMeasureAdd(VVMetalMeasureUserMemoryCopy, VVMetalMeasureNow() - started, range.length);
#endif
}

// 같은 기록에서 여러 번 붙잡혀도 한 번만 복사한다. 앞 명령 버퍼가 아직 이 버퍼를 읽는 중이면 그 내용도 바뀐다(Metal에서도
// GPU가 읽는 중에 CPU가 같은 메모리에 쓰면 정의되지 않음).
- (void)vvWillUseInRecording:(VVMetalRecording *)recording
{
    if (_userBytes == NULL) {
        return;
    }
    const uint64_t serial = recording.serial;
    os_unfair_lock_lock(&_syncLock);
    if (_syncedSerial != serial) {
        _syncedSerial = serial;
        [self copyUserRange:NSMakeRange(0, _length)];
    }
    os_unfair_lock_unlock(&_syncLock);
}

#pragma mark - MTLBuffer

- (void *)contents
{
    return _userBytes != NULL ? _userBytes : _contents;
}

- (NSUInteger)length
{
    return _length;
}

// 메모리가 coherent라 CPU가 쓴 범위를 따로 알릴 필요가 없다(Managed도 같은 메모리를 쓴다). NoCopy 흉내 버퍼는 그 범위를
// 사용자 메모리에서 다시 복사한다(WI-20.003).
- (void)didModifyRange:(NSRange)range
{
    if (_userBytes == NULL || range.location >= _length) {
        return;
    }
    const NSRange clamped = NSMakeRange(range.location, MIN(range.length, _length - range.location));
    os_unfair_lock_lock(&_syncLock);
    [self copyUserRange:clamped];
    os_unfair_lock_unlock(&_syncLock);
}

// buffer device address 기능은 켜지 않았다(argument buffer는 M7 범위 밖).
- (uint64_t)gpuAddress
{
    return 0;
}

- (void)addDebugMarker:(NSString *)marker range:(NSRange)range
{
}

- (void)removeAllDebugMarkers
{
}

- (nullable id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
                                             offset:(NSUInteger)offset
                                        bytesPerRow:(NSUInteger)bytesPerRow
{
    return [VVMetalTexture textureWithDevice:_device descriptor:descriptor buffer:self offset:offset bytesPerRow:bytesPerRow];
}

// MTLBuffer SPI(선택 메서드). QuartzCore CA::OGL::MetalContext::copy_image_to_texture가 NoCopy 버퍼로 부른다(WI-20.006).
// 2D만 다루므로 bytesPerImage는 쓰지 않는다.
- (nullable id<MTLTexture>)newLinearTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
                                                   offset:(NSUInteger)offset
                                              bytesPerRow:(NSUInteger)bytesPerRow
                                            bytesPerImage:(NSUInteger)bytesPerImage
{
    return [self newTextureWithDescriptor:descriptor offset:offset bytesPerRow:bytesPerRow];
}

- (nullable id<MTLBuffer>)newRemoteBufferViewForDevice:(id<MTLDevice>)device
{
    return nil;
}

- (nullable id<MTLBuffer>)remoteStorageBuffer
{
    return nil;
}

// macOS 26 SDK에서 추가된 요구 메서드. 대상 macOS 15에서는 Metal이 부르지 않지만 SDK 프로토콜을 채택했으므로 구현한다.
- (MTLBufferSparseTier)sparseBufferTier API_AVAILABLE(macos(26.0))
{
    return MTLBufferSparseTierNone;
}

- (nullable id<MTLTensor>)newTensorWithDescriptor:(MTLTensorDescriptor *)descriptor
                                          offset:(NSUInteger)offset
                                           error:(NSError **)error API_AVAILABLE(macos(26.0))
{
    return nil;
}

#pragma mark - MTLResource

- (NSString *)label
{
    return _label;
}

- (void)setLabel:(NSString *)label
{
    _label = [label copy];
}

- (id<MTLDevice>)device
{
    return _device;
}

- (MTLCPUCacheMode)cpuCacheMode
{
    return (MTLCPUCacheMode)((_options & MTLResourceCPUCacheModeMask) >> MTLResourceCPUCacheModeShift);
}

- (MTLStorageMode)storageMode
{
    return storageModeOf(_options);
}

- (MTLHazardTrackingMode)hazardTrackingMode
{
    return (MTLHazardTrackingMode)((_options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift);
}

- (MTLResourceOptions)resourceOptions
{
    return _options;
}

// 퍼지 가능 상태는 지원하지 않는다. 항상 비휘발로 답한다.
- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    return MTLPurgeableStateNonVolatile;
}

- (nullable id<MTLHeap>)heap
{
    return nil;
}

- (NSUInteger)heapOffset
{
    return 0;
}

- (NSUInteger)allocatedSize
{
    return (NSUInteger)_allocatedSize;
}

- (void)makeAliasable
{
}

- (BOOL)isAliasable
{
    return NO;
}

// 메모리 소유권 이전(task identity)은 지원하지 않는다.
- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)taskIdToken
{
    return KERN_NOT_SUPPORTED;
}

@end

long VVMetalLiveBufferCount(void)
{
    return gLiveBuffers;
}
