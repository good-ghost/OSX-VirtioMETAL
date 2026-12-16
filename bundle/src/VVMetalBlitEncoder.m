// MTLBlitCommandEncoder 구현 (WI-11.006, REQ-097).
//
// 범위를 벗어난 명령은 Metal 검증 레이어라면 프로세스를 멈추는 사용 오류다. 이 구현은 그 명령을 기록하지 않고 로그를 남긴다
// (GPU 메모리를 넘겨 쓰지 않는 것이 우선, NFR-014).
#import "VVMetalAstc.h"
#import "VVMetalIndirectCommandBuffer.h"
#import "VVMetalCounters.h"
#import "VVMetalBlitEncoder.h"

#import "VVMetalPolicy.h"
#import "VVMetalTexture.h"

// vkCmdFillBuffer는 오프셋과 크기가 4의 배수여야 한다(Vulkan 사양).
static const NSUInteger kFillAlignment = 4;

static BOOL rangeFits(NSUInteger offset, NSUInteger size, NSUInteger length)
{
    return offset <= length && size <= length - offset;
}

@implementation VVMetalBlitEncoder {
    VVMetalPassCounters *_passCounters;  // 패스 설명자의 샘플 자리(WI-32.002)
    BOOL _copyingDecodedAstc;            // ASTC를 푼 임시 버퍼를 복사하는 중(WI-32.005)
    id<VVMetalEncoderOwner> _owner;
    VVMetalRecording *_recording;
    id<MTLDevice> _device;
    NSString *_label;
    BOOL _ended;
    PFN_vkCmdCopyBuffer _copyBuffer;
    PFN_vkCmdFillBuffer _fillBuffer;
    PFN_vkCmdCopyBufferToImage _copyBufferToImage;
    PFN_vkCmdCopyImageToBuffer _copyImageToBuffer;
    PFN_vkCmdCopyImage _copyImage;
    PFN_vkCmdBlitImage _blitImage;  // 그래픽 큐가 없으면 쓰지 않는다
}

+ (instancetype)encoderWithOwner:(id<VVMetalEncoderOwner>)owner
                       recording:(VVMetalRecording *)recording
                          device:(id<MTLDevice>)device
{
    return [[VVMetalBlitEncoder alloc] initWithOwner:owner recording:recording device:device];
}

- (instancetype)initWithOwner:(id<VVMetalEncoderOwner>)owner recording:(VVMetalRecording *)recording device:(id<MTLDevice>)device
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    _owner = owner;
    _recording = recording;
    _device = device;
    _copyBuffer = (PFN_vkCmdCopyBuffer)[recording deviceProcAddr:"vkCmdCopyBuffer"];
    _fillBuffer = (PFN_vkCmdFillBuffer)[recording deviceProcAddr:"vkCmdFillBuffer"];
    _copyBufferToImage = (PFN_vkCmdCopyBufferToImage)[recording deviceProcAddr:"vkCmdCopyBufferToImage"];
    _copyImageToBuffer = (PFN_vkCmdCopyImageToBuffer)[recording deviceProcAddr:"vkCmdCopyImageToBuffer"];
    _copyImage = (PFN_vkCmdCopyImage)[recording deviceProcAddr:"vkCmdCopyImage"];
    _blitImage = (PFN_vkCmdBlitImage)[recording deviceProcAddr:"vkCmdBlitImage"];
    return self;
}

// endEncoding 없이 버려진 인코더도 명령 버퍼가 다음 인코더를 만들 수 있게 한다.
- (void)dealloc
{
    if (!_ended) {
        [_owner encoderEnded];
    }
}

- (BOOL)canRecord:(const char *)command
{
    if (_ended) {
        os_log_error(VVMetalLog(), "blit: %{public}s after endEncoding is ignored", command);
        return NO;
    }
    if (_copyBuffer == NULL || _fillBuffer == NULL || _copyBufferToImage == NULL || _copyImageToBuffer == NULL || _copyImage == NULL) {
        os_log_error(VVMetalLog(), "blit: Vulkan functions missing");
        return NO;
    }
    return YES;
}

#pragma mark 버퍼 복사·채우기 (REQ-097)

