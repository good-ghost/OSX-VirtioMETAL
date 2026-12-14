// 장치 응답 실험 구현 (WI-29.004b). 설명은 VVMetalAnswers.h.
#import "VVMetalAnswers.h"

#ifdef VV_DEBUG

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/stat.h>

#import <stdatomic.h>

#import "VVMetalPolicy.h"

static const char *const kAnswersPath = "/private/var/tmp/vvmetal-answers";
static const char *const kDeviceClass = "VVMetalDevice";

static void replaceInteger(Class cls, NSString *name, unsigned long long value, unsigned long long skip)
{
    const SEL selector = NSSelectorFromString(name);
    const Method method = class_getInstanceMethod(cls, selector);
    const char *types = method != NULL ? method_getTypeEncoding(method) : NULL;
    if (types == NULL || method_getNumberOfArguments(method) != 2 || strchr("cCBsSiIlLqQ", types[0]) == NULL) {
        os_log_error(VVMetalLog(), "answers: %{public}@ is not an integer property", name);
        return;
    }
    unsigned long long (*original)(id, SEL) = (unsigned long long (*)(id, SEL))method_getImplementation(method);
    __block atomic_ullong calls = 0;
    const IMP answer = imp_implementationWithBlock(^unsigned long long(id device) {
        return atomic_fetch_add(&calls, 1) < skip ? original(device, selector) : value;
    });
    class_replaceMethod(cls, selector, answer, types);
    os_log_error(VVMetalLog(), "answers: %{public}@ = %llu after %llu calls (experiment)", name, value, skip);
}

static void installFamilies(Class cls, NSSet<NSNumber *> *families)
{
    const SEL selector = @selector(supportsFamily:);
    class_replaceMethod(cls, selector, imp_implementationWithBlock(^BOOL(id device, MTLGPUFamily family) {
                            (void)device;
                            return [families containsObject:@((NSInteger)family)];
                        }),
                        method_getTypeEncoding(class_getInstanceMethod(cls, selector)));
    os_log_error(VVMetalLog(), "answers: families %{public}@ (experiment)", [families.allObjects componentsJoinedByString:@","]);
}

static void removeHeaps(Class cls)
{
    const SEL selector = @selector(newHeapWithDescriptor:);
    class_replaceMethod(cls, selector, imp_implementationWithBlock(^id(id device, MTLHeapDescriptor *descriptor) {
                            (void)device;
                            (void)descriptor;
                            return nil;
                        }),
                        method_getTypeEncoding(class_getInstanceMethod(cls, selector)));
    os_log_error(VVMetalLog(), "answers: no heaps (experiment)");
}

// QuartzCore가 내보내는 공개 심볼로 이 프로세스의 CoreAnimation 옵션을 켠다(번호와 이름은 CAGetDebugOptionEnvVariableName으로 확인).
static void setCoreAnimationOption(int option)
{
    void (*set)(int, int) = (void (*)(int, int))dlsym(RTLD_DEFAULT, "CASetDebugOption");
    int (*get)(int) = (int (*)(int))dlsym(RTLD_DEFAULT, "CAGetDebugOption");
    const char *(*name)(int) = (const char *(*)(int))dlsym(RTLD_DEFAULT, "CAGetDebugOptionEnvVariableName");
    if (set == NULL || get == NULL || name == NULL) {
        os_log_error(VVMetalLog(), "answers: CoreAnimation options are not available");
        return;
    }
    set(option, 1);
    const char *optionName = name(option);
    os_log_error(VVMetalLog(), "answers: CoreAnimation option %{public}s = %d (experiment)", optionName ?: "?", get(option) & 1);
}

void VVMetalAnswersInstall(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        struct stat info;
        if (lstat(kAnswersPath, &info) != 0 || !S_ISREG(info.st_mode) || info.st_uid != 0) {
            return;
        }
        NSError *error = nil;
        NSString *text = [NSString stringWithContentsOfFile:@(kAnswersPath) encoding:NSUTF8StringEncoding error:&error];
        if (text == nil) {
            os_log_error(VVMetalLog(), "answers: cannot read the file: %{public}@", error.localizedDescription);
            return;
        }
        Class cls = objc_getClass(kDeviceClass);
        NSMutableSet<NSNumber *> *families = [NSMutableSet set];
        for (NSString *line in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
            NSArray<NSString *> *words = [line componentsSeparatedByString:@" "];
            if (words.count < 2) {
                continue;
            }
            if ([words[0] isEqualToString:@"family"]) {
                [families addObject:@(words[1].integerValue)];
            } else if ([words[0] isEqualToString:@"ca"]) {
                setCoreAnimationOption(words[1].intValue);
            } else if ([words[0] isEqualToString:@"noheap"]) {
                removeHeaps(cls);
            } else {
                replaceInteger(cls, words[0], strtoull(words[1].UTF8String, NULL, 0),
                               words.count > 2 ? strtoull(words[2].UTF8String, NULL, 0) : 0);
            }
        }
        if (families.count > 0) {
            installFamilies(cls, families);
        }
    });
}

#endif
