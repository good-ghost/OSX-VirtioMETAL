// 시험용 (WI-14.005에서 spike/ws-uc로 만들고 WI-23.002에서 feature/metal로 옮김, MU-14·19): WindowServer가 Metal 가속기
// 서비스(VVMetalAccelerator)에 여는 user client type 0·4를 열어 주고, 들어오는 호출(외부 메서드, 메모리 매핑, 알림 포트,
// 연결, 속성)을 모두 커널 로그에 남긴 뒤 실패로 돌려준다. boot-arg vvideo_metal_ucprobe에 kEnable 비트가 있을 때만 쓰고,
// 없으면 가속기 서비스는 지금처럼 type 0·4를 거절한다(PHASE-PLAN-23 §3: 실험 커널은 시험 전용).
//
// 블랙박스 실험(NFR-020 v3.3, WI-14.005b·23.002): boot-arg 값의 비트로 일부 호출에 성공으로 답해 다음 호출을 본다. 성공으로
// 답할 때 나머지 출력은 0으로 채운다. 응답 값은 모두 근거 없는 "실험 값"이다. WI-14.005b의 실험 3(잠금에 표면 주소를 줌)은
// WindowServer 충돌을 되풀이했고 뜻을 모르는 값을 정해야 해서 옮기지 않았다(PHASE-PLAN-23 §2·§3).
//
// 남기는 것: 여는 프로세스(pid, 이름), type, 선택자, scalar 입력 수와 앞 4개 값, struct 입력 크기와 앞 16바이트,
// 출력 크기. 입력 내용은 앞부분만 남긴다(호출 규약의 모양을 보려는 것이지 내용을 모으려는 것이 아니다).
#pragma once

#include <IOKit/IOUserClient.h>

// vvideo_metal_ucprobe 값의 비트
namespace vv::ucprobe {
inline constexpr uint32_t kEnable = 1u << 0;               // 기록용 user client를 연다
inline constexpr uint32_t kAnswerSurfaceSetIDMode = 1u << 1;  // type 0 선택자 7에 성공
inline constexpr uint32_t kAnswerType4Query = 1u << 2;        // type 4 선택자 0에 성공
inline constexpr uint32_t kAnswerSurfaceShape = 1u << 3;      // type 0 선택자 9(SetShape)·17(SetShapeBackingAndLength)에 성공
inline constexpr uint32_t kAnswerType4Rest = 1u << 6;         // type 4 선택자 4·7·8에 성공
// WI-33.001(관찰 실험, NFR-020): Apple 가속기 kext의 공개 Info.plist에 있는 IOAccelDisplayPipeCapabilities
// {DisplayPipeSupported, TransactionsSupported}를 가속기 서비스에 붙이고, WindowServer가 더 여는 user client를 기록한다.
inline constexpr uint32_t kPublishDisplayPipeCaps = 1u << 7;
inline constexpr uint32_t kProbeOtherTypes = 1u << 8;  // kEnable과 함께: 0·4 밖의 type도 기록용으로 연다(5와 Venus 연결 제외)
inline constexpr uint32_t kType4ValueShift = 4;               // type 4 선택자 0의 scalar 출력: 0 → 0, 1 → 1, 2 → 입력 그대로
inline constexpr uint32_t kType4ValueMask = 3u;
} // namespace vv::ucprobe

class VVAccelProbeUserClient : public IOUserClient {
    OSDeclareDefaultStructors(VVAccelProbeUserClient)

public:
    // 만들고 provider에 붙여 시작한다. 실패하면 nullptr. flags는 vv::ucprobe 비트.
    static VVAccelProbeUserClient *open(IOService *provider, task_t owningTask, void *securityID, UInt32 type,
                                        uint32_t flags);

    bool initWithTask(task_t owningTask, void *securityToken, UInt32 type, OSDictionary *properties) override;
    IOReturn externalMethod(uint32_t selector, IOExternalMethodArguments *arguments,
                            IOExternalMethodDispatch *dispatch = nullptr, OSObject *target = nullptr,
                            void *reference = nullptr) override;
    IOReturn clientMemoryForType(UInt32 type, IOOptionBits *options, IOMemoryDescriptor **memory) override;
    IOReturn registerNotificationPort(mach_port_t port, UInt32 type, io_user_reference_t refCon) override;
    IOReturn connectClient(IOUserClient *client) override;
    IOReturn setProperties(OSObject *properties) override;
    IOReturn clientClose() override;

private:
    IOReturn answer(uint32_t selector, IOExternalMethodArguments *arguments);
    // 같은 연결의 호출 기록이 넘치지 않게: 처음 kDetailedCalls번은 모두, 그 뒤는 kSampleEvery번마다 남긴다.
    bool shouldLog();

    UInt32 mType = 0;
    uint32_t mFlags = 0;
    int mPid = -1;
    char mProcess[32] = {};
    uint32_t mCalls = 0;
};
