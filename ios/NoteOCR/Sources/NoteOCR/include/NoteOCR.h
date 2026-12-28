#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface NoteOCRSession : NSObject
- (nullable instancetype)initWithPath:(NSString *)path error:(NSError **)error;
- (nullable instancetype)initWithPath:(NSString *)path preferCoreML:(BOOL)preferCoreML error:(NSError **)error;
- (nullable instancetype)initWithPath:(NSString *)path coreMLWidth:(NSInteger)width error:(NSError **)error;
- (nullable NSData *)run:(NSMutableData *)pixels width:(NSInteger)width height:(NSInteger)height
                 classes:(NSInteger)classes error:(NSError **)error;
@end
/// Serial, offline inference. Input is a row-major sequence of 17 int32 values per step.
@interface NoteVoice : NSObject
- (nullable instancetype)initWithDirectory:(NSString *)directory cantonese:(BOOL)cantonese;
- (nullable NSData *)render:(NSData *)rows cancelled:(BOOL (^)(void))cancelled;
@end
NS_ASSUME_NONNULL_END
