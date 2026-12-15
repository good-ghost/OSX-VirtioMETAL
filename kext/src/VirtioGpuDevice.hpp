// virtio-gpu 장치 서비스 (P1). PCI 장치에 별도 IOMatchCategory로 붙는다 (AppleVirtIOPCITransport와 공존,
// docs/research/apple-virtio-transport.md). 전송 계층을 소유하고 장치 초기화를 진행한다.
//
// 초기화 순서 (§3.1.1): reset → ACKNOWLEDGE → DRIVER → feature 협상 → FEATURES_OK 확인(WI-1.003)
// → 인터럽트 준비(WI-1.005) → controlq·cursorq 등록(WI-1.004) → DRIVER_OK → GET_DISPLAY_INFO 1회(WI-1.007).
//
// 명령 (WI-1.007, WI-7.002, REQ-023, REQ-024): 2D 명령은 controlq에 한 번에 하나만 보낸다(화면 슬롯 1개). IOCommandGate 안에서 요청을 링에 올리고
// notify한 뒤 commandSleep으로 완료를 기다린다(타임아웃 상수). 완료는 인터럽트·Poll 처리기가 같은 워크루프에서
// used 링을 회수하며 commandWakeup으로 알린다. 응답은 길이·type을 검사한 뒤에만 쓴다.
//
// 인터럽트 (WI-1.005, boot-arg `vvideo_irq=0|1|2`):
//   IOPCIDevice가 이미 붙여 둔 인터럽트 소스를 그대로 쓴다. configureInterrupts는 이 장치에서
//   kIOReturnUnsupported를 돌려준다(WI-1.005 실측) — PCI 계층이 MSI-X 소스 1개를 미리 구성해 둔다.
//   MSI-X(기본): 소스가 3개 이상이면 벡터 0 config, 1 controlq, 2 cursorq. 1~2개면 셋 다 벡터 0을 같이 쓰고,
//     인터럽트마다 config 이벤트와 두 큐를 모두 확인한다.
//   INTx: 레거시(레벨) 소스가 있을 때만. 필터에서 ISR을 읽어(읽으면 지워짐) 원인을 저장하고 워크루프에서 처리한다.
//   Poll: 마지막 대체 수단이자 13·14의 방식(MA-121). 타이머로 used 링과 config 이벤트를 확인한다. 장치가 쥔 명령이 있는
//     동안만 1 ms마다 확인하고 없으면 10 ms로 돌아간다(WI-30.004).
//   요청한 방식의 소스가 없으면 MSI-X → INTx → Poll 순으로 내려간다.
// 모든 처리는 이 서비스의 워크루프에서 직렬화된다.
//
// 주기 타이머로 장치 상태를 감시한다 (T-05). DEVICE_NEEDS_RESET이 오르거나 DRIVER_OK가 사라지거나 명령이
// 시간 초과되면 reset 후 처음부터 다시 올린다 (WI-1.006, REQ-017). 복구는 시작 한 번에 kMaxRecoveries회까지만 하고,
// 넘으면 장치를 FAILED로 두고 손을 뗀다. 복구 뒤 GET_DISPLAY_INFO를 워크루프 밖(thread_call)에서 다시 보내
// 명령 경로까지 살아났는지 확인한다. boot-arg `vvideo_test_reset=1`이면 시작 30초 뒤 외부 reset을 흉내 내 복구 경로를 시험한다.
// P1 동안은 디버깅을 위해 초기화에 실패해도 start()가 true를 돌려 객체를 남기고 결과를 VV* 속성으로 공개한다.
// P2에서 프레임버퍼와 연결할 때는 실패 시 false를 돌려준다 (REQ-005).
#pragma once

#include <IOKit/IOService.h>

#include <kern/thread_call.h>

#include "vv/BlobTable.hpp"
#include "vv/BootHold.hpp"
#include "vv/Capset.hpp"
#include "vv/CommandSlots.hpp"
#include "vv/Cursor.hpp"
#include "vv/DeviceHealth.hpp"
#include "vv/DirtyTiles.hpp"
#include "vv/DisplayMode.hpp"
#include "vv/GpuCommand.hpp"
#include "vv/RangeAllocator.hpp"
#include "vv/RenderApi.h"
#include "vv/RenderContexts.hpp"
#include "vv/VirtioFeatures.hpp"
#include "vv/VirtioIrq.hpp"
#include "vv/VirtioPciLayout.hpp"

class IOCommandGate;
class IOFilterInterruptEventSource;
class IOInterruptEventSource;
class IOMemoryMap;
class IOPCIDevice;
class IOTimerEventSource;
class IOWorkLoop;
class VirtioPciTransport;
class VirtioGpuRender;
class VVMetalAccelerator;
class VirtioQueue;
class VVDmaBuffer;

