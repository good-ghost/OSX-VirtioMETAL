// MTLArgumentEncoder 구현 (WI-30.010).
#import "VVMetalArgumentEncoder.h"

#import <objc/message.h>
#import <objc/runtime.h>

#import "VVMetalPolicy.h"
#import "VVMetalReflection.h"
#include "vvair2spv/vvair2spv.h"

static NSString *const kBitcodeSelectorName = @"bitcodeData";
static const NSUInteger kResourceSlotBytes = 8;  // 버퍼 주소, 텍스처·샘플러 번호
static const NSUInteger kMinimumAlignment = 8;

// 이어지는 번호 count개가 stride 간격으로 놓인 자리
typedef struct {
    vvair2spv_indirect_kind kind;
    uint32_t index;
    uint32_t count;
    NSUInteger offset;
    NSUInteger stride;
} VVArgumentSlot;

@implementation VVMetalArgumentEncoder {
    id<MTLDevice> _device;
    NSMutableData *_slots;  // VVArgumentSlot 배열
    NSUInteger _length;
    NSUInteger _alignment;
    NSString *_label;
    id<MTLBuffer> _buffer;
    uint8_t *_base;  // 쓸 자리의 시작. argument buffer를 정하지 않았거나 CPU로 쓸 수 없으면 NULL
}

- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _slots = [NSMutableData data];
    _alignment = kMinimumAlignment;
    return self;
}

#pragma mark 배치

// 필드들을 자리로 편다. 안쪽 구조체의 위치와 번호는 바깥 필드의 것에 더한다.
- (BOOL)addMembersOf:(const vvair2spv_argument *)argument parent:(size_t)parent offset:(NSUInteger)offset index:(uint32_t)index
{
    for (size_t i = parent; i < argument->member_count; i++) {
        const vvair2spv_struct_member *m = &argument->members[i];
        if (m->parent != parent) {
            continue;
        }
        const uint32_t elements = MAX(m->array_length, 1u);
        switch (m->indirect_kind) {
        case VVAIR2SPV_INDIRECT_STRUCT:
            if (elements > 1) {
                os_log_error(VVMetalLog(), "argument encoder: array of structs '%{public}s' is not supported", m->name);
                return NO;
            }
            if (![self addMembersOf:argument parent:i + 1 offset:offset + m->offset index:index + m->indirect_index]) {
                return NO;
            }
            break;
        case VVAIR2SPV_INDIRECT_BUFFER:
        case VVAIR2SPV_INDIRECT_TEXTURE:
        case VVAIR2SPV_INDIRECT_SAMPLER:
        case VVAIR2SPV_INDIRECT_CONSTANT: {
            // 배열은 두 모양이다: 자원 배열(번호 여러 개, 크기는 전체)과 길이가 있는 배열(크기는 원소 하나)
            const uint32_t count = MAX(m->indirect_count, elements);
            const VVArgumentSlot slot = {m->indirect_kind, index + m->indirect_index, count, offset + m->offset,
                                         m->array_length > 0 ? m->size : m->size / count};
            [_slots appendBytes:&slot length:sizeof slot];
            break;
        }
        case VVAIR2SPV_INDIRECT_NONE:
        case VVAIR2SPV_INDIRECT_OTHER:
            os_log_error(VVMetalLog(), "argument encoder: member '%{public}s' (%{public}s) is not supported", m->name, m->type_name);
            return NO;
        }
    }
    return YES;
}

