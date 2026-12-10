// mtlfuncdump: metallib의 함수마다 AIR 비트코드를 꺼낸다 (WI-26.006, 셰이더 기능 조사).
//
// 번들이 파이프라인을 만들 때 쓰는 것과 같은 경로(Metal이 읽은 함수 객체의 비트코드)로 꺼내, 리눅스 변환기
// (converter/run-dumps.sh, tools/air-convert.cpp)가 읽는 형식으로 남긴다: <출력 폴더>/<번호>-<함수>.bc와 같은 이름의 .txt
// ("function <이름>" 줄과 단계). 시스템 셰이더(QuartzCore, SkyLight 등)는 Apple 것이라 출력은 분석에만 쓰고 저장소에 넣지 않는다.
//
// 사용: VVMETAL_ENABLE=1 mtlfuncdump <file.metallib> <출력 폴더>
// 종료 코드: 0 = 모든 함수를 남김, 1 = 일부를 남기지 못함, 2 = 장치 없음·사용법 오류.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/message.h>

#include <stdio.h>
#include <string.h>

static const char *const kDeviceName = "Virtio GPU";
static NSString *const kBitcodeSelectorName = @"bitcodeData";  // 번들과 같은 비공개 접근자(VVMetalRenderPipeline.m)

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

static NSData *functionBitcode(id<MTLFunction> function)
{
    const SEL selector = NSSelectorFromString(kBitcodeSelectorName);
    if (![(id)function respondsToSelector:selector]) {
        return nil;
    }
    id data = ((id (*)(id, SEL))objc_msgSend)((id)function, selector);
    return [data isKindOfClass:[NSData class]] ? data : nil;
}

static const char *stageName(MTLFunctionType type)
{
    switch (type) {
    case MTLFunctionTypeVertex:
        return "vertex";
    case MTLFunctionTypeFragment:
        return "fragment";
    case MTLFunctionTypeKernel:
        return "kernel";
    default:
        return "other";
    }
}

// 파일 이름에 쓸 수 있게 영숫자·밑줄 밖의 글자를 '_'로 바꾼다.
static NSString *safeName(NSString *name)
{
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < name.length && result.length < 80; i++) {
        const unichar c = [name characterAtIndex:i];
        const BOOL plain = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
        const unichar kept = plain ? c : (unichar)'_';
        [result appendString:[NSString stringWithCharacters:&kept length:1]];
    }
    return result;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc != 3) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlfuncdump <file.metallib> <출력 폴더>\n");
            return 2;
        }
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            fprintf(stderr, "mtlfuncdump: %s 장치가 없습니다(VVMETAL_ENABLE=1, 번들 설치 확인)\n", kDeviceName);
            return 2;
        }
        NSError *error = nil;
        id<MTLLibrary> library = [device newLibraryWithURL:[NSURL fileURLWithPath:@(argv[1])] error:&error];
        if (library == nil) {
            fprintf(stderr, "mtlfuncdump: 라이브러리를 읽지 못했습니다: %s\n", error.localizedDescription.UTF8String);
            return 2;
        }
        NSString *outDir = @(argv[2]);
        if (![NSFileManager.defaultManager createDirectoryAtPath:outDir withIntermediateDirectories:YES attributes:nil error:&error]) {
            fprintf(stderr, "mtlfuncdump: 출력 폴더를 만들지 못했습니다: %s\n", error.localizedDescription.UTF8String);
            return 2;
        }
        NSArray<NSString *> *names = [library.functionNames sortedArrayUsingSelector:@selector(compare:)];
        long written = 0, missing = 0;
        for (NSUInteger i = 0; i < names.count; i++) {
            @autoreleasepool {
                id<MTLFunction> function = [library newFunctionWithName:names[i]];
                NSData *bitcode = function != nil ? functionBitcode(function) : nil;
                if (bitcode.length == 0) {
                    fprintf(stderr, "skip %s: no bitcode\n", names[i].UTF8String);
                    missing++;
                    continue;
                }
                NSString *base = [NSString stringWithFormat:@"%04lu-%@", (unsigned long)i, safeName(names[i])];
                NSString *summary = [NSString stringWithFormat:@"function %@\nstage %s\nbytes %lu\n", names[i],
                                                               stageName(function.functionType), (unsigned long)bitcode.length];
                const BOOL ok = [bitcode writeToFile:[outDir stringByAppendingPathComponent:[base stringByAppendingPathExtension:@"bc"]]
                                          atomically:NO] &&
                                [[summary dataUsingEncoding:NSUTF8StringEncoding]
                                    writeToFile:[outDir stringByAppendingPathComponent:[base stringByAppendingPathExtension:@"txt"]]
                                     atomically:NO];
                written += ok;
                missing += !ok;
            }
        }
        printf("functions=%lu written=%ld missing=%ld\n", (unsigned long)names.count, written, missing);
        return missing == 0 ? 0 : 1;
    }
}
