// MTLTexture 구현 (WI-15.003, REQ-112).
//
// 설계(METAL-DESIGN §10.4):
// - 모든 텍스처는 장치 전용 메모리의 VkImage이고 레이아웃은 늘 VK_IMAGE_LAYOUT_GENERAL이다. 만들 때 한 번 바꾸고
//   (제출만 하고 기다리지 않음, 이후 제출은 큐 순서상 그 뒤다), 명령 사이는 기록의 전역 메모리 장벽이 맡는다.
// - Shared·Managed의 CPU 접근(replaceRegion·getBytes)은 임시 버퍼와 복사를 제출하고 끝날 때까지 기다린다. Metal도 이
//   호출을 CPU에서 바로 끝내므로 결과는 같고, 대신 호출마다 큐 왕복 비용이 든다.
// - IOSurface 텍스처의 내용은 IOSurface 메모리다. CPU 접근은 IOSurface를 바로 읽고 쓴다. 명령 버퍼가 처음 쓸 때(인코딩
//   시점) IOSurface 내용을 이미지로 올리고, GPU가 썼으면 완료 뒤 IOSurface로 되돌린다. 그래서 (1) 인코딩 뒤 커밋 전에 CPU가
//   쓴 내용은 그 명령 버퍼에 보이지 않고, (2) 명령 버퍼 실행 중 CPU가 IOSurface에 쓴 내용은 되돌리기가 덮어쓴다.
#import "VVMetalAstc.h"
#import "VVMetalTexture.h"

#import "VVMetalResourceHeap.h"

#import <objc/runtime.h>

#import <os/lock.h>

#import "VVMetalBlitEncoder.h"
#import "VVMetalBuffer.h"
#import "VVMetalPolicy.h"
#import "VVMetalStaging.h"
#import "VVMetalStreamCopy.h"
#import "VVMetalStats.h"
#import "VVMetalTrace.h"

#ifdef VV_DEBUG
// 시각 기록(WI-23.001)에 만들기·해제를 남길 IOSurface 이미지의 최소 픽셀 수. 창·화면 크기 표면만 남기고 작은 표면은 뺀다.
static const uint64_t kTimelineMinPixels = 1024ull * 512;
#endif

#include <string.h>

// 프로토콜 메서드는 Metal이 정한 서명을 그대로 따라야 한다.
#pragma clang diagnostic ignored "-Wunused-parameter"

// Metal(macOS)의 2D 텍스처 크기와 배열 길이 상한(Metal feature set tables)
static const NSUInteger kMaxTextureDimension = 16384;
static const NSUInteger kMaxArrayLength = 2048;
static const NSUInteger kCubeFaces = 6;
static const NSUInteger kMaxTexelBufferWidth = 64 * 1024 * 1024;  // Metal 기능 표의 Mac 한계(6400만 텍셀)
static const NSUInteger kTexelBufferAlignment = 16;  // minimumTextureBufferAlignmentForPixelFormat:의 답과 같음
// 3D 텍스처 한 변의 최대(Vulkan maxImageDimension3D의 필수 최솟값 2048, WI-19.001)
static const NSUInteger kMaxTextureDimension3D = 2048;

static _Atomic long gLiveImages;

long VVMetalLiveImageCount(void)
{
    return gLiveImages;
}

static id<VVMetalDeviceInternal> internalOf(id<MTLDevice> device)
{
    return (id<VVMetalDeviceInternal>)device;
}

static NSUInteger fullMipCount(NSUInteger width, NSUInteger height, NSUInteger depth)
{
    NSUInteger levels = 1;
    for (NSUInteger size = MAX(MAX(width, height), depth); size > 1; size >>= 1) {
        levels++;
    }
    return levels;
}

#pragma mark - VVMetalImage

@interface VVMetalImage ()
- (instancetype)initWithDevice:(id<MTLDevice>)device formatInfo:(VVMetalFormatInfo)formatInfo;
- (BOOL)createWithWidth:(uint32_t)width
                 height:(uint32_t)height
                  depth:(uint32_t)depth
              mipLevels:(uint32_t)mipLevels
            arrayLayers:(uint32_t)arrayLayers
                   cube:(BOOL)cube
                  usage:(VkImageUsageFlags)usage;
- (void)attachIOSurface:(IOSurfaceRef)iosurface plane:(NSUInteger)plane;
// 1D·1D 배열 텍스처(WI-22.003): createWithWidth: 앞에 부른다. VK_IMAGE_TYPE_1D로 만든다(변환기가 texture1d를 Dim1D로 바꿈).
@property(nonatomic) BOOL oneDimensional;
- (void)attachBuffer:(VVMetalBuffer *)buffer offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow;
// IOSurface나 버퍼와 복사로 이어진 이미지인지
@property(nonatomic, readonly) BOOL copiedFromHost;
// 같은 IOSurface를 감싼 새 텍스처가 이 이미지를 나눠 쓸 수 있는지(WI-20.001)
- (BOOL)canShareWithFormat:(VVMetalFormatInfo)format usage:(VkImageUsageFlags)usage;
- (void)surfaceRegion:(MTLRegion)region bytes:(void *)bytes bytesPerRow:(NSUInteger)bytesPerRow write:(BOOL)write;
@property(nonatomic, readonly) VkDeviceSize allocatedSize;
@end

@implementation VVMetalImage {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    VkImage _image;
    VkDeviceMemory _memory;
    VkDeviceSize _allocatedSize;
    VVMetalFormatInfo _formatInfo;
    uint32_t _width;
    uint32_t _height;
    uint32_t _depth;  // 3D 텍스처의 깊이(그 밖에는 1, WI-19.001)
    uint32_t _mipLevels;
    uint32_t _arrayLayers;
    BOOL _cubeCompatible;
    IOSurfaceRef _iosurface;
    NSUInteger _plane;
    VVMetalBuffer *_backingBuffer;  // WI-20.006
    NSUInteger _backingOffset;
    NSUInteger _backingRowBytes;
    VkImageUsageFlags _usage;
    // 쓰기를 기록했지만 아직 IOSurface로 되돌리지 않은 명령 버퍼 수(WI-20.001). 0보다 크면 이미지가 IOSurface보다 새롭다.
    _Atomic int _pendingWrites;
    BOOL _counted;
    // 이미지와 IOSurface 내용이 같아졌을 때의 IOSurface seed(WI-26.005). 올린 직후와 GPU 결과를 되돌린 직후에 기록하고,
    // 다음 올리기에서 seed가 그대로면 CPU 복사를 건너뛴다. 되돌리기를 버리면(이미지가 IOSurface와 다를 수 있음) 지운다.
    os_unfair_lock _seedLock;
    uint32_t _syncedSeed;  // _seedLock
    BOOL _seedValid;       // _seedLock
}

- (instancetype)initWithDevice:(id<MTLDevice>)device formatInfo:(VVMetalFormatInfo)formatInfo
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _seedLock = OS_UNFAIR_LOCK_INIT;
    _device = device;
    _vulkan = [internalOf(device) vvVulkan];
    _formatInfo = formatInfo;
    return self;
}

- (BOOL)createWithWidth:(uint32_t)width
                 height:(uint32_t)height
                  depth:(uint32_t)depth
              mipLevels:(uint32_t)mipLevels
            arrayLayers:(uint32_t)arrayLayers
                   cube:(BOOL)cube
                  usage:(VkImageUsageFlags)usage
{
    PFN_vkCreateImage createImage = (PFN_vkCreateImage)[_vulkan deviceProcAddr:"vkCreateImage"];
    PFN_vkGetImageMemoryRequirements getRequirements =
        (PFN_vkGetImageMemoryRequirements)[_vulkan deviceProcAddr:"vkGetImageMemoryRequirements"];
    PFN_vkAllocateMemory allocateMemory = (PFN_vkAllocateMemory)[_vulkan deviceProcAddr:"vkAllocateMemory"];
    PFN_vkBindImageMemory bindMemory = (PFN_vkBindImageMemory)[_vulkan deviceProcAddr:"vkBindImageMemory"];
    if (createImage == NULL || getRequirements == NULL || allocateMemory == NULL || bindMemory == NULL) {
        os_log_error(VVMetalLog(), "texture: Vulkan functions missing");
        return NO;
    }
    _width = width;
    _height = height;
    _depth = depth;
    _mipLevels = mipLevels;
    _arrayLayers = arrayLayers;
    _cubeCompatible = cube;
    _usage = usage;
    const BOOL color = _formatInfo.aspects == VK_IMAGE_ASPECT_COLOR_BIT;
    // 색 형식은 다른 형식의 뷰(newTextureViewWithPixelFormat:)를 위해 MUTABLE_FORMAT으로 만든다.
    const VkImageCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .flags = (cube ? VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT : 0) | (color ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0),
        .imageType = _oneDimensional ? VK_IMAGE_TYPE_1D : depth > 1 ? VK_IMAGE_TYPE_3D : VK_IMAGE_TYPE_2D,
        .format = _formatInfo.format,
        .extent = {width, height, depth},
        .mipLevels = mipLevels,
        .arrayLayers = arrayLayers,
        .samples = (VkSampleCountFlagBits)MAX(_sampleCount, 1u),
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = usage,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    const VkDevice device = _vulkan.device;
    VkResult result = createImage(device, &info, NULL, &_image);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: vkCreateImage %d (format %d %ux%ux%u levels %u layers %u)", result, info.format, width,
                     height, depth, mipLevels, arrayLayers);
        _image = VK_NULL_HANDLE;
        return NO;
    }
    gLiveImages++;
    _counted = YES;
    VkMemoryRequirements requirements;
    getRequirements(device, _image, &requirements);
    const VkPhysicalDeviceMemoryProperties memory = _vulkan.memoryProperties;
    uint32_t typeIndex = UINT32_MAX;
    for (uint32_t i = 0; i < memory.memoryTypeCount && typeIndex == UINT32_MAX; i++) {
        if ((requirements.memoryTypeBits & (1u << i)) != 0 &&
            (memory.memoryTypes[i].propertyFlags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT) != 0) {
            typeIndex = i;
        }
    }
    if (typeIndex == UINT32_MAX) {
        os_log_error(VVMetalLog(), "texture: no device-local memory type (bits 0x%x)", requirements.memoryTypeBits);
        return NO;
    }
    const VkMemoryAllocateInfo allocateInfo = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = requirements.size,
        .memoryTypeIndex = typeIndex,
    };
    result = allocateMemory(device, &allocateInfo, NULL, &_memory);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: vkAllocateMemory %d (size %llu)", result, requirements.size);
        _memory = VK_NULL_HANDLE;
        return NO;
    }
    _allocatedSize = requirements.size;
    result = bindMemory(device, _image, _memory, 0);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: vkBindImageMemory %d", result);
        return NO;
    }
    return [self transitionToGeneral];
}

// UNDEFINED → GENERAL. 기다리지 않는다: 이 이미지를 쓰는 제출은 모두 큐 순서상 이 뒤이고, 장벽의 두 번째 범위가
// 뒤의 모든 명령을 포함한다(ALL_COMMANDS).
- (BOOL)transitionToGeneral
{
    VVMetalRecording *recording = [VVMetalRecording recordingWithVulkan:_vulkan];
    PFN_vkCmdPipelineBarrier barrier = (PFN_vkCmdPipelineBarrier)[_vulkan deviceProcAddr:"vkCmdPipelineBarrier"];
    if (recording == nil || barrier == NULL) {
        os_log_error(VVMetalLog(), "texture: cannot record the initial layout transition");
        return NO;
    }
    const VkImageMemoryBarrier toGeneral = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = 0,
        .dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT,
        .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
        .newLayout = VK_IMAGE_LAYOUT_GENERAL,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = _image,
        .subresourceRange = {_formatInfo.aspects, 0, VK_REMAINING_MIP_LEVELS, 0, VK_REMAINING_ARRAY_LAYERS},
    };
    barrier(recording.commandBuffer, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0, NULL, 0, NULL, 1,
            &toGeneral);
    [recording retainObject:self];
    const VkResult result = [internalOf(_device) vvSubmitRecording:recording wait:NO];
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: initial layout transition not submitted (%d)", result);
        return NO;
    }
    return YES;
}