+ (instancetype)encoderWithDevice:(id<MTLDevice>)device
                         function:(id<MTLFunction>)function
                      bufferIndex:(NSUInteger)index
                       reflection:(id __autoreleasing *)reflection
{
    const SEL selector = NSSelectorFromString(kBitcodeSelectorName);
    id bitcode = [(id)function respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)((id)function, selector) : nil;
    if (![bitcode isKindOfClass:[NSData class]]) {
        os_log_error(VVMetalLog(), "argument encoder: function %{public}@ has no bitcode", function.name);
        return nil;
    }
    vvair2spv_result described;
    const vvair2spv_status status =
        vvair2spv_describe_function([(NSData *)bitcode bytes], [(NSData *)bitcode length], function.name.UTF8String, &described);
    VVMetalArgumentEncoder *encoder = nil;
    if (status != VVAIR2SPV_OK) {
        os_log_error(VVMetalLog(), "argument encoder: function %{public}@: %{public}s", function.name, described.error ?: "no reason");
    } else {
        for (size_t i = 0; i < described.argument_count; i++) {
            const vvair2spv_argument *argument = &described.arguments[i];
            if (argument->kind != VVAIR2SPV_ARGUMENT_BUFFER || argument->index != index || argument->argument_buffer == 0) {
                continue;
            }
            encoder = [[VVMetalArgumentEncoder alloc] initWithDevice:device];
            encoder->_length = argument->size;
            encoder->_alignment = MAX((NSUInteger)argument->align, kMinimumAlignment);
            if (![encoder addMembersOf:argument parent:0 offset:0 index:0]) {
                encoder = nil;
            } else if (reflection != NULL) {
                *reflection = VVMetalBindingsFromResult(&described)[i];
            }
            break;
        }
        if (encoder == nil) {
            os_log_error(VVMetalLog(), "argument encoder: buffer %lu of function %{public}@ is not a supported argument buffer",
                         (unsigned long)index, function.name);
        }
    }
    vvair2spv_result_free(&described);
    return encoder;
}

// 스칼라·벡터·행렬의 크기와 정렬(MSL 규칙: 3성분 벡터는 4성분 자리를 쓴다). 모르는 형식이면 NO.
static BOOL constantLayout(MTLDataType type, NSUInteger *size, NSUInteger *alignment)
{
    const struct {
        MTLDataType first;  // 1성분. 2·3·4성분이 이어진다
        NSUInteger bytes;
    } vectors[] = {{MTLDataTypeFloat, 4}, {MTLDataTypeHalf, 2}, {MTLDataTypeInt, 4},   {MTLDataTypeUInt, 4},  {MTLDataTypeShort, 2},
                   {MTLDataTypeUShort, 2}, {MTLDataTypeChar, 1}, {MTLDataTypeUChar, 1}, {MTLDataTypeBool, 1}, {MTLDataTypeLong, 8},
                   {MTLDataTypeULong, 8}};
    for (size_t i = 0; i < sizeof vectors / sizeof vectors[0]; i++) {
        if (type >= vectors[i].first && type < vectors[i].first + 4) {
            const NSUInteger components = type - vectors[i].first + 1;
            *size = *alignment = vectors[i].bytes * (components == 3 ? 4 : components);
            return YES;
        }
    }
    const struct {
        MTLDataType first;  // 2x2. 2x3, 2x4, 3x2 … 4x4가 이어진다
        NSUInteger bytes;
    } matrices[] = {{MTLDataTypeFloat2x2, 4}, {MTLDataTypeHalf2x2, 2}};
    for (size_t i = 0; i < sizeof matrices / sizeof matrices[0]; i++) {
        if (type >= matrices[i].first && type < matrices[i].first + 9) {
            const NSUInteger columns = (type - matrices[i].first) / 3 + 2, rows = (type - matrices[i].first) % 3 + 2;
            *alignment = matrices[i].bytes * (rows == 3 ? 4 : rows);
            *size = *alignment * columns;
            return YES;
        }
    }
    return NO;
}

static NSUInteger alignUp(NSUInteger value, NSUInteger alignment)
{
    return (value + alignment - 1) / alignment * alignment;
}

