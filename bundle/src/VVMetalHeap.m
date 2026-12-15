// MTLHeap 구현 (WI-29.004). 설명은 VVMetalHeap.h.
#import "VVMetalHeap.h"

#import "VVMetalPolicy.h"
#import "VVMetalTextureFormat.h"

#import <os/lock.h>

// 텍스처는 페이지, 버퍼는 Metal의 상수 버퍼 정렬(VVMetalLimits의 minConstantBufferAlignmentBytes)에 맞춘다.
static const NSUInteger kTextureAlignment = 4096;
static const NSUInteger kBufferAlignment = 256;

static NSUInteger alignUp(NSUInteger value, NSUInteger alignment)
{
    return (value + alignment - 1) / alignment * alignment;
}

MTLSizeAndAlign VVMetalHeapTextureSizeAndAlign(MTLTextureDescriptor *descriptor)
{
    VVMetalFormatInfo info;
    if (descriptor == nil || !VVMetalFormatLookup(descriptor.pixelFormat, &info) || info.bytesPerPixel == 0) {
        return (MTLSizeAndAlign){0, 0};
    }
    NSUInteger slices = MAX((NSUInteger)1, descriptor.arrayLength);
    if (descriptor.textureType == MTLTextureTypeCube || descriptor.textureType == MTLTextureTypeCubeArray) {
        slices *= 6;
    }
    NSUInteger width = MAX((NSUInteger)1, descriptor.width);
    NSUInteger height = MAX((NSUInteger)1, descriptor.height);
    NSUInteger depth = MAX((NSUInteger)1, descriptor.depth);
    NSUInteger total = 0;
    for (NSUInteger level = 0; level < MAX((NSUInteger)1, descriptor.mipmapLevelCount); level++) {
        total += VVMetalFormatBlocks(info, width) * VVMetalFormatBlocks(info, height) * depth * info.bytesPerPixel;
        width = MAX((NSUInteger)1, width / 2);
        height = MAX((NSUInteger)1, height / 2);
        depth = MAX((NSUInteger)1, depth / 2);
    }
    total *= slices * MAX((NSUInteger)1, descriptor.sampleCount);
    return (MTLSizeAndAlign){alignUp(total, kTextureAlignment), kTextureAlignment};
}

MTLSizeAndAlign VVMetalHeapBufferSizeAndAlign(NSUInteger length)
{
    if (length == 0) {
        return (MTLSizeAndAlign){0, 0};
    }
    return (MTLSizeAndAlign){alignUp(length, kBufferAlignment), kBufferAlignment};
}

@interface VVMetalHeap ()
- (BOOL)reserveSize:(NSUInteger)size;
- (void)returnSize:(NSUInteger)size;
@end

@implementation VVMetalHeapAllocation {
    VVMetalHeap *_owner;
    NSUInteger _size;
}

// 자리가 없으면 nil.
- (nullable instancetype)initWithHeap:(VVMetalHeap *)heap size:(NSUInteger)size
{
    self = [super init];
    if (self == nil || ![heap reserveSize:size]) {
        return nil;
    }
    _owner = heap;
    _size = size;
    return self;
}

- (id<MTLHeap>)heap
{
    return _owner;
}

- (void)dealloc
{
    [_owner returnSize:_size];
}

@end

@implementation VVMetalHeap {
    id<MTLDevice> _device;
    NSString *_label;
    NSUInteger _size;
    MTLStorageMode _storageMode;
    MTLCPUCacheMode _cpuCacheMode;
    MTLHazardTrackingMode _hazardTrackingMode;
    os_unfair_lock _lock;
    NSUInteger _usedSize;  // 살아 있는 자리(VVMetalHeapAllocation)의 크기 합
}

+ (instancetype)heapWithDevice:(id<MTLDevice>)device descriptor:(MTLHeapDescriptor *)descriptor
{
    if (descriptor.type != MTLHeapTypeAutomatic) {
        os_log_error(VVMetalLog(), "heap not created: type %ld is not supported (automatic only)", (long)descriptor.type);
        return nil;
    }
    if (descriptor.size == 0 || descriptor.storageMode == MTLStorageModeMemoryless) {
        os_log_error(VVMetalLog(), "heap not created: size %lu storage %lu", (unsigned long)descriptor.size,
                     (unsigned long)descriptor.storageMode);
        return nil;
    }
    return [[self alloc] initWithDevice:device descriptor:descriptor];
}

- (instancetype)initWithDevice:(id<MTLDevice>)device descriptor:(MTLHeapDescriptor *)descriptor
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _size = descriptor.size;
    _storageMode = descriptor.storageMode;
    _cpuCacheMode = descriptor.cpuCacheMode;
    _hazardTrackingMode = descriptor.hazardTrackingMode;
    _lock = OS_UNFAIR_LOCK_INIT;
    os_log(VVMetalLog(), "heap created: size %lu storage %lu", (unsigned long)_size, (unsigned long)_storageMode);
    return self;
}

- (BOOL)reserveSize:(NSUInteger)size
{
    os_unfair_lock_lock(&_lock);
    const BOOL fits = size <= _size && _usedSize <= _size - size;
    if (fits) {
        _usedSize += size;
    }
    os_unfair_lock_unlock(&_lock);
    return fits;
}

- (void)returnSize:(NSUInteger)size
{
    os_unfair_lock_lock(&_lock);
    _usedSize -= size;
    os_unfair_lock_unlock(&_lock);
}

