// mtlfuzzlib: 망가뜨린 metallib에서 라이브러리·파이프라인 생성이 오류로 끝나는지 본다 (WI-13.002, AC-17, REQ-101, NFR-019).
//
// 기준 metallib을 입력마다 무작위로 바꾸거나 잘라 newLibraryWithData:로 읽고, 나온 함수마다 파이프라인을 만든다
// (dispatch는 하지 않는다: 망가진 커널이 GPU를 오래 붙잡으면 T-15에 걸림). 실행은 자식 프로세스가 하고, 부모는 자식이
// 남기는 단계 표시로 끝난 방식을 센다. 자식이 죽으면 그 입력의 단계로 충돌 위치를 나눈다:
//   - library: Metal의 metallib 해석 중(Apple 코드, 우리가 고칠 수 없음)
//   - pipeline: 파이프라인 생성 중(번들·변환기, 변환기 안의 LLVM 비트코드 리더 포함, NFR-019 v2.9)
// 죽은 입력의 metallib과 그때 변환하던 함수의 비트코드를 저장 폴더에 남겨 따로 분석한다. 그 다음 입력부터 자식을 다시
// 띄운다. 자식이 kChildSilenceSeconds 동안 아무것도 남기지 않으면 멈춘 것으로 보고 끝낸다.
//
// --rehash: 바꾼 뒤 함수 해시를 모듈의 SHA-256으로 다시 맞춘다. 번들은 해시가 다른 metallib을 Metal에 넘기기 전에 거부하므로
// (WI-13.002b), 그대로는 망가진 비트코드가 파이프라인 단계(변환기 안의 LLVM)까지 가지 않는다. 이 모드로 해시 밖의 구조 검사와
// 그 뒤 경로를 시험한다.
//
// 사용: VVMETAL_ENABLE=1 mtlfuzzlib [--rehash] <metallib> <입력 수> [씨앗] [저장 폴더]
// 종료 코드: 0 = pipeline 단계 충돌·멈춤 없음, 1 = 있음(LLVM 안인지는 저장한 비트코드를 리눅스 변환기로 나눔, MA-45),
//           2 = 사용법 오류·장치 없음.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#include <CommonCrypto/CommonDigest.h>

extern char **environ;

static const char *const kDeviceName = "Virtio GPU";
static const uint32_t kDefaultSeed = 20261205;
// 자식이 이 시간 동안 아무 표시도 남기지 않으면 멈춘 것으로 본다. 정상 입력은 1초 안에 끝난다. macOS의 LLVM은 일부
// 망가진 비트코드에서 멈추지 않고 메모리를 초당 약 2 GB씩 늘리므로(WI-13.002) 짧게 둬 게스트 메모리를 지킨다.
static const int kChildSilenceSeconds = 8;
// 바꾸는 바이트 수의 상한과 바꾸기 방식(0 = 자르기, 그 밖 = 바이트 바꾸기).
static const uint32_t kMaxFlips = 16;
static const uint32_t kMutationModes = 4;
// 이보다 큰 함수 비트코드는 저장하지 않고 크기만 남긴다. 망가진 metallib에서 Metal이 원래 파일보다 훨씬 큰 bitcodeData
// (30 GB)를 준 일이 있다(WI-13.002). 기준 커널의 비트코드는 4 KiB 안팎이다.
static const NSUInteger kMaxSavedBitcode = 1u << 20;

// metallib 형식(METAL-ANALYSIS MA-25·MA-47): 함수 목록 오프셋·크기는 헤더 0x18·0x20, 모듈 목록 오프셋·크기는 0x48·0x50.
static const size_t kHeaderSize = 0x58;
static const size_t kFunctionListField = 0x18;
static const size_t kModuleListField = 0x48;

typedef struct {
    uint32_t state;
} Random;

static uint32_t nextRandom(Random *random)
{
    random->state = random->state * 1664525u + 1013904223u;
    return random->state >> 8;
}

static uint64_t read64(const uint8_t *p)
{
    uint64_t value;
    memcpy(&value, p, sizeof value);
    return value;
}

static uint32_t read32(const uint8_t *p)
{
    uint32_t value;
    memcpy(&value, p, sizeof value);
    return value;
}

static BOOL within(uint64_t offset, uint64_t size, uint64_t limit)
{
    return offset <= limit && size <= limit - offset;
}

