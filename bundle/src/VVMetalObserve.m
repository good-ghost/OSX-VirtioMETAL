// 관찰 기록 (WI-14.002). 설명은 VVMetalObserve.h.
#import "VVMetalObserve.h"

#import <IOSurface/IOSurfaceRef.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <os/log.h>

#include <string.h>

static const char *const kLogSubsystem = "local.virtiovga.VirtioMetal";
static const char *const kLogCategory = "observe";
// 원래 구현을 옮겨 두는 별칭 선택자의 앞부분
static const char *const kAliasPrefix = "vvobs_";
// 관찰할 번들 클래스. 장치는 기반 클래스 _MTLDevice의 메서드까지 본다(Metal이 부르는 대부분이 그쪽에 있다).
static const char *const kObservedClasses[] = {
    "VVMetalDevice",        "VVMetalBuffer",          "VVMetalCommandQueue",    "VVMetalCommandBuffer",
    "VVMetalBlitEncoder",   "VVMetalComputeEncoder",  "VVMetalComputePipeline",
    "VVMetalSamplerState",  "VVMetalDepthStencilState", "VVMetalTexture", "VVMetalRenderPipeline",
    "VVMetalRenderEncoder",
};
// 수명 관리·런타임 질의처럼 기록할 뜻이 없거나 가로채면 위험한 선택자
static const char *const kExcludedSelectors[] = {
    "dealloc", ".cxx_destruct", "retain", "release", "autorelease", "retainCount", "_tryRetain", "_isDeallocating",
    "allowsWeakReference", "retainWeakReference", "respondsToSelector:", "conformsToProtocol:", "isKindOfClass:",
    "isMemberOfClass:", "class", "superclass", "hash", "isEqual:", "self", "zone", "description", "debugDescription",
    "methodSignatureForSelector:", "forwardInvocation:", "forwardingTargetForSelector:", "doesNotRecognizeSelector:",
    "isProxy", "performSelector:", "performSelector:withObject:", "performSelector:withObject:withObject:", "copy",
    "mutableCopy", "copyWithZone:", "mutableCopyWithZone:",
    // 번들 내부끼리 부르는 메서드(다른 프로세스의 호출이 아님)
    "vkBuffer", "bufferMask", "threadgroupMask", "pipelineLayout", "setLayout",
    "pipelineForThreadgroupSize:threadgroupWords:", "encoderEnded", "encoderFailed:",
    "formatInfo", "baseLevel", "baseLayer", "sliceCount", "sizeOfLevel:", "containsRegion:level:slice:",
    "useInRecording:write:", "sampledView", "storageView", "attachmentViewForLevel:slice:", "imageWidth", "imageHeight",
    "pipeline", "pipelineLayout", "topologyClass", "vertexBufferMask", "colorAttachmentCount", "hasDepth", "hasStencil",
    "setLayoutForStage:", "bindingsForStage:count:", "mismatchWithColorFormats:count:depth:stencil:",
};
// 이 앞부분으로 시작하는 선택자도 뺀다: 초기화(객체가 아직 준비되지 않음)와 번들 내부 이름(vv…)
static const char *const kExcludedPrefixes[] = {"init", "_init", "vv", "."};

static os_log_t observeLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(kLogSubsystem, kLogCategory);
    });
    return log;
}

static os_unfair_lock gCountLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSNumber *> *gCounts;
// 원래 forwardInvocation:·respondsToSelector:·doesNotRecognizeSelector: 구현(클래스별)
static NSMutableDictionary<NSString *, NSValue *> *gOriginals;

static BOOL isPowerOfTwo(uint64_t value)
{
    return value != 0 && (value & (value - 1)) == 0;
}

// 호출 수를 세고, 1·2·4·8… 번째면 남긴다.
static void record(Class cls, const char *event, const char *name, NSString *detail)
{
    NSString *key = [NSString stringWithFormat:@"%s %s %s", class_getName(cls), event, name];
    uint64_t count;
    os_unfair_lock_lock(&gCountLock);
    count = gCounts[key].unsignedLongLongValue + 1;
    gCounts[key] = @(count);
    os_unfair_lock_unlock(&gCountLock);
    if (isPowerOfTwo(count)) {
        os_log(observeLog(), "%{public}s %{public}s %{public}s n=%llu%{public}@", class_getName(cls), event, name, count,
               detail ?: @"");
    }
}

