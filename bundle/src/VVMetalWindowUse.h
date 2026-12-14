// 커널의 호스트 창 몫(컨텍스트마다 128 MiB, MA-94)을 번들의 어떤 메모리가 차지하는지 종류별로 센다 (WI-29.005, REQ-131).
//
// 성능 측정(VVMetalMeasuring)이 켜져 있을 때만 센다. 꺼져 있으면 모든 함수가 바로 돌아온다.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSUInteger, VVMetalWindowKind) {
    VVMetalWindowShared,         // 앱의 Shared 버퍼
    VVMetalWindowManaged,        // 앱의 Managed 버퍼
    VVMetalWindowNoCopy,         // newBufferWithBytesNoCopy 흉내의 복사본
    VVMetalWindowStagingLeased,  // 빌려준 임시 버퍼(GPU 완료까지)
    VVMetalWindowStagingIdle,    // 임시 버퍼 풀에서 쉬는 버퍼
    VVMetalWindowUpload,         // 업로드 풀의 조각(쓰는 중·쉬는 중)
    VVMetalWindowPoolIdle,       // 버퍼 메모리 풀에서 쉬는 메모리
    VVMetalWindowKindCount,
};

// key는 매핑한 메모리를 쥔 객체의 주소다. 객체를 붙잡지 않는다.
void VVMetalWindowUseAdd(const void *key, VVMetalWindowKind kind, uint64_t bytes);
// 등록되지 않은 key면 아무것도 하지 않는다.
void VVMetalWindowUseSetKind(const void *key, VVMetalWindowKind kind);
void VVMetalWindowUseRemove(const void *key);

// 지금의 종류별 개수·바이트와 큰 덩어리(1 MiB 이상) 크기별 개수, 커널이 마지막으로 공개한 창 사용량을 로그(category
// "window")에 남긴다. wanted는 만들려던 크기(없으면 0).
void VVMetalWindowUseLog(const char *reason, uint64_t wanted);

NS_ASSUME_NONNULL_END
