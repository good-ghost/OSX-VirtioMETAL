// MTLComputePipelineState 구현 (WI-11.007, REQ-099·101).
//
// 함수 객체(Metal의 _MTLFunctionInternal)의 -bitcodeData(AIR 비트코드 래퍼, MA-36)를 변환기(libvvair2spv)로 SPIR-V로
// 바꾸고, METAL-DESIGN §5.3의 대응대로 descriptor set 0(binding n = [[buffer(n)]])과 spec 상수(SpecId 0·1·2 = threadgroup
// 크기, 100+n = [[threadgroup(n)]] 워드 수)를 채운다. 변환 결과는 실행 중에 검증하지 않는다(REQ-101 v2.9).
// 변환기 안의 LLVM 비트코드 리더는 망가진 입력에서 프로세스를 죽일 수 있다(NFR-019 v2.9). 그 입력은 Metal이 만든
// 함수 객체에서만 오지만, 앱이 준 망가진 metallib에서 나올 수 있다(MA-45). 멈춰서 메모리를 늘리는 경우는 감시가 끝낸다.
#import "VVMetalFunctionTable.h"
#import "VVMetalComputePipeline.h"

#import "VVMetalResourceHeap.h"

#import <objc/message.h>
#import <os/lock.h>

#import "VVMetalConversionGuard.h"
#import "VVMetalFailureDump.h"
#import "VVMetalPolicy.h"
#import "VVMetalReflection.h"
#import "VVMetalState.h"
#import "VVMetalStats.h"
#import "VVMetalTrace.h"

#include "vvair2spv/vvair2spv.h"

// 프로토콜 메서드는 Metal이 정한 서명을 그대로 따라야 해서, 쓰지 않는 인자가 많다.
#pragma clang diagnostic ignored "-Wunused-parameter"

// 함수 객체가 AIR을 주는 선택자(런타임 메타데이터로 확인, NFR-020 v2.5, MA-36). VVMetalPolicy가 허용 판단에서도 확인한다.
static NSString *const kBitcodeSelectorName = @"bitcodeData";
// METAL-DESIGN §5.3: threadgroup 크기 SpecId 0·1·2, dispatch가 정한 크기 SpecId 3·4·5(WI-29.010), [[threadgroup(n)]] 길이 SpecId 100+n.
static const uint32_t kThreadgroupSizeSpecId = 0;
static const uint32_t kNominalSizeSpecId = 3;
static const uint32_t kThreadgroupLengthSpecIdBase = 100;
// SPIR-V OpCapability(17)의 Int64(11). 장치가 shaderInt64를 지원하지 않으면 이 기능을 쓰는 셰이더를 거절한다.
static const uint32_t kSpirvOpCapability = 17;
static const uint32_t kSpirvCapabilityInt64 = 11;
static const size_t kSpirvHeaderWords = 5;
// 비워 둔 선택 인자 대신 묶는 버퍼의 크기. 셰이더는 이 인자를 골랐을 때만 읽는다(MA-137).
static const NSUInteger kZeroBufferBytes = 4096;

static _Atomic long gLivePipelines;

long VVMetalLivePipelineCount(void)
{
    return gLivePipelines;
}

// 파이프라인 캐시의 열쇠. 쓰지 않는 threadgroup 번호의 길이는 0으로 둬 같은 열쇠가 되게 한다.
typedef struct {
    uint32_t size[3];
    uint32_t nominal[3];  // 격자 가장자리 조각: dispatch가 정한 크기. 안쪽과 나누어떨어지는 격자는 0(size와 같음)
    uint32_t words[VVMetalArgumentSlotCount];
} VVPipelineKey;

