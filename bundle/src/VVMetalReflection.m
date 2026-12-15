// 파이프라인의 인자 정보(reflection) 구현 (WI-29.010).
#import "VVMetalReflection.h"

#import <objc/runtime.h>

// MTLArgument·arguments는 macOS 13에서 MTLBinding으로 대체됐지만 예전 앱이 계속 쓴다.
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

// 공개 클래스의 +alloc은 Metal 내부 클래스의 객체를 만들 수 있게 재정의돼 있다. 하위 클래스는 늘 자기 객체를 만든다.
#define VV_OWN_ALLOC                                                                                                             \
    +(instancetype)allocWithZone : (struct _NSZone *)zone                                                                         \
    {                                                                                                                            \
        (void)zone;                                                                                                              \
        return class_createInstance(self, 0);                                                                                    \
    }                                                                                                                            \
    +(instancetype)alloc                                                                                                          \
    {                                                                                                                            \
        return class_createInstance(self, 0);                                                                                    \
    }

#pragma mark - 형식 이름

typedef struct {
    const char *name;
    MTLDataType first;  // 스칼라. 2·3·4 벡터가 바로 뒤에 이어진다(MTLDataType의 배치)
} VVScalarName;

static const VVScalarName kScalarNames[] = {
    {"float", MTLDataTypeFloat}, {"half", MTLDataTypeHalf},   {"int", MTLDataTypeInt},     {"uint", MTLDataTypeUInt},
    {"short", MTLDataTypeShort}, {"ushort", MTLDataTypeUShort}, {"char", MTLDataTypeChar}, {"uchar", MTLDataTypeUChar},
    {"bool", MTLDataTypeBool},   {"long", MTLDataTypeLong},   {"ulong", MTLDataTypeULong},
};
_Static_assert(MTLDataTypeFloat4 == MTLDataTypeFloat + 3 && MTLDataTypeHalf4 == MTLDataTypeHalf + 3 && MTLDataTypeInt4 == MTLDataTypeInt + 3 &&
                   MTLDataTypeUInt4 == MTLDataTypeUInt + 3 && MTLDataTypeShort4 == MTLDataTypeShort + 3 &&
                   MTLDataTypeUShort4 == MTLDataTypeUShort + 3 && MTLDataTypeChar4 == MTLDataTypeChar + 3 &&
                   MTLDataTypeUChar4 == MTLDataTypeUChar + 3 && MTLDataTypeBool4 == MTLDataTypeBool + 3 &&
                   MTLDataTypeLong4 == MTLDataTypeLong + 3 && MTLDataTypeULong4 == MTLDataTypeULong + 3,
               "MTLDataType vectors follow their scalar");
// 행렬: 열(2~4) × 행(2~4)이 열 순서로 이어진다
_Static_assert(MTLDataTypeFloat4x4 == MTLDataTypeFloat2x2 + 8 && MTLDataTypeFloat3x2 == MTLDataTypeFloat2x2 + 3 &&
                   MTLDataTypeHalf4x4 == MTLDataTypeHalf2x2 + 8 && MTLDataTypeHalf3x2 == MTLDataTypeHalf2x2 + 3,
               "MTLDataType matrices are ordered by column");

static const char *skipPrefix(const char *name, const char *prefix)
{
    const size_t length = strlen(prefix);
    return strncmp(name, prefix, length) == 0 ? name + length : name;
}

// MSL 형식 이름 → MTLDataType. 모르는 이름(열거형 등)은 None이다. packed_와 atomic_은 안의 형식으로 답한다.
static MTLDataType dataTypeNamed(const char *typeName)
{
    const char *name = skipPrefix(skipPrefix(typeName, "packed_"), "atomic_");
    for (size_t i = 0; i < sizeof kScalarNames / sizeof kScalarNames[0]; i++) {
        const char *rest = skipPrefix(name, kScalarNames[i].name);
        if (rest == name) {
            continue;
        }
        if (rest[0] == '\0') {
            return kScalarNames[i].first;
        }
        const BOOL dimension = rest[0] >= '2' && rest[0] <= '4';
        if (dimension && rest[1] == '\0') {
            return kScalarNames[i].first + (MTLDataType)(rest[0] - '1');
        }
        if (dimension && rest[1] == 'x' && rest[2] >= '2' && rest[2] <= '4' && rest[3] == '\0') {
            const MTLDataType cell = (MTLDataType)((rest[0] - '2') * 3 + (rest[2] - '2'));
            if (kScalarNames[i].first == MTLDataTypeFloat) {
                return MTLDataTypeFloat2x2 + cell;
            }
            if (kScalarNames[i].first == MTLDataTypeHalf) {
                return MTLDataTypeHalf2x2 + cell;
            }
        }
    }
    return MTLDataTypeNone;
}