class VirtioGpuDevice : public IOService {
    OSDeclareDefaultStructors(VirtioGpuDevice)

public:
    IOService *probe(IOService *provider, SInt32 *score) override;
    bool start(IOService *provider) override;
    void stop(IOService *provider) override;
    IOWorkLoop *getWorkLoop() const override;
    // 변경 감지 전송 설정을 실행 중에 바꾼다 (WI-4.004, root만). VVDirtyFlush(0/1), VVDirtyTile.
    IOReturn setProperties(OSObject *properties) override;

    // 화면 출력 (WI-2.005, VirtioGpuDeviceScanout.cpp). 프레임버퍼 클래스(VirtioVideoFramebuffer)가 부른다.
    // 장치가 초기화되어 프레임버퍼를 줄 수 있으면 true.
    bool isReadyForFramebuffer() const;
    // 현재 프레임버퍼를 retain해서 돌려준다 (호출자가 release). 모드는 modeOut에.
    VVDmaBuffer *copyFramebuffer(vv::display::Mode *modeOut) const;
    // scanout 0에 프레임버퍼를 연결하고 주기 전송을 시작한다. 워크루프 밖에서 부른다.
    IOReturn startScanout();
    // 주기 전송을 멈추고 scanout을 끈 뒤 resource를 정리한다. 워크루프 밖에서 부른다.
    void stopScanout();
    // 해상도를 바꾼다 (WI-3.002, REQ-034). 프레임버퍼는 최대 모드 크기로 한 번 잡아 두고 모든 모드가 앞부분을 쓴다
    // (실행 중 물리 연속 재할당을 피하기 위해, T-01). scanout 중이면 전송을 멈추고 새 크기의 resource로 바꾼 뒤 다시 시작한다.
    IOReturn changeMode(const vv::display::Mode &mode);
    // 디스플레이 잠자기(WI-4.002, REQ-053): 꺼지면 주기 전송을 멈추고, 켜지면 다시 시작한다.
    // 프레임버퍼 클래스가 IOGraphics 전원 속성(kIOPowerAttribute)을 받을 때 부른다.
    void setDisplayPowered(bool powered);
    // 프레임버퍼 전원 단계가 바뀔 때 장치 상태를 로그로 남긴다 (WI-4.003 진단). 시스템 잠자기(0)에서 깨어난 뒤
    // QEMU가 virtio 장치를 reset했는지(device_status·queue_enable) PCI 명령 레지스터가 복원됐는지 본다.
    void noteFramebufferPowerState(unsigned long state);
    // 하드웨어 커서 (WI-4.001, REQ-033, VirtioGpuDeviceCursor.cpp). 프레임버퍼의 setCursorImage·setCursorState가 부른다.
    // 커서 backing(64×64 BGRA)을 비우고 CPU 주소를 돌려준다. 커서 resource가 없으면 만든다(controlq, 기다림).
    // 실패하면 nullptr. 워크루프 밖에서 부른다.
    uint8_t *prepareCursorImage();
    // prepareCursorImage로 받은 버퍼에 이미지를 채운 뒤 부른다. 장치로 보내고(TRANSFER) 보이는 중이면 UPDATE_CURSOR.
    IOReturn commitCursorImage(uint32_t width, uint32_t height, uint32_t hotX, uint32_t hotY);
    // 커서 왼쪽 위 좌표와 표시 여부. 응답을 기다리지 않는다(cursorq에 올리고 회수는 나중에).
    void setCursorState(int32_t left, int32_t top, bool visible);
    // 변환 실패 등으로 하드웨어 커서를 숨긴다.
    void hideCursor();
    // 장치가 알려 준 선호 해상도 (WI-3.004).
    vv::display::Mode preferredMode() const { return mPreferredMode; }
    // 검증을 통과한 EDID를 out에 복사하고 길이를 돌려준다. 없으면 0 (WI-3.003).
    size_t copyEdid(uint8_t *out, size_t capacity) const;
    // 프레임버퍼 클래스가 붙거나(attached=true) 떨어질 때 알린다 (takeover 확인용).
    void framebufferAttached(IOService *framebuffer, bool attached);

    // 사용자 공간 인터페이스(VirtioGpuUserClient)가 쓴다 (WI-7.007). 나머지 3D 동작은 아래 private에 있다.
    // WindowServer 켬 조건(vvideo_metal_ws)으로 Metal 서비스를 공개해 둔 상태인지 (WI-14.004). Venus user client가 읽는다.
    bool metalWindowServerAllowed() const { return mMetalWindowServerAllowed; }
    void describeRender(VVRenderDeviceInfo *info, bool windowServer);
    IOReturn readVenusCapset(uint32_t id, uint32_t version, void *out, uint32_t *bytes);

private:
    friend class VirtioGpuUserClient;