- (void)attachIOSurface:(IOSurfaceRef)iosurface plane:(NSUInteger)plane
{
    _iosurface = (IOSurfaceRef)CFRetain(iosurface);
    _plane = plane;
#ifdef VV_DEBUG
    if ((uint64_t)_width * _height >= kTimelineMinPixels) {
        VVMetalTraceTimeline([NSString stringWithFormat:@"surface image created %ux%u sid=%u plane=%lu", _width, _height,
                                                        IOSurfaceGetID(iosurface), (unsigned long)plane]);
    }
#endif
}

// texture buffer(WI-30.006): VkImage 없이 버퍼 메모리만 쓴다. CPU 접근은 버퍼 텍스처와 같은 길(surfaceRegion)을 쓴다.
- (void)useTexelBuffer:(VVMetalBuffer *)buffer offset:(NSUInteger)offset width:(uint32_t)width
{
    _width = width;
    _height = _depth = _mipLevels = _arrayLayers = 1;
    [self attachBuffer:buffer offset:offset bytesPerRow:width * _formatInfo.bytesPerPixel];
}

- (void)attachBuffer:(VVMetalBuffer *)buffer offset:(NSUInteger)offset bytesPerRow:(NSUInteger)bytesPerRow
{
    _backingBuffer = buffer;
    _backingOffset = offset;
    _backingRowBytes = bytesPerRow;
}

- (BOOL)copiedFromHost
{
    return _iosurface != NULL || _backingBuffer != nil;
}

- (id<MTLBuffer>)backingBuffer
{
    return _backingBuffer;
}

- (NSUInteger)backingOffset
{
    return _backingOffset;
}

- (NSUInteger)backingBytesPerRow
{
    return _backingRowBytes;
}

- (VkImageUsageFlags)imageUsage
{
    return _usage;
}

// 크기·IOSurface·평면은 찾는 열쇠가 같으므로 여기서는 형식과 용도만 본다. 색 이미지는 MUTABLE_FORMAT이라 텍셀 크기가 같으면
// 텍스처가 자기 형식의 뷰를 만들 수 있다. 용도는 이미지가 새 텍스처의 용도를 모두 가져야 한다.
- (BOOL)canShareWithFormat:(VVMetalFormatInfo)format usage:(VkImageUsageFlags)usage
{
    const BOOL sameFormat = format.format == _formatInfo.format;
    const BOOL viewCompatible = format.aspects == VK_IMAGE_ASPECT_COLOR_BIT && _formatInfo.aspects == VK_IMAGE_ASPECT_COLOR_BIT &&
                                format.bytesPerPixel == _formatInfo.bytesPerPixel;
    return (sameFormat || viewCompatible) && (_usage & usage) == usage;
}

- (void)dealloc
{
    if (_iosurface != NULL) {
#ifdef VV_DEBUG
        if ((uint64_t)_width * _height >= kTimelineMinPixels) {
            VVMetalTraceTimeline([NSString stringWithFormat:@"surface image released %ux%u sid=%u plane=%lu", _width, _height,
                                                            IOSurfaceGetID(_iosurface), (unsigned long)_plane]);
        }
#endif
        CFRelease(_iosurface);
    }
    if (_vulkan.deviceLost) {
        if (_counted) {
            gLiveImages--;
        }
        return;  // 장치 손실 뒤에는 Vulkan을 부르지 않는다(VVMetalVulkan.deviceLost)
    }
    const VkDevice device = _vulkan.device;
    const uint64_t freeStarted = VVMetalMeasureNow();
    if (_image != VK_NULL_HANDLE) {
        ((PFN_vkDestroyImage)[_vulkan deviceProcAddr:"vkDestroyImage"])(device, _image, NULL);
    }
    if (_memory != VK_NULL_HANDLE) {
        ((PFN_vkFreeMemory)[_vulkan deviceProcAddr:"vkFreeMemory"])(device, _memory, NULL);
    }
    if (freeStarted != 0) {
        VVMetalMeasureAdd(VVMetalMeasureFreeImage, VVMetalMeasureNow() - freeStarted, 0);
    }
    if (_counted) {
        gLiveImages--;
    }
}

- (VkImage)image
{
    return _image;
}

- (VVMetalFormatInfo)formatInfo
{
    return _formatInfo;
}

- (uint32_t)mipLevels
{
    return _mipLevels;
}

- (uint32_t)arrayLayers
{
    return _arrayLayers;
}

- (BOOL)cubeCompatible
{
    return _cubeCompatible;
}

- (IOSurfaceRef)iosurface
{
    return _iosurface;
}

- (VkDeviceSize)allocatedSize
{
    return _allocatedSize;
}

#pragma mark IOSurface 평면

- (void *)planeBaseAddress
{
    if (_backingBuffer != nil) {
        return (uint8_t *)_backingBuffer.contents + _backingOffset;
    }
    return IOSurfaceGetPlaneCount(_iosurface) == 0 ? IOSurfaceGetBaseAddress(_iosurface)
                                                   : IOSurfaceGetBaseAddressOfPlane(_iosurface, _plane);
}

- (size_t)planeBytesPerRow
{
    if (_backingBuffer != nil) {
        return _backingRowBytes;
    }
    return IOSurfaceGetPlaneCount(_iosurface) == 0 ? IOSurfaceGetBytesPerRow(_iosurface)
                                                   : IOSurfaceGetBytesPerRowOfPlane(_iosurface, _plane);
}

// 텍스처 크기만큼(마지막 줄은 너비까지만) 복사할 바이트 수
- (size_t)surfaceCopyLength
{
    return [self planeBytesPerRow] * (_height - 1) + (size_t)_width * _formatInfo.bytesPerPixel;
}

- (VkBufferImageCopy)surfaceCopyRegion
{
    return (VkBufferImageCopy){
        .bufferOffset = _backingBuffer != nil ? _backingOffset : 0,
        .bufferRowLength = (uint32_t)([self planeBytesPerRow] / _formatInfo.bytesPerPixel),
        .bufferImageHeight = 0,
        .imageSubresource = {_formatInfo.aspects, 0, 0, 1},
        .imageOffset = {0, 0, 0},
        .imageExtent = {_width, _height, 1},
    };
}

// CPU 접근: IOSurface(또는 버퍼) 메모리에서 바로 읽고 쓴다(내용이 그 메모리이므로).
- (void)surfaceRegion:(MTLRegion)region bytes:(void *)bytes bytesPerRow:(NSUInteger)bytesPerRow write:(BOOL)write
{
    if (_backingBuffer != nil) {
        uint8_t *base = [self planeBaseAddress];
        const size_t rowBytes = region.size.width * _formatInfo.bytesPerPixel;
        for (NSUInteger y = 0; y < region.size.height; y++) {
            uint8_t *line = base + (region.origin.y + y) * _backingRowBytes + region.origin.x * _formatInfo.bytesPerPixel;
            uint8_t *userLine = (uint8_t *)bytes + y * bytesPerRow;
            VVMetalStreamCopy(write ? line : userLine, write ? userLine : line, rowBytes);
        }
        if (write) {
            // NoCopy 흉내 버퍼면 사용자 메모리에 쓴 것을 복사본에도 반영한다
            [_backingBuffer didModifyRange:NSMakeRange(_backingOffset + region.origin.y * _backingRowBytes,
                                                       (region.size.height - 1) * _backingRowBytes +
                                                           (region.origin.x + region.size.width) * _formatInfo.bytesPerPixel)];
        }
        return;
    }
    const IOSurfaceLockOptions options = write ? 0 : kIOSurfaceLockReadOnly;
    const kern_return_t locked = IOSurfaceLock(_iosurface, options, NULL);
    if (locked != KERN_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: IOSurfaceLock 0x%x", locked);
        return;
    }
    uint8_t *base = [self planeBaseAddress];
    const size_t surfaceRow = [self planeBytesPerRow];
    const size_t rowBytes = region.size.width * _formatInfo.bytesPerPixel;
    for (NSUInteger y = 0; y < region.size.height; y++) {
        uint8_t *surfaceLine = base + (region.origin.y + y) * surfaceRow + region.origin.x * _formatInfo.bytesPerPixel;
        uint8_t *userLine = (uint8_t *)bytes + y * bytesPerRow;
        if (write) {
            memcpy(surfaceLine, userLine, rowBytes);
        } else {
            memcpy(userLine, surfaceLine, rowBytes);
        }
    }
    IOSurfaceUnlock(_iosurface, options, NULL);
}

#pragma mark VVMetalCopiedSurface

// IOSurface(ID)마다 기록했지만 아직 되돌리지 않은 GPU 결과 수(WI-19.003 측정, WI-26.003부터 측정이 켜져 있을 때만 셈). 같은 IOSurface를 감싼 이미지가 따로 있을 수
// 있어(WI-20.001에서 나눌 수 없는 경우) 이미지가 아니라 IOSurface ID로 센다. delta를 더한 뒤의 값을 돌려준다.
static int pendingDownloads(IOSurfaceRef surface, int delta)
{
    if (surface == NULL) {
        return 0;  // 버퍼 텍스처(WI-20.006)
    }
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static NSMutableDictionary<NSNumber *, NSNumber *> *counts;
    NSNumber *key = @(IOSurfaceGetID(surface));
    os_unfair_lock_lock(&lock);
    if (counts == nil) {
        counts = [NSMutableDictionary dictionary];
    }
    const int value = counts[key].intValue + delta;
    if (value > 0) {
        counts[key] = @(value);
    } else {
        [counts removeObjectForKey:key];
    }
    os_unfair_lock_unlock(&lock);
    return value;
}

// 버퍼 텍스처(WI-20.006): 버퍼 → 이미지를 GPU 복사로 기록한다. 버퍼를 기록에 붙잡아 NoCopy 흉내 버퍼면 사용자 메모리가
// 복사본에 반영되게 한다. 앞 쓰기가 되돌려지지 않았으면 IOSurface와 같은 이유로 건너뛴다.
- (id)recordBufferUploadInto:(VVMetalRecording *)recording
{
    [recording retainObject:_backingBuffer];
    if (_pendingWrites > 0) {
        return _backingBuffer;
    }
    PFN_vkCmdCopyBufferToImage copy = (PFN_vkCmdCopyBufferToImage)[recording deviceProcAddr:"vkCmdCopyBufferToImage"];
    if (copy == NULL) {
        os_log_error(VVMetalLog(), "texture: buffer texture upload not recorded");
        return nil;
    }
    const VkBufferImageCopy region = [self surfaceCopyRegion];
    copy(recording.commandBuffer, _backingBuffer.vkBuffer, _image, VK_IMAGE_LAYOUT_GENERAL, 1, &region);
    [recording barrierAfterCommand];
    return _backingBuffer;
}