static NSError *pipelineError(MTLLibraryError code, NSString *message)
{
    return [NSError errorWithDomain:MTLLibraryErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

static MTLLibraryError libraryErrorForStatus(vvair2spv_status status)
{
    switch (status) {
    case VVAIR2SPV_UNSUPPORTED:
    case VVAIR2SPV_NOT_IMPLEMENTED:
        return MTLLibraryErrorUnsupported;
    case VVAIR2SPV_INVALID_ARGUMENT:
    case VVAIR2SPV_INVALID_INPUT:
        return MTLLibraryErrorCompileFailure;
    case VVAIR2SPV_OK:
    case VVAIR2SPV_INTERNAL:
        break;
    }
    return MTLLibraryErrorInternal;
}

static BOOL spirvUsesInt64(const uint32_t *words, size_t count)
{
    for (size_t i = kSpirvHeaderWords; i < count;) {
        const uint32_t length = words[i] >> 16;
        const uint32_t opcode = words[i] & 0xFFFFu;
        if (length == 0 || i + length > count) {
            return NO;
        }
        if (opcode == kSpirvOpCapability && length >= 2 && words[i + 1] == kSpirvCapabilityInt64) {
            return YES;
        }
        i += length;
    }
    return NO;
}

@implementation VVMetalComputePipeline {
    id<MTLDevice> _device;
    VVMetalVulkan *_vulkan;
    NSString *_label;
    NSString *_functionName;
    NSUInteger _maxTotalThreads;
    uint32_t _bufferMask;
    uint32_t _threadgroupMask;
    BOOL _usesGridConstants;
    BOOL _usesResourceHeap;
    uint32_t _optionalBufferMask;
    VVMetalBuffer *_zeroBuffer;  // _optionalBufferMask가 0이 아닐 때만
    NSArray *_reflected;  // 인자 정보(WI-29.010)
    // 변환기에 넘긴 연결 함수 이름(순서대로). 함수 핸들의 번호는 이 순번 + 1이다(WI-32.004)
    NSArray<NSString *> *_linkedNames;
    VkShaderModule _shader;
    VkDescriptorSetLayout _setLayout;
    VkPipelineLayout _pipelineLayout;
    NSMutableData *_imageBindings;                         // VVMetalShaderBinding 배열(텍스처·샘플러, WI-20.007)
    NSMutableArray<VVMetalSamplerState *> *_immutableSamplers;  // constexpr sampler(layout이 붙잡는 동안 살려 둠)
    os_unfair_lock _cacheLock;
    NSMutableDictionary<NSData *, NSNumber *> *_cache;  // VVPipelineKey → VkPipeline
    PFN_vkCreateComputePipelines _createPipelines;
    PFN_vkDestroyPipeline _destroyPipeline;
    BOOL _counted;
}

+ (instancetype)pipelineWithDevice:(id<MTLDevice>)device
                            vulkan:(VVMetalVulkan *)vulkan
                          function:(id<MTLFunction>)function
                   linkedFunctions:(MTLLinkedFunctions *)linkedFunctions
                             label:(NSString *)label
                   maxTotalThreads:(NSUInteger)maxTotalThreads
                             error:(NSError **)error
{
    VVMetalComputePipeline *pipeline = [[VVMetalComputePipeline alloc] initWithDevice:device vulkan:vulkan label:label];
    NSError *failure = [pipeline buildFromFunction:function linkedFunctions:linkedFunctions maxTotalThreads:maxTotalThreads];
    if (failure != nil) {
        os_log_error(VVMetalLog(), "pipeline %{public}@ not created: %{public}@", function.name ?: @"(nil)",
                     failure.localizedDescription);
        VVMetalCount(VVMetalCounterPipelineFailures);
        if (error != NULL) {
            *error = failure;
        }
        return nil;  // dealloc이 만든 데까지 해제한다
    }
    VVMetalCount(VVMetalCounterPipelinesCreated);
    os_log_debug(VVMetalLog(), "pipeline %{public}@ created: buffers=0x%x threadgroup=0x%x", function.name, pipeline->_bufferMask,
                 pipeline->_threadgroupMask);
    if (error != NULL) {
        *error = nil;
    }
    return pipeline;
}

- (instancetype)initWithDevice:(id<MTLDevice>)device vulkan:(VVMetalVulkan *)vulkan label:(NSString *)label
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _device = device;
    _vulkan = vulkan;
    _label = [label copy];
    _cacheLock = OS_UNFAIR_LOCK_INIT;
    _cache = [NSMutableDictionary dictionary];
    _createPipelines = (PFN_vkCreateComputePipelines)[vulkan deviceProcAddr:"vkCreateComputePipelines"];
    _destroyPipeline = (PFN_vkDestroyPipeline)[vulkan deviceProcAddr:"vkDestroyPipeline"];
    gLivePipelines++;
    _counted = YES;
    return self;
}

// 함수 객체의 AIR 비트코드. 없으면 nil.
static NSData *functionBitcode(id<MTLFunction> function)
{
    const SEL selector = NSSelectorFromString(kBitcodeSelectorName);
    if (![(id)function respondsToSelector:selector]) {
        return nil;
    }
    id data = ((id (*)(id, SEL))objc_msgSend)((id)function, selector);
    return [data isKindOfClass:[NSData class]] ? data : nil;
}

// 성공하면 nil, 실패하면 원인을 담은 오류.
- (NSError *)buildFromFunction:(id<MTLFunction>)function
               linkedFunctions:(MTLLinkedFunctions *)linkedFunctions
               maxTotalThreads:(NSUInteger)maxTotalThreads
{
    if (function == nil || ![(id)function conformsToProtocol:@protocol(MTLFunction)]) {
        return pipelineError(MTLLibraryErrorCompileFailure, @"compute function is missing");
    }
    if (function.device != _device) {
        return pipelineError(MTLLibraryErrorCompileFailure, @"compute function belongs to another device");
    }
    if (function.functionType != MTLFunctionTypeKernel) {
        return pipelineError(MTLLibraryErrorCompileFailure,
                             [NSString stringWithFormat:@"function %@ is not a kernel function", function.name]);
    }
    if (_createPipelines == NULL || _destroyPipeline == NULL) {
        return pipelineError(MTLLibraryErrorInternal, @"Vulkan pipeline functions missing");
    }
    if (_vulkan.deviceLost) {
        return pipelineError(MTLLibraryErrorInternal, @"the Vulkan device was lost");
    }
    NSData *bitcode = functionBitcode(function);
    if (bitcode.length == 0) {
        return pipelineError(MTLLibraryErrorInternal,
                             [NSString stringWithFormat:@"function %@ has no AIR bitcode", function.name]);
    }
    _functionName = [function.name copy];
    const uint32_t deviceMaxThreads = _vulkan.limits.maxTotalThreadsPerThreadgroup;
    _maxTotalThreads = maxTotalThreads > 0 ? MIN(maxTotalThreads, deviceMaxThreads) : deviceMaxThreads;

    vvair2spv_result converted;
    // LLVM이 멈춰 메모리를 계속 늘리면 감시가 프로세스를 끝낸다(VVMetalConversionGuard, WI-13.002).
    VVMetalConversionGuard *guard = [VVMetalConversionGuard guardForConversionOf:_functionName];
#ifdef VV_DEBUG
    VVMetalConversionGuardTestHook();
#endif
    // 셰이더가 이름으로 부르는 연결 함수(MPSNDArray·MPSGraph의 prefix·postfix, WI-29.010b, MA-137). 비트코드를 함께 넘겨 인라인한다.
    NSArray<id<MTLFunction>> *visible = [(linkedFunctions.functions ?: @[]) arrayByAddingObjectsFromArray:linkedFunctions.privateFunctions ?: @[]];
    NSMutableArray<NSData *> *linkedBitcode = [NSMutableArray array];  // 변환이 끝날 때까지 붙잡는다
    vvair2spv_linked_function linked[visible.count > 0 ? visible.count : 1];
    for (id<MTLFunction> linkedFunction in visible) {
        NSData *data = functionBitcode(linkedFunction);
        if (data.length > 0) {
            linked[linkedBitcode.count] = (vvair2spv_linked_function){data.bytes, data.length, linkedFunction.name.UTF8String};
            [linkedBitcode addObject:data];
        }
    }
    NSMutableArray<NSString *> *linkedNames = [NSMutableArray array];
    for (NSUInteger i = 0; i < linkedBitcode.count; i++) {
        [linkedNames addObject:@(linked[i].name)];
    }
    _linkedNames = linkedNames;
    const vvair2spv_options options = {.linked_functions = linked, .linked_function_count = linkedBitcode.count};
    const vvair2spv_status status = vvair2spv_convert_function(bitcode.bytes, bitcode.length, _functionName.UTF8String, &options, &converted);
    [guard stop];
    if (status != VVAIR2SPV_OK) {
        NSString *message = [NSString stringWithFormat:@"cannot convert function %@ (status %d): %s", _functionName, (int)status,
                                                       converted.error != NULL ? converted.error : "no reason"];
        VVMetalDumpFailedFunction(_functionName, bitcode, message);
        for (id<MTLFunction> linkedFunction in visible) {
            VVMetalDumpFailedFunction(linkedFunction.name, functionBitcode(linkedFunction) ?: [NSData data], [@"linked into " stringByAppendingString:_functionName]);
        }
        vvair2spv_result_free(&converted);
        return pipelineError(libraryErrorForStatus(status), message);
    }
#ifdef VV_DEBUG
    // 조사용: 변환에 성공한 함수도 남긴다(VVMetalRenderPipeline과 같음, WI-21.002)
    NSString *dumpNames = VVMetalTraceRequestedNames();
    if (dumpNames != nil && [_functionName containsString:dumpNames]) {
        VVMetalDumpFailedFunction(_functionName, bitcode, @"converted; dumped on request (VVMETAL_DUMP_FUNCTIONS)");
    }
#endif
    _bufferMask = converted.buffer_mask;
    _threadgroupMask = converted.threadgroup_mask;
    _optionalBufferMask = converted.optional_buffer_mask & converted.buffer_mask;
    if (_optionalBufferMask != 0) {
        _zeroBuffer = (VVMetalBuffer *)[_device newBufferWithLength:kZeroBufferBytes options:MTLResourceStorageModeShared];
        if (_zeroBuffer != nil) {
            memset(_zeroBuffer.contents, 0, kZeroBufferBytes);
        }
    }
    _usesGridConstants = converted.uses_grid_constants != 0;
    _usesResourceHeap = converted.uses_resource_heap != 0;
    _reflected = VVMetalBindingsFromResult(&converted);
    NSError *failure = nil;
    // 텍스처·샘플러도 렌더 파이프라인과 같은 binding으로 묶는다(WI-20.007, MPS 이미지 커널, MA-81).
    if (!_vulkan.supportsShaderInt64 && spirvUsesInt64(converted.words, converted.word_count)) {
        failure = pipelineError(MTLLibraryErrorUnsupported, @"function needs 64-bit integers but the Vulkan device has no shaderInt64");
    } else if ((converted.uses_resource_heap != 0 && _vulkan.resourceHeap == nil) ||
               (converted.uses_buffer_addresses != 0 && !_vulkan.features.argumentBuffers)) {
        failure = pipelineError(MTLLibraryErrorUnsupported, @"function uses an argument buffer but the Vulkan device does not support it");
    } else {
        failure = [self createShader:converted.words wordCount:converted.word_count];
    }
    if (failure == nil) {
        failure = [self createLayoutsWithBindings:converted.bindings count:converted.binding_count];
    }
    vvair2spv_result_free(&converted);
    if (failure != nil) {
        return failure;
    }
    // 장치가 셰이더를 받는지 만들 때 확인한다(기본 threadgroup 크기 1×1×1). 실패를 dispatch까지 미루지 않는다(REQ-101).
    uint32_t words[VVMetalArgumentSlotCount];
    for (uint32_t slot = 0; slot < VVMetalArgumentSlotCount; slot++) {
        words[slot] = 1;
    }
    const uint32_t one[3] = {1, 1, 1};
    if ([self pipelineForThreadgroupSize:one nominalSize:one threadgroupWords:words] == VK_NULL_HANDLE) {
        return pipelineError(MTLLibraryErrorInternal, @"the Vulkan device refused the converted shader");
    }
    return nil;
}

- (NSError *)createShader:(const uint32_t *)words wordCount:(size_t)wordCount
{
    PFN_vkCreateShaderModule createShader = (PFN_vkCreateShaderModule)[_vulkan deviceProcAddr:"vkCreateShaderModule"];
    if (createShader == NULL) {
        return pipelineError(MTLLibraryErrorInternal, @"vkCreateShaderModule missing");
    }
    const VkShaderModuleCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO,
        .codeSize = wordCount * sizeof(uint32_t),
        .pCode = words,
    };
    const VkResult result = createShader(_vulkan.device, &info, NULL, &_shader);
    return result == VK_SUCCESS ? nil
                                : pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreateShaderModule %d", result]);
}