- (void)copyFromBuffer:(id<MTLBuffer>)sourceBuffer
          sourceOffset:(NSUInteger)sourceOffset
              toBuffer:(id<MTLBuffer>)destinationBuffer
     destinationOffset:(NSUInteger)destinationOffset
                  size:(NSUInteger)size
{
    if (![self canRecord:"copyFromBuffer"]) {
        return;
    }
    if (![(id)sourceBuffer isKindOfClass:[VVMetalBuffer class]] || ![(id)destinationBuffer isKindOfClass:[VVMetalBuffer class]]) {
        os_log_error(VVMetalLog(), "blit: copyFromBuffer with a buffer from another device is ignored");
        return;
    }
    if (!rangeFits(sourceOffset, size, sourceBuffer.length) || !rangeFits(destinationOffset, size, destinationBuffer.length)) {
        os_log_error(VVMetalLog(), "blit: copyFromBuffer out of range (src %lu+%lu/%lu, dst %lu+%lu/%lu) is ignored",
                     (unsigned long)sourceOffset, (unsigned long)size, (unsigned long)sourceBuffer.length,
                     (unsigned long)destinationOffset, (unsigned long)size, (unsigned long)destinationBuffer.length);
        return;
    }
    if (size == 0) {
        return;
    }
    // Vulkan은 같은 버퍼 안에서 겹치는 복사를 허용하지 않는다(Metal도 겹침은 정의하지 않음).
    if (sourceBuffer == destinationBuffer && sourceOffset < destinationOffset + size && destinationOffset < sourceOffset + size) {
        os_log_error(VVMetalLog(), "blit: overlapping copy within one buffer is ignored");
        return;
    }
    const VkBufferCopy region = {.srcOffset = sourceOffset, .dstOffset = destinationOffset, .size = size};
    _copyBuffer(_recording.commandBuffer, ((VVMetalBuffer *)sourceBuffer).vkBuffer, ((VVMetalBuffer *)destinationBuffer).vkBuffer,
                1, &region);
    [_recording retainObject:sourceBuffer];
    [_recording retainObject:destinationBuffer];
    [_recording barrierAfterCommand];
}

// Metal은 바이트 하나로 채운다. 4바이트 정렬된 가운데는 vkCmdFillBuffer로, 앞뒤 1~3바이트는 패턴 버퍼에서 복사한다.
- (void)fillBuffer:(id<MTLBuffer>)buffer range:(NSRange)range value:(uint8_t)value
{
    if (![self canRecord:"fillBuffer"]) {
        return;
    }
    if (![(id)buffer isKindOfClass:[VVMetalBuffer class]]) {
        os_log_error(VVMetalLog(), "blit: fillBuffer with a buffer from another device is ignored");
        return;
    }
    if (!rangeFits(range.location, range.length, buffer.length)) {
        os_log_error(VVMetalLog(), "blit: fillBuffer out of range (%lu+%lu/%lu) is ignored", (unsigned long)range.location,
                     (unsigned long)range.length, (unsigned long)buffer.length);
        return;
    }
    if (range.length == 0) {
        return;
    }
    const NSUInteger start = range.location;
    const NSUInteger end = range.location + range.length;
    const NSUInteger alignedStart = MIN((start + kFillAlignment - 1) / kFillAlignment * kFillAlignment, end);
    const NSUInteger alignedEnd = MAX(end / kFillAlignment * kFillAlignment, alignedStart);
    const VkBuffer target = ((VVMetalBuffer *)buffer).vkBuffer;
    if (alignedEnd > alignedStart) {
        _fillBuffer(_recording.commandBuffer, target, alignedStart, alignedEnd - alignedStart, 0x01010101u * value);
    }
    VkBufferCopy edges[2];
    uint32_t edgeCount = 0;
    const VkDeviceSize patternOffset = (VkDeviceSize)value * kFillAlignment;
    if (alignedStart > start) {
        edges[edgeCount++] = (VkBufferCopy){.srcOffset = patternOffset, .dstOffset = start, .size = alignedStart - start};
    }
    if (end > alignedEnd) {
        edges[edgeCount++] = (VkBufferCopy){.srcOffset = patternOffset, .dstOffset = alignedEnd, .size = end - alignedEnd};
    }
    if (edgeCount > 0) {
        VVMetalBuffer *pattern = [(id<VVMetalDeviceInternal>)_device vvFillPatternBuffer];
        if (pattern == nil) {
            os_log_error(VVMetalLog(), "blit: fill pattern buffer unavailable, %u unaligned edges not filled", edgeCount);
        } else {
            _copyBuffer(_recording.commandBuffer, pattern.vkBuffer, target, edgeCount, edges);
            [_recording retainObject:pattern];
        }
    }
    [_recording retainObject:buffer];
    [_recording barrierAfterCommand];
}

#pragma mark MTLCommandEncoder

- (void)endEncoding
{
    if (_ended) {
        return;
    }
    if (_passCounters != nil && _recording != nil) {
        [_passCounters recordEndIn:_recording commandBuffer:_recording.commandBuffer];
    }
    _ended = YES;
    // 기록은 명령 버퍼가 완료까지 쥔다. 인코더는 자동 해제 풀에 오래 남을 수 있으므로 여기서 놓아, GPU가 끝나면 기록이 쥔
    // 임시 버퍼가 바로 풀에 돌아오게 한다(WI-28.003, METAL-ANALYSIS MA-119). 이 뒤의 기록 메서드는 canRecord에서 막힌다.
    _recording = nil;
    [_owner encoderEnded];
}

// 검증 레이어가 묻는다(WI-29.011). 명령 버퍼가 인코더의 주인이고, 끝난 인코더는 nil이다(레이어가 이것으로 인코딩이 끝났는지 본다).
- (id<MTLCommandBuffer>)commandBuffer
{
    return _ended ? nil : (id<MTLCommandBuffer>)_owner;
}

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

- (void)insertDebugSignpost:(NSString *)string
{
}

- (void)pushDebugGroup:(NSString *)string
{
}

- (void)popDebugGroup
{
}

#pragma mark 지원하지 않는 명령 (카운터, 간접 명령 버퍼)