// 함수마다 HASH를 그 함수 모듈의 SHA-256으로 다시 쓴다. 읽을 수 없는 항목은 그대로 둔다(번들의 구조 검사가 거를 몫).
static void rehashLibrary(NSMutableData *data)
{
    uint8_t *bytes = data.mutableBytes;
    const uint64_t length = data.length;
    if (length < kHeaderSize) {
        return;
    }
    const uint64_t listOffset = read64(bytes + kFunctionListField), listSize = read64(bytes + kFunctionListField + 8);
    const uint64_t modulesOffset = read64(bytes + kModuleListField), modulesSize = read64(bytes + kModuleListField + 8);
    if (listSize > length || !within(listOffset, listSize + 4, length) || !within(modulesOffset, modulesSize, length)) {
        return;
    }
    const uint64_t listEnd = listOffset + 4 + listSize;
    uint64_t at = listOffset + 4;
    for (uint32_t i = 0, count = read32(bytes + listOffset); i < count && within(at, 4, listEnd); i++) {
        const uint64_t entryEnd = at + read32(bytes + at);
        if (entryEnd <= at + 4 || entryEnd > listEnd) {
            return;
        }
        uint8_t *hash = NULL;
        uint64_t moduleSize = UINT64_MAX, moduleOffset = UINT64_MAX;
        for (uint64_t q = at + 4; q + 6 <= entryEnd && memcmp(bytes + q, "ENDT", 4) != 0;) {
            const uint16_t n = (uint16_t)(bytes[q + 4] | bytes[q + 5] << 8);
            if (q + 6 + n > entryEnd) {
                break;
            }
            if (memcmp(bytes + q, "HASH", 4) == 0 && n == CC_SHA256_DIGEST_LENGTH) {
                hash = bytes + q + 6;
            } else if (memcmp(bytes + q, "MDSZ", 4) == 0 && n == 8) {
                moduleSize = read64(bytes + q + 6);
            } else if (memcmp(bytes + q, "OFFT", 4) == 0 && n == 24) {
                moduleOffset = read64(bytes + q + 6 + 16);
            }
            q += 6 + n;
        }
        if (hash != NULL && within(moduleOffset, moduleSize, modulesSize) && moduleSize <= UINT32_MAX) {
            CC_SHA256(bytes + modulesOffset + moduleOffset, (CC_LONG)moduleSize, hash);
        }
        at = entryEnd;
    }
}

// 입력 index의 망가뜨린 metallib. 부모와 자식이 같은 씨앗으로 같은 입력을 만든다.
static NSData *mutatedLibrary(NSData *original, uint32_t seed, long index, BOOL rehash)
{
    Random rng = {seed ^ (uint32_t)(index * 2654435761u)};
    NSMutableData *data = [original mutableCopy];
    uint8_t *bytes = data.mutableBytes;
    const NSUInteger length = data.length;
    if (nextRandom(&rng) % kMutationModes == 0) {
        data.length = nextRandom(&rng) % length;
    } else {
        const uint32_t flips = 1 + nextRandom(&rng) % kMaxFlips;
        for (uint32_t f = 0; f < flips; f++) {
            const NSUInteger at = nextRandom(&rng) % length;
            bytes[at] = (nextRandom(&rng) % 2 == 0) ? (uint8_t)nextRandom(&rng) : (uint8_t)(bytes[at] ^ (1u << (nextRandom(&rng) % 8)));
        }
    }
    if (rehash) {
        rehashLibrary(data);
    }
    return data;
}

static id<MTLDevice> findDevice(void)
{
    for (id<MTLDevice> device in MTLCopyAllDevices()) {
        if (strcmp(device.name.UTF8String, kDeviceName) == 0) {
            return device;
        }
    }
    return nil;
}

// 함수 객체의 AIR(런타임 메타데이터로 확인한 선택자, NFR-020 v2.5, MA-36). 저장해 두었다가 충돌을 분석한다.
static NSData *functionBitcode(id function)
{
    const SEL selector = NSSelectorFromString(@"bitcodeData");
    if (![function respondsToSelector:selector]) {
        return nil;
    }
    id data = ((id (*)(id, SEL))objc_msgSend)(function, selector);
    return [data isKindOfClass:[NSData class]] ? data : nil;
}

static void mark(const char *format, ...) __attribute__((format(printf, 1, 2)));

static void mark(const char *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    vprintf(format, arguments);
    va_end(arguments);
    fflush(stdout);
}

#pragma mark - 자식