// 버퍼 n은 binding n의 storage buffer(METAL-DESIGN §5.3), 텍스처·샘플러는 변환기가 준 binding(§5.6, WI-20.007).
- (NSError *)createLayoutsWithBindings:(const vvair2spv_binding *)converted count:(size_t)convertedCount
{
    PFN_vkCreateDescriptorSetLayout createSetLayout =
        (PFN_vkCreateDescriptorSetLayout)[_vulkan deviceProcAddr:"vkCreateDescriptorSetLayout"];
    PFN_vkCreatePipelineLayout createPipelineLayout = (PFN_vkCreatePipelineLayout)[_vulkan deviceProcAddr:"vkCreatePipelineLayout"];
    if (createSetLayout == NULL || createPipelineLayout == NULL) {
        return pipelineError(MTLLibraryErrorInternal, @"Vulkan layout functions missing");
    }
    if ((uint32_t)__builtin_popcount(_bufferMask) > _vulkan.limits.maxComputeBuffers) {
        return pipelineError(MTLLibraryErrorUnsupported, @"function uses more buffers than the device supports");
    }
    VkDescriptorSetLayoutBinding bindings[VVMetalArgumentSlotCount + convertedCount];
    VkSampler immutable[convertedCount > 0 ? convertedCount : 1];
    uint32_t bindingCount = 0;
    for (uint32_t slot = 0; slot < VVMetalArgumentSlotCount; slot++) {
        if ((_bufferMask & (1u << slot)) != 0) {
            bindings[bindingCount++] = (VkDescriptorSetLayoutBinding){
                .binding = slot,
                .descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                .descriptorCount = 1,
                .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT,
            };
        }
    }
    _imageBindings = [NSMutableData data];
    _immutableSamplers = [NSMutableArray array];
    for (size_t i = 0; i < convertedCount; i++) {
        const vvair2spv_binding *b = &converted[i];
        if (b->kind == VVAIR2SPV_BINDING_BUFFER) {
            continue;  // 위에서 bufferMask로 넣었다
        }
        const VkDescriptorType type = VVMetalDescriptorType(b);
        bindings[bindingCount] = (VkDescriptorSetLayoutBinding){
            .binding = b->binding, .descriptorType = type, .descriptorCount = 1, .stageFlags = VK_SHADER_STAGE_COMPUTE_BIT};
        if (b->kind == VVAIR2SPV_BINDING_CONSTANT_SAMPLER) {
            NSString *reason = nil;
            VVMetalSamplerState *sampler = VVMetalConstantSampler(_device, _vulkan, b, &reason);
            if (sampler == nil) {
                return pipelineError(MTLLibraryErrorUnsupported, reason);
            }
            [_immutableSamplers addObject:sampler];
            immutable[i] = sampler.sampler;
            bindings[bindingCount].pImmutableSamplers = &immutable[i];
        } else {
            const VVMetalShaderBinding record = VVMetalShaderBindingOf(b);
            [_imageBindings appendBytes:&record length:sizeof record];
        }
        bindingCount++;
    }
    const VkDescriptorSetLayoutCreateInfo setInfo = {
        .sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = bindingCount,
        .pBindings = bindings,
    };
    VkResult result = createSetLayout(_vulkan.device, &setInfo, NULL, &_setLayout);
    if (result != VK_SUCCESS) {
        return pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreateDescriptorSetLayout %d", result]);
    }
    VVMetalResourceHeap *heap = _usesResourceHeap ? _vulkan.resourceHeap : nil;
    const VkDescriptorSetLayout sets[VVMetalHeapDescriptorSet + 1] = {_setLayout, heap.emptyLayout, heap.layout};
    const VkPushConstantRange gridConstants = {VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof(VVMetalGridConstants)};
    const VkPipelineLayoutCreateInfo layoutInfo = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = heap != nil ? VVMetalHeapDescriptorSet + 1 : 1,
        .pSetLayouts = sets,
        .pushConstantRangeCount = _usesGridConstants ? 1 : 0,
        .pPushConstantRanges = &gridConstants,
    };
    result = createPipelineLayout(_vulkan.device, &layoutInfo, NULL, &_pipelineLayout);
    return result == VK_SUCCESS
               ? nil
               : pipelineError(MTLLibraryErrorInternal, [NSString stringWithFormat:@"vkCreatePipelineLayout %d", result]);
}