+ (instancetype)encoderWithDevice:(id<MTLDevice>)device arguments:(NSArray<MTLArgumentDescriptor *> *)arguments
{
    VVMetalArgumentEncoder *encoder = [[VVMetalArgumentEncoder alloc] initWithDevice:device];
    NSArray<MTLArgumentDescriptor *> *sorted = [arguments
        sortedArrayUsingComparator:^NSComparisonResult(MTLArgumentDescriptor *a, MTLArgumentDescriptor *b) {
            return a.index < b.index ? NSOrderedAscending : a.index > b.index ? NSOrderedDescending : NSOrderedSame;
        }];
    NSUInteger offset = 0;
    for (MTLArgumentDescriptor *d in sorted) {
        NSUInteger size = kResourceSlotBytes, alignment = kResourceSlotBytes;
        vvair2spv_indirect_kind kind = VVAIR2SPV_INDIRECT_CONSTANT;
        if (d.dataType == MTLDataTypePointer) {
            kind = VVAIR2SPV_INDIRECT_BUFFER;
        } else if (d.dataType == MTLDataTypeTexture) {
            kind = VVAIR2SPV_INDIRECT_TEXTURE;
        } else if (d.dataType == MTLDataTypeSampler) {
            kind = VVAIR2SPV_INDIRECT_SAMPLER;
        } else if (!constantLayout(d.dataType, &size, &alignment)) {
            os_log_error(VVMetalLog(), "argument encoder: data type %lu is not supported", (unsigned long)d.dataType);
            return nil;
        }
        offset = alignUp(offset, kind == VVAIR2SPV_INDIRECT_CONSTANT ? MAX(alignment, d.constantBlockAlignment) : alignment);
        const VVArgumentSlot slot = {kind, (uint32_t)d.index, (uint32_t)MAX(d.arrayLength, (NSUInteger)1), offset, size};
        [encoder->_slots appendBytes:&slot length:sizeof slot];
        offset += size * slot.count;
        encoder->_alignment = MAX(encoder->_alignment, alignment);
    }
    if (offset == 0) {
        os_log_error(VVMetalLog(), "argument encoder: no arguments");
        return nil;
    }
    encoder->_length = alignUp(offset, encoder->_alignment);
    return encoder;
}

#pragma mark 쓰기

// 번호의 자리. 종류가 다르거나 없으면 NULL이고 이유를 로그에 남긴다.
- (void *)placeFor:(NSUInteger)index kind:(vvair2spv_indirect_kind)kind command:(const char *)command
{
    const VVArgumentSlot *slots = _slots.bytes;
    for (size_t i = 0; i < _slots.length / sizeof *slots; i++) {
        if (slots[i].kind == kind && index >= slots[i].index && index - slots[i].index < slots[i].count) {
            if (_base == NULL) {
                os_log_error(VVMetalLog(), "argument encoder: %{public}s before setArgumentBuffer with a CPU-writable buffer", command);
                return NULL;
            }
            return _base + slots[i].offset + (index - slots[i].index) * slots[i].stride;
        }
    }
    os_log_error(VVMetalLog(), "argument encoder: %{public}s at index %lu: no such argument", command, (unsigned long)index);
    return NULL;
}

- (void)write:(uint64_t)value at:(NSUInteger)index kind:(vvair2spv_indirect_kind)kind command:(const char *)command
{
    void *place = [self placeFor:index kind:kind command:command];
    if (place != NULL) {
        memcpy(place, &value, sizeof value);
    }
}

- (void)setArgumentBuffer:(id<MTLBuffer>)argumentBuffer offset:(NSUInteger)offset
{
    _buffer = argumentBuffer;
    _base = NULL;
    if (argumentBuffer == nil) {
        return;
    }
    if (argumentBuffer.contents == NULL || offset > argumentBuffer.length || _length > argumentBuffer.length - offset) {
        os_log_error(VVMetalLog(), "argument encoder: argument buffer (length %lu, offset %lu) cannot hold %lu bytes written by the CPU",
                     (unsigned long)argumentBuffer.length, (unsigned long)offset, (unsigned long)_length);
        return;
    }
    _base = (uint8_t *)argumentBuffer.contents + offset;
}

- (void)setArgumentBuffer:(id<MTLBuffer>)argumentBuffer startOffset:(NSUInteger)startOffset arrayElement:(NSUInteger)arrayElement
{
    [self setArgumentBuffer:argumentBuffer offset:startOffset + arrayElement * alignUp(_length, _alignment)];
}