static BOOL selectorExcluded(const char *name)
{
    for (size_t i = 0; i < sizeof kExcludedSelectors / sizeof kExcludedSelectors[0]; i++) {
        if (strcmp(name, kExcludedSelectors[i]) == 0) {
            return YES;
        }
    }
    for (size_t i = 0; i < sizeof kExcludedPrefixes / sizeof kExcludedPrefixes[0]; i++) {
        if (strncmp(name, kExcludedPrefixes[i], strlen(kExcludedPrefixes[i])) == 0) {
            return YES;
        }
    }
    return strncmp(name, kAliasPrefix, strlen(kAliasPrefix)) == 0;
}

static SEL aliasFor(SEL sel)
{
    return sel_registerName([NSString stringWithFormat:@"%s%s", kAliasPrefix, sel_getName(sel)].UTF8String);
}

// NSInvocation으로 다룰 수 있는 서명인지. 공용체·비트필드·알 수 없는 형식은 건너뛴다.
static NSMethodSignature *usableSignature(const char *types)
{
    if (types == NULL || strchr(types, '(') != NULL || strchr(types, 'b') != NULL) {
        return nil;
    }
    // '?'는 블록(@?), 함수 포인터(^?), 이름 없는 구조체({?=…}, MTLSize 등)일 때만 받는다. 그 밖(SIMD 벡터 등)은
    // NSInvocation이 다루지 못할 수 있다.
    for (const char *p = strchr(types, '?'); p != NULL; p = strchr(p + 1, '?')) {
        if (p == types || (p[-1] != '@' && p[-1] != '^' && p[-1] != '{')) {
            return nil;
        }
    }
    @try {
        return [NSMethodSignature signatureWithObjCTypes:types];
    } @catch (NSException *exception) {
        return nil;
    }
}

// 반환값 요지: 스칼라는 값, 객체는 클래스 이름. 나머지는 형식만.
static NSString *returnSummary(NSInvocation *invocation)
{
    const char *type = invocation.methodSignature.methodReturnType;
    while (*type == 'r' || *type == 'n' || *type == 'N' || *type == 'o' || *type == 'O' || *type == 'R' || *type == 'V') {
        type++;  // 형식 한정자
    }
    if (*type == 'v') {
        return @"";
    }
    if (strchr("cCsSiIlLqQB", *type) != NULL && invocation.methodSignature.methodReturnLength <= sizeof(int64_t)) {
        int64_t value = 0;
        [invocation getReturnValue:&value];
        const NSUInteger length = invocation.methodSignature.methodReturnLength;
        if (length < sizeof value) {
            value &= (int64_t)((1ULL << (length * 8)) - 1);  // 남는 바이트는 정해져 있지 않다
        }
        return [NSString stringWithFormat:@" -> %lld", value];
    }
    if (*type == '@') {
        __unsafe_unretained id object = nil;
        [invocation getReturnValue:&object];
        return object == nil ? @" -> nil" : [NSString stringWithFormat:@" -> %s", class_getName(object_getClass(object))];
    }
    return [NSString stringWithFormat:@" -> (%s)", type];
}

static IMP originalImp(Class cls, const char *name)
{
    NSValue *value = gOriginals[[NSString stringWithFormat:@"%s %s", class_getName(cls), name]];
    return (IMP)value.pointerValue;
}

// 관찰한 클래스를 self의 클래스 계층에서 찾는다(하위 클래스가 생겨도 원래 구현을 찾게).
static Class observedClassOf(id self, const char *name)
{
    for (Class cls = object_getClass(self); cls != Nil; cls = class_getSuperclass(cls)) {
        if (originalImp(cls, name) != NULL) {
            return cls;
        }
    }
    return Nil;
}

