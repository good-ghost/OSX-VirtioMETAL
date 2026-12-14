// 텍스처 복사용 임시 버퍼 풀 (WI-15.003).
#import "VVMetalStaging.h"

#import <os/lock.h>

#import "VVMetalPolicy.h"
#import "VVMetalReclaim.h"
#import "VVMetalWindowUse.h"

// 가장 작은 버퍼. 작은 복사가 잦아도 버퍼 수가 늘지 않게 한다.
static const NSUInteger kMinStagingLength = 64 * 1024;
// 쉬는 버퍼 합의 상한. 4K BGRA8 화면(약 33 MB) 두 장이 들어가는 크기다.
static const NSUInteger kMaxIdleBytes = 80 * 1024 * 1024;
// 빌릴 때 요청보다 이만큼 넘게 큰 쉬는 버퍼는 고르지 않는다(작은 요청이 큰 버퍼를 오래 잡지 않게).
static const NSUInteger kMaxOversize = 4;
// 임시 버퍼를 만들지 못했을 때 빌려준 버퍼가 풀에 돌아오기를 기다리는 시간의 합 상한(WI-28.003, MA-115). 커널 창 몫이
// 앞 명령 버퍼들의 임시 버퍼로 차 있으면 쉬는 버퍼를 비워도 자리가 없다. 그 버퍼는 GPU가 끝내고 명령 버퍼의 완료 처리가
// 기록을 놓을 때 돌아온다. 기다리지 않으면 그 명령 버퍼를 버리게 되어(WindowServer 한 프레임) 잠깐 기다리는 편이 낫다.
// 상한은 지금 인코딩 중인 명령 버퍼가 쥔 버퍼처럼 돌아오지 않는 경우에 인코딩 스레드를 오래 잡지 않기 위한 것이다.
static const NSTimeInterval kMaxReturnWaitSeconds = 0.5;

static _Atomic long gIdleStagingBuffers;
// 이 프로세스의 풀(약한 참조). VVMetalStagingReleaseOldest가 돈다.
static os_unfair_lock gPoolsLock = OS_UNFAIR_LOCK_INIT;
static NSHashTable<VVMetalStagingPool *> *gPools;

long VVMetalIdleStagingBufferCount(void)
{
    return gIdleStagingBuffers;
}

@interface VVMetalStagingPool ()
- (void)returnBuffer:(VVMetalBuffer *)buffer;
- (void)noteReturned;
- (NSUInteger)releaseOldestKeeping:(NSUInteger)keepBytes;
- (NSUInteger)releaseAtLeast:(NSUInteger)minBytes;
@end

// 쉬는 버퍼를 내놓을 때까지 풀을 돈다.
static NSUInteger releaseFromPools(NSUInteger (^release)(VVMetalStagingPool *pool))
{
    os_unfair_lock_lock(&gPoolsLock);
    NSArray<VVMetalStagingPool *> *pools = gPools.allObjects;
    os_unfair_lock_unlock(&gPoolsLock);
    for (VVMetalStagingPool *pool in pools) {
        const NSUInteger released = release(pool);
        if (released != 0) {
            return released;
        }
    }
    return 0;
}

NSUInteger VVMetalStagingReleaseOldest(NSUInteger keepBytes)
{
    return releaseFromPools(^NSUInteger(VVMetalStagingPool *pool) {
        return [pool releaseOldestKeeping:keepBytes];
    });
}

NSUInteger VVMetalStagingRelease(NSUInteger minBytes)
{
    return releaseFromPools(^NSUInteger(VVMetalStagingPool *pool) {
        return [pool releaseAtLeast:minBytes];
    });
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
    _buffer = nil;  // 풀이 쉬게 두지 않은 버퍼는 여기서 해제된다
    [_pool noteReturned];  // 해제까지 끝난 뒤에 알려야 기다리던 쪽이 그 자리를 쓸 수 있다
}

@end

@implementation VVMetalStagingPool {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    os_unfair_lock _lock;
    NSMutableArray<VVMetalBuffer *> *_idle;
    NSUInteger _idleBytes;
    NSCondition *_returnCondition;  // _outstanding, _returnCount를 보호하고 버퍼가 돌아올 때 알린다
    NSUInteger _outstanding;        // 빌려주고 아직 돌아오지 않은 버퍼 수
    uint64_t _returnCount;          // 돌아온 버퍼 수(누적)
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
    _returnCondition = [[NSCondition alloc] init];
    os_unfair_lock_lock(&gPoolsLock);
    if (gPools == nil) {
        gPools = [NSHashTable weakObjectsHashTable];
    }
    [gPools addObject:self];
    os_unfair_lock_unlock(&gPoolsLock);
    return self;
}

- (NSUInteger)releaseOldestKeeping:(NSUInteger)keepBytes
{
    VVMetalBuffer *oldest = nil;
    os_unfair_lock_lock(&_lock);
    if (_idleBytes > keepBytes) {
        oldest = _idle.firstObject;  // 뒤에 넣고 앞에서 놓는다
        if (oldest != nil) {
            [_idle removeObjectAtIndex:0];
            _idleBytes -= oldest.length;
            gIdleStagingBuffers--;
        }
    }
    os_unfair_lock_unlock(&_lock);
    return oldest.length;  // oldest는 여기서 해제된다(잠금 밖)
}

- (NSUInteger)releaseAtLeast:(NSUInteger)minBytes
{
    VVMetalBuffer *chosen = nil;
    os_unfair_lock_lock(&_lock);
    for (VVMetalBuffer *buffer in _idle) {
        if (buffer.length >= minBytes &&
            (chosen == nil || (minBytes != 0 ? buffer.length < chosen.length : buffer.length > chosen.length))) {
            chosen = buffer;
        }
    }
    if (chosen != nil) {
        [_idle removeObjectIdenticalTo:chosen];
        _idleBytes -= chosen.length;
        gIdleStagingBuffers--;
    }
    os_unfair_lock_unlock(&_lock);
    return chosen.length;  // chosen은 여기서 해제된다(잠금 밖)
}

