// mtlselfind: 선택자를 구현한 클래스와 선언한 프로토콜을 런타임 메타데이터로 찾아 형식을 적어 낸다 (WI-29.002, NFR-020).
// macOS 26 WindowServer가 우리 객체에 부르는 새 선택자(예: setResponsibleProcess:)의 인자·반환 형식을 확인할 때 쓴다.
// Metal·QuartzCore·IOSurface를 불러 둔 뒤 모든 클래스와 프로토콜을 본다. 공개 Objective-C 런타임 API만 쓴다(mtlifacedump와 같음).
// 사용: mtlselfind <선택자>...   (빌드: tests/metal/build-tools.sh, 배포 대상 13.0)
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

#include <stdio.h>
#include <stdlib.h>

static void findInClasses(SEL selector)
{
    unsigned int count = 0;
    Class *classes = objc_copyClassList(&count);
    for (unsigned int i = 0; i < count; i++) {
        // 상위 클래스에서 물려받은 것은 빼고, 그 클래스가 직접 가진 메서드만 적는다.
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(classes[i], &methodCount);
        for (unsigned int m = 0; m < methodCount; m++) {
            if (method_getName(methods[m]) == selector) {
                printf("class %s instance %s\n", class_getName(classes[i]), method_getTypeEncoding(methods[m]) ?: "?");
            }
        }
        free(methods);
        methods = class_copyMethodList(object_getClass(classes[i]), &methodCount);
        for (unsigned int m = 0; m < methodCount; m++) {
            if (method_getName(methods[m]) == selector) {
                printf("class %s class-method %s\n", class_getName(classes[i]), method_getTypeEncoding(methods[m]) ?: "?");
            }
        }
        free(methods);
    }
    free(classes);
}

static void findInProtocols(SEL selector)
{
    unsigned int count = 0;
    Protocol *__unsafe_unretained *protocols = objc_copyProtocolList(&count);
    const BOOL flags[][2] = {{YES, YES}, {NO, YES}, {YES, NO}, {NO, NO}};
    for (unsigned int i = 0; i < count; i++) {
        for (size_t f = 0; f < sizeof flags / sizeof flags[0]; f++) {
            struct objc_method_description d = protocol_getMethodDescription(protocols[i], selector, flags[f][0], flags[f][1]);
            if (d.name != NULL) {
                printf("protocol %s %s %s %s\n", protocol_getName(protocols[i]), flags[f][0] ? "required" : "optional",
                       flags[f][1] ? "instance" : "class", d.types ?: "?");
            }
        }
    }
    free(protocols);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "사용: mtlselfind <선택자>...\n");
            return 2;
        }
        // 클래스·프로토콜이 등록되도록 프레임워크를 쓴다(장치는 없어도 됨).
        (void)MTLCopyAllDevices();
        (void)[CALayer layer];
        for (int i = 1; i < argc; i++) {
            SEL selector = sel_registerName(argv[i]);
            printf("== %s\n", argv[i]);
            findInClasses(selector);
            findInProtocols(selector);
        }
    }
    return 0;
}