    static constexpr unsigned kQueueCount = 2;
    static constexpr uint32_t kRenderSlotCount = 48;
    static constexpr uint32_t kCommandSlotCapacity = 1 + kRenderSlotCount;
    static constexpr uint32_t kMaxRenderContexts = 16;
    static constexpr uint32_t kMaxSubmitsPerContext = 16;
    using RenderContexts = vv::render::RenderContexts<kMaxRenderContexts, kMaxSubmitsPerContext>;

    bool bringUpDevice(const char **failureReason);
    // reset부터 FEATURES_OK까지. 장치가 3D 조합을 거절하면 2D로 한 번 더 협상한다 (WI-7.004).
    bool negotiateDevice(const char **failureReason);
    void recoverDevice(const char *reason);
    void giveUpDevice(const char *reason);
    void releaseQueues();
    static void deferredDisplayQuery(thread_call_param_t owner, thread_call_param_t);
    static void testResetFired(OSObject *owner, IOTimerEventSource *sender);
    // 실행 중 reset 시험 (WI-7.008, root, setProperties VVTestReset). 1 = 외부 reset 흉내, 2 = 드라이버가 스스로 복구,
    // 3 = 복구가 일어날 때까지 controlq를 장치에 알리지 않아 명령 시간 초과를 일으킴 (T-13).
    IOReturn runResetTest(uint32_t kind);
    bool prepareInterrupts();
    // MSI-X를 만들지 못했을 때: configureInterrupts로 벡터를 요청해 다시 해 보고, 안 되면 폴링으로 바꾼다(WI-28.006).
    void recoverFromMsixFailure();
    bool prepareMsix();
    bool prepareIntx();
    void findInterruptSources();
    bool setupQueues();
    void enableInterrupts();
    void releaseInterrupts();
    void releaseDevice();
    void failDevice(const char *reason);
    void publishPciDiagnostics(IOPCIDevice *pci);
    void publishInterruptSources();
    // Venus가 쓸 hostmem 창을 찾아 속성으로 남긴다 (WI-7.003, REQ-088). 매핑하지 않는다.
    void findHostVisibleWindow();

    // 3D(Venus) 준비 (VirtioGpuDeviceRender.cpp, WI-7.004)
    // 장치의 capset 목록과 Venus capset을 읽는다. 3D를 협상했을 때만 한다. 워크루프 밖에서 부른다.
    void queryCapsets();
    vv::virtio::gpu::CapsetStatus fetchVenusCapset(uint32_t bytes);
    void publishRender();

    // 컨텍스트·제출·fence (WI-7.005, REQ-082, REQ-084). 모두 워크루프 밖에서 부른다.
    void prepareRender();
    // vvideo_metal=1이고 3D 준비가 끝났으면 Metal용 IOAccelerator 서비스를 공개한다(WI-10.001, REQ-090).
    void prepareMetal();
    // 복구·포기 뒤 Metal 서비스를 유지할지 판단하고 필요하면 비동기로 내린다(WI-10.003). 워크루프 문맥에서 부른다.
    void reviewMetalService();
    // stop용: 게이트 안에서 서비스 포인터를 넘겨받아 복구 경로와 겹치지 않게 한다. 호출자가 종료·release한다.
    VVMetalAccelerator *takeMetalService();
    bool isRenderReady() const;
    // windowServer면 호스트 창을 더 쓸 수 있는 컨텍스트로 만든다(vv::render::windowQuota).
    IOReturn createRenderContext(uint32_t *indexOut, bool windowServer = false);
    // 남은 제출을 잠시 기다린 뒤 장치에서 없앤다. 끝나지 않는 제출이 있으면 자리는 Zombie로 남는다.
    void destroyRenderContext(uint32_t index);
    // 명령을 커널 버퍼로 복사해 보내고 순번을 돌려준다. 완료를 기다리지 않는다.
    IOReturn submitRender(uint32_t index, uint32_t ring, const void *data, uint32_t bytes, uint64_t *sequenceOut);
    // 순번의 완료를 timeoutMs까지 기다린다. 성공하면 kIOReturnSuccess, 기한이 지나면 kIOReturnTimeout,
    // 컨텍스트를 잃었으면 kIOReturnAborted. 신호로 끊겨도 kIOReturnTimeout이므로 부른 쪽이 다시 기다린다.
    IOReturn waitRender(uint32_t index, uint32_t ring, uint64_t sequence, uint32_t timeoutMs);
    void finishRenderSlot(uint32_t slot);
    // 게이트 안에서 action을 부른다.
    template <typename Action>
    IOReturn inGate(Action action);
    void publishRenderStats();

