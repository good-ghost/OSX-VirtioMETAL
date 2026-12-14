// mtlifacedump: 번들이 기대는 Metal 비공개·공개 인터페이스를 런타임 메타데이터로 적어 낸다 (WI-27.009, REQ-127, NFR-020).
// macOS 빌드마다 실행해 결과를 비교한다(diff). 장치나 번들 없이 Metal.framework만 불러 읽으므로 어느 VM에서나 돌고,
// macOS 13부터 실행되게 빌드한다. 공개 Objective-C 런타임 API만 쓴다(NFR-020 v2.5, tests/metal/probe/objcmeta.m과 같은 방법).
// 출력: 빌드 정보, 클래스마다 상위 클래스·ivar(이름, 타입 인코딩, 오프셋)·인스턴스 메서드(선택자, 타입), 프로토콜마다
// 필수·선택 인스턴스 메서드. 줄은 정렬해 비교하기 쉽게 한다.
// 빌드: tests/metal/build-tools.sh(배포 대상 13.0). 사용: mtlifacedump > <빌드>.txt, 비교: tests/metal/iface-compare.py
// 컴파일러가 없는 VM에서는 개발 VM에서 빌드한 실행 파일을 복사해 돌린다.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>

#include <stdlib.h>
#include <sys/sysctl.h>

// 번들이 상속하거나 부르는 클래스(VVMetalDevice : _MTLDevice, 함수 객체의 bitcodeData(_MTLFunction에 있고 _MTLFunctionInternal이
// 물려받음), MA-11·30·31·36)와
// 그 주변(라이브러리·함수·큐)
static const char *const kClasses[] = {"_MTLDevice", "_MTLFunction", "_MTLFunctionInternal", "_MTLLibrary",
                                       "_MTLCommandQueue", "_MTLCommandBuffer", "MTLCompileOptions", "MTLTextureDescriptor"};
// 번들의 객체가 따르는 프로토콜(장치는 MTLDevice·MTLDeviceSPI를 붙임, MA-21)
static const char *const kProtocols[] = {"MTLDevice",
                                         "MTLDeviceSPI",
                                         "MTLCommandQueue",
                                         "MTLCommandBuffer",
                                         "MTLCommandEncoder",
                                         "MTLComputeCommandEncoder",
                                         "MTLRenderCommandEncoder",
                                         "MTLBlitCommandEncoder",
                                         "MTLResource",
                                         "MTLBuffer",
                                         "MTLTexture",
                                         "MTLSamplerState",
                                         "MTLComputePipelineState",
                                         "MTLRenderPipelineState",
                                         "MTLDepthStencilState",
                                         "MTLLibrary",
                                         "MTLFunction",
                                         "MTLEvent",
                                         "MTLSharedEvent",
                                         // WI-29.004: 힙(26 WindowServer·MPS)
                                         "MTLHeap",
                                         "MTLHeapSPI"};

static NSString *sysctlString(const char *name)
{
    char buffer[256] = "";
    size_t length = sizeof buffer;
    return sysctlbyname(name, buffer, &length, NULL, 0) == 0 ? @(buffer) : @"?";
}

static void printSorted(NSMutableArray<NSString *> *lines)
{
    [lines sortUsingSelector:@selector(compare:)];
    for (NSString *line in lines) {
        printf("%s\n", line.UTF8String);
    }
}

static void dumpClass(const char *name)
{
    Class cls = objc_getClass(name);
    if (cls == Nil) {
        printf("class %s: missing\n", name);
        return;
    }
    Class superclass = class_getSuperclass(cls);
    printf("class %s: superclass=%s instanceSize=%zu\n", name, superclass != Nil ? class_getName(superclass) : "(none)",
           class_getInstanceSize(cls));
    unsigned count = 0;
    Ivar *ivars = class_copyIvarList(cls, &count);
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (unsigned i = 0; i < count; i++) {
        const char *type = ivar_getTypeEncoding(ivars[i]);
        NSUInteger size = 0;
        NSUInteger alignment = 0;
        if (type != NULL && type[0] != '\0') {
            @try {
                NSGetSizeAndAlignment(type, &size, &alignment);
            } @catch (NSException *exception) {
                size = 0;  // 비트 필드 등 크기를 셀 수 없는 인코딩
            }
        }
        [lines addObject:[NSString stringWithFormat:@"  ivar %s offset=%td size=%lu type=%s", ivar_getName(ivars[i]),
                                                    ivar_getOffset(ivars[i]), (unsigned long)size, type != NULL ? type : "?"]];
    }
    free(ivars);
    printSorted(lines);
    lines = [NSMutableArray array];
    Method *methods = class_copyMethodList(cls, &count);
    for (unsigned i = 0; i < count; i++) {
        const char *types = method_getTypeEncoding(methods[i]);
        [lines addObject:[NSString stringWithFormat:@"  method %s %s", sel_getName(method_getName(methods[i])), types != NULL ? types : "?"]];
    }
    free(methods);
    printSorted(lines);
}

static void dumpProtocol(const char *name)
{
    Protocol *protocol = objc_getProtocol(name);
    if (protocol == NULL) {
        printf("protocol %s: missing\n", name);
        return;
    }
    printf("protocol %s:\n", name);
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (int required = 1; required >= 0; required--) {
        unsigned count = 0;
        struct objc_method_description *methods = protocol_copyMethodDescriptionList(protocol, required, YES, &count);
        for (unsigned i = 0; i < count; i++) {
            [lines addObject:[NSString stringWithFormat:@"  %s %s %s", required ? "required" : "optional", sel_getName(methods[i].name),
                                                        methods[i].types != NULL ? methods[i].types : "?"]];
        }
        free(methods);
    }
    printSorted(lines);
}

int main(void)
{
    @autoreleasepool {
        // Metal.framework를 불러 클래스·프로토콜을 등록시킨다(장치는 만들지 않음)
        (void)[MTLCompileOptions class];
        printf("build %s %s %s\n", sysctlString("kern.osproductversion").UTF8String, sysctlString("kern.osversion").UTF8String,
               sysctlString("hw.machine").UTF8String);
        for (size_t i = 0; i < sizeof kClasses / sizeof kClasses[0]; i++) {
            dumpClass(kClasses[i]);
        }
        for (size_t i = 0; i < sizeof kProtocols / sizeof kProtocols[0]; i++) {
            dumpProtocol(kProtocols[i]);
        }
        return 0;
    }
}