typedef struct {
    const char *prefix;  // "texture2d<" 처럼 '<'까지
    MTLTextureType type;
    BOOL depth;
} VVTextureName;

static const VVTextureName kTextureNames[] = {
    {"texture1d<", MTLTextureType1D, NO},
    {"texture1d_array<", MTLTextureType1DArray, NO},
    {"texture2d<", MTLTextureType2D, NO},
    {"texture2d_array<", MTLTextureType2DArray, NO},
    {"texture2d_ms<", MTLTextureType2DMultisample, NO},
    {"texture2d_ms_array<", MTLTextureType2DMultisampleArray, NO},
    {"texture3d<", MTLTextureType3D, NO},
    {"texturecube<", MTLTextureTypeCube, NO},
    {"texturecube_array<", MTLTextureTypeCubeArray, NO},
    {"texture_buffer<", MTLTextureTypeTextureBuffer, NO},
    {"depth2d<", MTLTextureType2D, YES},
    {"depth2d_array<", MTLTextureType2DArray, YES},
    {"depth2d_ms<", MTLTextureType2DMultisample, YES},
    {"depth2d_ms_array<", MTLTextureType2DMultisampleArray, YES},
    {"depthcube<", MTLTextureTypeCube, YES},
    {"depthcube_array<", MTLTextureTypeCubeArray, YES},
};

#pragma mark - 형식 객체

@class VVMetalStructType;

@interface VVMetalArrayType : MTLArrayType {
@public
    MTLDataType _element;
    NSUInteger _length;
    NSUInteger _elementStride;
    VVMetalStructType *_structType;
}
@end

@implementation VVMetalArrayType
VV_OWN_ALLOC
- (MTLDataType)dataType
{
    return MTLDataTypeArray;
}
- (MTLDataType)elementType
{
    return _element;
}
- (NSUInteger)arrayLength
{
    return _length;
}
- (NSUInteger)stride
{
    return _elementStride;
}
- (NSUInteger)argumentIndexStride
{
    return 0;  // argument buffer는 지원하지 않는다
}
- (MTLStructType *)elementStructType
{
    return (MTLStructType *)_structType;
}
- (MTLArrayType *)elementArrayType
{
    return nil;
}
- (MTLTextureReferenceType *)elementTextureReferenceType
{
    return nil;
}
- (MTLPointerType *)elementPointerType
{
    return nil;
}
- (MTLTensorReferenceType *)elementTensorReferenceType API_AVAILABLE(macos(26.0))
{
    return nil;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: type %lu x %lu, stride %lu>", self.class, (unsigned long)_element, (unsigned long)_length,
                                      (unsigned long)_elementStride];
}
@end

@interface VVMetalStructMember : MTLStructMember {
@public
    NSString *_memberName;
    NSUInteger _memberOffset;
    MTLDataType _type;
    NSUInteger _argumentIndex;
    VVMetalStructType *_structType;
    VVMetalArrayType *_arrayType;
}
@end

@implementation VVMetalStructMember
VV_OWN_ALLOC
- (NSUInteger)argumentIndex
{
    return _argumentIndex;
}
- (NSString *)name
{
    return _memberName;
}
- (NSUInteger)offset
{
    return _memberOffset;
}
- (MTLDataType)dataType
{
    return _type;
}
- (MTLStructType *)structType
{
    return (MTLStructType *)_structType;
}
- (MTLArrayType *)arrayType
{
    return _arrayType;
}
- (MTLTextureReferenceType *)textureReferenceType
{
    return nil;
}
- (MTLPointerType *)pointerType
{
    return nil;
}
- (MTLTensorReferenceType *)tensorReferenceType API_AVAILABLE(macos(26.0))
{
    return nil;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %@ type %lu offset %lu>", self.class, _memberName, (unsigned long)_type, (unsigned long)_memberOffset];
}
@end

