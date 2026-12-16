// 함수 테이블과 함수 핸들 (WI-32.004, REQ-139, METAL-DESIGN §10.8). 설명은 VVMetalFunctionTable.h.
#import "VVMetalFunctionTable.h"

#import <os/log.h>

#import "VVMetalBuffer.h"
#import "VVMetalPolicy.h"

// 칸 하나의 크기. 변환기(rewriteFunctionTableCalls)가 8바이트 칸의 아래 32비트를 함수 번호로 읽는다.
static const NSUInteger kSlotBytes = sizeof(uint64_t);

@implementation VVMetalFunctionHandle {
    id<MTLFunction> _function;
    id<MTLDevice> _device;
}

- (instancetype)initWithFunction:(id<MTLFunction>)function number:(uint32_t)number device:(id<MTLDevice>)device
{
    self = [super init];
    if (self != nil) {
        _function = function;
        _number = number;
        _device = device;
    }
    return self;
}

- (MTLFunctionType)functionType
{
    return _function.functionType;
}

- (NSString *)name
{
    return _function.name;
}

- (id<MTLDevice>)device
{
    return _device;
}

// 셰이더가 핸들을 값으로 받는 쓰임(argument buffer)은 테이블 칸과 같은 번호로 답한다.
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){_number};
}

@end

@implementation VVMetalVisibleFunctionTable {
    VVMetalBuffer *_buffer;
    NSUInteger _count;
}

+ (nullable instancetype)tableWithDevice:(id<MTLDevice>)device functionCount:(NSUInteger)count
{
    if (count == 0 || count > NSUIntegerMax / kSlotBytes) {
        os_log_error(VVMetalLog(), "visible function table: bad function count %lu", (unsigned long)count);
        return nil;
    }
    id<MTLBuffer> buffer = [device newBufferWithLength:count * kSlotBytes options:MTLResourceStorageModeShared];
    if (![(id)buffer isKindOfClass:[VVMetalBuffer class]]) {
        os_log_error(VVMetalLog(), "visible function table: buffer not created");
        return nil;
    }
    memset(buffer.contents, 0, buffer.length);  // 0은 빈 칸
    VVMetalVisibleFunctionTable *table = [[VVMetalVisibleFunctionTable alloc] initPrivate];
    table->_buffer = (VVMetalBuffer *)buffer;
    table->_count = count;
    return table;
}

- (instancetype)initPrivate
{
    return [super init];
}

- (VVMetalBuffer *)vvBuffer
{
    return _buffer;
}

- (void)setFunction:(nullable id<MTLFunctionHandle>)function atIndex:(NSUInteger)index
{
    if (index >= _count) {
        os_log_error(VVMetalLog(), "visible function table: index %lu out of range %lu", (unsigned long)index, (unsigned long)_count);
        return;
    }
    uint64_t value = 0;
    if ([(id)function isKindOfClass:[VVMetalFunctionHandle class]]) {
        value = ((VVMetalFunctionHandle *)function).number;
    } else if (function != nil) {
        os_log_error(VVMetalLog(), "visible function table: handle is not from this device's pipeline, slot %lu left empty",
                     (unsigned long)index);
    }
    ((uint64_t *)_buffer.contents)[index] = value;
}

- (void)setFunctions:(const id<MTLFunctionHandle> _Nullable[_Nonnull])functions withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setFunction:functions[i] atIndex:range.location + i];
    }
}

// argument buffer에 테이블을 넣는 쓰임은 지원하지 않는다(인코더에 직접 묶는 것만).
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){0};
}

#pragma mark MTLResource (버퍼를 따름)

- (id<MTLDevice>)device
{
    return _buffer.device;
}

- (NSString *)label
{
    return _buffer.label;
}

- (void)setLabel:(NSString *)label
{
    _buffer.label = label;
}

- (MTLCPUCacheMode)cpuCacheMode
{
    return _buffer.cpuCacheMode;
}

- (MTLStorageMode)storageMode
{
    return _buffer.storageMode;
}

- (MTLHazardTrackingMode)hazardTrackingMode
{
    return _buffer.hazardTrackingMode;
}

- (MTLResourceOptions)resourceOptions
{
    return _buffer.resourceOptions;
}

- (MTLPurgeableState)setPurgeableState:(MTLPurgeableState)state
{
    return [_buffer setPurgeableState:state];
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
    return _buffer.allocatedSize;
}

- (void)makeAliasable
{
}

- (BOOL)isAliasable
{
    return NO;
}

- (kern_return_t)setOwnerWithIdentity:(task_id_token_t)task_id_token
{
    (void)task_id_token;
    return KERN_SUCCESS;
}

@end