// 무시하면 결과가 틀린 채 성공으로 보이므로 명령 버퍼를 오류로 끝낸다(WI-29.009).
- (void)failUnsupported:(const char *)command
{
    os_log_error(VVMetalLog(), "blit: %{public}s is not supported", command);
    [_owner encoderFailed:[NSString stringWithFormat:@"%s is not supported", command]];
}

// 버퍼는 coherent 메모리라 Managed 동기화가 필요 없다. 텍스처는 아래 synchronizeTexture와 같다.
- (void)synchronizeResource:(id<MTLResource>)resource
{
}

// getBytes는 GPU 이미지를 기다려 읽고 IOSurface 텍스처는 완료 때 되돌리므로 Managed 동기화로 할 일이 없다(WI-15.003).
- (void)synchronizeTexture:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level
{
}

#pragma mark 텍스처 복사·mipmap (WI-15.003, REQ-112)

- (VVMetalTexture *)ourTexture:(id<MTLTexture>)texture command:(const char *)command
{
    if (![(id)texture isKindOfClass:[VVMetalTexture class]]) {
        os_log_error(VVMetalLog(), "blit: %{public}s with a texture from another device is ignored", command);
        return nil;
    }
    if (texture.textureType == MTLTextureTypeTextureBuffer) {
        // 이미지가 없다. Metal에서도 texture buffer의 복사는 버퍼로 한다(WI-30.006)
        [_owner encoderFailed:[NSString stringWithFormat:@"%s with a texture buffer", command]];
        return nil;
    }
    return (VVMetalTexture *)texture;
}

static BOOL regionsOverlap(MTLOrigin a, MTLOrigin b, MTLSize size)
{
    return a.x < b.x + size.width && b.x < a.x + size.width && a.y < b.y + size.height && b.y < a.y + size.height &&
           a.z < b.z + size.depth && b.z < a.z + size.depth;
}