@interface VVMetalStructType : MTLStructType {
@public
    NSArray<MTLStructMember *> *_list;
}
@end

@implementation VVMetalStructType
VV_OWN_ALLOC
- (MTLDataType)dataType
{
    return MTLDataTypeStruct;
}
- (NSArray<MTLStructMember *> *)members
{
    return _list;
}
- (MTLStructMember *)memberByName:(NSString *)name
{
    for (MTLStructMember *member in _list) {
        if ([member.name isEqualToString:name]) {
            return member;
        }
    }
    return nil;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %@>", self.class, _list];
}
@end

@interface VVMetalPointerType : MTLPointerType {
@public
    MTLDataType _element;
    MTLBindingAccess _pointerAccess;
    NSUInteger _elementAlignment;
    NSUInteger _elementSize;
    VVMetalStructType *_structType;
}
@end

@implementation VVMetalPointerType
VV_OWN_ALLOC
- (MTLDataType)dataType
{
    return MTLDataTypePointer;
}
- (MTLDataType)elementType
{
    return _element;
}
- (MTLBindingAccess)access
{
    return _pointerAccess;
}
- (NSUInteger)alignment
{
    return _elementAlignment;
}
- (NSUInteger)dataSize
{
    return _elementSize;
}
- (BOOL)elementIsArgumentBuffer
{
    return NO;
}
- (MTLStructType *)elementStructType
{
    return _structType;
}
- (MTLArrayType *)elementArrayType
{
    return nil;
}
@end

// parent(1부터, 맨 위는 0)의 필드들. 변환기는 중첩된 필드를 바깥 필드 뒤에 놓으므로 부모는 항상 앞에 있고, 재귀는 끝난다.
static VVMetalStructType *structTypeOf(const vvair2spv_argument *argument, size_t parent)
{
    NSMutableArray<MTLStructMember *> *members = [NSMutableArray array];
    for (size_t i = parent; i < argument->member_count; i++) {
        const vvair2spv_struct_member *from = &argument->members[i];
        if (from->parent != parent) {
            continue;
        }
        VVMetalStructMember *member = [[VVMetalStructMember alloc] init];
        member->_memberName = @(from->name) ?: @"";
        member->_memberOffset = from->offset;
        VVMetalStructType *inner = from->is_struct ? structTypeOf(argument, i + 1) : nil;
        // argument buffer의 자원 자리는 형식 이름이 가리키는 값이 아니라 자원 종류로 답한다(WI-30.010)
        const MTLDataType type = from->is_struct                                          ? MTLDataTypeStruct
                                 : from->indirect_kind == VVAIR2SPV_INDIRECT_BUFFER  ? MTLDataTypePointer
                                 : from->indirect_kind == VVAIR2SPV_INDIRECT_TEXTURE ? MTLDataTypeTexture
                                 : from->indirect_kind == VVAIR2SPV_INDIRECT_SAMPLER ? MTLDataTypeSampler
                                                                                     : dataTypeNamed(from->type_name);
        member->_argumentIndex = from->indirect_index;
        if (from->array_length > 0) {
            VVMetalArrayType *array = [[VVMetalArrayType alloc] init];
            array->_element = type;
            array->_length = from->array_length;
            array->_elementStride = from->size;
            array->_structType = inner;
            member->_type = MTLDataTypeArray;
            member->_arrayType = array;
        } else {
            member->_type = type;
            member->_structType = inner;
        }
        [members addObject:member];
    }
    VVMetalStructType *type = [[VVMetalStructType alloc] init];
    type->_list = [members copy];
    return type;
}

#pragma mark - 인자