// 자리를 먼저 잡고 make로 자원을 만든다. 자리가 없으면 Metal과 같이 nil(호출자가 장치에서 따로 만든다).
// 만들지 못하면 자리 객체가 해제되며 자리를 돌려준다.
- (nullable id)allocateSize:(NSUInteger)size make:(id<VVMetalHeapResource> (^)(void))make NS_RETURNS_RETAINED
{
    VVMetalHeapAllocation *allocation = size > 0 ? [[VVMetalHeapAllocation alloc] initWithHeap:self size:size] : nil;
    if (allocation == nil) {
        return nil;
    }
    id<VVMetalHeapResource> resource = make();
    [resource vvSetHeapAllocation:allocation];
    return resource;
}

#pragma mark - MTLHeap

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

- (MTLStorageMode)storageMode
{
    return _storageMode;
}

- (MTLCPUCacheMode)cpuCacheMode
{
    return _cpuCacheMode;
}

- (MTLHazardTrackingMode)hazardTrackingMode
{
    return _hazardTrackingMode;
}

- (MTLResourceOptions)resourceOptions
{
    return ((MTLResourceOptions)_storageMode << MTLResourceStorageModeShift) |
           ((MTLResourceOptions)_cpuCacheMode << MTLResourceCPUCacheModeShift) |
           ((MTLResourceOptions)_hazardTrackingMode << MTLResourceHazardTrackingModeShift);
}

- (NSUInteger)size
{
    return _size;
}

- (NSUInteger)usedSize
{
    os_unfair_lock_lock(&_lock);
    const NSUInteger used = _usedSize;
    os_unfair_lock_unlock(&_lock);
    return used;
}

- (NSUInteger)currentAllocatedSize
{
    return _size;
}

// MTLAllocation(macOS 15 SDK)의 크기. 힙 전체 크기로 답한다(Metal 힙과 같이 만든 때 크기를 잡아 둔 것으로 본다).
- (NSUInteger)allocatedSize
{
    return _size;
}

- (NSUInteger)maxAvailableSizeWithAlignment:(NSUInteger)alignment
{
    const NSUInteger used = self.usedSize;
    const NSUInteger free = used < _size ? _size - used : 0;
    return alignment > 1 ? free / alignment * alignment : free;
}

- (MTLHeapType)type
{
    return MTLHeapTypeAutomatic;
}

- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    (void)state;
    return MTLPurgeableStateNonVolatile;  // 버퍼·텍스처와 같이 퍼지 가능 상태는 지원하지 않는다
}

- (nullable id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options
{
    // 저장·캐시·위험 추적 방식은 힙의 것을 쓴다(Metal은 다르면 오류).
    const MTLResourceOptions heapOptions = (options & ~(MTLResourceStorageModeMask | MTLResourceCPUCacheModeMask)) |
                                           ((MTLResourceOptions)_storageMode << MTLResourceStorageModeShift) |
                                           ((MTLResourceOptions)_cpuCacheMode << MTLResourceCPUCacheModeShift);
    id<MTLDevice> device = _device;
    return [self allocateSize:VVMetalHeapBufferSizeAndAlign(length).size
                         make:^id<VVMetalHeapResource> {
                             return (id<VVMetalHeapResource>)[device newBufferWithLength:length options:heapOptions];
                         }];
}

- (nullable id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor
{
    MTLTextureDescriptor *heapDescriptor = [descriptor copy];
    heapDescriptor.storageMode = _storageMode;
    heapDescriptor.cpuCacheMode = _cpuCacheMode;
    id<MTLDevice> device = _device;
    return [self allocateSize:VVMetalHeapTextureSizeAndAlign(heapDescriptor).size
                         make:^id<VVMetalHeapResource> {
                             return (id<VVMetalHeapResource>)[device newTextureWithDescriptor:heapDescriptor];
                         }];
}

// 배치 힙 전용 메서드. 자동 배치 힙에서는 Metal도 쓰지 못한다.
- (nullable id<MTLBuffer>)newBufferWithLength:(NSUInteger)length options:(MTLResourceOptions)options offset:(NSUInteger)offset
{
    (void)length;
    (void)options;
    (void)offset;
    return nil;
}

- (nullable id<MTLTexture>)newTextureWithDescriptor:(MTLTextureDescriptor *)descriptor offset:(NSUInteger)offset
{
    (void)descriptor;
    (void)offset;
    return nil;
}

// raytracing은 지원하지 않는다(장치와 같음).
- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)size
{
    (void)size;
    return nil;
}

- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)descriptor
{
    (void)descriptor;
    return nil;
}

- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithSize:(NSUInteger)size offset:(NSUInteger)offset
{
    (void)size;
    (void)offset;
    return nil;
}

- (nullable id<MTLAccelerationStructure>)newAccelerationStructureWithDescriptor:(MTLAccelerationStructureDescriptor *)descriptor
                                                                         offset:(NSUInteger)offset
{
    (void)descriptor;
    (void)offset;
    return nil;
}

#pragma mark - MTLHeapSPI (형식은 mtlifacedump로 확인, METAL-ANALYSIS MA-130)

// MPS가 부른다(선택 메서드지만 respondsToSelector: 없이 부름). 보호 메모리는 지원하지 않는다(텍스처와 같음).
- (unsigned long long)protectionOptions
{
    return 0;
}

- (unsigned long long)unfilteredResourceOptions
{
    return self.resourceOptions;
}

- (unsigned long long)memoryPoolId
{
    return 0;
}

- (NSString *)formattedDescription:(unsigned long long)indentation
{
    (void)indentation;
    return self.description;
}

- (nullable id)newAccelerationStructureWithSize:(unsigned long long)size resourceIndex:(unsigned long long)index
{
    (void)size;
    (void)index;
    return nil;
}

- (nullable id)newAccelerationStructureWithSize:(unsigned long long)size
                                         offset:(unsigned long long)offset
                                  resourceIndex:(unsigned long long)index
{
    (void)size;
    (void)offset;
    (void)index;
    return nil;
}

@end