- (VkPipeline)pipelineForThreadgroupSize:(const uint32_t *)size nominalSize:(const uint32_t *)nominal threadgroupWords:(const uint32_t *)words
{
    VVPipelineKey key;
    memset(&key, 0, sizeof key);
    memcpy(key.size, size, sizeof key.size);
    if (memcmp(size, nominal, sizeof key.size) != 0) {
        memcpy(key.nominal, nominal, sizeof key.nominal);
    }
    for (uint32_t slot = 0; slot < VVMetalArgumentSlotCount; slot++) {
        if ((_threadgroupMask & (1u << slot)) != 0) {
            key.words[slot] = words[slot];
        }
    }
    NSData *keyData = [NSData dataWithBytes:&key length:sizeof key];
    os_unfair_lock_lock(&_cacheLock);
    NSNumber *cached = _cache[keyData];
    os_unfair_lock_unlock(&_cacheLock);
    if (cached != nil) {
        return (VkPipeline)cached.unsignedLongLongValue;
    }
    VkPipeline pipeline = [self createPipelineForKey:&key];
    if (pipeline == VK_NULL_HANDLE) {
        return VK_NULL_HANDLE;
    }
    // 두 스레드가 같은 열쇠로 동시에 만들었으면 먼저 넣은 것을 쓰고 나중 것은 지운다(아직 기록에 쓰이지 않음).
    os_unfair_lock_lock(&_cacheLock);
    NSNumber *existing = _cache[keyData];
    if (existing == nil) {
        _cache[keyData] = @((uint64_t)pipeline);
    }
    os_unfair_lock_unlock(&_cacheLock);
    if (existing != nil) {
        _destroyPipeline(_vulkan.device, pipeline, NULL);
        return (VkPipeline)existing.unsignedLongLongValue;
    }
    return pipeline;
}

