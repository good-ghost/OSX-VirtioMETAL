// mtllibcheck: 번들의 metallib 사전 검사(bundle/src/VVMetalLibraryCheck.m)를 설치 없이 시험한다 (WI-13.002b, REQ-101).
//
// 사용:
//   mtllibcheck --self-test <기준 metallib>  기준 파일은 통과하고, 알려진 방식으로 망가뜨린 사본은 맞는 이유로 거부되는지
//   mtllibcheck <파일>... | -               파일마다 판정(-이면 표준 입력의 줄마다 경로). 정상 metallib이 거부되지 않는지 볼 때
// 종료 코드: 0 = 기대대로(자체 시험 통과, 또는 거부된 파일 없음), 1 = 아님, 2 = 사용법 오류.
#import <Foundation/Foundation.h>

#include <stdio.h>
#include <string.h>

#import "VVMetalLibraryCheck.h"

static const size_t kModuleListField = 0x48;
static const uint8_t kUnknownFunctionType = 0x35;  // MA-45의 Metal assert 입력과 같은 값

typedef void (^Corruption)(NSMutableData *data);

// 첫 함수 항목의 태그 값 위치(태그 이름 뒤 길이 2바이트 다음). 없으면 NSNotFound.
static NSUInteger tagValue(NSData *data, const char *tag)
{
    const NSRange found = [data rangeOfData:[NSData dataWithBytes:tag length:4] options:0 range:NSMakeRange(0, data.length)];
    return found.location == NSNotFound ? NSNotFound : found.location + 6;
}

static BOOL expectReason(NSData *data, NSString *name, NSString *expected)
{
    NSString *reason = VVMetalLibraryRejectionReason(data.bytes, data.length);
    const BOOL ok = expected == nil ? reason == nil : [reason containsString:expected];
    printf("%s %s: %s\n", ok ? "ok  " : "FAIL", name.UTF8String, reason == nil ? "accepted" : reason.UTF8String);
    return ok;
}

static int selfTest(NSString *path)
{
    NSData *original = [NSData dataWithContentsOfFile:path];
    if (original.length == 0) {
        fprintf(stderr, "기준 metallib을 읽지 못했습니다: %s\n", path.UTF8String);
        return 2;
    }
    uint64_t modules = 0;
    memcpy(&modules, (const uint8_t *)original.bytes + kModuleListField, sizeof modules);
    NSDictionary<NSString *, NSArray *> *cases = @{
        @"unknown function type value" : @[ @"function type", ^(NSMutableData *d) {
            ((uint8_t *)d.mutableBytes)[tagValue(d, "TYPE")] = kUnknownFunctionType;
        } ],
        @"function type tag renamed" : @[ @"function type", ^(NSMutableData *d) {
            ((uint8_t *)d.mutableBytes)[tagValue(d, "TYPE") - 3] = 'b';
        } ],
        @"truncated by one byte" : @[ @"file size", ^(NSMutableData *d) {
            d.length -= 1;
        } ],
        @"module byte changed" : @[ @"hash", ^(NSMutableData *d) {
            ((uint8_t *)d.mutableBytes)[modules + 0x100] ^= 1;
        } ],
        @"module size past the list" : @[ @"module outside", ^(NSMutableData *d) {
            const uint64_t huge = UINT64_MAX - 8;
            memcpy((uint8_t *)d.mutableBytes + tagValue(d, "MDSZ"), &huge, sizeof huge);
        } ],
        @"function count too large" : @[ @"function list", ^(NSMutableData *d) {
            uint64_t list = 0;
            memcpy(&list, (const uint8_t *)d.bytes + 0x18, sizeof list);
            const uint32_t count = UINT32_MAX;
            memcpy((uint8_t *)d.mutableBytes + list, &count, sizeof count);
        } ],
        @"wrapper magic changed" : @[ @"bitcode wrapper", ^(NSMutableData *d) {
            ((uint8_t *)d.mutableBytes)[modules] ^= 0xff;
        } ],
        @"section past the file" : @[ @"outside the file", ^(NSMutableData *d) {
            const uint64_t past = d.length;
            memcpy((uint8_t *)d.mutableBytes + kModuleListField, &past, sizeof past);
        } ],
    };
    int failures = expectReason(original, @"reference", nil) ? 0 : 1;
    for (NSString *name in [cases.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSMutableData *copy = [original mutableCopy];
        ((Corruption)cases[name][1])(copy);
        failures += expectReason(copy, name, cases[name][0]) ? 0 : 1;
    }
    // MTLB가 아닌 형식은 검사하지 않는다(Metal에 맡김).
    failures += expectReason([NSData dataWithBytes:"\xca\xfe\xba\xbe\0\0\0\x0c" length:8], @"other format", nil) ? 0 : 1;
    printf("self-test failures=%d\n", failures);
    return failures == 0 ? 0 : 1;
}

static BOOL checkFile(NSString *path, long *rejected)
{
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    if (data == nil) {
        printf("skip %s (not readable)\n", path.UTF8String);
        return NO;
    }
    NSString *reason = VVMetalLibraryRejectionReason(data.bytes, data.length);
    if (reason != nil) {
        printf("REJECT %s: %s\n", path.UTF8String, reason.UTF8String);
        (*rejected)++;
    }
    return YES;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc == 3 && strcmp(argv[1], "--self-test") == 0) {
            return selfTest(@(argv[2]));
        }
        if (argc < 2) {
            fprintf(stderr, "사용: mtllibcheck --self-test <기준 metallib> | mtllibcheck <파일>... | -\n");
            return 2;
        }
        long files = 0, rejected = 0;
        if (argc == 2 && strcmp(argv[1], "-") == 0) {
            char line[4096];
            while (fgets(line, sizeof line, stdin) != NULL) {
                line[strcspn(line, "\n")] = 0;
                files += checkFile(@(line), &rejected) ? 1 : 0;
            }
        } else {
            for (int i = 1; i < argc; i++) {
                files += checkFile(@(argv[i]), &rejected) ? 1 : 0;
            }
        }
        printf("files=%ld rejected=%ld\n", files, rejected);
        return rejected == 0 ? 0 : 1;
    }
}