static NSUInteger roundedLength(NSUInteger length)
{
    NSUInteger rounded = kMinStagingLength;
    while (rounded < length && rounded <= NSUIntegerMax / 2) {
        rounded *= 2;
    }
    return rounded;
}

// 쉬는 버퍼 가운데 length에 맞는 가장 작은 것을 꺼낸다. 없으면 nil.
- (nullable VVMetalBuffer *)takeIdleWithLength:(NSUInteger)length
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
    return chosen;
}

- (nullable VVMetalBuffer *)createWithLength:(NSUInteger)rounded
{
    return [VVMetalBuffer bufferWithDevice:_device
                                    vulkan:_vulkan
                                    length:rounded
                                 maxLength:(NSUInteger)_vulkan.limits.maxBufferLength
                                   options:MTLResourceStorageModeShared
                                     bytes:NULL];
}

- (uint64_t)returnCount
{
    [_returnCondition lock];
    const uint64_t count = _returnCount;
    [_returnCondition unlock];
    return count;
}

// 돌아온 버퍼 수가 *seen보다 늘기를 최대 timeout초 기다리고 *seen을 지금 값으로 바꾼다. 늘었으면 YES, 빌려준 것이 없으면 바로 NO.
// 만들기를 시도하기 전에 센 값을 넘겨야, 만들다 실패하고 기다리기 시작하는 사이에 돌아온 버퍼를 놓치지 않는다(WI-29.006).
- (BOOL)waitForReturnSince:(uint64_t *)seen timeout:(NSTimeInterval)timeout
{
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    [_returnCondition lock];
    while (_returnCount == *seen && _outstanding > 0) {
        if (![_returnCondition waitUntilDate:deadline]) {
            break;
        }
    }
    const BOOL returned = _returnCount != *seen;
    *seen = _returnCount;
    [_returnCondition unlock];
    return returned;
}

// 만들지 못했을 때: 빌려준 버퍼가 돌아오기를 기다리고, 그 버퍼를 다시 쓰거나 쉬는 버퍼를 비운 뒤 다시 만든다. 돌아오는 버퍼가
// 없거나 상한이 지나면 nil(WI-28.003, MA-115).
- (nullable VVMetalBuffer *)bufferAfterReturnWithLength:(NSUInteger)length rounded:(NSUInteger)rounded since:(uint64_t)seen
{
    NSDate *started = [NSDate date];
    NSTimeInterval remaining = kMaxReturnWaitSeconds;
    while (remaining > 0 && [self waitForReturnSince:&seen timeout:remaining]) {
        VVMetalBuffer *buffer = [self takeIdleWithLength:length];
        if (buffer == nil) {
            buffer = [self createWithLength:rounded];  // 막히면 쉬는 메모리를 놓고 다시 해 본다
        }
        const double waitedMs = -started.timeIntervalSinceNow * 1000.0;
        if (buffer != nil) {
            os_log(VVMetalLog(), "staging pool: got a %lu-byte buffer after waiting %.1f ms for returned buffers",
                   (unsigned long)buffer.length, waitedMs);
            return buffer;
        }
        remaining = kMaxReturnWaitSeconds - waitedMs / 1000.0;
    }
    return nil;
}

- (VVMetalStagingLease *)leaseWithLength:(NSUInteger)length
{
    VVMetalBuffer *chosen = [self takeIdleWithLength:length];
    if (chosen == nil) {
        const NSUInteger rounded = roundedLength(length);
        const uint64_t seen = [self returnCount];
        chosen = [self createWithLength:rounded];
        if (chosen == nil) {
            chosen = [self bufferAfterReturnWithLength:length rounded:rounded since:seen];
        }
        if (chosen == nil) {
            VVMetalWindowUseLog("staging-failed", rounded);
            os_log_error(VVMetalLog(), "staging pool: cannot create a %lu-byte buffer", (unsigned long)rounded);
            return nil;
        }
    }
    VVMetalWindowUseSetKind((__bridge const void *)chosen, VVMetalWindowStagingLeased);
    [_returnCondition lock];
    _outstanding++;
    [_returnCondition unlock];
    return [[VVMetalStagingLease alloc] initWithPool:self buffer:chosen];
}

- (void)returnBuffer:(VVMetalBuffer *)buffer
{
    os_unfair_lock_lock(&_lock);
    const BOOL keep = buffer.length <= kMaxIdleBytes - MIN(_idleBytes, kMaxIdleBytes);
    if (keep) {
        [_idle addObject:buffer];
        _idleBytes += buffer.length;
        VVMetalWindowUseSetKind((__bridge const void *)buffer, VVMetalWindowStagingIdle);
        gIdleStagingBuffers++;
    }
    const BOOL above = _idleBytes > VVMetalQuietKeepStagingBytes;
    os_unfair_lock_unlock(&_lock);
    if (keep && above) {
        VVMetalReclaimWhenQuiet();
    }
    if (!keep) {
        os_log_debug(VVMetalLog(), "staging pool: releasing a %lu-byte buffer (idle %lu bytes)", (unsigned long)buffer.length,
                     (unsigned long)_idleBytes);
    }
}

// 빌려준 버퍼가 쉬게 되었거나 해제되었다. 기다리는 쪽은 둘 다 자리가 생긴 것으로 본다(WI-28.003).
- (void)noteReturned
{
    [_returnCondition lock];
    _outstanding--;
    _returnCount++;
    [_returnCondition broadcast];
    [_returnCondition unlock];
}

@end