- (VkPipeline)createPipelineForKey:(const VVPipelineKey *)key
{
    if (_vulkan.deviceLost) {
        os_log_error(VVMetalLog(), "pipeline %{public}@: device lost", _functionName);
        return VK_NULL_HANDLE;
    }
    VkSpecializationMapEntry entries[6 + VVMetalArgumentSlotCount];
    uint32_t data[6 + VVMetalArgumentSlotCount];
    uint32_t count = 0;
    for (uint32_t axis = 0; axis < 3; axis++) {
        entries[count] = (VkSpecializationMapEntry){
            .constantID = kThreadgroupSizeSpecId + axis, .offset = count * sizeof(uint32_t), .size = sizeof(uint32_t)};
        data[count++] = key->size[axis];
    }
    for (uint32_t axis = 0; axis < 3; axis++) {
        entries[count] = (VkSpecializationMapEntry){
            .constantID = kNominalSizeSpecId + axis, .offset = count * sizeof(uint32_t), .size = sizeof(uint32_t)};
        data[count++] = key->nominal[axis];
    }
    for (uint32_t slot = 0; slot < VVMetalArgumentSlotCount; slot++) {
        if ((_threadgroupMask & (1u << slot)) != 0) {
            entries[count] = (VkSpecializationMapEntry){
                .constantID = kThreadgroupLengthSpecIdBase + slot, .offset = count * sizeof(uint32_t), .size = sizeof(uint32_t)};
            data[count++] = key->words[slot];
        }
    }
    const VkSpecializationInfo specialization = {
        .mapEntryCount = count,
        .pMapEntries = entries,
        .dataSize = count * sizeof(uint32_t),
        .pData = data,
    };
    // SIMD 폭 고정(WI-27.003): 모든 compute 파이프라인에 같은 subgroup 크기를 줘 threadExecutionWidth와 맞춘다.
    // computeFullSubgroups는 주지 않는다(Metal도 threadgroup이 SIMD 폭의 배수가 아니면 마지막 SIMD 그룹이 덜 찬다).
    const uint32_t requiredSubgroupSize = _vulkan.features.computeSubgroupSize;
    const VkPipelineShaderStageRequiredSubgroupSizeCreateInfo subgroupSize = {
        .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_REQUIRED_SUBGROUP_SIZE_CREATE_INFO,
        .requiredSubgroupSize = requiredSubgroupSize,
    };
    const VkComputePipelineCreateInfo info = {
        .sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO,
        .flags = key->nominal[0] != 0 ? VK_PIPELINE_CREATE_DISPATCH_BASE_BIT : 0,  // 가장자리 조각은 vkCmdDispatchBase로 실행한다
        .stage =
            {
                .sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO,
                .pNext = requiredSubgroupSize != 0 ? &subgroupSize : NULL,
                .stage = VK_SHADER_STAGE_COMPUTE_BIT,
                .module = _shader,
                .pName = "main",
                .pSpecializationInfo = &specialization,
            },
        .layout = _pipelineLayout,
    };
    VkPipeline pipeline = VK_NULL_HANDLE;
    const VkResult result = _createPipelines(_vulkan.device, VK_NULL_HANDLE, 1, &info, NULL, &pipeline);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "pipeline %{public}@: vkCreateComputePipelines %d (threadgroup %ux%ux%u)", _functionName, result,
                     key->size[0], key->size[1], key->size[2]);
        return VK_NULL_HANDLE;
    }
    return pipeline;
}