- (id)vvRecordUploadInto:(VVMetalRecording *)recording
{
    if (_backingBuffer != nil) {
        return [self recordBufferUploadInto:recording];
    }
    PFN_vkCmdCopyBufferToImage copy = (PFN_vkCmdCopyBufferToImage)[recording deviceProcAddr:"vkCmdCopyBufferToImage"];
    if (copy == NULL) {
        os_log_error(VVMetalLog(), "texture: IOSurface upload not recorded");
        return nil;
    }
    // 앞 명령 버퍼의 쓰기가 아직 IOSurface로 되돌려지지 않았으면 이미지가 더 새롭다. 올리면 앞 결과를 지우므로(MA-77) 이미지를
    // 그대로 쓴다. 한 장치의 명령 버퍼는 한 Vulkan 큐에 커밋 순서로 제출되므로 GPU에서도 앞 쓰기 뒤에 실행된다. 올릴 것이
    // 없으면 임시 버퍼를 빌리지 않는다. 읽기만 하는 기록이 화면 크기 버퍼를 GPU 완료까지 잡아 커널의 창 몫을 채웠다(WI-29.006,
    // MA-131). 이 기록이 나중에 쓰면 vvDownloadStateFromUpload:이 빌린다.
    if (_pendingWrites > 0) {
        VVMetalCountSurfaceEvent(VVMetalSurfaceSkippedUpload);
        return [NSNull null];
    }
    // 앞에서 맞춘 뒤 IOSurface가 바뀌지 않았으면(seed 그대로) 이미지가 이미 같은 내용이다(WI-26.005).
    os_unfair_lock_lock(&_seedLock);
    const BOOL unchanged = _seedValid && IOSurfaceGetSeed(_iosurface) == _syncedSeed;
    os_unfair_lock_unlock(&_seedLock);
    if (unchanged) {
        VVMetalCountSurfaceEvent(VVMetalSurfaceUnchangedUpload);
        return [NSNull null];
    }
    VVMetalStagingLease *lease = [[internalOf(_device) vvStagingPool] leaseWithLength:[self surfaceCopyLength]];
    if (lease == nil) {
        os_log_error(VVMetalLog(), "texture: IOSurface upload not recorded");
        return nil;
    }
    const uint64_t started = VVMetalMeasureNow();
    if (started != 0 && pendingDownloads(_iosurface, 0) > 0) {
        VVMetalCountSurfaceEvent(VVMetalSurfaceStaleUpload);
    }
    uint32_t seed = 0;
    const kern_return_t locked = IOSurfaceLock(_iosurface, kIOSurfaceLockReadOnly, &seed);
    if (locked != KERN_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: IOSurfaceLock 0x%x, upload not recorded", locked);
        return nil;
    }
    VVMetalStreamCopy(lease.contents, [self planeBaseAddress], [self surfaceCopyLength]);
    IOSurfaceUnlock(_iosurface, kIOSurfaceLockReadOnly, NULL);
    // 기록한 복사가 GPU에서 실행되면 이미지는 이 seed의 내용이다. 앞선 GPU 쓰기는 없으므로(_pendingWrites 0) 바로 기록한다.
    os_unfair_lock_lock(&_seedLock);
    _syncedSeed = seed;
    _seedValid = YES;
    os_unfair_lock_unlock(&_seedLock);
    if (started != 0) {
        VVMetalMeasureAdd(VVMetalMeasureSurfaceUpload, VVMetalMeasureNow() - started, [self surfaceCopyLength]);
    }
    const VkBufferImageCopy region = [self surfaceCopyRegion];
    copy(recording.commandBuffer, lease.buffer.vkBuffer, _image, VK_IMAGE_LAYOUT_GENERAL, 1, &region);
    [recording barrierAfterCommand];
    return lease;
}

- (id)vvDownloadStateFromUpload:(id)state
{
    if (state != [NSNull null]) {
        return state;
    }
    VVMetalStagingLease *lease = [[internalOf(_device) vvStagingPool] leaseWithLength:[self surfaceCopyLength]];
    if (lease == nil) {
        os_log_error(VVMetalLog(), "texture: no staging buffer for the IOSurface download");
    }
    return lease;
}

- (void)vvRecordDownloadInto:(VVMetalRecording *)recording state:(id)state
{
    PFN_vkCmdCopyImageToBuffer copy = (PFN_vkCmdCopyImageToBuffer)[recording deviceProcAddr:"vkCmdCopyImageToBuffer"];
    const VkBufferImageCopy region = [self surfaceCopyRegion];
    // 버퍼 텍스처는 버퍼로 바로 되돌린다(NoCopy 흉내 버퍼의 사용자 메모리에는 보이지 않음, METAL-DESIGN §3.3)
    const VkBuffer target = _backingBuffer != nil ? _backingBuffer.vkBuffer : ((VVMetalStagingLease *)state).buffer.vkBuffer;
    copy(recording.commandBuffer, _image, VK_IMAGE_LAYOUT_GENERAL, target, 1, &region);
}

- (void)vvBeginWrite
{
    _pendingWrites++;
    if (VVMetalMeasuring()) {
        pendingDownloads(_iosurface, 1);
    }
}

// 되돌리기를 끝냈거나 버렸을 때. 복사가 끝난 뒤에 불러야 그 사이의 올리기가 낡은 내용을 읽지 않는다.
- (void)endWrite
{
    _pendingWrites--;
    if (VVMetalMeasuring()) {
        pendingDownloads(_iosurface, -1);
    }
}

- (void)vvAbandonWrite
{
    // GPU가 이미지에 일부만 썼을 수 있다. 다음 올리기는 IOSurface에서 다시 맞춘다(WI-26.005).
    os_unfair_lock_lock(&_seedLock);
    _seedValid = NO;
    os_unfair_lock_unlock(&_seedLock);
    [self endWrite];
}

- (void)vvCompleteDownloadWithState:(id)state
{
    if (_backingBuffer != nil) {
        [self endWrite];  // GPU가 버퍼에 바로 썼다
        return;
    }
    VVMetalStagingLease *lease = state;
    const uint64_t started = VVMetalMeasureNow();
    const kern_return_t locked = IOSurfaceLock(_iosurface, 0, NULL);
    if (locked != KERN_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: IOSurfaceLock 0x%x, GPU result not written back", locked);
        os_unfair_lock_lock(&_seedLock);
        _seedValid = NO;  // 이미지가 IOSurface보다 새롭다
        os_unfair_lock_unlock(&_seedLock);
        [self endWrite];
        return;
    }
    VVMetalStreamCopy([self planeBaseAddress], lease.contents, [self surfaceCopyLength]);
#ifdef VV_DEBUG
    if (_plane == 0) {
        VVMetalTraceDumpSurface(IOSurfaceGetID(_iosurface), [self planeBaseAddress], IOSurfaceGetWidth(_iosurface),
                                IOSurfaceGetHeight(_iosurface), IOSurfaceGetBytesPerRow(_iosurface), IOSurfaceGetPixelFormat(_iosurface));
    }
#endif
    IOSurfaceUnlock(_iosurface, 0, NULL);
    // 되돌린 뒤 IOSurface는 이미지와 같다. 쓰기 잠금을 풀면 seed가 바뀌므로 푼 뒤의 값을 기록한다. 푼 직후 다른 쪽이 쓰면
    // 그 쓰기를 놓칠 수 있지만, 같은 IOSurface에 우리 결과와 다른 쪽의 CPU 쓰기가 동시에 오는 경우는 순서가 정해지지 않는다.
    os_unfair_lock_lock(&_seedLock);
    _syncedSeed = IOSurfaceGetSeed(_iosurface);
    _seedValid = YES;
    os_unfair_lock_unlock(&_seedLock);
    [self endWrite];
    if (started != 0) {
        VVMetalMeasureAdd(VVMetalMeasureSurfaceDownload, VVMetalMeasureNow() - started, [self surfaceCopyLength]);
    }
}

@end

#pragma mark - VVMetalTexture

@implementation VVMetalTexture {
    id<MTLDevice> _device;
    VVMetalHeapAllocation *_heapAllocation;  // 힙이 만든 자원이면 그 자리(해제 때 힙에 돌려줌, WI-29.004)
    VVMetalImage *_image;
    VVMetalTexture *_parent;
    MTLPixelFormat _pixelFormat;
    VVMetalFormatInfo _formatInfo;
    MTLTextureType _textureType;
    NSUInteger _width;
    NSUInteger _height;
    NSUInteger _depth;  // 3D 텍스처(WI-19.001), 그 밖에는 1
    NSUInteger _mipmapLevelCount;
    NSUInteger _sliceCount;
    uint32_t _baseLevel;
    uint32_t _baseLayer;
    NSUInteger _parentRelativeLevel;
    NSUInteger _parentRelativeSlice;
    MTLResourceOptions _options;
    MTLTextureUsage _usage;
    MTLTextureSwizzleChannels _swizzle;
    BOOL _allowGPUOptimizedContents;
    NSUInteger _iosurfacePlane;
    BOOL _ownsBuffer;  // 장치가 만든 texture buffer: 버퍼를 안에서 만들었다
    VkBufferView _texelView;  // _viewLock
    uint32_t _heapSlot;       // _viewLock. argument buffer 배열의 번호, 0이면 넣지 않음(WI-30.010)
    NSString *_label;
    int _responsibleProcess;
    os_unfair_lock _viewLock;
    NSMutableDictionary<NSNumber *, NSNumber *> *_views;  // 열쇠(종류·level·slice) → VkImageView
}

// 렌더 패스 서술자는 Metal 검증이 켜져 있으면 텍스처가 내부 프로토콜 MTLTextureImplementation을 따르는지 확인한다(WI-29.011, MA-138).
// SDK에 없는 프로토콜이라 실행 중에 붙인다. 없는 macOS 버전에서는 아무 일도 하지 않는다.
+ (void)initialize
{
    Protocol *implementation = objc_getProtocol("MTLTextureImplementation");
    if (self == [VVMetalTexture class] && implementation != nil) {
        class_addProtocol(self, implementation);
    }
}

// sparse 텍스처는 없다(검증 레이어가 묻는다)
- (BOOL)isSparse
{
    return NO;
}

// 위 프로토콜이 요구하는 단 하나의 추가 메서드: 들여쓴 설명(검증 레이어의 오류 문구에 쓰임)
- (NSString *)formattedDescription:(NSUInteger)indent
{
    NSString *padding = [@"" stringByPaddingToLength:indent withString:@" " startingAtIndex:0];
    return [NSString stringWithFormat:@"%@%@ type %lu format %lu %lux%lux%lu levels %lu usage 0x%lx storage %lu", padding, [super description],
                                      (unsigned long)self.textureType, (unsigned long)self.pixelFormat, (unsigned long)self.width,
                                      (unsigned long)self.height, (unsigned long)self.depth, (unsigned long)self.mipmapLevelCount,
                                      (unsigned long)self.usage, (unsigned long)self.storageMode];
}

static BOOL storageModeSupported(MTLStorageMode mode)
{
    return mode == MTLStorageModeShared || mode == MTLStorageModeManaged || mode == MTLStorageModePrivate;
}

static BOOL isMultisampleType(MTLTextureType type)
{
    return type == MTLTextureType2DMultisample || type == MTLTextureType2DMultisampleArray;
}

