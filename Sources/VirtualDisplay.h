#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
@interface CGVirtualDisplayMode : NSObject
- (instancetype)initWithWidth:(NSUInteger)width height:(NSUInteger)height refreshRate:(CGFloat)refreshRate;
@property(readonly) NSUInteger width; @property(readonly) NSUInteger height; @property(readonly) CGFloat refreshRate;
@end
@interface CGVirtualDisplaySettings : NSObject
@property(retain) NSArray<CGVirtualDisplayMode*>* modes; @property unsigned int hiDPI;
@end
@interface CGVirtualDisplayDescriptor : NSObject
@property(retain) dispatch_queue_t queue; @property(retain) NSString* name;
@property unsigned int maxPixelsHigh; @property unsigned int maxPixelsWide; @property CGSize sizeInMillimeters;
@property unsigned int productID; @property unsigned int vendorID; @property unsigned int serialNum;
@property(copy) void (^terminationHandler)(id, id);
@end
@interface CGVirtualDisplay : NSObject
- (instancetype)initWithDescriptor:(CGVirtualDisplayDescriptor*)descriptor;
- (BOOL)applySettings:(CGVirtualDisplaySettings*)settings;
@property(readonly) CGDirectDisplayID displayID;
@end
