//
//  OMHReadinessProbe.m
//  OMH
//

#import "OMHReadinessProbe.h"
#import <CoreFoundation/CoreFoundation.h>

// A redirect must not stand in for the local OpenCode health endpoint.
@interface OMHReadinessNoRedirect : NSObject <NSURLSessionTaskDelegate>
@end
@implementation OMHReadinessNoRedirect
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request
    completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    completionHandler(nil);
}
@end

@interface OMHReadinessProbe ()
@property (nonatomic) NSURL *url;
@property (nonatomic) NSTimeInterval interval;
@property (nonatomic) NSTimeInterval timeout;
@property (nonatomic, copy, nullable) OMHReadinessHandler handler;
@property (nonatomic) NSDate *startedAt;
@property (nonatomic) NSUInteger generation;
@property (nonatomic, readwrite, getter=isRunning) BOOL running;
@end

@implementation OMHReadinessProbe

+ (NSURLSession *)ephemeralSessionRequiringOpenCodeHealth:(BOOL)requiresOpenCodeHealth {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = 3;
    config.timeoutIntervalForResource = 3;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalAndRemoteCacheData;
    config.waitsForConnectivity = NO;
    if (requiresOpenCodeHealth)
        return [NSURLSession sessionWithConfiguration:config delegate:[OMHReadinessNoRedirect new] delegateQueue:nil];
    return [NSURLSession sessionWithConfiguration:config];
}

- (instancetype)initWithURL:(NSURL *)url interval:(NSTimeInterval)interval timeout:(NSTimeInterval)timeout {
    if (self = [super init]) {
        _url = url;
        _interval = MAX(interval, 0.05);
        _timeout = timeout;
        _session = [OMHReadinessProbe ephemeralSessionRequiringOpenCodeHealth:[url.path isEqualToString:@"/global/health"]];
    }
    return self;
}

- (void)startWithHandler:(OMHReadinessHandler)handler {
    NSAssert(NSThread.isMainThread, @"start on main");
    [self cancel];
    self.handler = handler;
    self.startedAt = NSDate.date;
    self.running = YES;
    self.generation++;
    [self probeWithGeneration:self.generation];
}

- (void)cancel {
    NSAssert(NSThread.isMainThread, @"cancel on main");
    if (!self.running)
        return;
    self.running = NO;
    self.generation++;
    OMHReadinessHandler handler = self.handler;
    self.handler = nil;
    if (handler)
        handler(NO, -self.startedAt.timeIntervalSinceNow);
}

- (void)finish:(BOOL)ready {
    if (!self.running)
        return;
    self.running = NO;
    self.generation++;
    OMHReadinessHandler handler = self.handler;
    self.handler = nil;
    if (handler)
        handler(ready, -self.startedAt.timeIntervalSinceNow);
}

- (void)probeWithGeneration:(NSUInteger)generation {
    if (generation != self.generation || !self.running)
        return;
    if (self.timeout > 0 && -self.startedAt.timeIntervalSinceNow > self.timeout) {
        [self finish:NO];
        return;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:self.url];
    req.HTTPMethod = @"GET";
    req.cachePolicy = NSURLRequestReloadIgnoringLocalAndRemoteCacheData;
    const BOOL requiresOpenCodeHealth = [req.URL.path isEqualToString:@"/global/health"];
    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL ok = NO;
        if ([response isKindOfClass:NSHTTPURLResponse.class]) {
            NSInteger code = ((NSHTTPURLResponse *) response).statusCode;
            // A 404/405 can come from an unrelated listener or an unready
            // guest server. Require a successful endpoint response.
            ok = code >= 200 && code < 400;
            if (requiresOpenCodeHealth) {
                // The root UI can respond while the OpenCode HTTP service is not usable.
                // Only the expected 200/healthy:true JSON counts; a placeholder or a
                // response forwarded to another endpoint is not readiness.
                id payload = code == 200 && data.length > 0 && data.length <= 16384
                    ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
                id healthy = [payload isKindOfClass:NSDictionary.class] ? [(NSDictionary *)payload objectForKey:@"healthy"] : nil;
                ok = !error && [response.URL isEqual:req.URL] &&
                    [healthy isKindOfClass:NSNumber.class] &&
                    CFGetTypeID((__bridge CFTypeRef)healthy) == CFBooleanGetTypeID() &&
                    [(NSNumber *)healthy boolValue];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (self == nil || generation != self.generation || !self.running)
                return;
            if (ok) {
                [self finish:YES];
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (self.interval * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf probeWithGeneration:generation];
            });
        });
    }];
    [task resume];
}

+ (void)checkURL:(NSURL *)url timeout:(NSTimeInterval)timeout completion:(void (^)(BOOL))completion {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.timeoutIntervalForRequest = timeout;
    config.timeoutIntervalForResource = timeout;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalAndRemoteCacheData;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"GET";
    [[session dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        BOOL ok = NO;
        if ([response isKindOfClass:NSHTTPURLResponse.class])
            ok = ((NSHTTPURLResponse *) response).statusCode >= 200 && ((NSHTTPURLResponse *) response).statusCode < 400;
        dispatch_async(dispatch_get_main_queue(), ^{ completion(ok); });
        [session finishTasksAndInvalidate];
    }] resume];
}

@end