// 서술자 요지(WI-15.001): 만들기 메서드에 넘어온 공개 Metal 서술자의 주요 속성. 공개 속성만 읽는다.
static NSString *descriptorSummary(id object)
{
    if ([object isKindOfClass:[MTLTextureDescriptor class]]) {
        MTLTextureDescriptor *d = object;
        return [NSString stringWithFormat:@"texture type=%lu format=%lu %lux%lux%lu mips=%lu array=%lu samples=%lu usage=0x%lx storage=%lu",
                (unsigned long)d.textureType, (unsigned long)d.pixelFormat, (unsigned long)d.width, (unsigned long)d.height,
                (unsigned long)d.depth, (unsigned long)d.mipmapLevelCount, (unsigned long)d.arrayLength,
                (unsigned long)d.sampleCount, (unsigned long)d.usage, (unsigned long)d.storageMode];
    }
    if ([object isKindOfClass:[MTLSamplerDescriptor class]]) {
        MTLSamplerDescriptor *d = object;
        return [NSString stringWithFormat:@"sampler min=%lu mag=%lu mip=%lu s=%lu t=%lu r=%lu aniso=%lu compare=%lu normalized=%d lod=%.1f..%.1f border=%lu",
                (unsigned long)d.minFilter, (unsigned long)d.magFilter, (unsigned long)d.mipFilter, (unsigned long)d.sAddressMode,
                (unsigned long)d.tAddressMode, (unsigned long)d.rAddressMode, (unsigned long)d.maxAnisotropy,
                (unsigned long)d.compareFunction, d.normalizedCoordinates, d.lodMinClamp, d.lodMaxClamp, (unsigned long)d.borderColor];
    }
    if ([object isKindOfClass:[MTLDepthStencilDescriptor class]]) {
        MTLDepthStencilDescriptor *d = object;
        return [NSString stringWithFormat:@"depthStencil compare=%lu write=%d front=%d back=%d", (unsigned long)d.depthCompareFunction,
                d.depthWriteEnabled, d.frontFaceStencil != nil, d.backFaceStencil != nil];
    }
    if ([object isKindOfClass:[MTLRenderPipelineDescriptor class]]) {
        MTLRenderPipelineDescriptor *d = object;
        NSMutableString *colors = [NSMutableString string];
        for (NSUInteger i = 0; i < 4; i++) {
            MTLRenderPipelineColorAttachmentDescriptor *c = d.colorAttachments[i];
            if (c.pixelFormat != MTLPixelFormatInvalid) {
                [colors appendFormat:@" c%lu=%lu/blend%d", (unsigned long)i, (unsigned long)c.pixelFormat, c.blendingEnabled];
            }
        }
        return [NSString stringWithFormat:@"renderPipeline vertex=%@ fragment=%@%@ depth=%lu stencil=%lu samples=%lu vertexAttrs=%d",
                d.vertexFunction.name ?: @"-", d.fragmentFunction.name ?: @"-", colors, (unsigned long)d.depthAttachmentPixelFormat,
                (unsigned long)d.stencilAttachmentPixelFormat, (unsigned long)d.rasterSampleCount,
                d.vertexDescriptor.attributes[0].format != MTLVertexFormatInvalid];
    }
    if ([object isKindOfClass:[MTLHeapDescriptor class]]) {
        MTLHeapDescriptor *d = object;
        return [NSString stringWithFormat:@"heap size=%lu storage=%lu type=%ld", (unsigned long)d.size,
                (unsigned long)d.storageMode, (long)d.type];
    }
    if ([object isKindOfClass:[MTLRenderPassDescriptor class]]) {
        MTLRenderPassDescriptor *d = object;
        id<MTLTexture> t = d.colorAttachments[0].texture;
        return [NSString stringWithFormat:@"renderPass c0=%@ format=%lu %lux%lu load=%lu store=%lu depth=%d",
                t != nil ? NSStringFromClass([(NSObject *)t class]) : @"-", (unsigned long)t.pixelFormat, (unsigned long)t.width,
                (unsigned long)t.height, (unsigned long)d.colorAttachments[0].loadAction,
                (unsigned long)d.colorAttachments[0].storeAction, d.depthAttachment.texture != nil];
    }
    return nil;
}

static NSMutableSet<NSString *> *gDescriptorSeen;
static const NSUInteger kMaxDescriptorSummaries = 512;

// 인자 가운데 서술자와 IOSurface의 요지를 처음 나올 때 한 번씩 남긴다.
static void recordDescriptors(Class cls, NSInvocation *invocation)
{
    NSMethodSignature *signature = invocation.methodSignature;
    const char *name = sel_getName(invocation.selector);
    for (NSUInteger i = 2; i < signature.numberOfArguments; i++) {
        const char *type = [signature getArgumentTypeAtIndex:i];
        NSString *summary = nil;
        if (type[0] == '@' && type[1] == '\0') {
            __unsafe_unretained id object = nil;
            [invocation getArgument:&object atIndex:(NSInteger)i];
            summary = object != nil ? descriptorSummary(object) : nil;
        } else if (strstr(type, "IOSurface") != NULL) {
            IOSurfaceRef surface = NULL;
            [invocation getArgument:&surface atIndex:(NSInteger)i];
            if (surface != NULL) {
                summary = [NSString stringWithFormat:@"iosurface %zux%zu format=0x%x bpe=%zu", IOSurfaceGetWidth(surface),
                           IOSurfaceGetHeight(surface), (unsigned)IOSurfaceGetPixelFormat(surface),
                           IOSurfaceGetBytesPerElement(surface)];
            }
        }
        if (summary == nil) {
            continue;
        }
        NSString *key = [NSString stringWithFormat:@"%s %s %@", class_getName(cls), name, summary];
        BOOL fresh;
        os_unfair_lock_lock(&gCountLock);
        fresh = gDescriptorSeen.count < kMaxDescriptorSummaries && ![gDescriptorSeen containsObject:key];
        if (fresh) {
            [gDescriptorSeen addObject:key];
        }
        os_unfair_lock_unlock(&gCountLock);
        if (fresh) {
            os_log(observeLog(), "%{public}s desc %{public}s %{public}@", class_getName(cls), name, summary);
        }
    }
}

