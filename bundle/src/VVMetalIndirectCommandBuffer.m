// 간접 명령 버퍼 (WI-32.003, REQ-139, METAL-DESIGN §10.8). 설명은 VVMetalIndirectCommandBuffer.h.
#import "VVMetalIndirectCommandBuffer.h"

#import <os/lock.h>
#import <os/log.h>

#import "VVMetalPolicy.h"

// 명령 자리 하나가 차지한다고 답하는 크기. Metal은 ICB의 크기를 장치마다 다르게 답한다. 우리는 CPU 객체라 실제 GPU
// 메모리는 쓰지 않지만, allocatedSize가 0이면 앱이 메모리 계산을 틀릴 수 있어 그럴듯한 값을 둔다.
static const NSUInteger kBytesPerCommand = 256;
// Metal의 버퍼 묶음 자리 수(31)를 넘는 번호는 받지 않는다.
static const NSUInteger kMaxBufferIndex = 31;

typedef NS_ENUM(NSUInteger, VVIndirectKind) {
    VVIndirectKindNone = 0,
    VVIndirectKindDraw,
    VVIndirectKindDrawIndexed,
    VVIndirectKindDrawPatches,
    VVIndirectKindDrawIndexedPatches,
    VVIndirectKindDrawMesh,
    VVIndirectKindDispatchThreadgroups,
    VVIndirectKindDispatchThreads,
};

// 버퍼 묶음 하나(번호, 버퍼, offset, 정점 속성 stride).
@interface VVIndirectBinding : NSObject <NSCopying>
@property(nonatomic, strong) id<MTLBuffer> buffer;
@property(nonatomic) NSUInteger offset;
@property(nonatomic) NSUInteger stride;
@property(nonatomic) BOOL hasStride;
@end

@implementation VVIndirectBinding
- (id)copyWithZone:(NSZone *)zone
{
    VVIndirectBinding *copy = [[VVIndirectBinding allocWithZone:zone] init];
    copy.buffer = _buffer;
    copy.offset = _offset;
    copy.stride = _stride;
    copy.hasStride = _hasStride;
    return copy;
}
@end

static void bind(NSMutableDictionary<NSNumber *, VVIndirectBinding *> *bindings, id<MTLBuffer> buffer, NSUInteger offset, NSUInteger index,
                 BOOL hasStride, NSUInteger stride)
{
    if (index >= kMaxBufferIndex) {
        os_log_error(VVMetalLog(), "indirect command: buffer index %lu out of range, ignored", (unsigned long)index);
        return;
    }
    VVIndirectBinding *binding = [[VVIndirectBinding alloc] init];
    binding.buffer = buffer;
    binding.offset = offset;
    binding.hasStride = hasStride;
    binding.stride = stride;
    bindings[@(index)] = binding;
}

static NSMutableDictionary *deepCopy(NSDictionary *bindings)
{
    return [[NSMutableDictionary alloc] initWithDictionary:bindings copyItems:YES];
}

#pragma mark 렌더 명령

@interface VVIndirectRenderCommand : NSObject <MTLIndirectRenderCommand>
@property(nonatomic) VVIndirectKind kind;
@end

@implementation VVIndirectRenderCommand {
    @public
    id<MTLRenderPipelineState> _pipeline;
    NSMutableDictionary<NSNumber *, VVIndirectBinding *> *_vertexBuffers;
    NSMutableDictionary<NSNumber *, VVIndirectBinding *> *_fragmentBuffers;
    id<MTLDepthStencilState> _depthStencil;
    BOOL _hasDepthStencil;
    float _depthBias[3];
    BOOL _hasDepthBias;
    MTLDepthClipMode _clipMode;
    BOOL _hasClipMode;
    MTLCullMode _cullMode;
    BOOL _hasCullMode;
    MTLWinding _winding;
    BOOL _hasWinding;
    MTLTriangleFillMode _fillMode;
    BOOL _hasFillMode;
    MTLPrimitiveType _primitive;
    NSUInteger _start;
    NSUInteger _count;
    NSUInteger _instanceCount;
    NSUInteger _baseInstance;
    NSInteger _baseVertex;
    MTLIndexType _indexType;
    id<MTLBuffer> _indexBuffer;
    NSUInteger _indexOffset;
    // 패치(WI-32.006): 패치 색인 버퍼와 계수 버퍼
    id<MTLBuffer> _patchIndexBuffer;
    NSUInteger _patchIndexOffset;
    NSUInteger _controlPoints;
    id<MTLBuffer> _factorBuffer;
    NSUInteger _factorOffset;
    NSUInteger _factorStride;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        [self reset];
    }
    return self;
}