- (void)setBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    const uint64_t address = buffer != nil ? buffer.gpuAddress : 0;
    [self write:address != 0 ? address + offset : 0 at:index kind:VVAIR2SPV_INDIRECT_BUFFER command:"setBuffer"];
}

- (void)setBuffers:(const id<MTLBuffer> _Nullable[_Nonnull])buffers offsets:(const NSUInteger[_Nonnull])offsets withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setBuffer:buffers[i] offset:offsets[i] atIndex:range.location + i];
    }
}

- (void)setTexture:(id<MTLTexture>)texture atIndex:(NSUInteger)index
{
    [self write:texture != nil ? texture.gpuResourceID._impl : 0 at:index kind:VVAIR2SPV_INDIRECT_TEXTURE command:"setTexture"];
}

- (void)setTextures:(const id<MTLTexture> _Nullable[_Nonnull])textures withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setTexture:textures[i] atIndex:range.location + i];
    }
}

- (void)setSamplerState:(id<MTLSamplerState>)sampler atIndex:(NSUInteger)index
{
    [self write:sampler != nil ? sampler.gpuResourceID._impl : 0 at:index kind:VVAIR2SPV_INDIRECT_SAMPLER command:"setSamplerState"];
}

- (void)setSamplerStates:(const id<MTLSamplerState> _Nullable[_Nonnull])samplers withRange:(NSRange)range
{
    for (NSUInteger i = 0; i < range.length; i++) {
        [self setSamplerState:samplers[i] atIndex:range.location + i];
    }
}

- (void *)constantDataAtIndex:(NSUInteger)index
{
    return [self placeFor:index kind:VVAIR2SPV_INDIRECT_CONSTANT command:"constantDataAtIndex"];
}

#pragma mark 속성

- (id<MTLDevice>)device
{
    return _device;
}

- (NSString *)label
{
    return _label;
}

- (void)setLabel:(NSString *)label
{
    _label = [label copy];
}

- (NSUInteger)encodedLength
{
    return _length;
}

- (NSUInteger)alignment
{
    return _alignment;
}

#pragma mark 지원하지 않는 것 (Tier 1 범위 밖)

- (void)unsupported:(const char *)command
{
    os_log_error(VVMetalLog(), "argument encoder: %{public}s is not supported", command);
}

- (id<MTLArgumentEncoder>)newArgumentEncoderForBufferAtIndex:(NSUInteger)index
{
    [self unsupported:"newArgumentEncoderForBufferAtIndex (nested argument buffer)"];
    return nil;
}

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)pipeline atIndex:(NSUInteger)index
{
    [self unsupported:"setRenderPipelineState"];
}

- (void)setRenderPipelineStates:(const id<MTLRenderPipelineState> _Nullable[_Nonnull])pipelines withRange:(NSRange)range
{
    [self unsupported:"setRenderPipelineStates"];
}

- (void)setComputePipelineState:(id<MTLComputePipelineState>)pipeline atIndex:(NSUInteger)index
{
    [self unsupported:"setComputePipelineState"];
}

- (void)setComputePipelineStates:(const id<MTLComputePipelineState> _Nullable[_Nonnull])pipelines withRange:(NSRange)range
{
    [self unsupported:"setComputePipelineStates"];
}

- (void)setIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandBuffer atIndex:(NSUInteger)index
{
    [self unsupported:"setIndirectCommandBuffer"];
}

- (void)setIndirectCommandBuffers:(const id<MTLIndirectCommandBuffer> _Nullable[_Nonnull])buffers withRange:(NSRange)range
{
    [self unsupported:"setIndirectCommandBuffers"];
}

- (void)setAccelerationStructure:(id<MTLAccelerationStructure>)accelerationStructure atIndex:(NSUInteger)index
{
    [self unsupported:"setAccelerationStructure"];
}

- (void)setVisibleFunctionTable:(id<MTLVisibleFunctionTable>)visibleFunctionTable atIndex:(NSUInteger)index
{
    [self unsupported:"setVisibleFunctionTable"];
}