// 서술자를 검사하고 VkImageUsageFlags를 고른다. 옮길 수 없으면 이유, 되면 nil.
static NSString *checkDescriptor(MTLTextureDescriptor *d, VVMetalVulkan *vulkan, VVMetalFormatInfo *format, VkImageUsageFlags *usage)
{
    if (d == nil) {
        return @"nil descriptor";
    }
    if (!VVMetalFormatLookup(d.pixelFormat, format)) {
        return [NSString stringWithFormat:@"pixel format %lu", (unsigned long)d.pixelFormat];
    }
    const MTLTextureType type = d.textureType;
    if (type != MTLTextureType2D && type != MTLTextureType2DArray && type != MTLTextureTypeCube && type != MTLTextureType3D &&
        type != MTLTextureType1D && type != MTLTextureType1DArray &&
        !(type == MTLTextureTypeCubeArray && vulkan.features.imageCubeArray) && !isMultisampleType(type)) {
        return [NSString stringWithFormat:@"texture type %lu", (unsigned long)type];
    }
    const BOOL volume = type == MTLTextureType3D;
    const BOOL line = type == MTLTextureType1D || type == MTLTextureType1DArray;  // WI-22.003
    const BOOL multisampled = isMultisampleType(type);  // WI-30.007
    if (multisampled ? (d.sampleCount < 2 || d.sampleCount > 64 || (vulkan.features.sampleCounts & d.sampleCount) == 0 ||
                        (d.sampleCount & (d.sampleCount - 1)) != 0)
                     : d.sampleCount != 1) {
        return [NSString stringWithFormat:@"sample count %lu", (unsigned long)d.sampleCount];
    }
    if (multisampled && (d.storageMode != MTLStorageModePrivate || d.mipmapLevelCount != 1 || (d.usage & MTLTextureUsageShaderWrite) != 0 ||
                         format->compressed || format->alphaOnly)) {
        return @"multisample texture that is not private, or with mipmaps, shader writes, or a compressed or A8 format";
    }
    const NSUInteger maxDimension = volume ? kMaxTextureDimension3D : kMaxTextureDimension;
    if (d.width < 1 || d.height < 1 || d.width > maxDimension || d.height > maxDimension || d.depth < 1 ||
        d.depth > (volume ? kMaxTextureDimension3D : 1)) {
        return [NSString stringWithFormat:@"size %lux%lux%lu", (unsigned long)d.width, (unsigned long)d.height,
                                          (unsigned long)d.depth];
    }
    const BOOL cube = type == MTLTextureTypeCube || type == MTLTextureTypeCubeArray;
    if (cube && d.width != d.height) {
        return @"cube with width != height";
    }
    if (line && d.height != 1) {
        return [NSString stringWithFormat:@"1D texture with height %lu", (unsigned long)d.height];
    }
    const BOOL array = type == MTLTextureType2DArray || type == MTLTextureType1DArray || type == MTLTextureTypeCubeArray ||
                       type == MTLTextureType2DMultisampleArray;
    if (d.arrayLength < 1 || d.arrayLength > kMaxArrayLength / (type == MTLTextureTypeCubeArray ? kCubeFaces : 1) || (!array && d.arrayLength != 1)) {
        return [NSString stringWithFormat:@"array length %lu", (unsigned long)d.arrayLength];
    }
    if (d.mipmapLevelCount < 1 || d.mipmapLevelCount > fullMipCount(d.width, d.height, d.depth)) {
        return [NSString stringWithFormat:@"mipmap level count %lu", (unsigned long)d.mipmapLevelCount];
    }
    if (!storageModeSupported(d.storageMode)) {
        return [NSString stringWithFormat:@"storage mode %lu", (unsigned long)d.storageMode];
    }
    if (volume && (d.usage & MTLTextureUsageRenderTarget) != 0) {
        return @"3D texture as a render target";  // 렌더 대상은 2D 뷰가 필요하다(이 Phase 범위 밖, PHASE-PLAN-19)
    }
    if (line && (d.usage & MTLTextureUsageRenderTarget) != 0) {
        return @"1D texture as a render target";  // 렌더 대상은 2D 뷰가 필요하다(WI-22.003 범위 밖)
    }
    if (format->compressed) {
        if (!vulkan.features.textureCompressionBC) {
            return [NSString stringWithFormat:@"pixel format %lu (the device has no BC support)", (unsigned long)d.pixelFormat];
        }
        // 3D BC(WI-32.005)는 장치가 그 형식의 3D 이미지를 만들 수 있을 때만. 블록은 4×4×1이라 깊이는 그대로다
        if (line || (volume && ![vulkan supports3DImageForFormat:format->format
                                                           usage:VK_IMAGE_USAGE_SAMPLED_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
                                                                 VK_IMAGE_USAGE_TRANSFER_DST_BIT])) {
            return [NSString stringWithFormat:@"compressed format with texture type %lu", (unsigned long)type];
        }
        if ((d.usage & (MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite)) != 0) {
            return @"compressed texture as a render target or shader-write texture";
        }
    }
    // ASTC(WI-32.005): 2D 계열만, 렌더 대상·셰이더 쓰기·다중 표본은 거절(블록을 풀어 담는 저장 형식이라 쓰면 ASTC가 아니다)
    if (format->astcWidth != 0 &&
        (volume || line || multisampled || (d.usage & (MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite)) != 0)) {
        return [NSString stringWithFormat:@"ASTC texture of type %lu or as a render target or shader-write texture", (unsigned long)type];
    }
    if (format->alphaOnly && (d.usage & (MTLTextureUsageRenderTarget | MTLTextureUsageShaderWrite)) != 0) {
        return @"A8Unorm texture as a render target or shader-write texture";  // 알파가 R 채널에 쓰일 것이라 맞지 않음
    }
    const VkFormatFeatureFlags features = [vulkan optimalTilingFeaturesForFormat:format->format];
    const VkFormatFeatureFlags transfer = VK_FORMAT_FEATURE_TRANSFER_SRC_BIT | VK_FORMAT_FEATURE_TRANSFER_DST_BIT;
    if ((features & transfer) != transfer) {
        return [NSString stringWithFormat:@"format %d has no transfer support (features 0x%x)", format->format, features];
    }
    const BOOL color = format->aspects == VK_IMAGE_ASPECT_COLOR_BIT;
    const VkFormatFeatureFlags attachmentFeature =
        color ? VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT : VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT;
    const MTLTextureUsage requested = d.usage;
    const BOOL any = requested == MTLTextureUsageUnknown;  // Metal: 아무 용도로나 쓸 수 있음
    // 표본·첨부는 장치가 지원하면 늘 켠다(CAMetalLayer 등이 선언과 다르게 쓸 수 있어 관대하게). 저장 이미지는 요청할 때만
    // 켠다(형식이 제한될 수 있음).
    *usage = VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    if (format->alphaOnly) {
        if ((features & VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT) == 0) {
            return @"A8Unorm (R8) cannot be sampled";
        }
        *usage |= VK_IMAGE_USAGE_SAMPLED_BIT;
        return nil;
    }
    if ((features & VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT) != 0) {
        *usage |= VK_IMAGE_USAGE_SAMPLED_BIT;
    } else if ((requested & MTLTextureUsageShaderRead) != 0) {
        return [NSString stringWithFormat:@"format %d cannot be sampled", format->format];
    }
    if ((features & attachmentFeature) != 0 && !volume && !line) {
        *usage |= color ? VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT : VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT;
    } else if ((requested & MTLTextureUsageRenderTarget) != 0) {
        return [NSString stringWithFormat:@"format %d cannot be a render target", format->format];
    }
    if (multisampled) {
        const VkImageCreateFlags flags = color ? VK_IMAGE_CREATE_MUTABLE_FORMAT_BIT : 0;
        if (([vulkan sampleCountsForFormat:format->format usage:*usage flags:flags] & d.sampleCount) == 0) {
            return [NSString stringWithFormat:@"format %d with %lu samples", format->format, (unsigned long)d.sampleCount];
        }
        return nil;  // 셰이더 쓰기는 없다
    }
    if ((requested & MTLTextureUsageShaderWrite) != 0 || any) {
        if ((features & VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT) != 0) {
            *usage |= VK_IMAGE_USAGE_STORAGE_BIT;
        } else if (!any) {
            return [NSString stringWithFormat:@"format %d cannot be written by shaders", format->format];
        }
    }
    return nil;
}

// 장치 안에서 같은 IOSurface(ID·평면·크기)를 감싼 텍스처가 나눠 쓰는 이미지(WI-20.001, MA-77). 따로 만들면 한 이미지의 GPU
// 결과가 IOSurface로 되돌려지기 전에 다른 이미지가 낡은 IOSurface를 올린다. 값은 약한 참조라 텍스처가 모두 사라지면 빠진다.
// 이미지가 IOSurface를 붙잡으므로 살아 있는 동안 ID는 다른 IOSurface에 다시 쓰이지 않는다.
static os_unfair_lock gSurfaceImageLock = OS_UNFAIR_LOCK_INIT;
static NSMapTable<NSString *, VVMetalImage *> *gSurfaceImages;

static NSString *surfaceImageKey(id<MTLDevice> device, IOSurfaceRef iosurface, NSUInteger plane, NSUInteger width, NSUInteger height)
{
    return [NSString stringWithFormat:@"%p/%u/%lu/%lux%lu", (__bridge void *)device, IOSurfaceGetID(iosurface), (unsigned long)plane,
                                      (unsigned long)width, (unsigned long)height];
}

// 나눠 쓸 수 있는 살아 있는 이미지. 없으면 nil.
static VVMetalImage *sharedSurfaceImage(NSString *key, VVMetalFormatInfo format, VkImageUsageFlags usage)
{
    os_unfair_lock_lock(&gSurfaceImageLock);
    VVMetalImage *image = [gSurfaceImages objectForKey:key];
    os_unfair_lock_unlock(&gSurfaceImageLock);
    if (image == nil) {
        return nil;
    }
    if (![image canShareWithFormat:format usage:usage]) {
        // 따로 만든다. 그 두 이미지 사이에서는 낡은 올리기가 남는다(debug 측정의 staleSurfaceUploads).
        os_log_info(VVMetalLog(), "texture (IOSurface): image not shared (format %d usage 0x%x, image format %d)", format.format,
                    usage, image.formatInfo.format);
        VVMetalCountSurfaceEvent(VVMetalSurfaceSeparateImage);
        return nil;
    }
    VVMetalCountSurfaceEvent(VVMetalSurfaceSharedImage);
    return image;
}

// 처음 만든 이미지만 둔다(나눌 수 없어 따로 만든 이미지는 넣지 않음). 동시에 만들어 이미 있으면 그대로 둔다.
static void registerSurfaceImage(NSString *key, VVMetalImage *image)
{
    os_unfair_lock_lock(&gSurfaceImageLock);
    if (gSurfaceImages == nil) {
        gSurfaceImages = [NSMapTable strongToWeakObjectsMapTable];
    }
    if ([gSurfaceImages objectForKey:key] == nil) {
        [gSurfaceImages setObject:image forKey:key];
    }
    os_unfair_lock_unlock(&gSurfaceImageLock);
}

static NSUInteger sliceCountOf(MTLTextureType type, NSUInteger arrayLength)
{
    if (type == MTLTextureTypeCubeArray) {
        return kCubeFaces * arrayLength;
    }
    const BOOL array = type == MTLTextureType2DArray || type == MTLTextureType1DArray || type == MTLTextureType2DMultisampleArray;
    return type == MTLTextureTypeCube ? kCubeFaces : array ? arrayLength : 1;
}

// texture buffer(WI-30.006). 내용은 버퍼 메모리이고 셰이더는 texel buffer 뷰로 바로 읽고 쓴다(복사 없음).
+ (instancetype)texelBufferWithDevice:(id<MTLDevice>)device
                           descriptor:(MTLTextureDescriptor *)d
                               buffer:(VVMetalBuffer *)buffer
                               offset:(NSUInteger)offset
{
    VVMetalVulkan *vulkan = [internalOf(device) vvVulkan];
    VVMetalFormatInfo format;
    NSString *reason = nil;
    if (!VVMetalFormatLookup(d.pixelFormat, &format) || format.aspects != VK_IMAGE_ASPECT_COLOR_BIT || format.compressed ||
        format.alphaOnly) {
        reason = [NSString stringWithFormat:@"pixel format %lu", (unsigned long)d.pixelFormat];
    } else if (d.width < 1 || d.width > kMaxTexelBufferWidth || d.height != 1 || d.depth != 1 || d.arrayLength != 1 || d.mipmapLevelCount != 1 ||
               d.sampleCount != 1 || !storageModeSupported(d.storageMode) || (d.usage & MTLTextureUsageRenderTarget) != 0) {
        reason = [NSString stringWithFormat:@"descriptor (%lux%lu, usage 0x%lx)", (unsigned long)d.width, (unsigned long)d.height, (unsigned long)d.usage];
    } else if (d.swizzle.red != MTLTextureSwizzleRed || d.swizzle.green != MTLTextureSwizzleGreen ||
               d.swizzle.blue != MTLTextureSwizzleBlue || d.swizzle.alpha != MTLTextureSwizzleAlpha) {
        reason = @"swizzle";  // VkBufferView에는 스위즐이 없다
    } else {
        const VkFormatFeatureFlags features = [vulkan bufferFeaturesForFormat:format.format];
        const BOOL writes = (d.usage & MTLTextureUsageShaderWrite) != 0;
        if ((features & VK_FORMAT_FEATURE_UNIFORM_TEXEL_BUFFER_BIT) == 0 ||
            (writes && (features & VK_FORMAT_FEATURE_STORAGE_TEXEL_BUFFER_BIT) == 0)) {
            reason = [NSString stringWithFormat:@"format %d has no texel buffer support (features 0x%x)", format.format, features];
        }
    }
    const NSUInteger length = reason == nil ? d.width * format.bytesPerPixel : 0;
    const BOOL owned = buffer == nil;
    if (reason == nil && owned) {
        buffer = (VVMetalBuffer *)[device newBufferWithLength:length options:d.resourceOptions];
        reason = buffer == nil ? @"buffer not created" : nil;
    }
    if (reason == nil && (offset % kTexelBufferAlignment != 0 || offset > buffer.length || length > buffer.length - offset)) {
        reason = [NSString stringWithFormat:@"offset %lu does not fit (buffer %lu)", (unsigned long)offset, (unsigned long)buffer.length];
    }
    if (reason != nil) {
        os_log_error(VVMetalLog(), "texture buffer not created: %{public}@", reason);
        return nil;
    }
    VVMetalImage *image = [[VVMetalImage alloc] initWithDevice:device formatInfo:format];
    [image useTexelBuffer:buffer offset:offset width:(uint32_t)d.width];
    VVMetalTexture *texture = [[VVMetalTexture alloc] initWithDevice:device image:image];
    texture->_ownsBuffer = owned;
    texture->_pixelFormat = d.pixelFormat;
    texture->_formatInfo = format;
    texture->_textureType = MTLTextureTypeTextureBuffer;
    texture->_width = d.width;
    texture->_height = 1;
    texture->_mipmapLevelCount = 1;
    texture->_sliceCount = 1;
    texture->_options = d.resourceOptions;
    texture->_usage = d.usage;
    texture->_allowGPUOptimizedContents = d.allowGPUOptimizedContents;
    return texture;
}