// 인자 하나. 종류마다 하위 클래스가 프로토콜을 따르게 해 conformsToProtocol: 로 종류를 가리는 앱도 맞게 동작한다.
@interface VVMetalBinding : MTLArgument <MTLBinding> {
@public
    NSString *_bindingName;
    NSUInteger _kind;  // MTLArgumentType과 MTLBindingType은 같은 값이다
    MTLBindingAccess _bindingAccess;
    NSUInteger _bindingIndex;
    BOOL _bindingUsed;
    NSUInteger _elementAlignment;
    NSUInteger _elementSize;
    MTLDataType _elementType;
    VVMetalStructType *_structType;
    VVMetalPointerType *_pointerType;
    MTLTextureType _texture;
    BOOL _depth;
}
@end
@interface VVMetalBufferBinding : VVMetalBinding <MTLBufferBinding>
@end
@interface VVMetalThreadgroupBinding : VVMetalBinding <MTLThreadgroupBinding>
@end
@interface VVMetalTextureBinding : VVMetalBinding <MTLTextureBinding>
@end

#pragma clang diagnostic push
// MTLArgument.type(MTLArgumentType)와 MTLBinding.type(MTLBindingType)은 이름이 같고 열거형만 다르다.
#pragma clang diagnostic ignored "-Wmismatched-return-types"
@implementation VVMetalBinding
VV_OWN_ALLOC
- (NSString *)name
{
    return _bindingName;
}
- (MTLBindingType)type
{
    return (MTLBindingType)_kind;
}
- (MTLBindingAccess)access
{
    return _bindingAccess;
}
- (NSUInteger)index
{
    return _bindingIndex;
}
- (BOOL)isActive
{
    return _bindingUsed;
}
- (BOOL)isUsed
{
    return _bindingUsed;
}
- (BOOL)isArgument
{
    return YES;
}
- (NSUInteger)bufferAlignment
{
    return _kind == MTLArgumentTypeBuffer ? _elementAlignment : 0;
}
- (NSUInteger)bufferDataSize
{
    return _kind == MTLArgumentTypeBuffer ? _elementSize : 0;
}
- (MTLDataType)bufferDataType
{
    return _kind == MTLArgumentTypeBuffer ? _elementType : MTLDataTypeNone;
}
- (MTLStructType *)bufferStructType
{
    return _structType;
}
- (MTLPointerType *)bufferPointerType
{
    return _pointerType;
}
- (NSUInteger)threadgroupMemoryAlignment
{
    return _kind == MTLArgumentTypeThreadgroupMemory ? _elementAlignment : 0;
}
- (NSUInteger)threadgroupMemoryDataSize
{
    return _kind == MTLArgumentTypeThreadgroupMemory ? _elementSize : 0;
}
- (MTLTextureType)textureType
{
    return _texture;
}
- (MTLDataType)textureDataType
{
    return _kind == MTLArgumentTypeTexture ? _elementType : MTLDataTypeNone;
}
- (BOOL)isDepthTexture
{
    return _depth;
}
- (NSUInteger)arrayLength
{
    return _kind == MTLArgumentTypeTexture ? 1 : 0;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %@ type %lu index %lu access %lu used %d size %lu align %lu data %lu>", self.class, _bindingName,
                                      (unsigned long)_kind, (unsigned long)_bindingIndex, (unsigned long)_bindingAccess, _bindingUsed,
                                      (unsigned long)_elementSize, (unsigned long)_elementAlignment, (unsigned long)_elementType];
}
@end
#pragma clang diagnostic pop

@implementation VVMetalBufferBinding
@end
@implementation VVMetalThreadgroupBinding
@end
@implementation VVMetalTextureBinding
@end

// "texture2d<float, sample>" → 텍스처 종류와 원소 형식
static void readTextureType(VVMetalBinding *binding, const char *typeName)
{
    for (size_t i = 0; i < sizeof kTextureNames / sizeof kTextureNames[0]; i++) {
        const char *rest = skipPrefix(typeName, kTextureNames[i].prefix);
        if (rest == typeName) {
            continue;
        }
        char element[16];
        const size_t length = strcspn(rest, ",>");
        if (length < sizeof element) {
            memcpy(element, rest, length);
            element[length] = '\0';
            binding->_elementType = dataTypeNamed(element);
        }
        binding->_texture = kTextureNames[i].type;
        binding->_depth = kTextureNames[i].depth;
        return;
    }
}