// 버퍼 ↔ 텍스처. 깊이+스텐실 복합 형식은 options로 한 면을 고른다(Metal 규칙).
- (void)copyBuffer:(id<MTLBuffer>)buffer
            offset:(NSUInteger)offset
       bytesPerRow:(NSUInteger)bytesPerRow
     bytesPerImage:(NSUInteger)bytesPerImage
              size:(MTLSize)size
           texture:(id<MTLTexture>)texture
             slice:(NSUInteger)slice
             level:(NSUInteger)level
            origin:(MTLOrigin)origin
           options:(MTLBlitOption)options
         toTexture:(BOOL)toTexture
{
    const char *command = toTexture ? "copyFromBuffer:toTexture" : "copyFromTexture:toBuffer";
    if (![self canRecord:command]) {
        return;
    }
    VVMetalTexture *target = [self ourTexture:texture command:command];
    if (target == nil) {
        return;
    }
    if (![(id)buffer isKindOfClass:[VVMetalBuffer class]]) {
        os_log_error(VVMetalLog(), "blit: %{public}s with a buffer from another device is ignored", command);
        return;
    }
    if (size.width == 0 || size.height == 0 || size.depth == 0) {
        return;
    }
    if (target.sampleCount > 1) {
        [_owner encoderFailed:[NSString stringWithFormat:@"%s with a multisample texture", command]];  // Vulkan도 Metal도 허용하지 않는다
        return;
    }
    const VVMetalFormatInfo format = target.formatInfo;
    if (format.astcWidth != 0 && !_copyingDecodedAstc) {
        // ASTC(WI-32.005): 버퍼의 블록을 지금(인코딩 때) 풀어 임시 버퍼에 담고 그것을 복사한다. 그래서 이 복사보다 앞서 GPU가
        // 그 버퍼에 쓴 내용은 반영되지 않는다. 되돌리기는 다시 부호화할 수 없어 지원하지 않는다.
        if (!toTexture) {
            [self failUnsupported:"copyFromTexture:toBuffer on an ASTC texture"];
            return;
        }
        if (offset > buffer.length || buffer.contents == NULL) {
            [self failUnsupported:"copyFromBuffer:toTexture for ASTC with an unreadable buffer"];
            return;
        }
        NSString *reason = nil;
        NSData *decoded = VVMetalAstcDecodeRegion(format, origin, size, MAX(target.width >> level, (NSUInteger)1),
                                                  MAX(target.height >> level, (NSUInteger)1), (const uint8_t *)buffer.contents + offset,
                                                  bytesPerRow, bytesPerImage, &reason);
        id<MTLBuffer> staging = decoded != nil ? [_device newBufferWithLength:MAX(decoded.length, (NSUInteger)4)
                                                                      options:MTLResourceStorageModeShared]
                                               : nil;
        if (staging == nil) {
            [_owner encoderFailed:[NSString stringWithFormat:@"%s: %@", command, reason ?: @"staging buffer not created"]];
            return;
        }
        memcpy(staging.contents, decoded.bytes, decoded.length);
        _copyingDecodedAstc = YES;
        [self copyBuffer:staging offset:0 bytesPerRow:size.width * 4 bytesPerImage:size.width * 4 * size.height size:size texture:texture
                   slice:slice level:level origin:origin options:options toTexture:YES];
        _copyingDecodedAstc = NO;
        return;
    }
    VkImageAspectFlags aspect = format.aspects;
    NSUInteger bytesPerPixel = format.bytesPerPixel;
    if (format.aspects == (VK_IMAGE_ASPECT_DEPTH_BIT | VK_IMAGE_ASPECT_STENCIL_BIT)) {
        if ((options & MTLBlitOptionDepthFromDepthStencil) != 0 && format.depthSubstitute) {
            // D32S8로 대체한 Depth24Unorm_Stencil8(WI-32.005): 깊이 값이 24비트 정수가 아니라 복사하지 않는다
            [self failUnsupported:"depth copy of Depth24Unorm_Stencil8"];
            return;
        } else if ((options & MTLBlitOptionDepthFromDepthStencil) != 0) {
            aspect = VK_IMAGE_ASPECT_DEPTH_BIT;
            bytesPerPixel = 4;  // Depth32Float_Stencil8의 깊이 면
        } else if ((options & MTLBlitOptionStencilFromDepthStencil) != 0) {
            aspect = VK_IMAGE_ASPECT_STENCIL_BIT;
            bytesPerPixel = 1;
        } else {
            os_log_error(VVMetalLog(), "blit: %{public}s on a depth-stencil texture needs a depth or stencil option", command);
            return;
        }
    }
    // Vulkan: 버퍼 offset은 텍셀 크기의 배수(깊이·스텐실 면은 4의 배수), 줄 길이는 텍셀 단위
    const NSUInteger offsetAlignment = aspect == VK_IMAGE_ASPECT_COLOR_BIT ? bytesPerPixel : 4;
    const MTLRegion region = {origin, size};
    // 3D 영역은 층 사이 간격 bytesPerImage가 층 하나(줄 × 높이)를 담고 줄 길이의 배수여야 한다(Vulkan bufferImageHeight).
    const BOOL layered = size.depth > 1;
    // 압축 형식은 줄·열을 블록 단위로 센다(bytesPerRow는 블록 한 줄의 바이트, WI-30.006)
    const NSUInteger side = VVMetalFormatBlockSide(format);
    const NSUInteger rows = VVMetalFormatBlocks(format, size.height), rowBytes = VVMetalFormatBlocks(format, size.width) * bytesPerPixel;
    const NSUInteger lastRowEnd = (layered ? bytesPerImage * (size.depth - 1) : 0) + bytesPerRow * (rows - 1) + rowBytes;
    if (![target containsRegion:region level:level slice:slice] || bytesPerRow % bytesPerPixel != 0 ||
        bytesPerRow < rowBytes || offset % offsetAlignment != 0 ||
        (layered && (bytesPerImage < bytesPerRow * rows || bytesPerImage % bytesPerRow != 0)) ||
        !rangeFits(offset, lastRowEnd, buffer.length)) {
        os_log_error(VVMetalLog(),
                     "blit: %{public}s out of range or misaligned (level %lu slice %lu, %lu,%lu,%lu %lux%lux%lu, offset %lu "
                     "row %lu image %lu, buffer %lu) is ignored",
                     command, (unsigned long)level, (unsigned long)slice, (unsigned long)origin.x, (unsigned long)origin.y,
                     (unsigned long)origin.z, (unsigned long)size.width, (unsigned long)size.height, (unsigned long)size.depth,
                     (unsigned long)offset, (unsigned long)bytesPerRow, (unsigned long)bytesPerImage, (unsigned long)buffer.length);
        return;
    }
    if (![target useInRecording:_recording write:toTexture]) {
        [_owner encoderFailed:@"IOSurface texture upload failed"];
        return;
    }
    const VkBufferImageCopy copy = {
        .bufferOffset = offset,
        .bufferRowLength = (uint32_t)(bytesPerRow / bytesPerPixel * side),
        .bufferImageHeight = layered ? (uint32_t)(bytesPerImage / bytesPerRow * side) : 0,
        .imageSubresource = {aspect, target.baseLevel + (uint32_t)level, target.baseLayer + (uint32_t)slice, 1},
        .imageOffset = {(int32_t)origin.x, (int32_t)origin.y, (int32_t)origin.z},
        .imageExtent = {(uint32_t)size.width, (uint32_t)size.height, (uint32_t)size.depth},
    };
    const VkBuffer vkBuffer = ((VVMetalBuffer *)buffer).vkBuffer;
    if (toTexture) {
        _copyBufferToImage(_recording.commandBuffer, vkBuffer, target.vvImage.image, VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
    } else {
        _copyImageToBuffer(_recording.commandBuffer, target.vvImage.image, VK_IMAGE_LAYOUT_GENERAL, vkBuffer, 1, &copy);
    }
    [_recording retainObject:buffer];
    [_recording barrierAfterCommand];
}

- (void)copyFromBuffer:(id<MTLBuffer>)sourceBuffer
               sourceOffset:(NSUInteger)sourceOffset
          sourceBytesPerRow:(NSUInteger)sourceBytesPerRow
        sourceBytesPerImage:(NSUInteger)sourceBytesPerImage
                 sourceSize:(MTLSize)sourceSize
                  toTexture:(id<MTLTexture>)destinationTexture
           destinationSlice:(NSUInteger)destinationSlice
           destinationLevel:(NSUInteger)destinationLevel
          destinationOrigin:(MTLOrigin)destinationOrigin
{
    [self copyBuffer:sourceBuffer
              offset:sourceOffset
         bytesPerRow:sourceBytesPerRow
       bytesPerImage:sourceBytesPerImage
                size:sourceSize
             texture:destinationTexture
               slice:destinationSlice
               level:destinationLevel
              origin:destinationOrigin
             options:MTLBlitOptionNone
           toTexture:YES];
}

- (void)copyFromBuffer:(id<MTLBuffer>)sourceBuffer
               sourceOffset:(NSUInteger)sourceOffset
          sourceBytesPerRow:(NSUInteger)sourceBytesPerRow
        sourceBytesPerImage:(NSUInteger)sourceBytesPerImage
                 sourceSize:(MTLSize)sourceSize
                  toTexture:(id<MTLTexture>)destinationTexture
           destinationSlice:(NSUInteger)destinationSlice
           destinationLevel:(NSUInteger)destinationLevel
          destinationOrigin:(MTLOrigin)destinationOrigin
                    options:(MTLBlitOption)options
{
    [self copyBuffer:sourceBuffer
              offset:sourceOffset
         bytesPerRow:sourceBytesPerRow
       bytesPerImage:sourceBytesPerImage
                size:sourceSize
             texture:destinationTexture
               slice:destinationSlice
               level:destinationLevel
              origin:destinationOrigin
             options:options
           toTexture:YES];
}

- (void)copyFromTexture:(id<MTLTexture>)sourceTexture
                 sourceSlice:(NSUInteger)sourceSlice
                 sourceLevel:(NSUInteger)sourceLevel
                sourceOrigin:(MTLOrigin)sourceOrigin
                  sourceSize:(MTLSize)sourceSize
                    toBuffer:(id<MTLBuffer>)destinationBuffer
           destinationOffset:(NSUInteger)destinationOffset
      destinationBytesPerRow:(NSUInteger)destinationBytesPerRow
    destinationBytesPerImage:(NSUInteger)destinationBytesPerImage
{
    [self copyBuffer:destinationBuffer
              offset:destinationOffset
         bytesPerRow:destinationBytesPerRow
       bytesPerImage:destinationBytesPerImage
                size:sourceSize
             texture:sourceTexture
               slice:sourceSlice
               level:sourceLevel
              origin:sourceOrigin
             options:MTLBlitOptionNone
           toTexture:NO];
}

- (void)copyFromTexture:(id<MTLTexture>)sourceTexture
                 sourceSlice:(NSUInteger)sourceSlice
                 sourceLevel:(NSUInteger)sourceLevel
                sourceOrigin:(MTLOrigin)sourceOrigin
                  sourceSize:(MTLSize)sourceSize
                    toBuffer:(id<MTLBuffer>)destinationBuffer
           destinationOffset:(NSUInteger)destinationOffset
      destinationBytesPerRow:(NSUInteger)destinationBytesPerRow
    destinationBytesPerImage:(NSUInteger)destinationBytesPerImage
                     options:(MTLBlitOption)options
{
    [self copyBuffer:destinationBuffer
              offset:destinationOffset
         bytesPerRow:destinationBytesPerRow
       bytesPerImage:destinationBytesPerImage
                size:sourceSize
             texture:sourceTexture
               slice:sourceSlice
               level:sourceLevel
              origin:sourceOrigin
             options:options
           toTexture:NO];
}

// 1D·1D 배열(VK_IMAGE_TYPE_1D)과 다른 종류 사이 복사는 Vulkan이 허용하지 않는다(WI-22.003)
static BOOL isOneDimensional(VVMetalTexture *texture)
{
    return texture.textureType == MTLTextureType1D || texture.textureType == MTLTextureType1DArray;
}

// 텍스처 사이 복사가 가능한 형식인지: 같은 텍셀 크기의 색 형식끼리, 깊이·스텐실은 같은 형식만(Vulkan vkCmdCopyImage 규칙).
static BOOL copyCompatible(VVMetalTexture *source, VVMetalTexture *destination)
{
    const VVMetalFormatInfo a = source.formatInfo, b = destination.formatInfo;
    // 3D와 2D 사이 복사는 Vulkan에서 층과 깊이를 맞바꾸는 규칙이 따로 있어 받지 않는다(WI-19.001).
    // 압축 형식과 아닌 형식 사이 복사는 크기를 블록으로 환산해야 해 받지 않는다(WI-30.006).
    return a.bytesPerPixel == b.bytesPerPixel && a.aspects == b.aspects && VVMetalFormatSameBlockClass(a, b) &&
           source.sampleCount == destination.sampleCount &&
           (a.aspects == VK_IMAGE_ASPECT_COLOR_BIT || a.format == b.format) &&
           (source.textureType == MTLTextureType3D) == (destination.textureType == MTLTextureType3D) &&
           isOneDimensional(source) == isOneDimensional(destination);
}

- (BOOL)useSource:(VVMetalTexture *)source destination:(VVMetalTexture *)destination
{
    if (![source useInRecording:_recording write:NO] || ![destination useInRecording:_recording write:YES]) {
        [_owner encoderFailed:@"IOSurface texture upload failed"];
        return NO;
    }
    return YES;
}

- (void)copyFromTexture:(id<MTLTexture>)sourceTexture
            sourceSlice:(NSUInteger)sourceSlice
            sourceLevel:(NSUInteger)sourceLevel
           sourceOrigin:(MTLOrigin)sourceOrigin
             sourceSize:(MTLSize)sourceSize
              toTexture:(id<MTLTexture>)destinationTexture
       destinationSlice:(NSUInteger)destinationSlice
       destinationLevel:(NSUInteger)destinationLevel
      destinationOrigin:(MTLOrigin)destinationOrigin
{
    const char *command = "copyFromTexture:toTexture (region)";
    if (![self canRecord:command]) {
        return;
    }
    VVMetalTexture *source = [self ourTexture:sourceTexture command:command];
    VVMetalTexture *destination = [self ourTexture:destinationTexture command:command];
    if (source == nil || destination == nil) {
        return;
    }
    if (sourceSize.width == 0 || sourceSize.height == 0 || sourceSize.depth == 0) {
        return;
    }
    const uint32_t sourceLayer = source.baseLayer + (uint32_t)sourceSlice;
    const uint32_t destinationLayer = destination.baseLayer + (uint32_t)destinationSlice;
    const uint32_t sourceMip = source.baseLevel + (uint32_t)sourceLevel;
    const uint32_t destinationMip = destination.baseLevel + (uint32_t)destinationLevel;
    if (![source containsRegion:(MTLRegion){sourceOrigin, sourceSize} level:sourceLevel slice:sourceSlice] ||
        ![destination containsRegion:(MTLRegion){destinationOrigin, sourceSize} level:destinationLevel slice:destinationSlice] ||
        !copyCompatible(source, destination)) {
        os_log_error(VVMetalLog(), "blit: %{public}s out of range or incompatible formats (%lu → %lu) is ignored", command,
                     (unsigned long)source.pixelFormat, (unsigned long)destination.pixelFormat);
        return;
    }
    // Vulkan은 같은 이미지의 같은 부분 자원 안에서 겹치는 복사를 허용하지 않는다(Metal도 겹침은 정의하지 않음).
    if (source.vvImage == destination.vvImage && sourceLayer == destinationLayer && sourceMip == destinationMip &&
        regionsOverlap(sourceOrigin, destinationOrigin, sourceSize)) {
        os_log_error(VVMetalLog(), "blit: overlapping copy within one texture is ignored");
        return;
    }
    if (![self useSource:source destination:destination]) {
        return;
    }
    const VkImageCopy copy = {
        .srcSubresource = {source.formatInfo.aspects, sourceMip, sourceLayer, 1},
        .srcOffset = {(int32_t)sourceOrigin.x, (int32_t)sourceOrigin.y, (int32_t)sourceOrigin.z},
        .dstSubresource = {destination.formatInfo.aspects, destinationMip, destinationLayer, 1},
        .dstOffset = {(int32_t)destinationOrigin.x, (int32_t)destinationOrigin.y, (int32_t)destinationOrigin.z},
        .extent = {(uint32_t)sourceSize.width, (uint32_t)sourceSize.height, (uint32_t)sourceSize.depth},
    };
    _copyImage(_recording.commandBuffer, source.vvImage.image, VK_IMAGE_LAYOUT_GENERAL, destination.vvImage.image,
               VK_IMAGE_LAYOUT_GENERAL, 1, &copy);
    [_recording barrierAfterCommand];
}

- (void)copyFromTexture:(id<MTLTexture>)sourceTexture
            sourceSlice:(NSUInteger)sourceSlice
            sourceLevel:(NSUInteger)sourceLevel
              toTexture:(id<MTLTexture>)destinationTexture
       destinationSlice:(NSUInteger)destinationSlice
       destinationLevel:(NSUInteger)destinationLevel
             sliceCount:(NSUInteger)sliceCount
             levelCount:(NSUInteger)levelCount
{
    const char *command = "copyFromTexture:toTexture (slices, levels)";
    if (![self canRecord:command]) {
        return;
    }
    VVMetalTexture *source = [self ourTexture:sourceTexture command:command];
    VVMetalTexture *destination = [self ourTexture:destinationTexture command:command];
    if (source == nil || destination == nil || sliceCount == 0 || levelCount == 0) {
        return;
    }
    BOOL valid = copyCompatible(source, destination) && sourceSlice < source.sliceCount &&
                 sliceCount <= source.sliceCount - sourceSlice && destinationSlice < destination.sliceCount &&
                 sliceCount <= destination.sliceCount - destinationSlice && sourceLevel < source.mipmapLevelCount &&
                 levelCount <= source.mipmapLevelCount - sourceLevel && destinationLevel < destination.mipmapLevelCount &&
                 levelCount <= destination.mipmapLevelCount - destinationLevel && source.vvImage != destination.vvImage;
    for (NSUInteger l = 0; valid && l < levelCount; l++) {
        const MTLSize a = [source sizeOfLevel:sourceLevel + l], b = [destination sizeOfLevel:destinationLevel + l];
        valid = a.width == b.width && a.height == b.height && a.depth == b.depth;
    }
    if (!valid) {
        os_log_error(VVMetalLog(), "blit: %{public}s with incompatible textures or ranges is ignored", command);
        return;
    }
    if (![self useSource:source destination:destination]) {
        return;
    }
    VkImageCopy copies[levelCount];
    for (NSUInteger l = 0; l < levelCount; l++) {
        const MTLSize size = [source sizeOfLevel:sourceLevel + l];
        copies[l] = (VkImageCopy){
            .srcSubresource = {source.formatInfo.aspects, source.baseLevel + (uint32_t)(sourceLevel + l),
                               source.baseLayer + (uint32_t)sourceSlice, (uint32_t)sliceCount},
            .dstSubresource = {destination.formatInfo.aspects, destination.baseLevel + (uint32_t)(destinationLevel + l),
                               destination.baseLayer + (uint32_t)destinationSlice, (uint32_t)sliceCount},
            .extent = {(uint32_t)size.width, (uint32_t)size.height, (uint32_t)size.depth},
        };
    }
    _copyImage(_recording.commandBuffer, source.vvImage.image, VK_IMAGE_LAYOUT_GENERAL, destination.vvImage.image,
               VK_IMAGE_LAYOUT_GENERAL, (uint32_t)levelCount, copies);
    [_recording barrierAfterCommand];
}

// 두 텍스처의 크기·mipmap 수·slice 수가 같아야 한다(Metal 규칙).
- (void)copyFromTexture:(id<MTLTexture>)sourceTexture toTexture:(id<MTLTexture>)destinationTexture
{
    if (sourceTexture.mipmapLevelCount != destinationTexture.mipmapLevelCount ||
        sourceTexture.width != destinationTexture.width || sourceTexture.height != destinationTexture.height ||
        sourceTexture.depth != destinationTexture.depth) {
        os_log_error(VVMetalLog(), "blit: copyFromTexture:toTexture with different sizes or mipmap counts is ignored");
        return;
    }
    VVMetalTexture *source = [self ourTexture:sourceTexture command:"copyFromTexture:toTexture"];
    VVMetalTexture *destination = [self ourTexture:destinationTexture command:"copyFromTexture:toTexture"];
    if (source == nil || destination == nil || source.sliceCount != destination.sliceCount) {
        return;
    }
    [self copyFromTexture:sourceTexture
              sourceSlice:0
              sourceLevel:0
                toTexture:destinationTexture
         destinationSlice:0
         destinationLevel:0
               sliceCount:source.sliceCount
               levelCount:source.mipmapLevelCount];
}

// 한 단계씩 앞 단계를 선형 필터로 줄여 쓴다(vkCmdBlitImage, 그래픽 큐 필요). 단계 사이는 기록의 장벽이 순서를 지킨다.
- (void)generateMipmapsForTexture:(id<MTLTexture>)texture
{
    if (![self canRecord:"generateMipmapsForTexture"]) {
        return;
    }
    VVMetalTexture *target = [self ourTexture:texture command:"generateMipmapsForTexture"];
    if (target == nil || target.mipmapLevelCount < 2) {
        return;
    }
    VVMetalVulkan *vulkan = [(id<VVMetalDeviceInternal>)_device vvVulkan];
    const VkFormatFeatureFlags needed = VK_FORMAT_FEATURE_BLIT_SRC_BIT | VK_FORMAT_FEATURE_BLIT_DST_BIT |
                                        VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT;
    const VVMetalFormatInfo format = target.vvImage.formatInfo;
    if (!vulkan.supportsGraphics || _blitImage == NULL ||
        ([vulkan optimalTilingFeaturesForFormat:format.format] & needed) != needed ||
        format.aspects != VK_IMAGE_ASPECT_COLOR_BIT || format.compressed) {
        os_log_error(VVMetalLog(), "blit: generateMipmapsForTexture for format %d is not supported (graphics queue %d)", format.format,
                     vulkan.supportsGraphics);
        [_owner encoderFailed:@"generateMipmapsForTexture is not supported for this pixel format"];
        return;
    }
    if (![target useInRecording:_recording write:YES]) {
        [_owner encoderFailed:@"IOSurface texture upload failed"];
        return;
    }
    const uint32_t layers = (uint32_t)target.sliceCount;
    for (NSUInteger level = 1; level < target.mipmapLevelCount; level++) {
        const MTLSize from = [target sizeOfLevel:level - 1], to = [target sizeOfLevel:level];
        const VkImageBlit blit = {
            .srcSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, target.baseLevel + (uint32_t)level - 1, target.baseLayer, layers},
            .srcOffsets = {{0, 0, 0}, {(int32_t)from.width, (int32_t)from.height, (int32_t)from.depth}},
            .dstSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, target.baseLevel + (uint32_t)level, target.baseLayer, layers},
            .dstOffsets = {{0, 0, 0}, {(int32_t)to.width, (int32_t)to.height, (int32_t)to.depth}},
        };
        _blitImage(_recording.commandBuffer, target.vvImage.image, VK_IMAGE_LAYOUT_GENERAL, target.vvImage.image,
                   VK_IMAGE_LAYOUT_GENERAL, 1, &blit, VK_FILTER_LINEAR);
        [_recording barrierAfterCommand];
    }
}

- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)texture
{
}

- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level
{
}

- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)texture
{
}

- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level
{
}

// 간접 명령 버퍼(WI-32.003): 명령은 실행을 인코딩할 때 풀어 내므로, 초기화·복사도 기록하는 때 바로 반영하면 순서가 맞다.
- (void)resetCommandsInBuffer:(id<MTLIndirectCommandBuffer>)buffer withRange:(NSRange)range
{
    if (![self canRecord:"resetCommandsInBuffer"]) {
        return;
    }
    if (![(id)buffer isKindOfClass:[VVMetalIndirectCommandBuffer class]] || ![(VVMetalIndirectCommandBuffer *)buffer resetRange:range]) {
        [self failUnsupported:"resetCommandsInBuffer with an invalid buffer or range"];
    }
}

- (void)copyIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)source
                      sourceRange:(NSRange)sourceRange
                      destination:(id<MTLIndirectCommandBuffer>)destination
                 destinationIndex:(NSUInteger)destinationIndex
{
    if (![self canRecord:"copyIndirectCommandBuffer"]) {
        return;
    }
    if (![(id)source isKindOfClass:[VVMetalIndirectCommandBuffer class]] ||
        ![(id)destination isKindOfClass:[VVMetalIndirectCommandBuffer class]] ||
        ![(VVMetalIndirectCommandBuffer *)source copyRange:sourceRange to:(VVMetalIndirectCommandBuffer *)destination
                                                       at:destinationIndex]) {
        [self failUnsupported:"copyIndirectCommandBuffer with invalid buffers or ranges"];
    }
}