static void observeForwardInvocation(id self, SEL _cmd, NSInvocation *invocation)
{
    const SEL selector = invocation.selector;
    const SEL alias = aliasFor(selector);
    Class cls = observedClassOf(self, "forwardInvocation:");
    if (cls != Nil && class_respondsToSelector(object_getClass(self), alias)) {
        recordDescriptors(cls, invocation);
        invocation.selector = alias;
        [invocation invoke];
        invocation.selector = selector;
        record(cls, "call", sel_getName(selector), returnSummary(invocation));
        return;
    }
    // 관찰하지 않은 선택자: 원래 처리(인식하지 못한 선택자 예외 등)로 넘긴다.
    IMP original = cls != Nil ? originalImp(cls, "forwardInvocation:") : NULL;
    if (original != NULL) {
        ((void (*)(id, SEL, NSInvocation *))original)(self, _cmd, invocation);
    } else {
        [self doesNotRecognizeSelector:selector];
    }
}

static BOOL observeRespondsToSelector(id self, SEL _cmd, SEL query)
{
    Class cls = observedClassOf(self, "respondsToSelector:");
    IMP original = cls != Nil ? originalImp(cls, "respondsToSelector:") : NULL;
    const BOOL answer = original != NULL && ((BOOL(*)(id, SEL, SEL))original)(self, _cmd, query);
    if (!answer && query != NULL) {
        record(cls, "responds-no", sel_getName(query), nil);
    }
    return answer;
}

static void observeDoesNotRecognize(id self, SEL _cmd, SEL selector)
{
    Class cls = observedClassOf(self, "doesNotRecognizeSelector:");
    record(cls, "unrecognized", sel_getName(selector), nil);
    IMP original = cls != Nil ? originalImp(cls, "doesNotRecognizeSelector:") : NULL;
    if (original != NULL) {
        ((void (*)(id, SEL, SEL))original)(self, _cmd, selector);
    }
}

// cls에 있는 원래 구현을 기록해 두고 hook으로 바꾼다(cls에 없으면 덮어쓰는 메서드를 더한다).
static void hookRuntimeMethod(Class cls, SEL sel, IMP hook)
{
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) {
        return;
    }
    const char *types = method_getTypeEncoding(method);
    NSString *key = [NSString stringWithFormat:@"%s %s", class_getName(cls), sel_getName(sel)];
    gOriginals[key] = [NSValue valueWithPointer:(const void *)method_getImplementation(method)];
    if (!class_addMethod(cls, sel, hook, types)) {
        method_setImplementation(class_getInstanceMethod(cls, sel), hook);
    }
}

// protocol과 그것이 따르는 프로토콜이 선언한 인스턴스 메서드 이름(필수·선택 모두)을 모은다.
static void collectProtocolSelectors(Protocol *protocol, NSMutableSet<NSString *> *names, NSMutableSet<NSString *> *visited)
{
    NSString *protocolName = @(protocol_getName(protocol));
    if ([visited containsObject:protocolName]) {
        return;
    }
    [visited addObject:protocolName];
    for (int required = 0; required < 2; required++) {
        unsigned int count = 0;
        struct objc_method_description *list = protocol_copyMethodDescriptionList(protocol, required, YES, &count);
        for (unsigned int i = 0; i < count; i++) {
            [names addObject:@(sel_getName(list[i].name))];
        }
        free(list);
    }
    unsigned int count = 0;
    Protocol *__unsafe_unretained *parents = protocol_copyProtocolList(protocol, &count);
    for (unsigned int i = 0; i < count; i++) {
        collectProtocolSelectors(parents[i], names, visited);
    }
    free(parents);
}