    // blob (VirtioGpuDeviceBlob.cpp, WI-7.006, REQ-083). 모두 워크루프 밖에서 부른다.
    bool allocateBlobState();
    void freeBlobState();
    // HOST3D blob을 만들어 컨텍스트에 붙인다. size는 page의 배수.
    IOReturn createBlob(uint32_t context, uint32_t flags, uint64_t size, uint64_t blobId, uint32_t *handleOut,
                        uint32_t *resourceIdOut);
    // 호스트 메모리를 창에 놓고 task에 매핑한다. cacheOut은 실제 매핑의 속성(kMapCache*)이며 장치가
    // 알려 준 것과 다를 수 있다(cached는 write-combine이 된다).
    IOReturn mapBlob(uint32_t context, uint32_t handle, task_t task, mach_vm_address_t *addressOut, uint64_t *sizeOut,
                     uint32_t *cacheOut);
    // task의 매핑을 먼저 없애고 호스트 매핑을 해제한다.
    IOReturn unmapBlob(uint32_t context, uint32_t handle);
    IOReturn freeBlob(uint32_t context, uint32_t handle);
    void releaseBlobs(uint32_t context);
    // 장치 reset 전에 task의 매핑을 모두 없앤다. 게이트(워크루프) 안에서 부른다.
    void revokeBlobMappings();
    void inGateRevokeBlobs();
    // 호스트 쪽 매핑 명령. 해제에 실패하면 창 범위를 다시 쓰지 않는다.
    IOReturn hostMapBlob(uint32_t context, uint32_t resourceId, uint64_t offset, uint32_t *cacheOut);
    IOReturn hostUnmapBlob(uint32_t context, uint32_t resourceId);
    IOReturn sendContextResource(vv::virtio::gpu::CtrlType type, uint32_t context, uint32_t resourceId);
    uint32_t allocateBlobId();
    // 호스트 공유 메모리로 생성·매핑·해제를 count번 반복하는 자체 시험 (root, setProperties VVBlobTest).
    IOReturn runBlobTest(uint32_t count);
    // 빈 제출로 컨텍스트·fence 경로를 count번 반복하는 자체 시험 (root, setProperties VVRenderTest).
    IOReturn runRenderTest(uint32_t count);
    void startTimers();
    void stopTimers();
    void checkStatus();
    void publishCounters();
    // 변경 감지 전송 (VirtioGpuDeviceDirty.cpp, WI-4.004)
    void loadDirtySettings();
    bool ensureShadow(const vv::display::Mode &mode);
    void releaseShadow();
    // 한 주기 전송. 실패하면 false (호출자가 resource를 다시 만든다). 바뀐 것이 없어 건너뛰어도 true.
    bool flushFrame(const vv::display::Mode &mode);
    IOReturn transferRect(uint32_t resourceId, const vv::dirty::Rect &rect, uint32_t pitch);
    IOReturn flushRect(uint32_t resourceId, const vv::dirty::Rect &rect);
    void publishDirtyStats();
    // 커서 (VirtioGpuDeviceCursor.cpp)
    bool ensureCursorResource();
    uint32_t cursorScaleSetting();
    void queueCursorCommand(const vv::virtio::gpu::UpdateCursor &request);
    static IOReturn gatedCursorSubmit(OSObject *owner, void *request, void *, void *, void *);
    void publishCursor();
    void releaseCursor();