+ (instancetype)textureWithDevice:(id<MTLDevice>)device descriptor:(MTLTextureDescriptor *)descriptor
{
    if (descriptor.textureType == MTLTextureTypeTextureBuffer) {
        return [self texelBufferWithDevice:device descriptor:descriptor buffer:nil offset:0];
    }
    return [self textureWithDevice:device descriptor:descriptor iosurface:NULL plane:0];
}

+ (instancetype)textureWithDevice:(id<MTLDevice>)device
                       descriptor:(MTLTextureDescriptor *)descriptor
                        iosurface:(IOSurfaceRef)iosurface
                            plane:(NSUInteger)plane
{
    VVMetalVulkan *vulkan = [internalOf(device) vvVulkan];
    if (vulkan.deviceLost) {
        os_log_error(VVMetalLog(), "texture not created: device lost");
        return nil;
    }
    VVMetalFormatInfo format;
    VkImageUsageFlags usage = 0;
    NSString *reason = checkDescriptor(descriptor, vulkan, &format, &usage);
    if (reason == nil && iosurface != NULL) {
        reason = [self checkIOSurface:iosurface plane:plane descriptor:descriptor format:format];
    }
    if (reason != nil) {
        os_log_error(VVMetalLog(), "texture%{public}s not created: %{public}@", iosurface != NULL ? " (IOSurface)" : "", reason);
        return nil;
    }
    const NSUInteger slices = sliceCountOf(descriptor.textureType, descriptor.arrayLength);
    NSString *surfaceKey =
        iosurface != NULL ? surfaceImageKey(device, iosurface, plane, descriptor.width, descriptor.height) : nil;
    VVMetalImage *image = surfaceKey != nil ? sharedSurfaceImage(surfaceKey, format, usage) : nil;
    if (image == nil) {
        image = [[VVMetalImage alloc] initWithDevice:device formatInfo:format];
        image.sampleCount = (uint32_t)descriptor.sampleCount;
        image.oneDimensional = descriptor.textureType == MTLTextureType1D || descriptor.textureType == MTLTextureType1DArray;
        if (![image createWithWidth:(uint32_t)descriptor.width
                             height:(uint32_t)descriptor.height
                              depth:(uint32_t)descriptor.depth
                          mipLevels:(uint32_t)descriptor.mipmapLevelCount
                        arrayLayers:(uint32_t)slices
                               cube:descriptor.textureType == MTLTextureTypeCube || descriptor.textureType == MTLTextureTypeCubeArray
                              usage:usage]) {
            return nil;  // VVMetalImage의 dealloc이 만든 데까지 해제한다
        }
        if (iosurface != NULL) {
            [image attachIOSurface:iosurface plane:plane];
            registerSurfaceImage(surfaceKey, image);
        }
    }
    VVMetalTexture *texture = [[VVMetalTexture alloc] initWithDevice:device image:image];
    texture->_pixelFormat = descriptor.pixelFormat;
    texture->_formatInfo = format;
    texture->_textureType = descriptor.textureType;
    texture->_width = descriptor.width;
    texture->_height = descriptor.height;
    texture->_depth = descriptor.depth;
    texture->_mipmapLevelCount = descriptor.mipmapLevelCount;
    texture->_sliceCount = slices;
    texture->_options = descriptor.resourceOptions;
    texture->_usage = descriptor.usage;
    texture->_swizzle = descriptor.swizzle;
    texture->_allowGPUOptimizedContents = descriptor.allowGPUOptimizedContents;
    texture->_iosurfacePlane = plane;
#ifdef VV_DEBUG
    VVMetalTraceDraw([NSString stringWithFormat:@"texture format=%lu type=%lu usage=0x%lx storage=%lu swizzle=%u,%u,%u,%u iosurface=%d",
                                                 (unsigned long)descriptor.pixelFormat, (unsigned long)descriptor.textureType,
                                                 (unsigned long)descriptor.usage, (unsigned long)descriptor.storageMode,
                                                 descriptor.swizzle.red, descriptor.swizzle.green, descriptor.swizzle.blue,
                                                 descriptor.swizzle.alpha, iosurface != NULL]);
#endif
    os_log_debug(VVMetalLog(), "texture created: format=%lu type=%lu %lux%lu levels=%lu slices=%lu usage=0x%lx iosurface=%d",
                 (unsigned long)descriptor.pixelFormat, (unsigned long)descriptor.textureType, (unsigned long)descriptor.width,
                 (unsigned long)descriptor.height, (unsigned long)descriptor.mipmapLevelCount, (unsigned long)slices,
                 (unsigned long)descriptor.usage, iosurface != NULL);
    return texture;
}

+ (instancetype)textureWithDevice:(id<MTLDevice>)device
                       descriptor:(MTLTextureDescriptor *)descriptor
                           buffer:(id<MTLBuffer>)buffer
                           offset:(NSUInteger)offset
                      bytesPerRow:(NSUInteger)bytesPerRow
{
    if (descriptor.textureType == MTLTextureTypeTextureBuffer) {
        if (![(id)buffer isKindOfClass:[VVMetalBuffer class]]) {
            os_log_error(VVMetalLog(), "texture buffer not created: buffer from another device");
            return nil;
        }
        return [self texelBufferWithDevice:device descriptor:descriptor buffer:(VVMetalBuffer *)buffer offset:offset];
    }
    VVMetalVulkan *vulkan = [internalOf(device) vvVulkan];
    VVMetalFormatInfo format;
    VkImageUsageFlags usage = 0;
    NSString *reason = vulkan.deviceLost ? @"device lost" : checkDescriptor(descriptor, vulkan, &format, &usage);
    if (reason == nil) {
        const NSUInteger bpp = format.bytesPerPixel;
        if (![(id)buffer isKindOfClass:[VVMetalBuffer class]] || buffer.storageMode == MTLStorageModePrivate) {
            reason = @"buffer from another device or private storage";
        } else if (descriptor.textureType != MTLTextureType2D || descriptor.mipmapLevelCount != 1 ||
                   format.aspects != VK_IMAGE_ASPECT_COLOR_BIT || format.compressed) {
            reason = @"buffer texture must be a 2D color texture without mipmaps";
        } else if (offset % bpp != 0 || bytesPerRow % bpp != 0 || bytesPerRow < descriptor.width * bpp ||
                   offset > buffer.length ||
                   bytesPerRow * (descriptor.height - 1) + descriptor.width * bpp > buffer.length - offset) {
            reason = [NSString stringWithFormat:@"offset %lu or bytesPerRow %lu does not fit (buffer %lu)", (unsigned long)offset,
                                                (unsigned long)bytesPerRow, (unsigned long)buffer.length];
        }
    }
    if (reason != nil) {
        os_log_error(VVMetalLog(), "texture (buffer) not created: %{public}@", reason);
        return nil;
    }
    VVMetalImage *image = [[VVMetalImage alloc] initWithDevice:device formatInfo:format];
    if (![image createWithWidth:(uint32_t)descriptor.width height:(uint32_t)descriptor.height depth:1 mipLevels:1 arrayLayers:1
                           cube:NO
                          usage:usage]) {
        return nil;
    }
    [image attachBuffer:(VVMetalBuffer *)buffer offset:offset bytesPerRow:bytesPerRow];
    VVMetalTexture *texture = [[VVMetalTexture alloc] initWithDevice:device image:image];
    texture->_pixelFormat = descriptor.pixelFormat;
    texture->_formatInfo = format;
    texture->_textureType = MTLTextureType2D;
    texture->_width = descriptor.width;
    texture->_height = descriptor.height;
    texture->_depth = 1;
    texture->_mipmapLevelCount = 1;
    texture->_sliceCount = 1;
    texture->_options = descriptor.resourceOptions;
    texture->_usage = descriptor.usage;
    texture->_swizzle = descriptor.swizzle;
    texture->_allowGPUOptimizedContents = descriptor.allowGPUOptimizedContents;
    return texture;
}

+ (NSString *)checkIOSurface:(IOSurfaceRef)iosurface
                       plane:(NSUInteger)plane
                  descriptor:(MTLTextureDescriptor *)d
                      format:(VVMetalFormatInfo)format
{
    const size_t planes = IOSurfaceGetPlaneCount(iosurface);
    if ((planes == 0 && plane != 0) || (planes > 0 && plane >= planes)) {
        return [NSString stringWithFormat:@"plane %lu of %zu", (unsigned long)plane, planes];
    }
    if (d.textureType != MTLTextureType2D || d.mipmapLevelCount != 1) {
        return @"IOSurface texture must be 2D without mipmaps";
    }
    if (format.aspects != VK_IMAGE_ASPECT_COLOR_BIT || format.compressed) {
        return @"IOSurface texture with a depth, stencil or compressed format";
    }
    const size_t width = planes == 0 ? IOSurfaceGetWidth(iosurface) : IOSurfaceGetWidthOfPlane(iosurface, plane);
    const size_t height = planes == 0 ? IOSurfaceGetHeight(iosurface) : IOSurfaceGetHeightOfPlane(iosurface, plane);
    const size_t element = planes == 0 ? IOSurfaceGetBytesPerElement(iosurface)
                                        : IOSurfaceGetBytesPerElementOfPlane(iosurface, plane);
    const size_t bytesPerRow = planes == 0 ? IOSurfaceGetBytesPerRow(iosurface) : IOSurfaceGetBytesPerRowOfPlane(iosurface, plane);
    if (d.width > width || d.height > height) {
        return [NSString stringWithFormat:@"texture %lux%lu larger than surface %zux%zu", (unsigned long)d.width,
                                          (unsigned long)d.height, width, height];
    }
    if (element != format.bytesPerPixel || bytesPerRow % format.bytesPerPixel != 0) {
        return [NSString stringWithFormat:@"surface element %zu bytes, row %zu bytes, format texel %u bytes", element, bytesPerRow,
                                          format.bytesPerPixel];
    }
    return nil;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device image:(VVMetalImage *)image
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _image = image;
    _depth = 1;
    _swizzle = MTLTextureSwizzleChannelsMake(MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue,
                                             MTLTextureSwizzleAlpha);
    _viewLock = OS_UNFAIR_LOCK_INIT;
    _views = [NSMutableDictionary dictionary];
    return self;
}

- (void)dealloc
{
    VVMetalVulkan *vulkan = [internalOf(_device) vvVulkan];
    if (_heapSlot != 0) {
        [vulkan.resourceHeap removeTexture:_heapSlot];
    }
    if ((_views.count == 0 && _texelView == VK_NULL_HANDLE) || vulkan.deviceLost) {
        return;  // 장치 손실 뒤에는 Vulkan을 부르지 않는다(VVMetalVulkan.deviceLost)
    }
    PFN_vkDestroyImageView destroy = (PFN_vkDestroyImageView)[vulkan deviceProcAddr:"vkDestroyImageView"];
    for (NSNumber *view in _views.allValues) {
        destroy(vulkan.device, (VkImageView)view.unsignedLongLongValue, NULL);
    }
    if (_texelView != VK_NULL_HANDLE) {
        ((PFN_vkDestroyBufferView)[vulkan deviceProcAddr:"vkDestroyBufferView"])(vulkan.device, _texelView, NULL);
    }
}