NSArray *VVMetalBindingsFromResult(const vvair2spv_result *result)
{
    NSMutableArray *bindings = [NSMutableArray arrayWithCapacity:result->argument_count];
    for (size_t i = 0; i < result->argument_count; i++) {
        const vvair2spv_argument *from = &result->arguments[i];
        Class cls = from->kind == VVAIR2SPV_ARGUMENT_BUFFER        ? [VVMetalBufferBinding class]
                    : from->kind == VVAIR2SPV_ARGUMENT_THREADGROUP ? [VVMetalThreadgroupBinding class]
                    : from->kind == VVAIR2SPV_ARGUMENT_TEXTURE     ? [VVMetalTextureBinding class]
                                                                   : [VVMetalBinding class];
        VVMetalBinding *binding = [[cls alloc] init];
        binding->_bindingName = @(from->name) ?: @"";
        binding->_kind = (NSUInteger)from->kind;
        binding->_bindingAccess = (MTLBindingAccess)from->access;
        binding->_bindingIndex = from->index;
        binding->_bindingUsed = from->used != 0;
        if (from->kind == VVAIR2SPV_ARGUMENT_TEXTURE) {
            readTextureType(binding, from->type_name);
        } else if (from->kind != VVAIR2SPV_ARGUMENT_SAMPLER) {
            binding->_elementAlignment = from->align;
            binding->_elementSize = from->size;
            binding->_elementType = from->member_count > 0 ? MTLDataTypeStruct : dataTypeNamed(from->type_name);
        }
        if (from->kind == VVAIR2SPV_ARGUMENT_BUFFER) {
            binding->_structType = from->member_count > 0 ? structTypeOf(from, 0) : nil;
            VVMetalPointerType *pointer = [[VVMetalPointerType alloc] init];
            pointer->_element = binding->_elementType;
            pointer->_pointerAccess = binding->_bindingAccess;
            pointer->_elementAlignment = from->align;
            pointer->_elementSize = from->size;
            pointer->_structType = binding->_structType;
            binding->_pointerType = pointer;
        }
        [bindings addObject:binding];
    }
    return [bindings copy];
}

#pragma mark - 파이프라인

@interface VVMetalComputeReflectionObject : MTLComputePipelineReflection {
@public
    NSArray *_list;
}
@end

@implementation VVMetalComputeReflectionObject
VV_OWN_ALLOC
- (NSArray *)bindings
{
    return _list;
}
- (NSArray *)arguments
{
    return _list;
}
// 검증 레이어가 묻는다(WI-29.011): 내장 인자 목록. 검사할 것이 없으므로 비운다.
- (NSArray *)builtInArguments
{
    return @[];
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %@>", self.class, _list];
}
@end

@interface VVMetalRenderReflectionObject : MTLRenderPipelineReflection {
@public
    NSArray *_vertex;
    NSArray *_fragment;
}
@end

@implementation VVMetalRenderReflectionObject
VV_OWN_ALLOC
- (NSArray *)vertexBindings
{
    return _vertex;
}
- (NSArray *)fragmentBindings
{
    return _fragment;
}
- (NSArray *)tileBindings
{
    return @[];
}
- (NSArray *)objectBindings
{
    return @[];
}
- (NSArray *)meshBindings
{
    return @[];
}
- (NSArray *)vertexArguments
{
    return _vertex;
}
- (NSArray *)fragmentArguments
{
    return _fragment;
}
- (NSArray *)vertexBuiltInArguments
{
    return @[];
}
- (NSArray *)fragmentBuiltInArguments
{
    return @[];
}
- (NSArray *)tileArguments
{
    return nil;
}
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: vertex %@ fragment %@>", self.class, _vertex, _fragment];
}
@end

MTLComputePipelineReflection *VVMetalComputeReflection(NSArray *bindings)
{
    VVMetalComputeReflectionObject *reflection = [[VVMetalComputeReflectionObject alloc] init];
    reflection->_list = bindings;
    return reflection;
}

MTLRenderPipelineReflection *VVMetalRenderReflection(NSArray *vertexBindings, NSArray *fragmentBindings)
{
    VVMetalRenderReflectionObject *reflection = [[VVMetalRenderReflectionObject alloc] init];
    reflection->_vertex = vertexBindings;
    reflection->_fragment = fragmentBindings;
    return reflection;
}