    // 장치 reset 뒤 기다리던 명령을 모두 버리고 깨운다. 게이트(워크루프) 안에서 부른다.
    void abortCommands();
    // 슬롯의 명령 버퍼. 렌더 슬롯은 kRenderSlotBytes 크기의 자기 칸을 쓴다.
    uint8_t *slotMemory(uint32_t slot, uint64_t &deviceAddress) const;
    // 명령 하나를 보내고 완료를 기다린다. 응답을 response에 복사하고 장치가 쓴 길이를 written에 남긴다.
    IOReturn submitCommand(const void *request, uint32_t requestBytes, void *response, uint32_t responseBytes,
                           uint32_t *written,
                           vv::virtio::SlotClass slotClass, uint32_t timeoutMs);
    static IOReturn gatedSubmit(OSObject *owner, void *request, void *response, void *lengths, void *written);
    // timeoutMs가 0이면 kCommandTimeoutMs. 더 길게 주면 그동안 다른 명령의 기한도 늘린다 (WI-7.006).
    // 명령을 보내고 응답 길이·type을 검사한다 (WI-2.001). 실패하면 명령 이름·logArg·응답 이름을 로그로 남긴다.
    // 워크루프 스레드에서 부르면 교착되므로 거절한다(kIOReturnNotPermitted). resultOut은 선택.
    IOReturn sendCommand(const void *request, uint32_t requestBytes, void *response, uint32_t responseBytes,
                         vv::virtio::gpu::CtrlType expected, uint32_t logArg,
                         vv::virtio::gpu::CommandResult *resultOut = nullptr,
                         vv::virtio::SlotClass slotClass = vv::virtio::SlotClass::Display, uint32_t timeoutMs = 0);
    // 응답이 헤더(RESP_OK_NODATA)뿐인 명령.
    IOReturn sendNodataCommand(const void *request, uint32_t requestBytes, uint32_t logArg,
                               vv::virtio::gpu::CommandResult *resultOut = nullptr);
    void queryDisplayInfo();
    // VIRTIO_GPU_CMD_GET_EDID (scanout 0). 검증을 통과하면 mEdid에 둔다 (WI-3.003, REQ-025, NFR-006).
    void queryEdid();
    // 디스플레이 변경 이벤트(WI-3.005) 뒤 다시 조회한 정보를 프레임버퍼에 알린다.
    void notifyDisplayChanged();
    void runSelfTest();

    // 2D resource 명령 (WI-2.004). 모두 워크루프 밖에서 부른다.
    IOReturn createResource2d(uint32_t resourceId, vv::virtio::gpu::Format format, const vv::display::Mode &mode);
    IOReturn attachBacking(uint32_t resourceId, uint64_t address, uint32_t length);
    IOReturn setScanout(uint32_t scanoutId, uint32_t resourceId, const vv::display::Mode &mode);
    IOReturn transferToHost(uint32_t resourceId, const vv::display::Mode &mode);
    IOReturn flushResource(uint32_t resourceId, const vv::display::Mode &mode);
    IOReturn detachBacking(uint32_t resourceId);
    IOReturn unrefResource(uint32_t resourceId);
    uint32_t allocateResourceId();
    // 시험 패턴 (boot-arg `vvideo_test_pattern=1`). 화면을 잠시 virtio-gpu로 바꿨다가 되돌린다.
    void runPatternTest();
    static void deferredPatternTest(thread_call_param_t owner, thread_call_param_t);
    static void patternTimerFired(OSObject *owner, IOTimerEventSource *sender);
    static IOReturn gatedReinitialize(OSObject *owner, void *, void *, void *, void *);
    void patternStage(const char *stage);
    bool allocateFramebuffer(const vv::display::Mode &mode);
    void probeContiguousAllocation();

    // scanout과 주기 전송 (WI-2.005). 전송 루프는 thread_call 하나가 mScanoutRequested 동안 돈다.
    static void deferredFlushLoop(thread_call_param_t owner, thread_call_param_t);
    void runFlushLoop();
    bool setUpScanoutResource();
    // 장치 reset으로 잃은 scanout resource를 잊는다(장치에는 이미 없으므로 명령을 보내지 않는다). 잊었으면 true.
    // 전송 오류만으로는 알 수 없다: QEMU의 virgl 경로는 없는 resource로 전송해도 오류를 주지 않는다 (T-07).
    bool forgetLostScanout();
    void tearDownScanoutResource(bool disableScanout);
    void publishScanout(const char *state);
    // 첫 scanout 전에 프레임버퍼를 검게 지운다 (WI-26.002, REQ-035 v4.9). scanout 연결 직전에 부른다.
    void clearFirstScanout();
    // 부팅 화면 동안 첫 SET_SCANOUT을 미루고 우리 화면을 VGA(GOP) 메모리에 비춘다(WI-27.006, REQ-035 v4.12, 기본 켜짐,
    // boot-arg `vvideo_boot_hold=<ms>`로 제한 시간을 바꾸고 0이면 끔). 첫 SET_SCANOUT 직후 호스트가 약 0.7초 다르게 보여 주는 결함(MA-100)을, 화면이 어차피
    // 검게 바뀌는 첫 모드 전환(로그인 창 전) 때로 옮겨 보이지 않게 하려는 시도다. 시작했으면 true.
    bool beginBootHold();
    // 비춤을 끝내고 VGA 메모리 매핑을 푼다. 우리 화면을 지울지는 이유에 따른다(vv/BootHold.hpp: 모드 설정·멈춤은
    // 전환 순간이 검게 보이도록 지우고, 시간 초과는 WindowServer가 그린 화면을 지키려고 지우지 않음, MA-116).
    void endBootHold(vv::BootHoldEnd end);
    // 같은 해상도의 모드 설정에서 유지를 끝낸다: 전송 루프를 멈추고 끝낸 뒤 다시 돌린다(WI-28.001).
    void endBootHoldForModeSet();
    // 전송 루프 한 주기의 비춤. 계속 미루는 중이면 true, 제한 시간이 지나 끝냈으면 false.
    bool continueBootHold(uint32_t elapsedMs);
    // 우리 장치가 화면을 맡을 수 없게 되면(시작 실패) GPU PCI 장치의 AAPL,iokit-ignore-ndrv를 지우고 매칭을 다시 돌려
    // IONDRV가 화면을 맡게 한다 (WI-2.008, REQ-004, REQ-005, AC-06). 실행 중 종료가 아니라 "붙이기"라 안전하다.
    void restoreNdrv(const char *reason);

