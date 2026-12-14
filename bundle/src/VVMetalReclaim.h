// 쉬는 매핑 메모리(임시 버퍼 풀, 버퍼 메모리 풀)를 언제 얼마나 놓을지 (WI-29.006, Q-33, METAL-ANALYSIS MA-132).
//
// 매핑한 메모리를 놓으면 장치가 약 100 ms 멈춘다(T-12). 화면 작업이 걸려 있을 때 놓으면 그 작업이 밀리므로,
//  - 창 몫에 막혔을 때는 필요한 크기가 들어갈 것을 골라 되도록 적은 수만 놓고(VVMetalReclaimIdle),
//  - 그 밖에는 명령 버퍼가 거의 없는 조용한 때에 하나씩 놓아 풀마다 낮은 선까지 줄인다(VVMetalReclaimWhenQuiet).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 풀마다 조용할 때 남기는 양(낮은 선). 이보다 많이 쉬게 되면 VVMetalReclaimWhenQuiet를 부른다.
extern const NSUInteger VVMetalQuietKeepStagingBytes;
extern const NSUInteger VVMetalQuietKeepPoolBytes;

// 쉬는 메모리를 적어도 wanted 바이트가 될 때까지 놓는다. 멈춤은 크기와 관계없이 놓는 횟수만큼 생기므로, wanted가 들어가는 가장
// 작은 것을 먼저 고르고 없으면 큰 것부터 놓는다. 놓은 바이트 수(0이면 놓을 것이 없음).
NSUInteger VVMetalReclaimIdle(NSUInteger wanted);

// 매핑할 메모리를 만들기 전에 부른다: 만들면 몫에서 Mesa 자리를 뺀 양을 넘을 때 쉬는 메모리를 먼저 놓는다. 놓을 것이 없으면
// 그대로 돌아온다(만들 수 있는지는 커널이 정한다). Mesa(Venus)는 명령 기록용 메모리를 같은 몫에서 얻고, 실패하면 명령을
// 기록하지 못해 WindowServer가 끝난 적이 있다(MA-132).
void VVMetalReclaimBeforeMapping(uint64_t bytes);
// 매핑한 메모리의 합을 센다(쉬는 것 포함).
void VVMetalMappedAdd(uint64_t bytes);
void VVMetalMappedRemove(uint64_t bytes);

// 풀에 메모리를 넣은 뒤 부른다. 낮은 선을 넘는 동안만 1초마다 살피고, 몇 번 이어서 조용할 때만 놓는다. 이미 예약돼 있으면 아무것도 하지 않는다.
void VVMetalReclaimWhenQuiet(void);

NS_ASSUME_NONNULL_END