#pragma mark 이미지 뷰 (WI-15.006)

typedef enum { VVViewSampled = 0, VVViewStorage = 1, VVViewAttachment = 2 } VVViewKind;

static VkComponentSwizzle componentSwizzle(MTLTextureSwizzle swizzle, BOOL alphaOnly)
{
    if (alphaOnly) {
        // A8: 논리 채널 빨강·초록·파랑은 0, 알파는 저장된 R
        switch (swizzle) {
        case MTLTextureSwizzleRed:
        case MTLTextureSwizzleGreen:
        case MTLTextureSwizzleBlue:
            return VK_COMPONENT_SWIZZLE_ZERO;
        case MTLTextureSwizzleAlpha:
            return VK_COMPONENT_SWIZZLE_R;
        default:
            break;
        }
    }
    // MTLTextureSwizzle: zero 0, one 1, red 2, green 3, blue 4, alpha 5 → VkComponentSwizzle ZERO 1, ONE 2, R 3, G 4, B 5, A 6
    return swizzle <= MTLTextureSwizzleAlpha ? (VkComponentSwizzle)(swizzle + 1) : VK_COMPONENT_SWIZZLE_IDENTITY;
}

- (VkImageView)viewOfKind:(VVViewKind)kind level:(NSUInteger)level slice:(NSUInteger)slice
{
    return [self viewOfKind:kind level:level slice:slice layers:1];
}

// layers > 1은 층으로 그리는 첨부 뷰(WI-32.006)
- (VkImageView)viewOfKind:(VVViewKind)kind level:(NSUInteger)level slice:(NSUInteger)slice layers:(uint32_t)layers
{
    const uint64_t key = ((uint64_t)kind << 56) | ((uint64_t)(layers - 1) << 40) | ((uint64_t)level << 24) | slice;
    os_unfair_lock_lock(&_viewLock);
    NSNumber *cached = _views[@(key)];
    os_unfair_lock_unlock(&_viewLock);
    if (cached != nil) {
        return (VkImageView)cached.unsignedLongLongValue;
    }
    VVMetalVulkan *vulkan = [internalOf(_device) vvVulkan];
    PFN_vkCreateImageView create = (PFN_vkCreateImageView)[vulkan deviceProcAddr:"vkCreateImageView"];
    if (create == NULL || vulkan.deviceLost || _image.image == VK_NULL_HANDLE) {
        return VK_NULL_HANDLE;  // texture buffer에는 이미지가 없다
    }
    const BOOL whole = kind != VVViewAttachment;
    VkImageViewType viewType = VK_IMAGE_VIEW_TYPE_2D;
    if (_textureType == MTLTextureType1D || _textureType == MTLTextureType1DArray) {
        viewType = whole && _textureType == MTLTextureType1DArray ? VK_IMAGE_VIEW_TYPE_1D_ARRAY : VK_IMAGE_VIEW_TYPE_1D;
    } else if (_textureType == MTLTextureType3D) {
        viewType = VK_IMAGE_VIEW_TYPE_3D;  // 표본·저장 뷰만(3D는 렌더 대상이 되지 않음)
    } else if (whole && (_textureType == MTLTextureType2DArray || _textureType == MTLTextureType2DMultisampleArray)) {
        viewType = VK_IMAGE_VIEW_TYPE_2D_ARRAY;
    } else if (whole && _textureType == MTLTextureTypeCube) {
        viewType = kind == VVViewStorage ? VK_IMAGE_VIEW_TYPE_2D_ARRAY : VK_IMAGE_VIEW_TYPE_CUBE;
    } else if (whole && _textureType == MTLTextureTypeCubeArray) {
        viewType = kind == VVViewStorage ? VK_IMAGE_VIEW_TYPE_2D_ARRAY : VK_IMAGE_VIEW_TYPE_CUBE_ARRAY;
    } else if (layers > 1) {
        viewType = VK_IMAGE_VIEW_TYPE_2D_ARRAY;
    }
    // 깊이+스텐실 형식을 셰이더가 읽을 때는 깊이 면만(Metal도 깊이 값을 읽는다)
    VkImageAspectFlags aspects = _formatInfo.aspects;
    if (kind != VVViewAttachment && aspects == (VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT)) {
        aspects = VK_IMAGE_ASPECT_DEPTH_BIT;
    }
    const BOOL color = _formatInfo.aspects == VK_IMAGE_ASPECT_COLOR_BIT;
    const VkImageViewUsageCreateInfo usage = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_USAGE_CREATE_INFO,
        .usage = kind == VVViewSampled   ? VK_IMAGE_USAGE_SAMPLED_BIT
                 : kind == VVViewStorage ? VK_IMAGE_USAGE_STORAGE_BIT
                 : color                 ? VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
                                         : VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT,
    };
    const VkImageViewCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .pNext = &usage,
        .image = _image.image,
        .viewType = viewType,
        .format = _formatInfo.format,
        .components = kind == VVViewSampled
                          ? (VkComponentMapping){componentSwizzle(_swizzle.red, _formatInfo.alphaOnly),
                                                 componentSwizzle(_swizzle.green, _formatInfo.alphaOnly),
                                                 componentSwizzle(_swizzle.blue, _formatInfo.alphaOnly),
                                                 componentSwizzle(_swizzle.alpha, _formatInfo.alphaOnly)}
                          : (VkComponentMapping){0, 0, 0, 0},
        .subresourceRange = {aspects, _baseLevel + (uint32_t)(whole ? 0 : level), whole ? (uint32_t)_mipmapLevelCount : 1,
                             _baseLayer + (uint32_t)(whole ? 0 : slice), whole ? (uint32_t)_sliceCount : layers},
    };
    VkImageView view = VK_NULL_HANDLE;
    const VkResult result = create(vulkan.device, &info, NULL, &view);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: vkCreateImageView %d (format %d kind %d)", result, info.format, kind);
        return VK_NULL_HANDLE;
    }
    os_unfair_lock_lock(&_viewLock);
    NSNumber *existing = _views[@(key)];
    if (existing == nil) {
        _views[@(key)] = @((uint64_t)view);
    }
    os_unfair_lock_unlock(&_viewLock);
    if (existing != nil) {  // 다른 스레드가 먼저 만들었으면 그것을 쓴다
        ((PFN_vkDestroyImageView)[vulkan deviceProcAddr:"vkDestroyImageView"])(vulkan.device, view, NULL);
        return (VkImageView)existing.unsignedLongLongValue;
    }
    return view;
}

- (NSString *)mismatchWithBinding:(VVMetalShaderBinding)binding
{
    if (binding.texelBuffer != (_textureType == MTLTextureTypeTextureBuffer)) {
        return binding.texelBuffer ? @"is not a texture buffer" : @"is a texture buffer but the shader expects an image";
    }
    if (!binding.texelBuffer && binding.multisampled != isMultisampleType(_textureType)) {
        return binding.multisampled ? @"is not a multisample texture" : @"is a multisample texture but the shader expects one sample";
    }
    return nil;
}

- (VkBufferView)texelBufferView
{
    VVMetalVulkan *vulkan = [internalOf(_device) vvVulkan];
    if (_textureType != MTLTextureTypeTextureBuffer || vulkan.deviceLost) {
        return VK_NULL_HANDLE;
    }
    os_unfair_lock_lock(&_viewLock);
    VkResult result = VK_SUCCESS;
    if (_texelView == VK_NULL_HANDLE) {
        const VkBufferViewCreateInfo info = {
            .sType = VK_STRUCTURE_TYPE_BUFFER_VIEW_CREATE_INFO,
            .buffer = ((VVMetalBuffer *)_image.backingBuffer).vkBuffer,
            .format = _formatInfo.format,
            .offset = _image.backingOffset,
            .range = _width * _formatInfo.bytesPerPixel,
        };
        result = ((PFN_vkCreateBufferView)[vulkan deviceProcAddr:"vkCreateBufferView"])(vulkan.device, &info, NULL, &_texelView);
    }
    const VkBufferView view = result == VK_SUCCESS ? _texelView : VK_NULL_HANDLE;
    os_unfair_lock_unlock(&_viewLock);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: vkCreateBufferView %d", result);
    }
    return view;
}

- (VkImageView)sampledView
{
    return [self viewOfKind:VVViewSampled level:0 slice:0];
}

- (VkImageView)storageView
{
    return [self viewOfKind:VVViewStorage level:0 slice:0];
}

- (VkImageView)attachmentViewForLevel:(NSUInteger)level slice:(NSUInteger)slice
{
    return [self attachmentViewForLevel:level slice:slice layers:1];
}

- (VkImageView)attachmentViewForLevel:(NSUInteger)level slice:(NSUInteger)slice layers:(uint32_t)layers
{
    if (layers < 1 || level >= _mipmapLevelCount || slice >= _sliceCount || layers > _sliceCount - slice ||
        _textureType == MTLTextureType3D || _textureType == MTLTextureType1D || _textureType == MTLTextureType1DArray) {
        return VK_NULL_HANDLE;
    }
    return [self viewOfKind:VVViewAttachment level:level slice:slice layers:layers];
}

- (uint32_t)imageWidth
{
    return (uint32_t)_width;
}

- (uint32_t)imageHeight
{
    return (uint32_t)_height;
}

#pragma mark 내부 접근

- (VVMetalImage *)vvImage
{
    return _image;
}

- (VVMetalFormatInfo)formatInfo
{
    return _formatInfo;
}

- (uint32_t)baseLevel
{
    return _baseLevel;
}

- (uint32_t)baseLayer
{
    return _baseLayer;
}

- (NSUInteger)sliceCount
{
    return _sliceCount;
}

- (MTLSize)sizeOfLevel:(NSUInteger)level
{
    if (level >= _mipmapLevelCount) {
        return MTLSizeMake(0, 0, 0);
    }
    return MTLSizeMake(MAX(_width >> level, (NSUInteger)1), MAX(_height >> level, (NSUInteger)1), MAX(_depth >> level, (NSUInteger)1));
}

- (BOOL)containsRegion:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice
{
    const MTLSize size = [self sizeOfLevel:level];
    // 압축 형식은 블록 경계에서 시작하고, 크기도 블록의 배수이거나 그 level의 끝에 닿아야 한다(WI-30.006)
    const NSUInteger side = VVMetalFormatBlockSide(_formatInfo);
    if (region.origin.x % side != 0 || region.origin.y % side != 0 ||
        (region.size.width % side != 0 && region.origin.x + region.size.width != size.width) ||
        (region.size.height % side != 0 && region.origin.y + region.size.height != size.height)) {
        return NO;
    }
    return level < _mipmapLevelCount && slice < _sliceCount && region.size.depth >= 1 && region.origin.z <= size.depth &&
           region.size.depth <= size.depth - region.origin.z && region.origin.x <= size.width &&
           region.size.width <= size.width - region.origin.x && region.origin.y <= size.height &&
           region.size.height <= size.height - region.origin.y;
}

- (BOOL)useInRecording:(VVMetalRecording *)recording write:(BOOL)write
{
    if (_textureType == MTLTextureTypeTextureBuffer) {
        [recording retainObject:_image.backingBuffer];  // 내용이 버퍼 메모리라 올리기·되돌리기가 없다
        [recording retainObject:self];
        return YES;
    }
    if (_image.copiedFromHost && ![recording useSurface:_image write:write]) {
        return NO;
    }
    [recording retainObject:self];
    return YES;
}

#pragma mark CPU 접근 (replaceRegion·getBytes)