// 기록이 이 객체를 완료까지 붙잡으므로, 해제될 때는 GPU가 이 파이프라인을 더 쓰지 않는다.
- (void)dealloc
{
    const VkDevice device = _vulkan.device;
    if (_vulkan.deviceLost) {
        if (_counted) {
            gLivePipelines--;
        }
        return;  // 장치 손실 뒤에는 Vulkan을 부르지 않는다(VVMetalVulkan.deviceLost)
    }
    if (_destroyPipeline != NULL) {
        for (NSNumber *pipeline in _cache.allValues) {
            _destroyPipeline(device, (VkPipeline)pipeline.unsignedLongLongValue, NULL);
        }
    }
    if (_pipelineLayout != VK_NULL_HANDLE) {
        ((PFN_vkDestroyPipelineLayout)[_vulkan deviceProcAddr:"vkDestroyPipelineLayout"])(device, _pipelineLayout, NULL);
    }
    if (_setLayout != VK_NULL_HANDLE) {
        ((PFN_vkDestroyDescriptorSetLayout)[_vulkan deviceProcAddr:"vkDestroyDescriptorSetLayout"])(device, _setLayout, NULL);
    }
    if (_shader != VK_NULL_HANDLE) {
        ((PFN_vkDestroyShaderModule)[_vulkan deviceProcAddr:"vkDestroyShaderModule"])(device, _shader, NULL);
    }
    if (_counted) {
        gLivePipelines--;
    }
}