    // 부트 프레임버퍼 넘겨받기 (WI-2.006 범위, boot-arg `vvideo_takeover=1`, VirtioGpuDeviceTakeover.cpp).
    static void takeoverTimerFired(OSObject *owner, IOTimerEventSource *sender);
    static void deferredTakeover(thread_call_param_t owner, thread_call_param_t);
    void runTakeover();
    void takeoverStage(const char *stage);
    // PCI 장치에 AAPL,iokit-ignore-ndrv가 있으면(부팅 때부터 IONDRV 없음) 시작을 마친 뒤 매칭을 한 번 더 돌린다.
    // 같은 매칭 회차에서 프레임버퍼 probe가 이 서비스의 start보다 먼저 돌아 거절됐을 수 있기 때문이다.
    void requestFramebufferMatch();
    static void deferredFramebufferMatch(thread_call_param_t owner, thread_call_param_t);

    void handleQueueEvent(unsigned queue);
    void handleConfigEvent();
    void handleSharedEvent();
    void handlePendingQueues();
    // 명령을 보낸 뒤 게이트 안에서 부른다. Poll 방식이면 확인 주기를 짧게 바꾸고, 아니면 아무 일도 하지 않는다.
    void pollSoon();

    static void msixFired(OSObject *owner, IOInterruptEventSource *sender, int count);
    static bool intxFilter(OSObject *owner, IOFilterInterruptEventSource *sender);
    static void intxFired(OSObject *owner, IOInterruptEventSource *sender, int count);
    static void statusTimerFired(OSObject *owner, IOTimerEventSource *sender);
    static void pollTimerFired(OSObject *owner, IOTimerEventSource *sender);

    IOPCIDevice *mPci = nullptr;
    IOWorkLoop *mWorkLoop = nullptr;
    VirtioPciTransport *mTransport = nullptr;
    VirtioQueue *mQueues[kQueueCount] = {};

    vv::virtio::IrqMode mIrqMode = vv::virtio::kDefaultIrqMode;
    static constexpr int kNoSource = -1;
    int mMsixIndices[vv::virtio::kSeparateMsixVectors] = {kNoSource, kNoSource, kNoSource};
    uint16_t mMsixSourceCount = 0;
    int mLegacyIndex = kNoSource;
    IOInterruptEventSource *mMsixSources[vv::virtio::kSeparateMsixVectors] = {};
    IOFilterInterruptEventSource *mIntxSource = nullptr;
    volatile uint32_t mIntxPendingIsr = 0;  // 필터(1차 인터럽트 문맥)가 쌓고 워크루프가 비운다

    vv::display::Mode mPreferredMode = vv::display::kFallbackMode;
    VVDmaBuffer *mFramebuffer = nullptr;  // 현재 모드의 프레임버퍼 (WI-2.003). 풀 상한 kFramebufferPoolBytes
    vv::display::Mode mFramebufferMode{};

    IOCommandGate *mGate = nullptr;
    VVDmaBuffer *mCommandBuffer = nullptr;  // 요청·응답을 담는 장치 공유 메모리
    // controlq 명령 슬롯 (WI-7.002). 화면 몫은 하나(2D 명령은 하나씩, REQ-024), 나머지는 3D를 켰을 때의 렌더 몫이다.
    vv::virtio::CommandSlots<kCommandSlotCapacity> mSlots;
    // commandSleep/Wakeup의 이벤트 주소로만 쓴다. 값은 의미가 없다.
    uint8_t mSlotEvents[kCommandSlotCapacity] = {};  // 슬롯 하나의 완료·버려짐
    uint8_t mSlotFreed = 0;                          // 슬롯이 비었음
    uint32_t mCommandsSent = 0;
    uint32_t mCommandTimeouts = 0;
    uint32_t mCommandErrors = 0;