- (void)reset
{
    _kind = VVIndirectKindNone;
    _pipeline = nil;
    _vertexBuffers = [NSMutableDictionary dictionary];
    _fragmentBuffers = [NSMutableDictionary dictionary];
    _depthStencil = nil;
    _hasDepthStencil = _hasDepthBias = _hasClipMode = _hasCullMode = _hasWinding = _hasFillMode = NO;
    _indexBuffer = nil;
    _patchIndexBuffer = nil;
    _factorBuffer = nil;
}

- (VVIndirectRenderCommand *)duplicate
{
    VVIndirectRenderCommand *c = [[VVIndirectRenderCommand alloc] init];
    c->_kind = _kind;
    c->_pipeline = _pipeline;
    c->_vertexBuffers = deepCopy(_vertexBuffers);
    c->_fragmentBuffers = deepCopy(_fragmentBuffers);
    c->_depthStencil = _depthStencil;
    c->_hasDepthStencil = _hasDepthStencil;
    memcpy(c->_depthBias, _depthBias, sizeof _depthBias);
    c->_hasDepthBias = _hasDepthBias;
    c->_clipMode = _clipMode;
    c->_hasClipMode = _hasClipMode;
    c->_cullMode = _cullMode;
    c->_hasCullMode = _hasCullMode;
    c->_winding = _winding;
    c->_hasWinding = _hasWinding;
    c->_fillMode = _fillMode;
    c->_hasFillMode = _hasFillMode;
    c->_primitive = _primitive;
    c->_start = _start;
    c->_count = _count;
    c->_instanceCount = _instanceCount;
    c->_baseInstance = _baseInstance;
    c->_baseVertex = _baseVertex;
    c->_indexType = _indexType;
    c->_indexBuffer = _indexBuffer;
    c->_indexOffset = _indexOffset;
    c->_patchIndexBuffer = _patchIndexBuffer;
    c->_patchIndexOffset = _patchIndexOffset;
    c->_controlPoints = _controlPoints;
    c->_factorBuffer = _factorBuffer;
    c->_factorOffset = _factorOffset;
    c->_factorStride = _factorStride;
    return c;
}

- (void)setRenderPipelineState:(id<MTLRenderPipelineState>)pipelineState
{
    _pipeline = pipelineState;
}

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    bind(_vertexBuffers, buffer, offset, index, NO, 0);
}

- (void)setVertexBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    bind(_vertexBuffers, buffer, offset, index, YES, stride);
}

- (void)setFragmentBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    bind(_fragmentBuffers, buffer, offset, index, NO, 0);
}

- (void)drawPrimitives:(MTLPrimitiveType)primitiveType
           vertexStart:(NSUInteger)vertexStart
           vertexCount:(NSUInteger)vertexCount
         instanceCount:(NSUInteger)instanceCount
          baseInstance:(NSUInteger)baseInstance
{
    _kind = VVIndirectKindDraw;
    _primitive = primitiveType;
    _start = vertexStart;
    _count = vertexCount;
    _instanceCount = instanceCount;
    _baseInstance = baseInstance;
}