// 검사를 통과하면 YES. 이유는 로그에 남긴다(Metal 검증 레이어라면 사용 오류).
- (BOOL)checkCPUAccess:(const char *)what region:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice
           bytesPerRow:(NSUInteger)bytesPerRow
         bytesPerImage:(NSUInteger)bytesPerImage
{
    if (region.size.depth > 1 && bytesPerImage < bytesPerRow * VVMetalFormatBlocks(_formatInfo, region.size.height)) {
        os_log_error(VVMetalLog(), "texture: %{public}s of %lu images with bytesPerImage %lu is ignored", what,
                     (unsigned long)region.size.depth, (unsigned long)bytesPerImage);
        return NO;
    }
    if (self.storageMode == MTLStorageModePrivate) {
        os_log_error(VVMetalLog(), "texture: %{public}s on a private texture is ignored", what);
        return NO;
    }
    if (_formatInfo.aspects == (VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT)) {
        os_log_error(VVMetalLog(), "texture: %{public}s on a depth-stencil texture is not supported", what);
        return NO;
    }
    if (![self containsRegion:region level:level slice:slice] ||
        bytesPerRow < VVMetalFormatBlocks(_formatInfo, region.size.width) * _formatInfo.bytesPerPixel) {
        os_log_error(VVMetalLog(), "texture: %{public}s out of range (level %lu slice %lu, %lu,%lu %lux%lu, row %lu) is ignored",
                     what, (unsigned long)level, (unsigned long)slice, (unsigned long)region.origin.x,
                     (unsigned long)region.origin.y, (unsigned long)region.size.width, (unsigned long)region.size.height,
                     (unsigned long)bytesPerRow);
        return NO;
    }
    return YES;
}

// 임시 버퍼(줄 사이 빈틈 없음)와 이미지 사이 복사를 제출하고 기다린다. toImage면 bytes → 이미지, 아니면 반대.
// 빌린 임시 버퍼의 자동 해제 참조를 여기서 비워, 부른 쪽의 풀이 빌 때까지 버퍼가 남지 않게 한다(WI-28.003, MA-119).
- (void)copyRegion:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice bytes:(void *)bytes
       bytesPerRow:(NSUInteger)bytesPerRow bytesPerImage:(NSUInteger)bytesPerImage toImage:(BOOL)toImage
{
    @autoreleasepool {
        [self copyRegionNow:region level:level slice:slice bytes:bytes bytesPerRow:bytesPerRow bytesPerImage:bytesPerImage
                    toImage:toImage];
    }
}

- (void)copyRegionNow:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice bytes:(void *)bytes
          bytesPerRow:(NSUInteger)bytesPerRow bytesPerImage:(NSUInteger)bytesPerImage toImage:(BOOL)toImage
{
    if (region.size.width == 0 || region.size.height == 0 || region.size.depth == 0) {
        return;
    }
    if (_image.copiedFromHost) {
        [_image surfaceRegion:region bytes:bytes bytesPerRow:bytesPerRow write:toImage];
        return;
    }
    id<VVMetalDeviceInternal> internal = internalOf(_device);
    VVMetalVulkan *vulkan = [internal vvVulkan];
    const size_t rowBytes = VVMetalFormatBlocks(_formatInfo, region.size.width) * _formatInfo.bytesPerPixel;
    const NSUInteger rows = VVMetalFormatBlocks(_formatInfo, region.size.height);  // 압축 형식은 블록 줄(WI-30.006)
    const size_t imageBytes = rowBytes * rows;  // 임시 버퍼에서 3D 층 하나(빈틈 없음)
    VVMetalStagingLease *lease = [[internal vvStagingPool] leaseWithLength:imageBytes * region.size.depth];
    VVMetalRecording *recording = [VVMetalRecording recordingWithVulkan:vulkan];
    if (lease == nil || recording == nil) {
        os_log_error(VVMetalLog(), "texture: CPU copy not recorded");
        return;
    }
    const VkBufferImageCopy copy = {
        .bufferOffset = 0,
        .imageSubresource = {_formatInfo.aspects, (uint32_t)(_baseLevel + level), (uint32_t)(_baseLayer + slice), 1},
        .imageOffset = {(int32_t)region.origin.x, (int32_t)region.origin.y, (int32_t)region.origin.z},
        .imageExtent = {(uint32_t)region.size.width, (uint32_t)region.size.height, (uint32_t)region.size.depth},
    };
    if (toImage) {
        for (NSUInteger z = 0; z < region.size.depth; z++) {
            for (NSUInteger y = 0; y < rows; y++) {
                memcpy((uint8_t *)lease.contents + z * imageBytes + y * rowBytes,
                       (const uint8_t *)bytes + z * bytesPerImage + y * bytesPerRow, rowBytes);
            }
        }
        ((PFN_vkCmdCopyBufferToImage)[vulkan deviceProcAddr:"vkCmdCopyBufferToImage"])(
            recording.commandBuffer, lease.buffer.vkBuffer, _image.image, VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
    } else {
        ((PFN_vkCmdCopyImageToBuffer)[vulkan deviceProcAddr:"vkCmdCopyImageToBuffer"])(
            recording.commandBuffer, _image.image, VK_IMAGE_LAYOUT_GENERAL, lease.buffer.vkBuffer, 1, &copy);
    }
    [recording barrierAfterCommand];
    [recording retainObject:self];
    [recording retainObject:lease];
    const VkResult result = [internal vvSubmitRecording:recording wait:YES];
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "texture: CPU copy failed (%d)", result);
        return;
    }
    if (!toImage) {
        for (NSUInteger z = 0; z < region.size.depth; z++) {
            for (NSUInteger y = 0; y < rows; y++) {
                VVMetalStreamCopy((uint8_t *)bytes + z * bytesPerImage + y * bytesPerRow,
                                  (const uint8_t *)lease.contents + z * imageBytes + y * rowBytes, rowBytes);
            }
        }
    }
}

- (void)replaceRegion:(MTLRegion)region
          mipmapLevel:(NSUInteger)level
                slice:(NSUInteger)slice
            withBytes:(const void *)pixelBytes
          bytesPerRow:(NSUInteger)bytesPerRow
        bytesPerImage:(NSUInteger)bytesPerImage
{
    // ASTC(WI-32.005): 블록을 풀어 저장 형식(RGBA8)의 텍셀로 올린다
    NSData *decoded = nil;
    if (_formatInfo.astcWidth != 0 && pixelBytes != NULL) {
        NSString *reason = nil;
        decoded = VVMetalAstcDecodeRegion(_formatInfo, region.origin, region.size, MAX(self.width >> level, (NSUInteger)1),
                                          MAX(self.height >> level, (NSUInteger)1), pixelBytes, bytesPerRow, bytesPerImage, &reason);
        if (decoded == nil) {
            os_log_error(VVMetalLog(), "texture: replaceRegion: %{public}@, ignored", reason);
            return;
        }
        pixelBytes = decoded.bytes;
        bytesPerRow = region.size.width * 4;
        bytesPerImage = bytesPerRow * region.size.height;
    }
    if (pixelBytes == NULL ||
        ![self checkCPUAccess:"replaceRegion" region:region level:level slice:slice bytesPerRow:bytesPerRow bytesPerImage:bytesPerImage]) {
        return;
    }
    [self copyRegion:region level:level slice:slice bytes:(void *)pixelBytes bytesPerRow:bytesPerRow bytesPerImage:bytesPerImage toImage:YES];
}

- (void)replaceRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level withBytes:(const void *)pixelBytes bytesPerRow:(NSUInteger)bytesPerRow
{
    // 3D 영역이면 층 사이 간격은 줄 × 높이(bytesPerImage가 없는 메서드)
    [self replaceRegion:region mipmapLevel:level slice:0 withBytes:pixelBytes bytesPerRow:bytesPerRow
          bytesPerImage:bytesPerRow * (_formatInfo.astcWidth != 0 ? VVMetalAstcBlockRows(_formatInfo, region.size.height)
                                                                  : VVMetalFormatBlocks(_formatInfo, region.size.height))];
}

- (void)getBytes:(void *)pixelBytes
      bytesPerRow:(NSUInteger)bytesPerRow
    bytesPerImage:(NSUInteger)bytesPerImage
       fromRegion:(MTLRegion)region
      mipmapLevel:(NSUInteger)level
            slice:(NSUInteger)slice
{
    if (_formatInfo.astcWidth != 0) {
        // ASTC는 풀어서 저장하므로 원래 블록으로 되돌릴 수 없다(WI-32.005)
        os_log_error(VVMetalLog(), "texture: getBytes on an ASTC texture is not supported");
        return;
    }
    if (pixelBytes == NULL ||
        ![self checkCPUAccess:"getBytes" region:region level:level slice:slice bytesPerRow:bytesPerRow bytesPerImage:bytesPerImage]) {
        return;
    }
    [self copyRegion:region level:level slice:slice bytes:pixelBytes bytesPerRow:bytesPerRow bytesPerImage:bytesPerImage toImage:NO];
}

- (void)getBytes:(void *)pixelBytes bytesPerRow:(NSUInteger)bytesPerRow fromRegion:(MTLRegion)region mipmapLevel:(NSUInteger)level
{
    [self getBytes:pixelBytes bytesPerRow:bytesPerRow
        bytesPerImage:bytesPerRow * VVMetalFormatBlocks(_formatInfo, region.size.height) fromRegion:region
       mipmapLevel:level slice:0];
}

#pragma mark 뷰

- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)pixelFormat
{
    return [self newTextureViewWithPixelFormat:pixelFormat
                                   textureType:_textureType
                                        levels:NSMakeRange(0, _mipmapLevelCount)
                                        slices:NSMakeRange(0, _sliceCount)
                                       swizzle:_swizzle];
}

- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)pixelFormat
                                    textureType:(MTLTextureType)textureType
                                         levels:(NSRange)levelRange
                                         slices:(NSRange)sliceRange
{
    return [self newTextureViewWithPixelFormat:pixelFormat textureType:textureType levels:levelRange slices:sliceRange swizzle:_swizzle];
}