    // 3D(Venus, WI-7.004). mRenderRequested와 창은 start에서 한 번 정한다.
    bool mRenderRequested = false;
    bool mMetalRequested = false;  // boot-arg vvideo_metal (WI-10.001). 기본은 꺼짐
    bool mMetalWindowServerRequested = false;  // boot-arg vvideo_metal_ws (WI-14.002). 기본은 꺼짐
    // 서비스를 공개하며 WindowServer를 허용했는지. 서비스를 내리면 false. 다른 스레드는 읽기만 한다(bool 한 개라 찢기지 않음).
    volatile bool mMetalWindowServerAllowed = false;
    bool mRenderRejected = false;  // 장치가 3D 조합을 거절했다. 이후 복구에서도 2D로만 협상한다
    bool mHostWindowUsable = false;
    vv::virtio::pci::SharedRegion mHostWindow{};
    vv::virtio::RenderDecision mRenderDecision = vv::virtio::RenderDecision::NotRequested;
    vv::virtio::gpu::CapsetStatus mCapsetStatus = vv::virtio::gpu::CapsetStatus::Missing;
    uint32_t mVenusCapsetBytes = 0;  // 0이면 쓸 수 있는 capset이 없다
    uint32_t mVenusWireVersion = 0;
    uint8_t mVenusCapset[vv::virtio::gpu::kMaxVenusCapsetBytes] = {};
    // 컨텍스트와 제출 (WI-7.005). 게이트 안에서만 만진다.
    struct RenderSubmit {
        bool active = false;  // 완료를 기다리는 주인이 없는(비동기) 제출이다
        uint32_t context = 0;
        uint32_t ring = 0;
        uint64_t sequence = 0;
    };
    VirtioGpuRender *mRenderService = nullptr;  // 3D 준비가 끝나면 등록한다
    VVMetalAccelerator *mMetalService = nullptr;  // vvideo_metal=1이고 Venus 서비스가 있으면 등록한다
    VVDmaBuffer *mRenderBuffer = nullptr;
    RenderContexts mContexts;
    RenderSubmit mRenderSubmits[kCommandSlotCapacity] = {};
    uint8_t mContextEvents[kMaxRenderContexts] = {};  // commandSleep/Wakeup의 이벤트 주소로만 쓴다
    uint32_t mRenderSubmitted = 0;
    uint32_t mRenderCompleted = 0;
    uint32_t mRenderErrors = 0;
    volatile SInt32 mRenderTestActive = 0;
    // blob (WI-7.006). 표와 창 할당기는 게이트 안에서만 만진다.
    vv::render::Blob *mBlobStorage = nullptr;
    vv::RangeAllocator::Range *mWindowRanges = nullptr;
    IOMemoryMap **mBlobMaps = nullptr;  // 번호는 BlobTable과 같다
    vv::render::BlobTable mBlobs;
    vv::RangeAllocator mWindow;
    uint32_t mBlobIdSeed = 0;
    bool mBlobIdSeeded = false;
    volatile SInt32 mBlobIdCounter = 0;
    // 오래 걸리는 명령(blob 매핑·해제)이 장치에 걸려 있는 수와, 끝난 횟수
    uint32_t mBlockingCommands = 0;
    uint32_t mBlockingFinished = 0;

    IOTimerEventSource *mStatusTimer = nullptr;
    IOTimerEventSource *mPollTimer = nullptr;
    bool mPollBusy = false;  // 짧은 주기로 확인하는 중. 게이트 안에서만 바꾼다
    vv::virtio::PollConfigPacer mPollPacer;
    IOTimerEventSource *mTestResetTimer = nullptr;
    bool mTestMuteControl = false;  // 시험: 복구 때까지 controlq를 알리지 않는다
    thread_call_t mDisplayQueryCall = nullptr;
    thread_call_t mPatternCall = nullptr;
    IOTimerEventSource *mPatternTimer = nullptr;
    // 실행 중인 thread_call(확인 명령·시험 패턴) 수. stop에서 0이 될 때까지 기다린다
    volatile SInt32 mDisplayQueryActive = 0;
    // 변경 감지 전송 (WI-4.004). shadow는 전송 루프 스레드만 쓴다.
    volatile bool mDirtyEnabled = false;
    volatile bool mShadowValid = false;
    volatile uint32_t mDirtyTile = 64;
    uint8_t *mShadow = nullptr;
    size_t mShadowBytes = 0;
    uint32_t mFullFrames = 0;
    uint32_t mPartialFrames = 0;
    uint32_t mSkippedFrames = 0;
    uint32_t mScans = 0;
    uint64_t mScanTicks = 0;
    uint64_t mSentBytes = 0;
    uint64_t mFullEquivalentBytes = 0;
    // 커서 (WI-4.001). resource는 장치 복구(reset) 때 사라지므로 만든 때의 복구 횟수를 기억해 다시 만든다.
    VVDmaBuffer *mCursorBacking = nullptr;   // 64×64 BGRA 이미지, 장치가 TRANSFER 때 읽는다
    VVDmaBuffer *mCursorRequests = nullptr;  // cursorq 요청 칸. 칸 번호 = 디스크립터 번호
    uint32_t mCursorResourceId = 0;
    uint32_t mCursorRecoveryEpoch = 0;
    uint32_t mCursorHotX = 0;
    uint32_t mCursorHotY = 0;
    uint32_t mCursorDeviceHotX = 0;  // 장치에 보낸(줄였을 수 있는) 이미지의 핫스팟
    uint32_t mCursorDeviceHotY = 0;
    uint32_t mCursorScale = 100;     // 50 또는 100. boot-arg vvideo_cursor_scale > Info.plist VVCursorScale
    vv::cursor::Position mCursorPosition{};  // 장치에 마지막으로 보낸 포인터 위치
    bool mCursorImageReady = false;
    bool mCursorVisible = false;
    uint32_t mCursorImages = 0;
    uint32_t mCursorMoves = 0;
    uint32_t mCursorHides = 0;
    uint32_t mCursorDrops = 0;
    uint32_t mCursorRejects = 0;
    volatile SInt32 mNextResourceId = 1;  // 0은 "resource 없음"(scanout 끄기)이라 쓰지 않는다