- (void)drawIndexedPrimitives:(MTLPrimitiveType)primitiveType
                   indexCount:(NSUInteger)indexCount
                    indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indexBuffer
            indexBufferOffset:(NSUInteger)indexBufferOffset
                instanceCount:(NSUInteger)instanceCount
                   baseVertex:(NSInteger)baseVertex
                 baseInstance:(NSUInteger)baseInstance
{
    _kind = VVIndirectKindDrawIndexed;
    _primitive = primitiveType;
    _count = indexCount;
    _indexType = indexType;
    _indexBuffer = indexBuffer;
    _indexOffset = indexBufferOffset;
    _instanceCount = instanceCount;
    _baseVertex = baseVertex;
    _baseInstance = baseInstance;
}

// 패치(테셀레이션, WI-32.006): 실행할 때 인코더의 setTessellationFactorBuffer·drawPatches·drawIndexedPatches로 옮긴다.
- (void)drawPatches:(NSUInteger)numberOfPatchControlPoints
                 patchStart:(NSUInteger)patchStart
                 patchCount:(NSUInteger)patchCount
           patchIndexBuffer:(nullable id<MTLBuffer>)patchIndexBuffer
     patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset
              instanceCount:(NSUInteger)instanceCount
               baseInstance:(NSUInteger)baseInstance
   tessellationFactorBuffer:(id<MTLBuffer>)buffer
tessellationFactorBufferOffset:(NSUInteger)offset
tessellationFactorBufferInstanceStride:(NSUInteger)instanceStride
{
    _kind = VVIndirectKindDrawPatches;
    _controlPoints = numberOfPatchControlPoints;
    _start = patchStart;
    _count = patchCount;
    _patchIndexBuffer = patchIndexBuffer;
    _patchIndexOffset = patchIndexBufferOffset;
    _instanceCount = instanceCount;
    _baseInstance = baseInstance;
    _factorBuffer = buffer;
    _factorOffset = offset;
    _factorStride = instanceStride;
}

- (void)drawIndexedPatches:(NSUInteger)numberOfPatchControlPoints
                 patchStart:(NSUInteger)patchStart
                 patchCount:(NSUInteger)patchCount
           patchIndexBuffer:(nullable id<MTLBuffer>)patchIndexBuffer
     patchIndexBufferOffset:(NSUInteger)patchIndexBufferOffset
    controlPointIndexBuffer:(id<MTLBuffer>)controlPointIndexBuffer
controlPointIndexBufferOffset:(NSUInteger)controlPointIndexBufferOffset
              instanceCount:(NSUInteger)instanceCount
               baseInstance:(NSUInteger)baseInstance
   tessellationFactorBuffer:(id<MTLBuffer>)buffer
tessellationFactorBufferOffset:(NSUInteger)offset
tessellationFactorBufferInstanceStride:(NSUInteger)instanceStride
{
    _kind = VVIndirectKindDrawIndexedPatches;
    _controlPoints = numberOfPatchControlPoints;
    _start = patchStart;
    _count = patchCount;
    _patchIndexBuffer = patchIndexBuffer;
    _patchIndexOffset = patchIndexBufferOffset;
    _indexBuffer = controlPointIndexBuffer;
    _indexOffset = controlPointIndexBufferOffset;
    _instanceCount = instanceCount;
    _baseInstance = baseInstance;
    _factorBuffer = buffer;
    _factorOffset = offset;
    _factorStride = instanceStride;
}

// mesh 셰이더는 범위 밖이다(PHASE-PLAN-32 §2). 기록만 하고 실행에서 지원하지 않는다고 알린다.
- (void)setObjectThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
}

- (void)setObjectBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
}

- (void)setMeshBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
}

- (void)drawMeshThreadgroups:(MTLSize)threadgroupsPerGrid
 threadsPerObjectThreadgroup:(MTLSize)threadsPerObjectThreadgroup
   threadsPerMeshThreadgroup:(MTLSize)threadsPerMeshThreadgroup
{
    _kind = VVIndirectKindDrawMesh;
}

