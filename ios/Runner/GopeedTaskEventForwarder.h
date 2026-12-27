// Adapted from GopeedLab/gopeed (ui/flutter/ios/Runner/GopeedTaskEventForwarder.h,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

#import <Flutter/Flutter.h>

NS_ASSUME_NONNULL_BEGIN

@interface GopeedTaskEventForwarder : NSObject

@property(atomic, assign) int64_t flutterEventMask;

- (instancetype)initWithChannel:(FlutterMethodChannel *)channel NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

FOUNDATION_EXPORT void GopeedSubscribeTaskEventsWithForwarder(
    int64_t combinedMask,
    int64_t flutterMask,
    GopeedTaskEventForwarder * _Nullable listener);

typedef void (^GopeedNativeInvokeCompletion)(
    BOOL success,
    NSString *payload);

FOUNDATION_EXPORT void GopeedInvokeAsyncNative(
    NSString *method,
    NSString *path,
    NSString *query,
    NSString *body,
    GopeedNativeInvokeCompletion completion);

FOUNDATION_EXPORT void GopeedInvokeAsyncWithResult(
    NSString *method,
    NSString *path,
    NSString *query,
    NSString *body,
    int64_t requestID,
    FlutterResult result);

NS_ASSUME_NONNULL_END
