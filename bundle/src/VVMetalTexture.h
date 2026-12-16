// MTLTexture 구현 (WI-15.003, REQ-112, METAL-DESIGN §10.4).
#import <IOSurface/IOSurfaceRef.h>
#import <Metal/Metal.h>

#import "VVMetalHeap.h"
#import "VVMetalRecording.h"
#import "VVMetalRenderPipeline.h"
#import "VVMetalTextureFormat.h"
#import "VVMetalVulkan.h"

NS_ASSUME_NONNULL_BEGIN

// 텍스처와 그 뷰가 함께 쓰는 VkImage 하나(장치 전용 메모리, 레이아웃은 늘 GENERAL). IOSurface 텍스처면 IOSurface를
// 붙잡고, 명령 버퍼가 쓸 때 복사로 잇는다(VVMetalCopiedSurface).
@interface VVMetalImage : NSObject <VVMetalCopiedSurface>

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VkImage image;
@property(nonatomic, readonly) VVMetalFormatInfo formatInfo;  // 이미지를 만든 형식
@property(nonatomic, readonly) uint32_t mipLevels;
@property(nonatomic, readonly) uint32_t arrayLayers;
@property(nonatomic, readonly) BOOL cubeCompatible;
@property(nonatomic, readonly) VkImageUsageFlags imageUsage;
@property(nonatomic) uint32_t sampleCount;  // 만들기 전에 정한다. 0은 1과 같다(WI-30.007)
@property(nonatomic, readonly, nullable) IOSurfaceRef iosurface;
// 버퍼 메모리를 내용으로 쓰는 텍스처(WI-20.006)의 버퍼. 그 밖에는 nil.
@property(nonatomic, readonly, nullable) id<MTLBuffer> backingBuffer;
@property(nonatomic, readonly) NSUInteger backingOffset;
@property(nonatomic, readonly) NSUInteger backingBytesPerRow;

@end

// 텍스처 하나 또는 다른 텍스처의 뷰. 뷰는 같은 VVMetalImage를 쓰고 시작 mip·레이어만 다르다.
@interface VVMetalTexture : NSObject <MTLTexture, VVMetalHeapResource>

// 실패(지원하지 않는 형식·종류·용도, 범위 밖 크기, Vulkan 할당 실패)하면 nil이고 이유를 로그에 남긴다.
+ (nullable instancetype)textureWithDevice:(id<MTLDevice>)device descriptor:(MTLTextureDescriptor *)descriptor;

// IOSurface 평면 하나를 내용으로 쓰는 2D 텍스처. 형식의 텍셀 크기가 평면의 요소 크기와 같아야 한다.
+ (nullable instancetype)textureWithDevice:(id<MTLDevice>)device
                                descriptor:(MTLTextureDescriptor *)descriptor
                                 iosurface:(nullable IOSurfaceRef)iosurface
                                     plane:(NSUInteger)plane;

// 버퍼 메모리를 내용으로 쓰는 2D 텍스처(MTLBuffer newTextureWithDescriptor:offset:bytesPerRow:와 비공개
// newLinearTextureWithDescriptor:…, WI-20.006). Venus에 선형 이미지를 버퍼 메모리에 얹는 길이 없어 IOSurface 텍스처처럼
// 복사로 잇는다: 명령 버퍼가 처음 쓸 때 버퍼 → 이미지(GPU 복사), GPU가 썼으면 끝낼 때 이미지 → 버퍼. CPU 접근은 버퍼
// 메모리를 바로 읽고 쓴다. 2D·mip 1·색 형식, offset·bytesPerRow는 텍셀 크기의 배수, 범위가 버퍼 안이어야 한다.
+ (nullable instancetype)textureWithDevice:(id<MTLDevice>)device
                                descriptor:(MTLTextureDescriptor *)descriptor
                                    buffer:(id<MTLBuffer>)buffer
                                    offset:(NSUInteger)offset
                               bytesPerRow:(NSUInteger)bytesPerRow;

- (instancetype)init NS_UNAVAILABLE;

@property(nonatomic, readonly) VVMetalImage *vvImage;
@property(nonatomic, readonly) VVMetalFormatInfo formatInfo;  // 이 텍스처(뷰)의 형식
@property(nonatomic, readonly) uint32_t baseLevel;             // 이미지에서 이 텍스처의 mip 0
@property(nonatomic, readonly) uint32_t baseLayer;             // 이미지에서 이 텍스처의 slice 0
@property(nonatomic, readonly) NSUInteger sliceCount;          // 2D 1, 2D 배열 arrayLength, 큐브 6

// level(이 텍스처 기준)의 크기. 범위 밖이면 0.
- (MTLSize)sizeOfLevel:(NSUInteger)level;

// 영역이 level·slice 안에 있는지(2D 종류만이라 origin.z = 0, depth = 1).
- (BOOL)containsRegion:(MTLRegion)region level:(NSUInteger)level slice:(NSUInteger)slice;

// 기록이 이 텍스처를 쓴다. IOSurface 텍스처면 올리기·되돌리기를 연결하고, 완료까지 붙잡는다. 실패하면 NO.
- (BOOL)useInRecording:(VVMetalRecording *)recording write:(BOOL)write;

// 셰이더가 읽는 뷰(텍스처 전체, 스위즐 반영)와 storage image 뷰, 렌더 첨부용 뷰(level·slice 하나). 텍스처가 사는 동안
// 캐시하고 텍스처가 해제될 때 지운다(기록이 텍스처를 완료까지 붙잡으므로 GPU가 쓰는 동안 남는다, WI-15.006).
// 만들지 못하면 VK_NULL_HANDLE이고 이유를 로그에 남긴다.
- (VkImageView)sampledView;
- (VkImageView)storageView;
// texture buffer(MTLTextureTypeTextureBuffer, WI-30.006)의 texel buffer 뷰. 다른 종류면 VK_NULL_HANDLE.
- (VkBufferView)texelBufferView;
// 셰이더가 받는 종류와 다르면 이유(texture buffer, 다중 표본). Vulkan은 이 둘이 다르면 정의하지 않은 동작이다.
- (nullable NSString *)mismatchWithBinding:(VVMetalShaderBinding)binding;
- (VkImageView)attachmentViewForLevel:(NSUInteger)level slice:(NSUInteger)slice;
// 층으로 그리기(WI-32.006): slice부터 layers개 층을 담은 2D 배열 뷰(layers가 1이면 위와 같음). 범위를 넘으면 VK_NULL_HANDLE.
- (VkImageView)attachmentViewForLevel:(NSUInteger)level slice:(NSUInteger)slice layers:(uint32_t)layers;
@property(nonatomic, readonly) uint32_t imageWidth;   // mip 0 크기(이미지 기준)
@property(nonatomic, readonly) uint32_t imageHeight;

@end

// 이 프로세스에서 살아 있는 VkImage 수(자원 회수 시험용).
long VVMetalLiveImageCount(void);

NS_ASSUME_NONNULL_END