- (void)drawMeshThreads:(MTLSize)threadsPerGrid
 threadsPerObjectThreadgroup:(MTLSize)threadsPerObjectThreadgroup
   threadsPerMeshThreadgroup:(MTLSize)threadsPerMeshThreadgroup
{
    _kind = VVIndirectKindDrawMesh;
}

// 렌더 명령 사이의 장벽: 우리 렌더 인코더는 그리기를 차례로 기록하므로 따로 할 일이 없다.
- (void)setBarrier
{
}

- (void)clearBarrier
{
}

- (void)setDepthStencilState:(nullable id<MTLDepthStencilState>)depthStencilState
{
    _depthStencil = depthStencilState;
    _hasDepthStencil = YES;
}

- (void)setDepthBias:(float)depthBias slopeScale:(float)slopeScale clamp:(float)clamp
{
    _depthBias[0] = depthBias;
    _depthBias[1] = slopeScale;
    _depthBias[2] = clamp;
    _hasDepthBias = YES;
}

- (void)setDepthClipMode:(MTLDepthClipMode)depthClipMode
{
    _clipMode = depthClipMode;
    _hasClipMode = YES;
}

- (void)setCullMode:(MTLCullMode)cullMode
{
    _cullMode = cullMode;
    _hasCullMode = YES;
}

- (void)setFrontFacingWinding:(MTLWinding)frontFacingWindning
{
    _winding = frontFacingWindning;
    _hasWinding = YES;
}

- (void)setTriangleFillMode:(MTLTriangleFillMode)fillMode
{
    _fillMode = fillMode;
    _hasFillMode = YES;
}

@end

#pragma mark compute 명령

@interface VVIndirectComputeCommand : NSObject <MTLIndirectComputeCommand>
@property(nonatomic) VVIndirectKind kind;
@end

@implementation VVIndirectComputeCommand {
    @public
    id<MTLComputePipelineState> _pipeline;
    NSMutableDictionary<NSNumber *, VVIndirectBinding *> *_buffers;
    NSMutableDictionary<NSNumber *, NSNumber *> *_threadgroupMemory;
    MTLRegion _stageInRegion;
    BOOL _hasStageInRegion;
    MTLSize _grid;
    MTLSize _threadsPerThreadgroup;
}

- (instancetype)init
{
    self = [super init];
    if (self != nil) {
        [self reset];
    }
    return self;
}

- (void)reset
{
    _kind = VVIndirectKindNone;
    _pipeline = nil;
    _buffers = [NSMutableDictionary dictionary];
    _threadgroupMemory = [NSMutableDictionary dictionary];
    _hasStageInRegion = NO;
}

- (VVIndirectComputeCommand *)duplicate
{
    VVIndirectComputeCommand *c = [[VVIndirectComputeCommand alloc] init];
    c->_kind = _kind;
    c->_pipeline = _pipeline;
    c->_buffers = deepCopy(_buffers);
    c->_threadgroupMemory = [_threadgroupMemory mutableCopy];
    c->_stageInRegion = _stageInRegion;
    c->_hasStageInRegion = _hasStageInRegion;
    c->_grid = _grid;
    c->_threadsPerThreadgroup = _threadsPerThreadgroup;
    return c;
}

- (void)setComputePipelineState:(id<MTLComputePipelineState>)pipelineState
{
    _pipeline = pipelineState;
}

- (void)setKernelBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset atIndex:(NSUInteger)index
{
    bind(_buffers, buffer, offset, index, NO, 0);
}

- (void)setKernelBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset attributeStride:(NSUInteger)stride atIndex:(NSUInteger)index
{
    bind(_buffers, buffer, offset, index, YES, stride);
}

- (void)concurrentDispatchThreadgroups:(MTLSize)threadgroupsPerGrid threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
{
    _kind = VVIndirectKindDispatchThreadgroups;
    _grid = threadgroupsPerGrid;
    _threadsPerThreadgroup = threadsPerThreadgroup;
}

