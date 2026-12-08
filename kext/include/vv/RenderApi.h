/* Venus 사용자 공간 인터페이스 (WI-7.007, REQ-085). 커널과 사용자 공간(Mesa 백엔드, 시험 도구)이 함께 쓰는 C 헤더.
 *
 * IOServiceOpen(서비스 "VirtioGpuRender", type 0)으로 연다. 3D를 켜지 않았으면 서비스가 없다.
 * 연결 하나가 컨텍스트 하나를 가진다. 핸들은 그 연결에서만 유효하다. 연결을 닫거나 프로세스가 끝나면 모두 회수된다.
 * 호출마다 scalar와 struct의 개수·크기가 정해져 있고 다르면 kIOReturnBadArgument다. */
#ifndef VV_RENDER_API_H
#define VV_RENDER_API_H

#include <stdint.h>

#define kVVRenderServiceClass "VirtioGpuRender"
#define kVVRenderConnectionType 0
/* (WI-14.008) 같은 Venus 연결을 Metal 가속기 서비스로도 연다. WindowServer 샌드박스는 VirtioGpuRender의 user client를 막지만
 * 가속기 서비스의 user client는 막지 않는다(METAL-ANALYSIS MA-53·54). WindowServer 켬 조건(vvideo_metal_ws=1)이 있을 때만
 * 열리며, type은 WindowServer·Metal이 여는 0~5와 겹치지 않게 정한다. 호출 규약은 아래와 같다. */
#define kVVRenderAcceleratorServiceClass "VVMetalAccelerator"
#define kVVRenderAcceleratorConnectionType 0x56
#define kVVRenderApiVersion 1

enum VVRenderSelector {
    /* struct 출력: VVRenderDeviceInfo */
    kVVRenderQueryDevice = 0,
    /* scalar 입력: capset id, 버전. struct 출력: capset 바이트(크기는 실제 길이로 줄어든다) */
    kVVRenderReadCapset = 1,
    /* scalar 입력: capset id. 연결당 한 번 */
    kVVRenderOpenContext = 2,
    /* scalar 입력: 종류(kVVRenderBlobHost3d), 플래그, 크기(page의 배수), blob id.
     * scalar 출력: 핸들, 장치의 resource 번호(Venus 명령 안에 쓴다) */
    kVVRenderAllocBlob = 3,
    /* scalar 입력: 핸들. scalar 출력: 주소, 크기, 실제 캐시 속성(kVVRenderCache*) */
    kVVRenderMapBlob = 4,
    /* scalar 입력: 핸들. 매핑돼 있으면 먼저 해제한다 */
    kVVRenderFreeBlob = 5,
    /* scalar 입력: ring. struct 입력: 명령(4바이트의 배수, 비어도 된다). scalar 출력: 순번.
     * 걸어 둔 제출이 많거나 신호로 끊기면 kIOReturnBusy이니 다시 시도한다 */
    kVVRenderSubmit = 6,
    /* scalar 입력: ring, 순번, 시간(ms, 최대 1000). 끝났으면 kIOReturnSuccess, 아직이면 kIOReturnTimeout,
     * 컨텍스트를 잃었으면 kIOReturnAborted. 신호로 끊겨도 kIOReturnTimeout이니 다시 기다린다 */
    kVVRenderWait = 7,
    kVVRenderSelectorCount
};

enum { kVVRenderBlobHost3d = 2 };
enum { kVVRenderBlobMappable = 1, kVVRenderBlobShareable = 2 };
/* write-combine: 쓰기 순서가 보장되지 않는다. 순서가 필요하면 sfence를 쓴다. 읽기는 캐시되지 않는다 */
enum { kVVRenderCacheCached = 1, kVVRenderCacheUncached = 2, kVVRenderCacheWriteCombine = 3 };

typedef struct VVRenderDeviceInfo {
    uint32_t apiVersion;
    uint32_t capsetId;        /* 쓸 수 있는 capset (Venus 4) */
    uint32_t capsetVersion;
    uint32_t capsetBytes;
    uint32_t ringCount;       /* ring 번호는 0 ~ ringCount - 1 */
    uint32_t maxSubmitBytes;
    uint32_t maxBlobs;        /* 컨텍스트 하나의 상한 */
    uint32_t maxPending;      /* 컨텍스트 하나가 걸어 둘 수 있는 제출 수 */
    uint32_t maxWaitMs;
    uint32_t pageBytes;
    uint64_t windowBytes;     /* hostmem 창 전체 */
    uint64_t maxMappedBytes;  /* 컨텍스트 하나가 매핑할 수 있는 합계 */
} VVRenderDeviceInfo;

#endif