- (uint32_t)bufferMask
{
    return _bufferMask;
}

- (uint32_t)threadgroupMask
{
    return _threadgroupMask;
}

- (VVMetalBuffer *)substituteForBuffer:(uint32_t)slot
{
    return (_optionalBufferMask & (1u << slot)) != 0 ? _zeroBuffer : nil;
}

- (BOOL)usesResourceHeap
{
    return _usesResourceHeap;
}

- (BOOL)usesGridConstants
{
    return _usesGridConstants;
}

- (NSString *)functionName
{
    return _functionName;
}

- (VkPipelineLayout)pipelineLayout
{
    return _pipelineLayout;
}

- (VkDescriptorSetLayout)setLayout
{
    return _setLayout;
}

- (const VVMetalShaderBinding *)imageBindingsWithCount:(NSUInteger *)count
{
    *count = _imageBindings.length / sizeof(VVMetalShaderBinding);
    return _imageBindings.bytes;
}

#pragma mark MTLComputePipelineState

- (NSString *)label
{
    return _label;
}

- (id<MTLDevice>)device
{
    return _device;
}

- (NSUInteger)maxTotalThreadsPerThreadgroup
{
    return _maxTotalThreads;
}

- (NSUInteger)threadExecutionWidth
{
    return _vulkan.limits.threadExecutionWidth;
}