- (void)concurrentDispatchThreads:(MTLSize)threadsPerGrid threadsPerThreadgroup:(MTLSize)threadsPerThreadgroup
{
    _kind = VVIndirectKindDispatchThreads;
    _grid = threadsPerGrid;
    _threadsPerThreadgroup = threadsPerThreadgroup;
}

// dispatch 사이 장벽: 우리 compute 인코더는 dispatch마다 장벽을 넣으므로 따로 할 일이 없다.
- (void)setBarrier
{
}

- (void)clearBarrier
{
}

// imageblock은 타일 셰이더용이라 범위 밖이다.
- (void)setImageblockWidth:(NSUInteger)width height:(NSUInteger)height
{
}

- (void)setThreadgroupMemoryLength:(NSUInteger)length atIndex:(NSUInteger)index
{
    _threadgroupMemory[@(index)] = @(length);
}

- (void)setStageInRegion:(MTLRegion)region
{
    _stageInRegion = region;
    _hasStageInRegion = YES;
}

@end

#pragma mark 간접 명령 버퍼

@implementation VVMetalIndirectCommandBuffer {
    id<MTLDevice> _device;
    MTLIndirectCommandBufferDescriptor *_descriptor;
    NSUInteger _count;
    MTLResourceOptions _options;
    NSString *_label;
    // 명령 자리. 처음 물을 때 만든다. 여러 스레드가 서로 다른 자리를 채울 수 있다.
    os_unfair_lock _lock;
    NSMutableDictionary<NSNumber *, VVIndirectRenderCommand *> *_render;
    NSMutableDictionary<NSNumber *, VVIndirectComputeCommand *> *_compute;
}

static const MTLIndirectCommandType kRenderTypes = MTLIndirectCommandTypeDraw | MTLIndirectCommandTypeDrawIndexed |
                                                   MTLIndirectCommandTypeDrawPatches | MTLIndirectCommandTypeDrawIndexedPatches;
static const MTLIndirectCommandType kComputeTypes = MTLIndirectCommandTypeConcurrentDispatch | MTLIndirectCommandTypeConcurrentDispatchThreads;

+ (nullable instancetype)bufferWithDevice:(id<MTLDevice>)device
                               descriptor:(MTLIndirectCommandBufferDescriptor *)descriptor
                          maxCommandCount:(NSUInteger)maxCount
                                  options:(MTLResourceOptions)options
{
    const MTLIndirectCommandType types = descriptor.commandTypes;
    NSString *reason = nil;
    if (maxCount == 0) {
        reason = @"maxCommandCount is 0";
    } else if (types == 0 || (types & ~(kRenderTypes | kComputeTypes)) != 0) {
        reason = [NSString stringWithFormat:@"command types 0x%lx (mesh commands are not supported)", (unsigned long)types];
    } else if ((types & kRenderTypes) != 0 && (types & kComputeTypes) != 0) {
        reason = @"render and compute commands mixed";
    }
    if (reason != nil) {
        os_log_error(VVMetalLog(), "indirect command buffer: %{public}@", reason);
        return nil;
    }
    VVMetalIndirectCommandBuffer *buffer = [[VVMetalIndirectCommandBuffer alloc] initPrivate];
    buffer->_device = device;
    buffer->_descriptor = [descriptor copy];
    buffer->_count = maxCount;
    buffer->_options = options;
    buffer->_label = @"";
    buffer->_lock = OS_UNFAIR_LOCK_INIT;
    buffer->_render = [NSMutableDictionary dictionary];
    buffer->_compute = [NSMutableDictionary dictionary];
    return buffer;
}

- (instancetype)initPrivate
{
    return [super init];
}

- (MTLIndirectCommandBufferDescriptor *)descriptor
{
    return _descriptor;
}

#pragma mark MTLIndirectCommandBuffer

- (NSUInteger)size
{
    return _count;
}

// GPU 주소로 ICB를 가리키는 기능(셰이더에서 채우기)은 지원하지 않는다.
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){0};
}

- (void)resetWithRange:(NSRange)range
{
    [self resetRange:range];
}

