// srclib: 우리 Metal 장치에서 라이브러리 생성 경로를 관찰한다 (WI-11.002b, MU-09, REQ-098).
// newLibraryWithSource:options:error:(소스)와 newLibraryWithURL:error:(metallib)를 부르고, 돌려받은 객체의 클래스,
// 오류, 함수 이름과 함수 객체의 클래스, 함수의 비트코드 형식을 출력한다. 비트코드 조회에만 런타임 메타데이터로 확인한
// 비공개 선택자를 쓴다(NFR-020 v2.5).
// 사용: VVMETAL_ENABLE=1 srclib <.metal 파일> [<.metallib 파일>]
//   SRCLIB_DUMP_DIR=<폴더>: 함수마다 비트코드를 <폴더>/<함수>.<source|metallib>.bc로 쓴다(변환기 fixture용, WI-12.002).
// 종료 코드: 0 = 실행됨(라이브러리 생성 성공 여부와 무관), 2 = 사용법 오류·장치 없음.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#include <stdio.h>
#include <stdlib.h>

static const char *const kDeviceName = "Virtio GPU";

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

// 함수 객체의 비트코드를 런타임 메타데이터로 확인한 선택자(-bitcodeData, -bitcodeType, NFR-020 v2.5)로 받아
// 크기와 앞 8바이트를 출력한다. 드라이버(우리 번들)가 파이프라인을 만들 때 받을 수 있는 형식인지 보기 위해서다.
static NSData *functionBitcode(id function)
{
    SEL bitcodeSelector = NSSelectorFromString(@"bitcodeData");
    if (![function respondsToSelector:bitcodeSelector]) {
        printf("    bitcodeData: 선택자 없음\n");
        return nil;
    }
    id data = ((id (*)(id, SEL))objc_msgSend)(function, bitcodeSelector);
    SEL typeSelector = NSSelectorFromString(@"bitcodeType");
    const unsigned type =
        [function respondsToSelector:typeSelector] ? ((unsigned char (*)(id, SEL))objc_msgSend)(function, typeSelector) : 0xff;
    if (![data isKindOfClass:[NSData class]]) {
        printf("    bitcodeData: class=%s (NSData 아님) bitcodeType=%u\n",
               data != nil ? NSStringFromClass([data class]).UTF8String : "nil", type);
        return nil;
    }
    NSData *bytes = data;
    const uint8_t *p = bytes.bytes;
    printf("    bitcodeData: class=%s length=%lu bitcodeType=%u head=", NSStringFromClass([data class]).UTF8String,
           (unsigned long)bytes.length, type);
    for (NSUInteger i = 0; i < MIN(bytes.length, (NSUInteger)8); i++) {
        printf("%02x", p[i]);
    }
    printf("\n");
    return bytes;
}

// 덤프 폴더가 있으면 함수 비트코드를 파일로 쓴다.
static void dumpBitcode(NSData *bitcode, NSString *functionName, const char *label)
{
    const char *directory = getenv("SRCLIB_DUMP_DIR");
    if (directory == NULL || bitcode == nil) {
        return;
    }
    NSString *path = [NSString stringWithFormat:@"%s/%@.%s.bc", directory, functionName, label];
    if (![bitcode writeToFile:path atomically:YES]) {
        printf("    dump failed: %s\n", path.UTF8String);
    } else {
        printf("    dumped %s.%s.bc (%lu bytes)\n", functionName.UTF8String, label, (unsigned long)bitcode.length);
    }
}

static NSData *report(const char *label, id<MTLLibrary> library, NSError *error, NSTimeInterval seconds)
{
    NSData *firstBitcode = nil;
    printf("%s: library=%s seconds=%.3f\n", label, library != nil ? NSStringFromClass([(id)library class]).UTF8String : "nil",
           seconds);
    if (error != nil) {
        printf("  error domain=%s code=%ld\n  %s\n", error.domain.UTF8String, (long)error.code,
               error.localizedDescription.UTF8String);
    }
    for (NSString *name in library.functionNames) {
        id<MTLFunction> function = [library newFunctionWithName:name];
        printf("  function %s class=%s type=%lu\n", name.UTF8String,
               function != nil ? NSStringFromClass([(id)function class]).UTF8String : "nil",
               (unsigned long)function.functionType);
        NSData *bitcode = function != nil ? functionBitcode(function) : nil;
        dumpBitcode(bitcode, name, label);
        if (firstBitcode == nil) {
            firstBitcode = bitcode;
        }
    }
    return firstBitcode;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 2 || argc > 3) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 srclib <.metal 파일> [<.metallib 파일>]\n");
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "%s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        NSError *error = nil;
        NSString *source = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:&error];
        if (source == nil) {
            fprintf(stderr, "소스를 읽지 못했습니다: %s\n", error.localizedDescription.UTF8String);
            return 2;
        }
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
        NSData *sourceBitcode = report("source", library, error, NSProcessInfo.processInfo.systemUptime - start);

        if (argc == 3) {
            error = nil;
            start = NSProcessInfo.processInfo.systemUptime;
            library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[2])] error:&error];
            NSData *metallibBitcode = report("metallib", library, error, NSProcessInfo.processInfo.systemUptime - start);
            // 같은 소스에서 나온 비트코드인지(컴파일 옵션 차이는 있을 수 있음) 크기와 내용으로 비교한다.
            printf("compare: source=%lu metallib=%lu identical=%d\n", (unsigned long)sourceBitcode.length,
                   (unsigned long)metallibBitcode.length, [sourceBitcode isEqualToData:metallibBitcode]);
        }
    }
    return 0;
}