- (void)optimizeIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)indirectCommandBuffer withRange:(NSRange)range
{
}

// 카운터(WI-32.002): 앞 명령이 끝난 뒤의 시각을 쓴다. 장벽은 기록 사이에 늘 있으므로 withBarrier와 관계없이 같다.
- (void)sampleCountersInBuffer:(id<MTLCounterSampleBuffer>)sampleBuffer
                 atSampleIndex:(NSUInteger)sampleIndex
                   withBarrier:(BOOL)barrier
{
    if (![self canRecord:"sampleCountersInBuffer"]) {
        return;
    }
    if (!VVMetalCounterIndexValid(sampleBuffer, sampleIndex)) {
        [self failUnsupported:"sampleCountersInBuffer with an invalid sample buffer or index"];
        return;
    }
    VVMetalCounterRecordReset(_recording, _recording.commandBuffer, sampleBuffer, sampleIndex);
    VVMetalCounterRecordWrite(_recording, _recording.commandBuffer, sampleBuffer, sampleIndex, VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT);
}

- (void)resolveCounters:(id<MTLCounterSampleBuffer>)sampleBuffer
                inRange:(NSRange)range
      destinationBuffer:(id<MTLBuffer>)destinationBuffer
      destinationOffset:(NSUInteger)destinationOffset
{
    if (![self canRecord:"resolveCounters"]) {
        return;
    }
    if (![(id)destinationBuffer isKindOfClass:[VVMetalBuffer class]] ||
        destinationOffset + range.length * sizeof(MTLCounterResultTimestamp) > destinationBuffer.length ||
        !VVMetalCounterRecordResolve(_recording, _recording.commandBuffer, sampleBuffer, range,
                                     ((VVMetalBuffer *)destinationBuffer).vkBuffer, destinationOffset)) {
        [self failUnsupported:"resolveCounters with an invalid range or buffer"];
        return;
    }
    [_recording retainObject:destinationBuffer];
}

