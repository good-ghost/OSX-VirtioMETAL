// 변환 실패 진단 (WI-16.001).
#import "VVMetalFailureDump.h"

#import <os/log.h>

#import "VVMetalPolicy.h"

#ifdef VV_DEBUG

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

// 번들 로그와 같은 subsystem의 별도 category. 수집 스크립트(scripts/metal-failed.sh)가 이 이름으로 거른다.
static const char *const kDumpLogSubsystem = "local.virtiovga.VirtioMetal";
static const char *const kDumpLogCategory = "dump";
static const char *const kEnableEnvironmentName = "VVMETAL_DUMP_FAILED";
static const char *const kDirectoryEnvironmentName = "VVMETAL_DUMP_DIR";
// 시험용: 1이면 파일을 쓰지 않고 로그 조각만 남긴다(샌드박스에서 파일을 못 쓰는 경우의 경로 확인).
static const char *const kLogOnlyEnvironmentName = "VVMETAL_DUMP_LOG_ONLY";
static NSString *const kSharedDirectory = @"/private/tmp/vvmetal-failed";
static NSString *const kTemporarySubdirectory = @"vvmetal-failed";
// os_log 한 줄에 넣는 base64 글자 수. 긴 메시지는 잘릴 수 있어 1 KB보다 충분히 작게 둔다.
static const NSUInteger kLogChunkCharacters = 600;
// 한 프로세스가 os_log로 남기는 비트코드 총량 상한. 로그 폭주로 logd가 프로세스 기록을 막는 것을 피한다.
static const NSUInteger kLogBudgetBytes = 4u << 20;

static os_log_t dumpLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(kDumpLogSubsystem, kDumpLogCategory);
    });
    return log;
}

static BOOL dumpRequested(void)
{
    const char *value = getenv(kEnableEnvironmentName);
    return (value != NULL && strcmp(value, "1") == 0) || VVMetalAllowedAsWindowServer();
}

// 같은 비트코드를 다시 남기지 않기 위한 내용 식별자(FNV-1a 64). 보안 용도가 아니다.
static uint64_t contentHash(NSData *data)
{
    uint64_t hash = 0xcbf29ce484222325ull;
    const uint8_t *bytes = data.bytes;
    for (NSUInteger i = 0; i < data.length; i++) {
        hash = (hash ^ bytes[i]) * 0x100000001b3ull;
    }
    return hash;
}

// 파일 이름에 쓸 수 있게 함수 이름의 영숫자·밑줄 밖의 글자를 '_'로 바꾸고 길이를 줄인다.
static NSString *safeName(NSString *name)
{
    static const NSUInteger kMaxLength = 80;
    NSMutableString *result = [NSMutableString string];
    for (NSUInteger i = 0; i < name.length && result.length < kMaxLength; i++) {
        const unichar c = [name characterAtIndex:i];
        const BOOL plain = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_';
        const unichar kept = plain ? c : (unichar)'_';
        [result appendString:[NSString stringWithCharacters:&kept length:1]];
    }
    return result.length > 0 ? result : @"unnamed";
}

static NSArray<NSString *> *candidateDirectories(void)
{
    NSMutableArray<NSString *> *directories = [NSMutableArray array];
    const char *configured = getenv(kDirectoryEnvironmentName);
    if (configured != NULL && configured[0] != '\0') {
        [directories addObject:@(configured)];
    }
    [directories addObject:kSharedDirectory];
    [directories addObject:[NSTemporaryDirectory() stringByAppendingPathComponent:kTemporarySubdirectory]];
    return directories;
}

// 파일 하나를 만들어 쓴다. 이미 있으면 덮어쓰지 않는다(O_EXCL). 실패하면 errno를 돌려준다.
static int writeNewFile(NSString *path, NSData *data)
{
    const int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
    if (fd < 0) {
        return errno;
    }
    const uint8_t *bytes = data.bytes;
    NSUInteger written = 0;
    int error = 0;
    while (written < data.length) {
        const ssize_t n = write(fd, bytes + written, data.length - written);
        if (n < 0) {
            if (errno == EINTR) {
                continue;
            }
            error = errno;
            break;
        }
        written += (NSUInteger)n;
    }
    if (close(fd) != 0 && error == 0) {
        error = errno;
    }
    return error;
}