// cls(와 상위 클래스)가 채택한 프로토콜의 선택자. 다른 프로세스가 부를 수 있는 메서드는 여기에 선언돼 있다.
static NSSet<NSString *> *protocolSelectors(Class cls)
{
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    NSMutableSet<NSString *> *visited = [NSMutableSet set];
    for (Class level = cls; level != Nil; level = class_getSuperclass(level)) {
        unsigned int count = 0;
        Protocol *__unsafe_unretained *protocols = class_copyProtocolList(level, &count);
        for (unsigned int i = 0; i < count; i++) {
            collectProtocolSelectors(protocols[i], names, visited);
        }
        free(protocols);
    }
    return names;
}

// cls와 그 상위(NSObject 앞까지)의 인스턴스 메서드를 관찰 경로로 돌린다. cls 자신에만 있는 메서드는 프로토콜에
// 선언된 것만 본다(나머지는 번들 내부끼리 부르는 메서드). 상위(_MTLDevice)에서 물려받은 메서드는 모두 본다.
static void observeClass(Class cls, NSUInteger *hooked, NSUInteger *skipped)
{
    NSSet<NSString *> *declared = protocolSelectors(cls);
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (Class level = cls; level != Nil && level != [NSObject class]; level = class_getSuperclass(level)) {
        unsigned int count = 0;
        Method *methods = class_copyMethodList(level, &count);
        for (unsigned int i = 0; i < count; i++) {
            const SEL sel = method_getName(methods[i]);
            const char *name = sel_getName(sel);
            NSString *key = @(name);
            if ([seen containsObject:key]) {
                continue;  // 하위 클래스가 덮어쓴 메서드는 한 번만
            }
            [seen addObject:key];
            if (selectorExcluded(name)) {
                continue;
            }
            // Metal 기반 클래스(_MTLDevice)에도 있는 메서드는 우리가 덮어썼더라도 Metal 쪽 선택자다.
            Class superclass = class_getSuperclass(cls);
            const BOOL inheritedFromMetal =
                superclass != [NSObject class] && class_getInstanceMethod(superclass, sel) != NULL;
            if (!inheritedFromMetal && ![declared containsObject:key]) {
                continue;  // 번들 내부 메서드
            }
            // 하위 클래스에서 보이는 구현(덮어쓴 것 포함)을 옮긴다.
            Method visible = class_getInstanceMethod(cls, sel);
            const char *types = method_getTypeEncoding(visible);
            NSMethodSignature *signature = usableSignature(types);
            if (signature == nil || !class_addMethod(cls, aliasFor(sel), method_getImplementation(visible), types)) {
                (*skipped)++;
                os_log(observeLog(), "skip %{public}s %{public}s types=%{public}s", class_getName(cls), name, types ?: "?");
                continue;
            }
            IMP forward = (IMP)_objc_msgForward;
#if defined(__x86_64__)
            // x86_64에서 16바이트보다 큰 구조체는 메모리로 돌려주므로 _stret 진입점을 써야 한다.
            if (signature.methodReturnType[0] == '{' && signature.methodReturnLength > 16) {
                forward = (IMP)_objc_msgForward_stret;
            }
#endif
            if (!class_addMethod(cls, sel, forward, types)) {
                method_setImplementation(class_getInstanceMethod(cls, sel), forward);
            }
            (*hooked)++;
        }
        free(methods);
    }
    hookRuntimeMethod(cls, @selector(forwardInvocation:), (IMP)observeForwardInvocation);
    hookRuntimeMethod(cls, @selector(respondsToSelector:), (IMP)observeRespondsToSelector);
    hookRuntimeMethod(cls, @selector(doesNotRecognizeSelector:), (IMP)observeDoesNotRecognize);
}

void VVMetalObserveInstall(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gCounts = [NSMutableDictionary dictionary];
        gDescriptorSeen = [NSMutableSet set];
        gOriginals = [NSMutableDictionary dictionary];
        for (size_t i = 0; i < sizeof kObservedClasses / sizeof kObservedClasses[0]; i++) {
            Class cls = objc_getClass(kObservedClasses[i]);
            if (cls == Nil) {
                os_log_error(observeLog(), "class %{public}s not found", kObservedClasses[i]);
                continue;
            }
            NSUInteger hooked = 0;
            NSUInteger skipped = 0;
            observeClass(cls, &hooked, &skipped);
            os_log(observeLog(), "installed %{public}s methods=%lu skipped=%lu pid=%d", kObservedClasses[i],
                   (unsigned long)hooked, (unsigned long)skipped, getpid());
        }
    });
}