// 표시: "I <i>" 시작, "L <i> <0|1>" 라이브러리, "F <i> <이름>" 파이프라인 시작, "P <i> <0|1> <code>" 파이프라인 끝, "D <i>" 끝.
static int runChild(NSString *libraryPath, uint32_t seed, long start, long end, NSString *directory, BOOL rehash)
{
    @autoreleasepool {
        id<MTLDevice> device = findDevice();
        if (device == nil) {
            return 2;
        }
        NSData *original = [NSData dataWithContentsOfFile:libraryPath];
        if (original.length == 0) {
            return 2;
        }
        NSString *currentLibrary = [directory stringByAppendingPathComponent:@"current.metallib"];
        NSString *currentBitcode = [directory stringByAppendingPathComponent:@"current.bc"];
        for (long i = start; i < end; i++) {
            @autoreleasepool {
                NSData *input = mutatedLibrary(original, seed, i, rehash);
                [input writeToFile:currentLibrary atomically:NO];
                mark("I %ld\n", i);
                dispatch_data_t data = dispatch_data_create(input.bytes, input.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
                NSError *error = nil;
                id<MTLLibrary> library = [device newLibraryWithData:data error:&error];
                mark("L %ld %d\n", i, library != nil);
                for (NSString *name in library.functionNames) {
                    id<MTLFunction> function = [library newFunctionWithName:name];
                    if (function == nil) {
                        continue;
                    }
                    NSData *bitcode = functionBitcode(function);
                    if (bitcode.length <= kMaxSavedBitcode) {
                        [bitcode writeToFile:currentBitcode atomically:NO];
                    } else {
                        [[NSFileManager defaultManager] removeItemAtPath:currentBitcode error:NULL];
                    }
                    mark("F %ld %s %lu\n", i, name.UTF8String, (unsigned long)bitcode.length);
                    NSError *pipelineError = nil;
                    id<MTLComputePipelineState> pipeline = [device newComputePipelineStateWithFunction:function error:&pipelineError];
                    mark("P %ld %d %ld\n", i, pipeline != nil, (long)pipelineError.code);
                }
            }
            // 풀을 비운 뒤(파이프라인·라이브러리 해제가 끝난 뒤)에 끝을 알린다. 해제 중 충돌도 그 입력의 단계로 센다.
            mark("D %ld\n", i);
        }
        return 0;
    }
}

#pragma mark - 부모

typedef struct {
    long inputs;
    long libraryOk, libraryNil;
    long pipelineOk, pipelineFailed;
    long pipelineFailedByCode[8];  // MTLLibraryError 코드별(0~7)
    long libraryCrashes, pipelineCrashes, hangs;
} Totals;

static pid_t spawnChild(const char *self, NSString *libraryPath, uint32_t seed, long start, long end, NSString *directory, BOOL rehash,
                        int *readFd)
{
    int pipeFds[2];
    if (pipe(pipeFds) != 0) {
        return -1;
    }
    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_adddup2(&actions, pipeFds[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, pipeFds[0]);
    posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0);
    char seedText[16], startText[24], endText[24];
    snprintf(seedText, sizeof seedText, "%u", seed);
    snprintf(startText, sizeof startText, "%ld", start);
    snprintf(endText, sizeof endText, "%ld", end);
    char *const argv[] = {(char *)self, "--child", (char *)libraryPath.UTF8String, seedText, startText, endText,
                          (char *)directory.UTF8String, rehash ? "rehash" : "plain", NULL};
    pid_t pid = -1;
    const int spawned = posix_spawn(&pid, self, &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(pipeFds[1]);
    if (spawned != 0) {
        close(pipeFds[0]);
        return -1;
    }
    *readFd = pipeFds[0];
    return pid;
}

// 자식이 죽은 입력을 저장 폴더에 남긴다.
static void keepCrashInput(NSString *directory, long index, const char *stage)
{
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSString *extension in @[ @"metallib", @"bc" ]) {
        NSString *from = [directory stringByAppendingPathComponent:[@"current." stringByAppendingString:extension]];
        NSString *to = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"crash-%ld-%s.%@", index, stage, extension]];
        [files removeItemAtPath:to error:NULL];
        [files copyItemAtPath:from toPath:to error:NULL];
    }
}

