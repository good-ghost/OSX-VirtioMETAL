// setBytes:length:atIndex:용 업로드 버퍼 풀 (WI-11.007).
#import "VVMetalUploadPool.h"

#import "VVMetalWindowUse.h"

#import <os/lock.h>
#include <string.h>

#import "VVMetalPolicy.h"

// 쉬는 버퍼를 이보다 많이 두지 않는다. 넘는 버퍼는 해제한다(짧은 순간에 많이 쓴 뒤 메모리를 계속 잡지 않게).
static const NSUInteger kMaxIdleChunks = 8;

static _Atomic long gIdleChunks;

long VVMetalIdleUploadChunkCount(void)
{
    return gIdleChunks;
}

@interface VVMetalUploadPool ()
- (void)returnBuffer:(VVMetalBuffer *)buffer;
@end

@implementation VVMetalUploadChunk {
    VVMetalUploadPool *_pool;
    VVMetalBuffer *_buffer;
    NSUInteger _used;
}

- (instancetype)initWithPool:(VVMetalUploadPool *)pool buffer:(VVMetalBuffer *)buffer
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _pool = pool;
    _buffer = buffer;
    return self;
}

- (VVMetalBuffer *)buffer
{
    return _buffer;
}

- (NSUInteger)copyBytes:(const void *)bytes length:(NSUInteger)length alignment:(NSUInteger)alignment
{
    const NSUInteger offset = (_used + alignment - 1) / alignment * alignment;
    if (offset > _buffer.length || length > _buffer.length - offset) {
        return NSNotFound;
    }
    memcpy((uint8_t *)_buffer.contents + offset, bytes, length);
    _used = offset + length;
    return offset;
}

- (void)dealloc
{
    [_pool returnBuffer:_buffer];
}

@end

@implementation VVMetalUploadPool {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    os_unfair_lock _lock;
    NSMutableArray<VVMetalBuffer *> *_idle;
}

+ (instancetype)poolWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan
{
    return [[VVMetalUploadPool alloc] initWithDevice:device vulkan:vulkan];
}

- (instancetype)initWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _vulkan = vulkan;
    _lock = OS_UNFAIR_LOCK_INIT;
    _idle = [NSMutableArray array];
    return self;
}

- (VVMetalUploadChunk *)acquireChunk
{
    os_unfair_lock_lock(&_lock);
    VVMetalBuffer *buffer = _idle.lastObject;
    if (buffer != nil) {
        [_idle removeLastObject];
        gIdleChunks--;
    }
    os_unfair_lock_unlock(&_lock);
    if (buffer == nil) {
        buffer = [VVMetalBuffer bufferWithDevice:_device
                                          vulkan:_vulkan
                                          length:VVMetalUploadChunkLength
                                       maxLength:VVMetalUploadChunkLength
                                         options:MTLResourceStorageModeShared
                                           bytes:NULL];
        if (buffer == nil) {
            os_log_error(VVMetalLog(), "upload pool: cannot create a %d-byte buffer", VVMetalUploadChunkLength);
            return nil;
        }
        VVMetalWindowUseSetKind((__bridge const void *)buffer, VVMetalWindowUpload);
    }
    return [[VVMetalUploadChunk alloc] initWithPool:self buffer:buffer];
}

- (void)returnBuffer:(VVMetalBuffer *)buffer
{
    os_unfair_lock_lock(&_lock);
    if (_idle.count < kMaxIdleChunks) {
        [_idle addObject:buffer];
        gIdleChunks++;
    }
    os_unfair_lock_unlock(&_lock);
}

@end
