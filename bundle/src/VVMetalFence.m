// MTLFence (WI-29.009).
#import "VVMetalFence.h"

@implementation VVMetalFence {
    id<MTLDevice> _device;
}

@synthesize label = _label;

- (instancetype)initWithDevice:(id<MTLDevice>)device
{
    self = [super init];
    if (self != nil) {
        _device = device;
    }
    return self;
}

- (id<MTLDevice>)device
{
    return _device;
}

@end
