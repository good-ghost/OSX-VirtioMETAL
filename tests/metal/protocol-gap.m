// protocol-gap: 프로토콜의 메서드 가운데 클래스(상위 포함)가 구현하지 않은 것을 이름과 타입 인코딩으로 출력한다
// (WI-11.002, NFR-020 v2.5 런타임 메타데이터). 공개 런타임 API만 쓰고 메서드 구현은 보지 않는다.
// 사용: protocol-gap [--load <번들 실행 파일>] <클래스> <프로토콜>...   예: protocol-gap _MTLDevice MTLDevice MTLDeviceSPI
// --load: 클래스를 찾기 전에 번들을 dlopen한다(우리 번들의 VVMetalDevice 확인용).
// 종료 코드: 0 = 출력함, 2 = 클래스·프로토콜 없음 또는 사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

static unsigned printGaps(Class cls, Protocol *protocol, BOOL required)
{
    unsigned count = 0, gaps = 0;
    struct objc_method_description *methods = protocol_copyMethodDescriptionList(protocol, required, YES, &count);
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (unsigned i = 0; i < count; i++) {
        if (!class_respondsToSelector(cls, methods[i].name)) {
            [lines addObject:[NSString stringWithFormat:@"%s %s %s  %s", protocol_getName(protocol),
                                                        required ? "required" : "optional",
                                                        sel_getName(methods[i].name), methods[i].types]];
            gaps++;
        }
    }
    free(methods);
    for (NSString *line in [lines sortedArrayUsingSelector:@selector(compare:)]) {
        printf("%s\n", line.UTF8String);
    }
    printf("%s %s: %u of %u not implemented\n", protocol_getName(protocol), required ? "required" : "optional", gaps, count);
    return gaps;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        (void)MTLCopyAllDevices;  // Metal.framework를 링크해 클래스와 프로토콜을 등록시킨다
        int first = 1;
        if (argc > 2 && strcmp(argv[1], "--load") == 0) {
            if (dlopen(argv[2], RTLD_NOW | RTLD_LOCAL) == NULL) {
                fprintf(stderr, "로드 실패: %s\n", dlerror());
                return 2;
            }
            first = 3;
        }
        if (argc < first + 2) {
            fprintf(stderr, "사용: protocol-gap [--load <번들 실행 파일>] <클래스> <프로토콜>...\n");
            return 2;
        }
        Class cls = objc_getClass(argv[first]);
        if (cls == Nil) {
            fprintf(stderr, "클래스 없음: %s\n", argv[first]);
            return 2;
        }
        for (int i = first + 1; i < argc; i++) {
            Protocol *protocol = objc_getProtocol(argv[i]);
            if (protocol == NULL) {
                fprintf(stderr, "프로토콜 없음: %s\n", argv[i]);
                return 2;
            }
            printGaps(cls, protocol, YES);
            printGaps(cls, protocol, NO);
        }
    }
    return 0;
}