// 커널 안에 크기가 정해진 threadgroup 배열은 변환기가 다루지 않는다(인자의 threadgroup 메모리만, METAL-DESIGN §5.3).
- (NSUInteger)staticThreadgroupMemoryLength
{
    return 0;
}

- (NSUInteger)imageblockMemoryLengthForDimensions:(MTLSize)imageblockDimensions
{
    return 0;
}

// 간접 명령 버퍼(WI-32.003)는 인코더 메서드로 풀어 내므로 어떤 파이프라인이든 쓸 수 있다.
- (BOOL)supportIndirectCommandBuffers
{
    return YES;
}

// GPU 주소로 파이프라인을 가리키는 기능(argument buffer, 간접 명령)은 범위 밖이다.
- (MTLResourceID)gpuResourceID
{
    return (MTLResourceID){0};
}

- (MTLShaderValidation)shaderValidation API_AVAILABLE(macos(15.0))
{
    return MTLShaderValidationDefault;
}

- (NSUInteger)allocatedSize
{
    return 0;
}

#pragma mark 함수 테이블 (WI-32.004)

// 파이프라인에 연결한 함수(linkedFunctions)만 핸들을 준다. 번호는 변환기에 넘긴 목록의 순번 + 1이다.
- (id<MTLFunctionHandle>)functionHandleWithFunction:(id<MTLFunction>)function
{
    const NSUInteger index = function.name != nil ? [_linkedNames indexOfObject:function.name] : NSNotFound;
    if (index == NSNotFound) {
        os_log_error(VVMetalLog(), "compute pipeline %{public}@: %{public}@ is not a linked function", _functionName, function.name);
        return nil;
    }
    return [[VVMetalFunctionHandle alloc] initWithFunction:function number:(uint32_t)(index + 1) device:_device];
}

- (id<MTLComputePipelineState>)newComputePipelineStateWithAdditionalBinaryFunctions:(NSArray<id<MTLFunction>> *)functions
                                                                              error:(NSError **)error
{
    if (error != NULL) {
        *error = pipelineError(MTLLibraryErrorUnsupported, @"additional binary functions are not supported");
    }
    return nil;
}

- (id<MTLVisibleFunctionTable>)newVisibleFunctionTableWithDescriptor:(MTLVisibleFunctionTableDescriptor *)descriptor
{
    return [VVMetalVisibleFunctionTable tableWithDevice:_device functionCount:descriptor.functionCount];
}

- (id<MTLIntersectionFunctionTable>)newIntersectionFunctionTableWithDescriptor:(MTLIntersectionFunctionTableDescriptor *)descriptor
{
    return nil;
}

// macOS 26에서 프로토콜에 추가됐다. 그 전에는 장치의 만들기 메서드가 쓴다(WI-29.010).
- (MTLComputePipelineReflection *)reflection
{
    return VVMetalComputeReflection(_reflected ?: @[]);
}

// 아래는 macOS 26 SDK에서 추가된 요구 메서드. 대상 macOS 15에서는 불리지 않는다.

- (id<MTLFunctionHandle>)functionHandleWithName:(NSString *)name API_AVAILABLE(macos(26.0))
{
    return nil;
}

- (id<MTLFunctionHandle>)functionHandleWithBinaryFunction:(id<MTL4BinaryFunction>)function API_AVAILABLE(macos(26.0))
{
    return nil;
}

- (id<MTLComputePipelineState>)newComputePipelineStateWithBinaryFunctions:(NSArray<id<MTL4BinaryFunction>> *)additionalBinaryFunctions
                                                                    error:(NSError **)error API_AVAILABLE(macos(26.0))
{
    if (error != NULL) {
        *error = pipelineError(MTLLibraryErrorUnsupported, @"binary functions are not supported");
    }
    return nil;
}

- (MTLSize)requiredThreadsPerThreadgroup API_AVAILABLE(macos(26.0))
{
    return MTLSizeMake(0, 0, 0);
}

@end