    thread_call_t mFlushCall = nullptr;
    volatile bool mScanoutRequested = false;
    volatile bool mFlushLoopRunning = false;
    uint32_t mScanoutResourceId = 0;  // 0이면 아직 연결 안 됨 (또는 장치 reset으로 잃음)
    uint32_t mScanoutRecoveryEpoch = 0;  // resource를 만든 때의 mRecoveries (T-07)
    uint32_t mFlushIntervalMs = 0;  // start에서 boot-arg로 정한다 (WI-2.007)
    uint32_t mModeChanges = 0;
    volatile bool mFlushPaused = false;  // 디스플레이가 꺼져 있는 동안 true
    uint32_t mScanoutBlanks = 0;         // 디스플레이 잠자기로 scanout을 끊은 횟수 (진단)
    bool mScanoutBlanked = false;        // 디스플레이 잠자기로 scanout을 끊어 둔 상태 (전송 루프만 바꾼다)
    uint32_t mDisplaySleeps = 0;
    uint32_t mDisplayWakes = 0;
    uint8_t mEdid[vv::virtio::gpu::kMaxEdidBytes] = {};
    size_t mEdidBytes = 0;
    uint32_t mDisplayEvents = 0;
    volatile bool mDisplayChangePending = false;  // config 이벤트(워크루프)가 세우고 확인 thread_call이 처리한다
    bool mFirstScanoutCleared = false;  // 첫 scanout 전에 한 번만 검게 지운다
    IOMemoryMap *mBootHoldMap = nullptr;  // 첫 SET_SCANOUT을 미루는 동안 비추는 VGA(GOP) 메모리 (WI-27.006)
    uint32_t mBootHoldRowBytes = 0;       // VGA 메모리의 줄 간격
    uint32_t mBootHoldRemainingMs = 0;    // 남은 제한 시간
    uint32_t mBootHoldHeldMs = 0;         // 미룬 시간(진단)
    uint32_t mBootHoldSinceMirrorMs = 0;  // 마지막 비춤 뒤 지난 시간
    uint32_t mBootHoldMirrors = 0;        // 비춘 횟수(진단)
    uint32_t mFlushes = 0;
    uint32_t mFlushErrors = 0;
    uint32_t mScanoutSetups = 0;

    IOTimerEventSource *mTakeoverTimer = nullptr;
    thread_call_t mTakeoverCall = nullptr;
    thread_call_t mFramebufferMatchCall = nullptr;
    IOService *mFramebufferClient = nullptr;  // retain하지 않는다 (프레임버퍼가 stop에서 떼어 낸다)
    bool mStopping = false;
    uint32_t mRecoveries = 0;        // 부팅 뒤 전체 (resource·컨텍스트를 잃었는지 가리는 번호로도 쓴다)
    uint32_t mRecentRecoveries = 0;  // 짧은 동안 되풀이된 횟수
    uint64_t mLastRecoveryMs = 0;
    bool mGivenUp = false;
    uint8_t mExpectedStatus = 0;
    uint32_t mStatusChecks = 0;
    uint32_t mStatusMismatches = 0;

    uint32_t mInterrupts = 0;
    uint32_t mConfigEvents = 0;
    uint32_t mQueueEvents[kQueueCount] = {};
    uint32_t mCompletions[kQueueCount] = {};
    uint32_t mDeviceErrors = 0;
};