- (id<MTLIndirectRenderCommand>)indirectRenderCommandAtIndex:(NSUInteger)commandIndex
{
    if (commandIndex >= _count || (_descriptor.commandTypes & kRenderTypes) == 0) {
        os_log_error(VVMetalLog(), "indirect command buffer: render command %lu out of range or wrong type", (unsigned long)commandIndex);
        return [[VVIndirectRenderCommand alloc] init];  // 쓰여도 실행되지 않는 빈 명령
    }
    os_unfair_lock_lock(&_lock);
    VVIndirectRenderCommand *command = _render[@(commandIndex)];
    if (command == nil) {
        command = [[VVIndirectRenderCommand alloc] init];
        _render[@(commandIndex)] = command;
    }
    os_unfair_lock_unlock(&_lock);
    return command;
}

- (id<MTLIndirectComputeCommand>)indirectComputeCommandAtIndex:(NSUInteger)commandIndex
{
    if (commandIndex >= _count || (_descriptor.commandTypes & kComputeTypes) == 0) {
        os_log_error(VVMetalLog(), "indirect command buffer: compute command %lu out of range or wrong type", (unsigned long)commandIndex);
        return [[VVIndirectComputeCommand alloc] init];
    }
    os_unfair_lock_lock(&_lock);
    VVIndirectComputeCommand *command = _compute[@(commandIndex)];
    if (command == nil) {
        command = [[VVIndirectComputeCommand alloc] init];
        _compute[@(commandIndex)] = command;
    }
    os_unfair_lock_unlock(&_lock);
    return command;
}

- (BOOL)validRange:(NSRange)range
{
    return range.location <= _count && range.length <= _count - range.location;
}

- (BOOL)resetRange:(NSRange)range
{
    if (![self validRange:range]) {
        return NO;
    }
    os_unfair_lock_lock(&_lock);
    for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
        [_render[@(i)] reset];
        [_compute[@(i)] reset];
    }
    os_unfair_lock_unlock(&_lock);
    return YES;
}

- (BOOL)copyRange:(NSRange)range to:(VVMetalIndirectCommandBuffer *)destination at:(NSUInteger)destinationIndex
{
    if (![self validRange:range] || ![destination validRange:NSMakeRange(destinationIndex, range.length)] ||
        destination->_descriptor.commandTypes != _descriptor.commandTypes) {
        return NO;
    }
    NSMutableArray *render = [NSMutableArray array];
    NSMutableArray *compute = [NSMutableArray array];
    os_unfair_lock_lock(&_lock);
    for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
        [render addObject:_render[@(i)] != nil ? [_render[@(i)] duplicate] : [NSNull null]];
        [compute addObject:_compute[@(i)] != nil ? [_compute[@(i)] duplicate] : [NSNull null]];
    }
    os_unfair_lock_unlock(&_lock);
    os_unfair_lock_lock(&destination->_lock);
    for (NSUInteger i = 0; i < range.length; i++) {
        NSNumber *key = @(destinationIndex + i);
        if (render[i] != [NSNull null]) {
            destination->_render[key] = render[i];
        } else {
            [destination->_render removeObjectForKey:key];
        }
        if (compute[i] != [NSNull null]) {
            destination->_compute[key] = compute[i];
        } else {
            [destination->_compute removeObjectForKey:key];
        }
    }
    os_unfair_lock_unlock(&destination->_lock);
    return YES;
}

#pragma mark 실행

static void applyBindings(NSDictionary<NSNumber *, VVIndirectBinding *> *bindings,
                          void (^plain)(id<MTLBuffer>, NSUInteger, NSUInteger),
                          void (^strided)(id<MTLBuffer>, NSUInteger, NSUInteger, NSUInteger))
{
    [bindings enumerateKeysAndObjectsUsingBlock:^(NSNumber *index, VVIndirectBinding *binding, __unused BOOL *stop) {
        if (binding.hasStride) {
            strided(binding.buffer, binding.offset, binding.stride, index.unsignedIntegerValue);
        } else {
            plain(binding.buffer, binding.offset, index.unsignedIntegerValue);
        }
    }];
}

