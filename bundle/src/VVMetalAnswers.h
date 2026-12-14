// 장치 응답을 바꿔 보는 조사용 기능 (WI-29.004b, 디버그 번들만, REQUIREMENT NFR-020 v3.3의 블랙박스 실험).
// root 소유 파일 /private/var/tmp/vvmetal-answers의 줄마다 "<선택자> <값> [<건너뛸 호출 수>]"을 읽어, 인자가 없고 정수(BOOL 포함)를
// 돌려주는 VVMetalDevice 메서드의 답을 실험 값으로 바꾼다. 특별한 줄: "family <MTLGPUFamily 값>"(supportsFamily:에 YES),
// "noheap 1"(newHeapWithDescriptor:가 nil), "ca <번호>"(CoreAnimation 옵션 켜기). 파일이 없으면 아무것도 바꾸지 않는다. release 번들에는 들어가지 않는다.
#ifndef VV_METAL_ANSWERS_H
#define VV_METAL_ANSWERS_H

#ifdef VV_DEBUG
void VVMetalAnswersInstall(void);
#endif

#endif