// 뷰 규칙(Metal 문서의 텍스처 뷰 호환 표를 좁힌 것): 같은 텍셀 크기의 색 형식끼리, 깊이·스텐실은 같은 형식만.
// 종류는 2D·2D 배열·큐브·큐브 배열 사이(큐브는 slice 6개, 큐브 배열은 6의 배수이고 이미지가 큐브 호환일 때), 3D는 3D끼리만(WI-19.001).
- (id<MTLTexture>)newTextureViewWithPixelFormat:(MTLPixelFormat)pixelFormat
                                    textureType:(MTLTextureType)textureType
                                         levels:(NSRange)levelRange
                                         slices:(NSRange)sliceRange
                                        swizzle:(MTLTextureSwizzleChannels)swizzle
{
    VVMetalFormatInfo format;
    NSString *reason = nil;
    const VVMetalVulkanFeatures vulkanFeatures = [internalOf(_device) vvVulkan].features;
    if (_textureType == MTLTextureTypeTextureBuffer) {
        reason = @"view of a texture buffer";
    } else if (!VVMetalFormatLookup(pixelFormat, &format)) {
        reason = [NSString stringWithFormat:@"pixel format %lu", (unsigned long)pixelFormat];
    } else if (format.bytesPerPixel != _formatInfo.bytesPerPixel || format.aspects != _formatInfo.aspects ||
               !VVMetalFormatSameBlockClass(format, _formatInfo) ||
               (format.aspects != VK_IMAGE_ASPECT_COLOR_BIT && format.format != _formatInfo.format)) {
        reason = [NSString stringWithFormat:@"format %lu is not compatible with %lu", (unsigned long)pixelFormat,
                                            (unsigned long)_pixelFormat];
    } else if (levelRange.length == 0 || levelRange.location >= _mipmapLevelCount ||
               levelRange.length > _mipmapLevelCount - levelRange.location || sliceRange.length == 0 ||
               sliceRange.location >= _sliceCount || sliceRange.length > _sliceCount - sliceRange.location) {
        reason = @"levels or slices out of range";
    } else if (isMultisampleType(textureType) != isMultisampleType(_textureType)) {
        reason = @"multisample texture views must stay multisample";
    } else if (isMultisampleType(textureType)) {
        reason = textureType == MTLTextureType2DMultisample && sliceRange.length != 1 ? @"2D multisample view with more than one slice" : nil;
    } else if ((textureType == MTLTextureType3D) != (_textureType == MTLTextureType3D)) {
        reason = @"3D texture views must stay 3D";  // 2D·3D 사이 뷰는 Vulkan 2D_ARRAY_COMPATIBLE가 필요(만들지 않음)
    } else if (textureType == MTLTextureType3D) {
        reason = nil;
    } else if ((textureType == MTLTextureType1D || textureType == MTLTextureType1DArray) !=
               (_textureType == MTLTextureType1D || _textureType == MTLTextureType1DArray)) {
        reason = @"1D texture views must stay 1D";  // 이미지 종류(VK_IMAGE_TYPE_1D)가 다르다(WI-22.003)
    } else if (textureType == MTLTextureType1D || textureType == MTLTextureType1DArray) {
        reason = textureType == MTLTextureType1D && sliceRange.length != 1 ? @"1D view with more than one slice" : nil;
    } else if (textureType == MTLTextureType2D ? sliceRange.length != 1
               : textureType == MTLTextureTypeCube
                   ? sliceRange.length != kCubeFaces || !_image.cubeCompatible
               : textureType == MTLTextureTypeCubeArray
                   ? sliceRange.length % kCubeFaces != 0 || !_image.cubeCompatible || !vulkanFeatures.imageCubeArray
                   : textureType != MTLTextureType2DArray) {
        reason = [NSString stringWithFormat:@"texture type %lu with %lu slices", (unsigned long)textureType,
                                            (unsigned long)sliceRange.length];
    }
    if (reason != nil) {
        os_log_error(VVMetalLog(), "texture view not created: %{public}@", reason);
        return nil;
    }
#ifdef VV_DEBUG
    VVMetalTraceEvent([NSString stringWithFormat:@"view %lu->%lu type %lu->%lu swizzle=%u,%u,%u,%u levels=%lu+%lu slices=%lu+%lu iosurface=%d",
                                                 (unsigned long)_pixelFormat, (unsigned long)pixelFormat, (unsigned long)_textureType,
                                                 (unsigned long)textureType, swizzle.red, swizzle.green, swizzle.blue, swizzle.alpha,
                                                 (unsigned long)levelRange.location, (unsigned long)levelRange.length,
                                                 (unsigned long)sliceRange.location, (unsigned long)sliceRange.length,
                                                 _image.iosurface != NULL]);
#endif
    VVMetalTexture *view = [[VVMetalTexture alloc] initWithDevice:_device image:_image];
    view->_parent = self;
    view->_pixelFormat = pixelFormat;
    view->_formatInfo = format;
    view->_textureType = textureType;
    view->_width = MAX(_width >> levelRange.location, (NSUInteger)1);
    view->_height = MAX(_height >> levelRange.location, (NSUInteger)1);
    view->_depth = MAX(_depth >> levelRange.location, (NSUInteger)1);
    view->_mipmapLevelCount = levelRange.length;
    view->_sliceCount = sliceRange.length;
    view->_baseLevel = _baseLevel + (uint32_t)levelRange.location;
    view->_baseLayer = _baseLayer + (uint32_t)sliceRange.location;
    view->_parentRelativeLevel = levelRange.location;
    view->_parentRelativeSlice = sliceRange.location;
    view->_options = _options;
    view->_usage = _usage;
    view->_swizzle = swizzle;
    view->_allowGPUOptimizedContents = _allowGPUOptimizedContents;
    view->_iosurfacePlane = _iosurfacePlane;
    return view;
}

// macOS 26 SDK에서 추가된 요구 메서드. 대상 macOS 15에서는 Metal이 부르지 않지만 SDK 프로토콜을 채택했으므로 구현한다.
- (id<MTLTexture>)newTextureViewWithDescriptor:(MTLTextureViewDescriptor *)descriptor API_AVAILABLE(macos(26.0))
{
    return [self newTextureViewWithPixelFormat:descriptor.pixelFormat
                                   textureType:descriptor.textureType
                                        levels:descriptor.levelRange
                                        slices:descriptor.sliceRange
                                       swizzle:descriptor.swizzle];
}

- (MTLTextureSparseTier)sparseTextureTier API_AVAILABLE(macos(26.0))
{
    return MTLTextureSparseTierNone;
}

- (id<MTLTexture>)newRemoteTextureViewForDevice:(id<MTLDevice>)device
{
    return nil;
}

- (MTLSharedTextureHandle *)newSharedTextureHandle
{
    return nil;
}

#pragma mark MTLTexture 속성

- (id<MTLTexture>)parentTexture
{
    return _parent;
}

- (NSUInteger)parentRelativeLevel
{
    return _parentRelativeLevel;
}

- (NSUInteger)parentRelativeSlice
{
    return _parentRelativeSlice;
}

// 뷰의 뿌리는 처음 만든 텍스처다(메모리를 가진 자원).
- (id<MTLResource>)rootResource
{
    VVMetalTexture *root = self;
    while (root->_parent != nil) {
        root = root->_parent;
    }
    return root;
}

- (id<MTLTexture>)remoteStorageTexture
{
    return nil;
}

- (id<MTLBuffer>)buffer
{
    return _ownsBuffer ? nil : _image.backingBuffer;
}

- (NSUInteger)bufferOffset
{
    return _image.backingOffset;
}

- (NSUInteger)bufferBytesPerRow
{
    return _image.backingBytesPerRow;
}

- (IOSurfaceRef)iosurface
{
    return _image.iosurface;
}

- (NSUInteger)iosurfacePlane
{
    return _iosurfacePlane;
}

- (MTLTextureType)textureType
{
    return _textureType;
}

- (MTLPixelFormat)pixelFormat
{
    return _pixelFormat;
}

- (NSUInteger)width
{
    return _width;
}

- (NSUInteger)height
{
    return _height;
}

- (NSUInteger)depth
{
    return _depth;
}

- (NSUInteger)mipmapLevelCount
{
    return _mipmapLevelCount;
}

- (NSUInteger)sampleCount
{
    return MAX(_image.sampleCount, 1u);
}

- (NSUInteger)arrayLength
{
    if (_textureType == MTLTextureTypeCubeArray) {
        return _sliceCount / kCubeFaces;
    }
    return _textureType == MTLTextureType2DArray || _textureType == MTLTextureType1DArray ||
                   _textureType == MTLTextureType2DMultisampleArray
               ? _sliceCount
               : 1;
}

- (MTLTextureUsage)usage
{
    return _usage;
}

- (BOOL)isShareable
{
    return NO;
}

- (BOOL)isFramebufferOnly
{
    return NO;
}

- (BOOL)allowGPUOptimizedContents
{
    return _allowGPUOptimizedContents;
}

- (MTLTextureCompressionType)compressionType
{
    return MTLTextureCompressionTypeLossless;
}

- (MTLTextureSwizzleChannels)swizzle
{
    return _swizzle;
}

// 인자 버퍼·간접 명령은 지원하지 않아(METAL-DESIGN §5.4) 이 객체를 구별하는 값만 준다.
// argument buffer 자리에 넣는 번호(WI-30.010). 처음 물을 때 배열에 넣고, 해제될 때 뺀다. 넣지 못하면 0(빈 자리).
- (MTLResourceID)gpuResourceID
{
    VVMetalResourceHeap *heap = [internalOf(_device) vvVulkan].resourceHeap;
    os_unfair_lock_lock(&_viewLock);
    uint32_t slot = _heapSlot;
    os_unfair_lock_unlock(&_viewLock);
    if (heap == nil || slot != 0) {
        return (MTLResourceID){._impl = slot};
    }
    if (_textureType == MTLTextureTypeTextureBuffer) {
        const VkBufferView view = [self texelBufferView];
        slot = view != VK_NULL_HANDLE ? [heap addTexelBuffer:view storage:(_usage & MTLTextureUsageShaderWrite) != 0] : VVMetalHeapNoSlot;
    } else {
        const VkImageUsageFlags usage = _image.imageUsage;
        const VkImageView sampled = (usage & VK_IMAGE_USAGE_SAMPLED_BIT) != 0 ? [self sampledView] : VK_NULL_HANDLE;
        const VkImageView storage = (usage & VK_IMAGE_USAGE_STORAGE_BIT) != 0 ? [self storageView] : VK_NULL_HANDLE;
        slot = [heap addImage:sampled storage:storage];
    }
    if (slot == VVMetalHeapNoSlot) {
        return (MTLResourceID){._impl = 0};
    }
    os_unfair_lock_lock(&_viewLock);
    const uint32_t existing = _heapSlot;
    if (existing == 0) {
        _heapSlot = slot;
    }
    os_unfair_lock_unlock(&_viewLock);
    if (existing != 0) {  // 다른 스레드가 먼저 넣었다
        [heap removeTexture:slot];
        slot = existing;
    }
    return (MTLResourceID){._impl = slot};
}

#pragma mark MTLTextureSPI (런타임 메타데이터, WI-15.003)

// 아래 값은 근거가 없는 실험 값이다(NFR-020 v3.3). 압축·회전·색 공간 변환이 없는 보통 텍스처로 답한다.
- (unsigned long long)colorSpaceConversionMatrix
{
    return 0;
}

- (long long)compressionFeedback
{
    return 0;
}

- (unsigned long long)compressionFootprint
{
    return 0;
}

// 메모리가 GPU 이미지와 복사로 이어져 있어, CPU가 바꿨다는 알림은 따로 할 일이 없다.
- (void)didModifyData
{
}

- (unsigned long long)gpuHandle
{
    return (unsigned long long)(uintptr_t)self;
}

- (BOOL)isCompressed
{
    return NO;
}

- (BOOL)isDrawable
{
    return NO;
}

- (unsigned long long)numFaces
{
    return _textureType == MTLTextureTypeCube || _textureType == MTLTextureTypeCubeArray ? kCubeFaces : 1;
}

- (unsigned long long)rotation
{
    return 0;
}

- (unsigned int)swizzleKey
{
    return 0;
}

#pragma mark MTLResourceSPI (런타임 메타데이터, WI-15.003)

// 근거가 없는 실험 값이다(NFR-020 v3.3). 별칭·보호·퍼지가 없고, 완료 여부는 명령 버퍼가 다루므로 늘 완료로 답한다.
- (unsigned long long)allocationID
{
    return (unsigned long long)(uintptr_t)_image;
}

- (BOOL)doesAliasResource:(id)resource
{
    return NO;
}

- (BOOL)doesAliasAnyResources:(const id _Nonnull *)resources count:(unsigned long long)count
{
    return NO;
}

- (BOOL)doesAliasAllResources:(const id _Nonnull *)resources count:(unsigned long long)count
{
    return NO;
}

- (BOOL)isComplete
{
    return YES;
}

- (BOOL)isWriteComplete
{
    return YES;
}

- (void)waitUntilComplete
{
}

- (BOOL)isPurgeable
{
    return NO;
}

- (unsigned long long)protectionOptions
{
    return 0;
}

- (int)responsibleProcess
{
    return _responsibleProcess;
}

- (void)setResponsibleProcess:(int)pid
{
    _responsibleProcess = pid;
}

- (unsigned long long)unfilteredResourceOptions
{
    return _options;
}

#pragma mark MTLResource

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
    return (MTLStorageMode)((_options & MTLResourceStorageModeMask) >> MTLResourceStorageModeShift);
}

- (MTLHazardTrackingMode)hazardTrackingMode
{
    return (MTLHazardTrackingMode)((_options & MTLResourceHazardTrackingModeMask) >> MTLResourceHazardTrackingModeShift);
}

- (MTLResourceOptions)resourceOptions
{
    return _options;
}

- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    return MTLPurgeableStateNonVolatile;
}

- (id<MTLHeap>)heap
{
    return _heapAllocation.heap;
}

// 힙이 만든 텍스처에 힙 자리를 알린다(WI-29.004, VVMetalHeapResource).
- (void)vvSetHeapAllocation:(VVMetalHeapAllocation *)allocation
{
    _heapAllocation = allocation;
}

- (NSUInteger)heapOffset
{
    return 0;
}

- (NSUInteger)allocatedSize
{
    return _parent != nil ? 0 : (NSUInteger)_image.allocatedSize;
}

- (void)makeAliasable
{
}

- (BOOL)isAliasable
{
    return NO;
}

- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)taskIdToken
{
    return KERN_NOT_SUPPORTED;
}

@end