static int runParent(const char *self, NSString *libraryPath, long count, uint32_t seed, NSString *directory, BOOL rehash)
{
    Totals totals = {0};
    NSDate *startTime = [NSDate date];
    long next = 0;
    while (next < count) {
        int readFd = -1;
        const pid_t pid = spawnChild(self, libraryPath, seed, next, count, directory, rehash, &readFd);
        if (pid < 0) {
            fprintf(stderr, "자식 프로세스를 띄우지 못했습니다\n");
            return 2;
        }
        FILE *stream = fdopen(readFd, "r");
        long current = -1;
        char stage = 0;  // 마지막 단계 표시: 'I' 'L' 'F' 'P' 'D'
        BOOL silent = NO;
        char line[512];
        for (;;) {
            struct pollfd waitFor = {.fd = readFd, .events = POLLIN};
            const int ready = poll(&waitFor, 1, kChildSilenceSeconds * 1000);
            if (ready == 0) {
                silent = YES;
                kill(pid, SIGKILL);
                break;
            }
            if (fgets(line, sizeof line, stream) == NULL) {
                break;
            }
            long index = -1;
            int ok = 0;
            long code = 0;
            switch (line[0]) {
            case 'I':
                sscanf(line + 2, "%ld", &current);
                totals.inputs++;
                break;
            case 'L':
                sscanf(line + 2, "%ld %d", &index, &ok);
                ok ? totals.libraryOk++ : totals.libraryNil++;
                break;
            case 'P':
                sscanf(line + 2, "%ld %d %ld", &index, &ok, &code);
                if (ok) {
                    totals.pipelineOk++;
                } else {
                    totals.pipelineFailed++;
                    totals.pipelineFailedByCode[code >= 0 && code < 8 ? code : 0]++;
                }
                break;
            default:
                break;
            }
            stage = line[0];
        }
        fclose(stream);
        int status = 0;
        waitpid(pid, &status, 0);
        const BOOL finished = WIFEXITED(status) && WEXITSTATUS(status) == 0 && stage == 'D' && current == count - 1;
        if (finished) {
            break;
        }
        if (WIFEXITED(status) && WEXITSTATUS(status) == 2) {
            fprintf(stderr, "자식이 장치나 metallib을 찾지 못했습니다\n");
            return 2;
        }
        if (current < 0) {
            fprintf(stderr, "자식이 첫 입력 전에 끝났습니다(status 0x%x)\n", status);
            return 2;
        }
        // 'I'·'L' 뒤에 죽으면 라이브러리 단계, 'F' 뒤면 파이프라인 단계. 'P'·'D' 뒤면 다음 일(다음 함수·입력) 전 단계다.
        const BOOL inPipeline = stage == 'F';
        const char *where = silent ? (inPipeline ? "pipeline-hang" : "library-hang") : inPipeline ? "pipeline" : "library";
        if (silent) {
            totals.hangs++;
        } else if (inPipeline) {
            totals.pipelineCrashes++;
        } else {
            totals.libraryCrashes++;
        }
        printf("  input %ld: child %s in %s stage (%s %d)\n", current, silent ? "stopped" : "died", where,
               WIFSIGNALED(status) ? "signal" : "exit", WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
        keepCrashInput(directory, current, where);
        next = current + 1;
    }
    const double seconds = -startTime.timeIntervalSinceNow;
    printf("inputs=%ld (seed %u%s) in %.1f s\n", totals.inputs, seed, rehash ? ", rehashed" : "", seconds);
    printf("library: created=%ld nil=%ld\n", totals.libraryOk, totals.libraryNil);
    printf("pipeline: created=%ld failed=%ld (unsupported=%ld internal=%ld compileFailure=%ld)\n", totals.pipelineOk,
           totals.pipelineFailed, totals.pipelineFailedByCode[MTLLibraryErrorUnsupported],
           totals.pipelineFailedByCode[MTLLibraryErrorInternal], totals.pipelineFailedByCode[MTLLibraryErrorCompileFailure]);
    printf("crashes: library stage (Metal)=%ld pipeline stage (bundle/converter)=%ld hangs=%ld\n", totals.libraryCrashes,
           totals.pipelineCrashes, totals.hangs);
    return totals.pipelineCrashes == 0 && totals.hangs == 0 ? 0 : 1;
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc == 8 && strcmp(argv[1], "--child") == 0) {
            return runChild(@(argv[2]), (uint32_t)strtoul(argv[3], NULL, 10), strtol(argv[4], NULL, 10), strtol(argv[5], NULL, 10),
                            @(argv[6]), strcmp(argv[7], "rehash") == 0);
        }
        const BOOL rehash = argc > 1 && strcmp(argv[1], "--rehash") == 0;
        if (rehash) {
            argv++;
            argc--;
        }
        if (argc < 3 || argc > 5) {
            fprintf(stderr, "사용: VVMETAL_ENABLE=1 mtlfuzzlib [--rehash] <metallib> <입력 수> [씨앗] [저장 폴더]\n");
            return 2;
        }
        const long count = strtol(argv[2], NULL, 10);
        const uint32_t seed = argc >= 4 ? (uint32_t)strtoul(argv[3], NULL, 10) : kDefaultSeed;
        NSString *directory = argc == 5 ? @(argv[4]) : [NSTemporaryDirectory() stringByAppendingPathComponent:@"mtlfuzzlib"];
        if (count < 1 || ![[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL]) {
            fprintf(stderr, "입력 수는 1 이상이고 저장 폴더를 만들 수 있어야 합니다\n");
            return 2;
        }
        char self[4096];
        uint32_t selfSize = sizeof self;
        if (_NSGetExecutablePath(self, &selfSize) != 0) {
            return 2;
        }
        printf("saving crash inputs in %s\n", directory.UTF8String);
        return runParent(self, @(argv[1]), count, seed, directory, rehash);
    }
}