- (void)vvBeginPassCounters:(VVMetalPassCounters *)counters
{
    _passCounters = counters;
    if ([self canRecord:"sampleBufferAttachments"]) {
        [counters recordStartIn:_recording commandBuffer:_recording.commandBuffer];
    }
}

// macOS 26 SDK에서 추가된 요구 메서드. 대상 macOS 15에서는 불리지 않는다.
- (void)copyFromTensor:(id<MTLTensor>)sourceTensor
          sourceOrigin:(MTLTensorExtents *)sourceOrigin
      sourceDimensions:(MTLTensorExtents *)sourceDimensions
              toTensor:(id<MTLTensor>)destinationTensor
     destinationOrigin:(MTLTensorExtents *)destinationOrigin
 destinationDimensions:(MTLTensorExtents *)destinationDimensions API_AVAILABLE(macos(26.0))
{
    [self failUnsupported:"copyFromTensor"];
}

// 명령 사이와 명령 버퍼 사이에 항상 장벽을 넣으므로(VVMetalRecording) 추가 장벽이 필요 없다.
- (void)barrierAfterQueueStages:(MTLStages)afterQueueStages beforeStages:(MTLStages)beforeStages API_AVAILABLE(macos(26.0))
{
}

// 명령 사이와 명령 버퍼 사이에 항상 장벽을 넣으므로(VVMetalRecording) fence가 따로 필요 없다.
- (void)updateFence:(id<MTLFence>)fence
{
}

- (void)waitForFence:(id<MTLFence>)fence
{
}

@end
