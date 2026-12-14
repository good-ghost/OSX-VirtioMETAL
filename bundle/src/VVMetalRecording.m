// 명령 버퍼 하나의 Vulkan 기록 (WI-11.006).
#import "VVMetalRecording.h"

#import "VVMetalBuffer.h"
#import "VVMetalPolicy.h"
#import "VVMetalReclaim.h"

// 명령 사이 장벽이 다루는 단계와 접근. blit(전송), compute(WI-11.007), 렌더 패스(WI-15.006: 정점 입력·색·깊이 첨부)가
// 서로의 쓰기를 읽을 수 있게 모든 단계·모든 메모리 접근으로 둔다. 이미지 레이아웃은 늘 GENERAL이라(METAL-DESIGN §10.4)
// 전역 메모리 장벽으로 충분하다.
static const VkPipelineStageFlags kCommandStages = VK_PIPELINE_STAGE_ALL_COMMANDS_BIT;
static const VkAccessFlags kCommandWrites = VK_ACCESS_MEMORY_WRITE_BIT;
static const VkAccessFlags kCommandReadsWrites = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;

// Mesa가 한 번에 매핑하는 공유 메모리 풀의 크기(vn_instance.c의 cs_shmem_pool).
static const NSUInteger kMesaMappingBytes = 8 * 1024 * 1024;

static _Atomic long gLiveRecordings;

long VVMetalLiveRecordingCount(void)
{
    return gLiveRecordings;
}

@implementation VVMetalRecording {
    VVMetalVulkan *_vulkan;
    VkCommandPool _pool;
    VkCommandBuffer _commandBuffer;
    NSMutableArray *_retained;
    NSMapTable<id<VVMetalCopiedSurface>, id> *_surfaces;  // 쓴 복사 이미지 → 올리기 상태
    NSMutableArray<id<VVMetalCopiedSurface>> *_writtenSurfaces;
    BOOL _downloadsRecorded;
    BOOL _downloadsCompleted;
    PFN_vkCmdPipelineBarrier _pipelineBarrier;
    PFN_vkEndCommandBuffer _endCommandBuffer;
    PFN_vkDestroyCommandPool _destroyCommandPool;
    BOOL _counted;
}

+ (instancetype)recordingWithVulkan:(VVMetalVulkan *)vulkan
{
    VVMetalRecording *recording = [[VVMetalRecording alloc] initWithVulkan:vulkan];
    if ([recording begin]) {
        return recording;
    }
    // Mesa가 명령 기록용 메모리를 매핑하지 못했을 수 있다. 쉬는 메모리를 놓고 한 번 다시 해 본다(WI-29.006, MA-132). 여기서
    // 실패하면 텍스처를 만들지 못하고 WindowServer는 그때 스스로 끝난다.
    recording = nil;
    if (vulkan.deviceLost || VVMetalReclaimIdle(kMesaMappingBytes) == 0) {
        return nil;
    }
    recording = [[VVMetalRecording alloc] initWithVulkan:vulkan];
    return [recording begin] ? recording : nil;
}

- (instancetype)initWithVulkan:(VVMetalVulkan *)vulkan
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _vulkan = vulkan;
    _retained = [NSMutableArray array];
    static _Atomic uint64_t lastSerial;
    _serial = ++lastSerial;
    _pipelineBarrier = (PFN_vkCmdPipelineBarrier)[vulkan deviceProcAddr:"vkCmdPipelineBarrier"];
    _endCommandBuffer = (PFN_vkEndCommandBuffer)[vulkan deviceProcAddr:"vkEndCommandBuffer"];
    _destroyCommandPool = (PFN_vkDestroyCommandPool)[vulkan deviceProcAddr:"vkDestroyCommandPool"];
    gLiveRecordings++;
    _counted = YES;
    return self;
}

- (BOOL)begin
{
    PFN_vkCreateCommandPool createPool = (PFN_vkCreateCommandPool)[_vulkan deviceProcAddr:"vkCreateCommandPool"];
    PFN_vkAllocateCommandBuffers allocate = (PFN_vkAllocateCommandBuffers)[_vulkan deviceProcAddr:"vkAllocateCommandBuffers"];
    PFN_vkBeginCommandBuffer beginBuffer = (PFN_vkBeginCommandBuffer)[_vulkan deviceProcAddr:"vkBeginCommandBuffer"];
    if (_vulkan.deviceLost) {
        os_log_error(VVMetalLog(), "recording: device lost");
        return NO;
    }
    if (createPool == NULL || allocate == NULL || beginBuffer == NULL || _pipelineBarrier == NULL ||
        _endCommandBuffer == NULL || _destroyCommandPool == NULL) {
        os_log_error(VVMetalLog(), "recording: Vulkan functions missing");
        return NO;
    }
    // 한 번 쓰고 버리는 명령 버퍼라 TRANSIENT 풀을 쓴다.
    const VkCommandPoolCreateInfo poolInfo = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = VK_COMMAND_POOL_CREATE_TRANSIENT_BIT,
        .queueFamilyIndex = _vulkan.queueFamilyIndex,
    };
    VkResult result = createPool(_vulkan.device, &poolInfo, NULL, &_pool);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "recording: vkCreateCommandPool %d", result);
        return NO;
    }
    const VkCommandBufferAllocateInfo allocateInfo = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = _pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    result = allocate(_vulkan.device, &allocateInfo, &_commandBuffer);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "recording: vkAllocateCommandBuffers %d", result);
        return NO;
    }
    const VkCommandBufferBeginInfo beginInfo = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    result = beginBuffer(_commandBuffer, &beginInfo);
    if (result != VK_SUCCESS) {
        os_log_error(VVMetalLog(), "recording: vkBeginCommandBuffer %d", result);
        return NO;
    }
    // 같은 큐에 먼저 제출된 명령 버퍼의 쓰기를 이 명령 버퍼가 보게 한다. 장벽의 첫 범위는 제출 순서상 앞선 명령을 모두 포함한다.
    [self barrierAfterCommand];
    return YES;
}