// 쓸 수 있는 첫 폴더에 비트코드(.bc)와 설명(.txt)을 남긴다. 남긴 비트코드 경로, 모두 실패하면 nil.
static NSString *_Nullable writeToFirstDirectory(NSString *base, NSData *bitcode, NSData *summary)
{
    for (NSString *directory in candidateDirectories()) {
        // 공용 폴더는 다른 사용자(WindowServer는 _windowserver)도 쓰므로 모두 쓸 수 있게 만든다. 이미 있으면 그대로 둔다.
        if (mkdir(directory.fileSystemRepresentation, 01777) == 0) {
            // mkdir은 umask를 적용하므로 만든 경우에만 권한을 다시 준다.
            chmod(directory.fileSystemRepresentation, 01777);
        } else if (errno != EEXIST) {
            os_log(dumpLog(), "dump directory %{public}@ not usable: %{public}s", directory, strerror(errno));
            continue;
        }
        NSString *bitcodePath = [directory stringByAppendingPathComponent:[base stringByAppendingPathExtension:@"bc"]];
        const int error = writeNewFile(bitcodePath, bitcode);
        if (error != 0) {
            os_log(dumpLog(), "dump directory %{public}@ not writable: %{public}s", directory, strerror(error));
            continue;
        }
        NSString *summaryPath = [directory stringByAppendingPathComponent:[base stringByAppendingPathExtension:@"txt"]];
        const int summaryError = writeNewFile(summaryPath, summary);
        if (summaryError != 0) {
            // 비트코드는 남았고 이유는 아래 로그 한 줄에도 있으므로 계속한다.
            os_log(dumpLog(), "dump summary %{public}@ not written: %{public}s", summaryPath, strerror(summaryError));
        }
        return bitcodePath;
    }
    return nil;
}

// 파일로 남기지 못했을 때: base64를 나눠 로그에 남긴다. 줄 형식은 scripts/metal-failed.sh가 읽는다.
static void logChunks(NSString *base, NSData *bitcode)
{
    static NSUInteger usedBytes = 0;
    if (usedBytes + bitcode.length > kLogBudgetBytes) {
        os_log_error(dumpLog(), "dump %{public}@ skipped: log budget of %lu bytes used", base, (unsigned long)kLogBudgetBytes);
        return;
    }
    usedBytes += bitcode.length;
    NSString *encoded = [bitcode base64EncodedStringWithOptions:0];
    const NSUInteger parts = (encoded.length + kLogChunkCharacters - 1) / kLogChunkCharacters;
    for (NSUInteger i = 0; i < parts; i++) {
        const NSRange range = NSMakeRange(i * kLogChunkCharacters, MIN(kLogChunkCharacters, encoded.length - i * kLogChunkCharacters));
        os_log(dumpLog(), "chunk %{public}@ %lu/%lu %{public}@", base, (unsigned long)(i + 1), (unsigned long)parts,
               [encoded substringWithRange:range]);
    }
}

void VVMetalDumpFailedFunction(NSString *functionName, NSData *bitcode, NSString *reason)
{
    if (bitcode.length == 0 || !dumpRequested()) {
        return;
    }
    static NSMutableSet<NSNumber *> *seen;
    static NSUInteger sequence = 0;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        seen = [NSMutableSet set];
    });
    const uint64_t hash = contentHash(bitcode);
    NSString *base = nil;
    // 파이프라인은 여러 스레드에서 만들어질 수 있다.
    @synchronized(seen) {
        if ([seen containsObject:@(hash)]) {
            return;
        }
        [seen addObject:@(hash)];
        sequence++;
        base = [NSString stringWithFormat:@"%d-%03lu-%016llx-%@", getpid(), (unsigned long)sequence, hash, safeName(functionName)];

        NSString *summaryText = [NSString stringWithFormat:@"process %s (%d)\nfunction %@\nbytes %lu\nreason %@\n", getprogname(),
                                                           getpid(), functionName, (unsigned long)bitcode.length, reason];
        const char *logOnly = getenv(kLogOnlyEnvironmentName);
        NSString *path = (logOnly != NULL && strcmp(logOnly, "1") == 0)
                             ? nil
                             : writeToFirstDirectory(base, bitcode, [summaryText dataUsingEncoding:NSUTF8StringEncoding]);
        // 이유는 파일과 별개로 항상 한 줄 남긴다(이름으로 파일·조각과 짝을 맞춤).
        os_log(dumpLog(), "failed %{public}@ bytes=%lu at=%{public}@ reason: %{public}@", base, (unsigned long)bitcode.length,
               path ?: @"log", reason);
        if (path == nil) {
            logChunks(base, bitcode);
        }
    }
}

#else

void VVMetalDumpFailedFunction(NSString *functionName, NSData *bitcode, NSString *reason)
{
    (void)functionName;
    (void)bitcode;
    (void)reason;
}

#endif