- (NSArray *)snapshotOf:(NSDictionary *)commands range:(NSRange)range
{
    NSMutableArray *list = [NSMutableArray array];
    os_unfair_lock_lock(&_lock);
    for (NSUInteger i = range.location; i < NSMaxRange(range); i++) {
        id command = commands[@(i)];
        if (command != nil) {
            [list addObject:[command duplicate]];
        }
    }
    os_unfair_lock_unlock(&_lock);
    return list;
}

// 렌더 상태를 이어받는지. 명령이 이 상태를 정하는 메서드와 설명자 속성은 macOS 26에서 생겼으므로, 그 전에는 늘 인코더의
// 상태를 이어받는다(명령이 정할 수 없다).
static BOOL inheritsState(MTLIndirectCommandBufferDescriptor *d, NSString *key)
{
    if (@available(macOS 26.0, *)) {
        return [[d valueForKey:key] boolValue];
    }
    return YES;
}

- (nullable NSString *)executeRange:(NSRange)range onRenderEncoder:(id<MTLRenderCommandEncoder>)encoder
{
    if (![self validRange:range] || (_descriptor.commandTypes & kRenderTypes) == 0) {
        return @"execution range out of bounds or not a render command buffer";
    }
    MTLIndirectCommandBufferDescriptor *d = _descriptor;
    for (VVIndirectRenderCommand *c in [self snapshotOf:_render range:range]) {
        if (c.kind == VVIndirectKindNone) {
            continue;  // 비었거나 초기화한 자리는 아무것도 하지 않는다
        }
        if (c.kind == VVIndirectKindDrawMesh) {
            return @"mesh commands are not supported";
        }
        if (!d.inheritPipelineState) {
            if (c->_pipeline == nil) {
                return @"indirect render command without a pipeline state";
            }
            [encoder setRenderPipelineState:c->_pipeline];
        }
        if (!d.inheritBuffers) {
            applyBindings(c->_vertexBuffers, ^(id<MTLBuffer> b, NSUInteger o, NSUInteger i) {
                [encoder setVertexBuffer:b offset:o atIndex:i];
            }, ^(id<MTLBuffer> b, NSUInteger o, NSUInteger s, NSUInteger i) {
                if (@available(macOS 14.0, *)) {
                    [encoder setVertexBuffer:b offset:o attributeStride:s atIndex:i];
                } else {
                    [encoder setVertexBuffer:b offset:o atIndex:i];
                }
            });
            applyBindings(c->_fragmentBuffers, ^(id<MTLBuffer> b, NSUInteger o, NSUInteger i) {
                [encoder setFragmentBuffer:b offset:o atIndex:i];
            }, ^(id<MTLBuffer> b, NSUInteger o, __unused NSUInteger s, NSUInteger i) {
                [encoder setFragmentBuffer:b offset:o atIndex:i];
            });
        }
        if (!inheritsState(d, @"inheritDepthStencilState") && c->_hasDepthStencil) {
            [encoder setDepthStencilState:c->_depthStencil];
        }
        if (!inheritsState(d, @"inheritDepthBias") && c->_hasDepthBias) {
            [encoder setDepthBias:c->_depthBias[0] slopeScale:c->_depthBias[1] clamp:c->_depthBias[2]];
        }
        if (!inheritsState(d, @"inheritDepthClipMode") && c->_hasClipMode) {
            [encoder setDepthClipMode:c->_clipMode];
        }
        if (!inheritsState(d, @"inheritCullMode") && c->_hasCullMode) {
            [encoder setCullMode:c->_cullMode];
        }
        if (!inheritsState(d, @"inheritFrontFacingWinding") && c->_hasWinding) {
            [encoder setFrontFacingWinding:c->_winding];
        }
        if (!inheritsState(d, @"inheritTriangleFillMode") && c->_hasFillMode) {
            [encoder setTriangleFillMode:c->_fillMode];
        }
        if (c.kind == VVIndirectKindDrawPatches || c.kind == VVIndirectKindDrawIndexedPatches) {
            [encoder setTessellationFactorBuffer:c->_factorBuffer offset:c->_factorOffset instanceStride:c->_factorStride];
            if (c.kind == VVIndirectKindDrawPatches) {
                [encoder drawPatches:c->_controlPoints patchStart:c->_start patchCount:c->_count patchIndexBuffer:c->_patchIndexBuffer
                    patchIndexBufferOffset:c->_patchIndexOffset instanceCount:c->_instanceCount baseInstance:c->_baseInstance];
            } else {
                [encoder drawIndexedPatches:c->_controlPoints patchStart:c->_start patchCount:c->_count patchIndexBuffer:c->_patchIndexBuffer
                     patchIndexBufferOffset:c->_patchIndexOffset controlPointIndexBuffer:c->_indexBuffer
              controlPointIndexBufferOffset:c->_indexOffset instanceCount:c->_instanceCount baseInstance:c->_baseInstance];
            }
        } else if (c.kind == VVIndirectKindDraw) {
            [encoder drawPrimitives:c->_primitive vertexStart:c->_start vertexCount:c->_count instanceCount:c->_instanceCount
                       baseInstance:c->_baseInstance];
        } else {
            [encoder drawIndexedPrimitives:c->_primitive indexCount:c->_count indexType:c->_indexType indexBuffer:c->_indexBuffer
                         indexBufferOffset:c->_indexOffset instanceCount:c->_instanceCount baseVertex:c->_baseVertex
                              baseInstance:c->_baseInstance];
        }
    }
    return nil;
}