- (void)setVisibleFunctionTables:(const id<MTLVisibleFunctionTable> _Nullable[_Nonnull])tables withRange:(NSRange)range
{
    [self unsupported:"setVisibleFunctionTables"];
}

- (void)setIntersectionFunctionTable:(id<MTLIntersectionFunctionTable>)table atIndex:(NSUInteger)index
{
    [self unsupported:"setIntersectionFunctionTable"];
}

- (void)setIntersectionFunctionTables:(const id<MTLIntersectionFunctionTable> _Nullable[_Nonnull])tables withRange:(NSRange)range
{
    [self unsupported:"setIntersectionFunctionTables"];
}

- (void)setDepthStencilState:(id<MTLDepthStencilState>)depthStencilState atIndex:(NSUInteger)index API_AVAILABLE(macos(26.0))
{
    [self unsupported:"setDepthStencilState"];
}

- (void)setDepthStencilStates:(const id<MTLDepthStencilState> _Nullable[_Nonnull])states withRange:(NSRange)range API_AVAILABLE(macos(26.0))
{
    [self unsupported:"setDepthStencilStates"];
}

@end

#pragma mark - 함수 객체

// 다른 장치의 함수는 원래(상위 클래스) 구현으로 보낸다. ARC의 new… 규칙에 맞게 보유한 객체를 돌려준다.
static id newArgumentEncoder(id self, SEL selector, NSUInteger index) NS_RETURNS_RETAINED;
static id newArgumentEncoder(id self, SEL selector, NSUInteger index)
{
    id<MTLDevice> device = [(id<MTLFunction>)self device];
    if ([(id)device conformsToProtocol:@protocol(VVMetalDeviceInternal)]) {
        return [VVMetalArgumentEncoder encoderWithDevice:device function:self bufferIndex:index reflection:NULL];
    }
    typedef id (*Original)(id, SEL, NSUInteger) NS_RETURNS_RETAINED;
    const Original original = (Original)class_getMethodImplementation(class_getSuperclass(object_getClass(self)), selector);
    return original(self, selector, index);
}

static id newArgumentEncoderWithReflection(id self, SEL selector, NSUInteger index, id __autoreleasing *reflection) NS_RETURNS_RETAINED;
static id newArgumentEncoderWithReflection(id self, SEL selector, NSUInteger index, id __autoreleasing *reflection)
{
    id<MTLDevice> device = [(id<MTLFunction>)self device];
    if ([(id)device conformsToProtocol:@protocol(VVMetalDeviceInternal)]) {
        return [VVMetalArgumentEncoder encoderWithDevice:device function:self bufferIndex:index reflection:reflection];
    }
    typedef id (*Original)(id, SEL, NSUInteger, id __autoreleasing *) NS_RETURNS_RETAINED;
    const Original original = (Original)class_getMethodImplementation(class_getSuperclass(object_getClass(self)), selector);
    return original(self, selector, index, reflection);
}

void VVMetalInstallArgumentEncoderHook(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // 함수 객체의 실제 클래스(_MTLFunctionInternal)에는 이 선택자가 없고 상위 클래스(_MTLFunction)에 있다(MA-27, mtlifacedump).
        // 하위 클래스에 더하기만 하므로 Metal의 구현은 그대로 남는다. 이미 있으면(다른 macOS 빌드) 건드리지 않는다.
        Class functionClass = objc_getClass("_MTLFunctionInternal");
        const SEL plain = @selector(newArgumentEncoderWithBufferIndex:), reflecting = @selector(newArgumentEncoderWithBufferIndex:reflection:);
        const BOOL added = functionClass != Nil && class_addMethod(functionClass, plain, (IMP)newArgumentEncoder, "@24@0:8Q16") &&
                           class_addMethod(functionClass, reflecting, (IMP)newArgumentEncoderWithReflection, "@32@0:8Q16^@24");
        if (!added) {
            os_log_error(VVMetalLog(), "argument encoder: function class not extended; newArgumentEncoderWithBufferIndex: stays with Metal");
        }
    });
}