- (VkCommandBuffer)commandBuffer
{
    return _commandBuffer;
}

- (PFN_vkVoidFunction)deviceProcAddr:(const char *)name
{
    return [_vulkan deviceProcAddr:name];
}

- (void)barrierAfterCommand
{
    const VkMemoryBarrier barrier = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = kCommandWrites,
        .dstAccessMask = kCommandReadsWrites,
    };
    _pipelineBarrier(_commandBuffer, kCommandStages, kCommandStages, 0, 1, &barrier, 0, NULL, 0, NULL);
}

// 인코더는 명령이 쓰는 버퍼를 여기서 붙잡는다(인코딩 시점). NoCopy 흉내 버퍼는 이때 사용자 메모리를 복사한다(WI-20.003).
- (void)retainObject:(id)object
{
    [_retained addObject:object];
    if ([object isKindOfClass:[VVMetalBuffer class]]) {
        [(VVMetalBuffer *)object vvWillUseInRecording:self];
    }
}

- (BOOL)useSurface:(id<VVMetalCopiedSurface>)surface write:(BOOL)write
{
    if (_surfaces == nil) {
        _surfaces = [NSMapTable strongToStrongObjectsMapTable];
        _writtenSurfaces = [NSMutableArray array];
    }
    if ([_surfaces objectForKey:surface] == nil) {
        // 올리기 상태(임시 버퍼)는 이 기록이 쥔다. 빌릴 때 생긴 자동 해제 참조를 여기서 비워, 인코딩한 스레드의 풀이 빌 때까지
        // 임시 버퍼가 남지 않게 한다. 남으면 GPU가 끝나도 풀에 돌아오지 않아 다음 명령 버퍼가 버퍼를 못 만든다(WI-28.003, MA-119).
        BOOL recorded = NO;
        @autoreleasepool {
            id state = [surface vvRecordUploadInto:self];
            if (state != nil) {
                [_surfaces setObject:state forKey:surface];
                recorded = YES;
            }
        }
        if (!recorded) {
            return NO;
        }
    }
    if (write && [_writtenSurfaces indexOfObjectIdenticalTo:surface] == NSNotFound) {
        @autoreleasepool {  // 위와 같은 이유(MA-119)
            id state = [surface vvDownloadStateFromUpload:[_surfaces objectForKey:surface]];
            if (state == nil) {
                return NO;
            }
            [_surfaces setObject:state forKey:surface];
        }
        [_writtenSurfaces addObject:surface];
        [surface vvBeginWrite];
    }
    return YES;
}

- (VkResult)finish
{
    // Venus는 기록 종료 때 명령을 ring에 쓴다. 장치 손실 뒤에는 부르지 않고 실패로 알린다(VVMetalVulkan.deviceLost).
    if (_vulkan.deviceLost) {
        return VK_ERROR_DEVICE_LOST;
    }
    // 마지막 명령 뒤에는 이미 장벽이 있다(barrierAfterCommand). 되돌리기 복사 뒤 아래 host 장벽이 CPU 읽기를 보장한다.
    for (id<VVMetalCopiedSurface> surface in _writtenSurfaces) {
        [surface vvRecordDownloadInto:self state:[_surfaces objectForKey:surface]];
    }
    _downloadsRecorded = _writtenSurfaces.count > 0;
    // 완료 뒤 CPU가 Shared 버퍼를 읽을 수 있게 GPU 쓰기를 host 읽기로 넘긴다(Vulkan 메모리 모델).
    const VkMemoryBarrier barrier = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
        .srcAccessMask = kCommandWrites,
        .dstAccessMask = VK_ACCESS_HOST_READ_BIT,
    };
    _pipelineBarrier(_commandBuffer, kCommandStages, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &barrier, 0, NULL, 0, NULL);
    return _endCommandBuffer(_commandBuffer);
}

- (void)completeSurfaceDownloads
{
    if (!_downloadsRecorded) {
        return;
    }
    for (id<VVMetalCopiedSurface> surface in _writtenSurfaces) {
        [surface vvCompleteDownloadWithState:[_surfaces objectForKey:surface]];
    }
    _downloadsCompleted = YES;
}

// 풀을 지우면 그 안의 명령 버퍼도 해제된다. GPU가 끝난 뒤에만 이 객체가 해제되도록 명령 버퍼가 관리한다.
- (void)dealloc
{
    // 되돌리지 않은 쓰기(인코딩·제출 실패, 오류 완료, 커밋하지 않은 명령 버퍼)를 끝낸다. 남기면 그 이미지는 계속 올리기를 건너뛴다.
    if (!_downloadsCompleted) {
        for (id<VVMetalCopiedSurface> surface in _writtenSurfaces) {
            [surface vvAbandonWrite];
        }
    }
    if (_pool != VK_NULL_HANDLE && _destroyCommandPool != NULL && !_vulkan.deviceLost) {
        _destroyCommandPool(_vulkan.device, _pool, NULL);
    }
    if (_counted) {
        gLiveRecordings--;
    }
}

@end