- (nullable NSString *)executeRange:(NSRange)range onComputeEncoder:(id<MTLComputeCommandEncoder>)encoder
{
    if (![self validRange:range] || (_descriptor.commandTypes & kComputeTypes) == 0) {
        return @"execution range out of bounds or not a compute command buffer";
    }
    MTLIndirectCommandBufferDescriptor *d = _descriptor;
    for (VVIndirectComputeCommand *c in [self snapshotOf:_compute range:range]) {
        if (c.kind == VVIndirectKindNone) {
            continue;
        }
        if (!d.inheritPipelineState) {
            if (c->_pipeline == nil) {
                return @"indirect compute command without a pipeline state";
            }
            [encoder setComputePipelineState:c->_pipeline];
        }
        if (!d.inheritBuffers) {
            applyBindings(c->_buffers, ^(id<MTLBuffer> b, NSUInteger o, NSUInteger i) {
                [encoder setBuffer:b offset:o atIndex:i];
            }, ^(id<MTLBuffer> b, NSUInteger o, NSUInteger s, NSUInteger i) {
                if (@available(macOS 14.0, *)) {
                    [encoder setBuffer:b offset:o attributeStride:s atIndex:i];
                } else {
                    [encoder setBuffer:b offset:o atIndex:i];
                }
            });
        }
        [c->_threadgroupMemory enumerateKeysAndObjectsUsingBlock:^(NSNumber *index, NSNumber *length, __unused BOOL *stop) {
            [encoder setThreadgroupMemoryLength:length.unsignedIntegerValue atIndex:index.unsignedIntegerValue];
        }];
        if (c->_hasStageInRegion) {
            [encoder setStageInRegion:c->_stageInRegion];
        }
        if (c.kind == VVIndirectKindDispatchThreadgroups) {
            [encoder dispatchThreadgroups:c->_grid threadsPerThreadgroup:c->_threadsPerThreadgroup];
        } else {
            [encoder dispatchThreads:c->_grid threadsPerThreadgroup:c->_threadsPerThreadgroup];
        }
    }
    return nil;
}

#pragma mark MTLResource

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
    _label = [label copy] ?: @"";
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
    (void)state;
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
    return _count * kBytesPerCommand;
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
