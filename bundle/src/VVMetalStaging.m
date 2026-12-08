// 텍스처 복사용 임시 버퍼 풀 (WI-15.003).
#import "VVMetalStaging.h"

#import <os/lock.h>

#import "VVMetalPolicy.h"

// 가장 작은 버퍼. 작은 복사가 잦아도 버퍼 수가 늘지 않게 한다.
static const NSUInteger kMinStagingLength = 64 * 1024;
// 쉬는 버퍼 합의 상한. 4K BGRA8 화면(약 33 MB) 두 장이 들어가는 크기다.
static const NSUInteger kMaxIdleBytes = 80 * 1024 * 1024;
// 빌릴 때 요청보다 이만큼 넘게 큰 쉬는 버퍼는 고르지 않는다(작은 요청이 큰 버퍼를 오래 잡지 않게).
static const NSUInteger kMaxOversize = 4;

static _Atomic long gIdleStagingBuffers;
// 이 프로세스의 풀(약한 참조). VVMetalStagingTrimAll이 돈다.
static os_unfair_lock gPoolsLock = OS_UNFAIR_LOCK_INIT;
static NSHashTable<VVMetalStagingPool *> *gPools;

long VVMetalIdleStagingBufferCount(void)
{
    return gIdleStagingBuffers;
}

@interface VVMetalStagingPool ()
- (void)returnBuffer:(VVMetalBuffer *)buffer;
- (NSUInteger)trimIdle;
@end

NSUInteger VVMetalStagingTrimAll(void)
{
    os_unfair_lock_lock(&gPoolsLock);
    NSArray<VVMetalStagingPool *> *pools = gPools.allObjects;
    os_unfair_lock_unlock(&gPoolsLock);
    NSUInteger released = 0;
    for (VVMetalStagingPool *pool in pools) {
        released += [pool trimIdle];
    }
    return released;
}

@implementation VVMetalStagingLease {
    VVMetalStagingPool *_pool;
    VVMetalBuffer *_buffer;
}

- (instancetype)initWithPool:(VVMetalStagingPool *)pool buffer:(VVMetalBuffer *)buffer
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

- (void *)contents
{
    return _buffer.contents;
}

- (void)dealloc
{
    [_pool returnBuffer:_buffer];
}

@end

@implementation VVMetalStagingPool {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    os_unfair_lock _lock;
    NSMutableArray<VVMetalBuffer *> *_idle;
    NSUInteger _idleBytes;
}

+ (instancetype)poolWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan
{
    return [[VVMetalStagingPool alloc] initWithDevice:device vulkan:vulkan];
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
    os_unfair_lock_lock(&gPoolsLock);
    if (gPools == nil) {
        gPools = [NSHashTable weakObjectsHashTable];
    }
    [gPools addObject:self];
    os_unfair_lock_unlock(&gPoolsLock);
    return self;
}

// 쉬는 버퍼를 모두 내놓는다. 해제(매핑 풀기·메모리 해제)는 잠금 밖에서 배열이 사라질 때 일어난다.
- (NSUInteger)trimIdle
{
    os_unfair_lock_lock(&_lock);
    NSArray<VVMetalBuffer *> *released = [_idle copy];
    const NSUInteger bytes = _idleBytes;
    [_idle removeAllObjects];
    _idleBytes = 0;
    gIdleStagingBuffers -= (long)released.count;
    os_unfair_lock_unlock(&_lock);
    if (released.count > 0) {
        os_log(VVMetalLog(), "staging pool: released %lu idle buffers (%lu bytes) to make room", (unsigned long)released.count,
               (unsigned long)bytes);
    }
    return bytes;
}

static NSUInteger roundedLength(NSUInteger length)
{
    NSUInteger rounded = kMinStagingLength;
    while (rounded < length && rounded <= NSUIntegerMax / 2) {
        rounded *= 2;
    }
    return rounded;
}

- (VVMetalStagingLease *)leaseWithLength:(NSUInteger)length
{
    VVMetalBuffer *chosen = nil;
    os_unfair_lock_lock(&_lock);
    for (VVMetalBuffer *buffer in _idle) {
        if (buffer.length >= length && buffer.length / kMaxOversize <= MAX(length, kMinStagingLength) &&
            (chosen == nil || buffer.length < chosen.length)) {
            chosen = buffer;
        }
    }
    if (chosen != nil) {
        [_idle removeObjectIdenticalTo:chosen];
        _idleBytes -= chosen.length;
        gIdleStagingBuffers--;
    }
    os_unfair_lock_unlock(&_lock);
    if (chosen == nil) {
        const NSUInteger rounded = roundedLength(length);
        chosen = [VVMetalBuffer bufferWithDevice:_device
                                          vulkan:_vulkan
                                          length:rounded
                                       maxLength:(NSUInteger)_vulkan.limits.maxBufferLength
                                         options:MTLResourceStorageModeShared
                                           bytes:NULL];
        if (chosen == nil) {
            os_log_error(VVMetalLog(), "staging pool: cannot create a %lu-byte buffer", (unsigned long)rounded);
            return nil;
        }
    }
    return [[VVMetalStagingLease alloc] initWithPool:self buffer:chosen];
}

- (void)returnBuffer:(VVMetalBuffer *)buffer
{
    os_unfair_lock_lock(&_lock);
    const BOOL keep = buffer.length <= kMaxIdleBytes - MIN(_idleBytes, kMaxIdleBytes);
    if (keep) {
        [_idle addObject:buffer];
        _idleBytes += buffer.length;
        gIdleStagingBuffers++;
    }
    os_unfair_lock_unlock(&_lock);
    if (!keep) {
        os_log_debug(VVMetalLog(), "staging pool: releasing a %lu-byte buffer (idle %lu bytes)", (unsigned long)buffer.length,
                     (unsigned long)_idleBytes);
    }
}

@end
