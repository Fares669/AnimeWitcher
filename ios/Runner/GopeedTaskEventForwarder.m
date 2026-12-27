// Adapted from GopeedLab/gopeed (ui/flutter/ios/Runner/GopeedTaskEventForwarder.m,
// commit 663a74bfa0395396935bd264b2a0d6861c49db2f).
// Licensed under the GNU General Public License v3.0 (GPLv3).

#import "GopeedTaskEventForwarder.h"

#import <Libgopeed/Libgopeed.h>

#import "Runner-Swift.h"

static int64_t GopeedTaskEventMaskForType(NSString * _Nullable type) {
  if ([type isEqualToString:@"task.done"]) {
    return 1LL << 0;
  }
  if ([type isEqualToString:@"task.error"]) {
    return 1LL << 1;
  }
  if ([type isEqualToString:@"task.start"]) {
    return 1LL << 2;
  }
  if ([type isEqualToString:@"task.progress"]) {
    return 1LL << 3;
  }
  if ([type isEqualToString:@"task.pause"]) {
    return 1LL << 4;
  }
  if ([type isEqualToString:@"task.delete"]) {
    return 1LL << 5;
  }
  return 0;
}

@interface GopeedTaskEventForwarder () <LibgopeedTaskEventListener>

@property(nonatomic, strong) FlutterMethodChannel *channel;

@end

@interface GopeedInvokeResultForwarder : NSObject <LibgopeedInvokeResultListener>

@property(nonatomic, copy, nullable) FlutterResult result;

- (instancetype)initWithResult:(FlutterResult)result;

@end

@implementation GopeedInvokeResultForwarder

- (instancetype)initWithResult:(FlutterResult)result {
  self = [super init];
  if (self) {
    _result = [result copy];
  }
  return self;
}

- (void)onResult:(int64_t)requestID
         success:(BOOL)success
         payload:(NSString * _Nullable)payload {
  FlutterResult result = self.result;
  self.result = nil;
  if (result == nil) {
    return;
  }
  dispatch_async(dispatch_get_main_queue(), ^{
    if (success) {
      result(payload ?: @"");
    } else {
      result([FlutterError errorWithCode:@"ERROR"
                                 message:payload ?: @"InvokeAsync failed"
                                 details:nil]);
    }
  });
}

@end

@interface GopeedNativeInvokeResultForwarder : NSObject <LibgopeedInvokeResultListener>

@property(nonatomic, copy, nullable) GopeedNativeInvokeCompletion completion;

- (instancetype)initWithCompletion:(GopeedNativeInvokeCompletion)completion;

@end

@implementation GopeedNativeInvokeResultForwarder

- (instancetype)initWithCompletion:(GopeedNativeInvokeCompletion)completion {
  self = [super init];
  if (self) {
    _completion = [completion copy];
  }
  return self;
}

- (void)onResult:(int64_t)requestID
         success:(BOOL)success
         payload:(NSString * _Nullable)payload {
  GopeedNativeInvokeCompletion completion = self.completion;
  self.completion = nil;
  if (completion == nil) {
    return;
  }
  completion(success, payload ?: @"");
}

@end

@implementation GopeedTaskEventForwarder

- (instancetype)initWithChannel:(FlutterMethodChannel *)channel {
  self = [super init];
  if (self) {
    _channel = channel;
    _flutterEventMask = 0;
  }
  return self;
}

- (void)onTaskEvent:(NSString * _Nullable)payload {
  NSString *arguments = payload ?: @"";
  NSData *data = [arguments dataUsingEncoding:NSUTF8StringEncoding];
  NSDictionary *json = nil;
  if (data) {
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([parsed isKindOfClass:[NSDictionary class]]) {
      json = parsed;
    }
  }

  NSString *type = [json[@"type"] isKindOfClass:[NSString class]] ? json[@"type"] : nil;
  NSString *taskID = [json[@"taskId"] isKindOfClass:[NSString class]] ? json[@"taskId"] : nil;
  NSString *groupID = [json[@"groupId"] isKindOfClass:[NSString class]] ? json[@"groupId"] : nil;

  BOOL continuedProcessingHandlesTask = NO;

  // iOS 26 system continued-processing Live Activity.
  if (@available(iOS 26.0, *)) {
    GopeedContinuedProcessingManager *manager = [GopeedContinuedProcessingManager shared];
    [manager handleTaskEventPayload:arguments];
    if ((taskID.length > 0 && [manager isHandlingTaskId:taskID]) ||
        (groupID.length > 0 && [manager isHandlingTaskId:groupID])) {
      continuedProcessingHandlesTask = YES;
    }
  }

  // When BGCPT is not handling the task, display Gopeed's custom ActivityKit Live Activity.
  if (!continuedProcessingHandlesTask) {
    [[GopeedLiveActivityManager shared] handleTaskEventPayload:arguments];
  }

  int64_t eventBit = GopeedTaskEventMaskForType(type);
  if (eventBit == 0 || (eventBit & self.flutterEventMask) == 0) {
    return;
  }

  FlutterMethodChannel *channel = self.channel;
  dispatch_async(dispatch_get_main_queue(), ^{
    [channel invokeMethod:@"taskEvent" arguments:arguments];
  });
}

@end

void GopeedSubscribeTaskEventsWithForwarder(
    int64_t combinedMask,
    int64_t flutterMask,
    GopeedTaskEventForwarder * _Nullable listener) {
  if (listener != nil) {
    listener.flutterEventMask = flutterMask;
  }
  LibgopeedSubscribeTaskEvents(combinedMask, combinedMask == 0 ? nil : listener);
}

void GopeedInvokeAsyncWithResult(
    NSString *method,
    NSString *path,
    NSString *query,
    NSString *body,
    int64_t requestID,
    FlutterResult result) {
  GopeedInvokeResultForwarder *forwarder =
      [[GopeedInvokeResultForwarder alloc] initWithResult:result];
  LibgopeedInvokeAsync(method, path, query, body, requestID, forwarder);
}

void GopeedInvokeAsyncNative(
    NSString *method,
    NSString *path,
    NSString *query,
    NSString *body,
    GopeedNativeInvokeCompletion completion) {
  if (completion == nil) {
    return;
  }
  GopeedNativeInvokeResultForwarder *forwarder =
      [[GopeedNativeInvokeResultForwarder alloc] initWithCompletion:completion];
  LibgopeedInvokeAsync(method, path, query, body, 0, forwarder);
}
