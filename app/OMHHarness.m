//
//  OMHHarness.m
//  OMH
//

#import "OMHHarness.h"
#import "OMHPortAllocator.h"
#import "OMHReadinessProbe.h"
#import "OMHGuestLauncher.h"
#import "OMHStartupMetrics.h"
#import "OMHProviderCredentials.h"

NSNotificationName const OMHHarnessStateDidChangeNotification = @"OMHHarnessStateDidChangeNotification";
static NSString *const kExpectedStartupKey = @"OMHExpectedStartupDuration";
static const NSTimeInterval kDefaultExpectedStartup = 25;
static NSString *const kRecentFailuresKey = @"OMHHarnessRecentFailures.1";
static const NSTimeInterval kPersistentFailureWindow = 10 * 60;

NSString *OMHHarnessStateName(OMHHarnessState state) {
    switch (state) {
        case OMHHarnessStateIdle: return @"idle";
        case OMHHarnessStateStarting: return @"starting";
        case OMHHarnessStateReady: return @"ready";
        case OMHHarnessStateRestarting: return @"restarting";
        case OMHHarnessStateFailed: return @"failed";
        case OMHHarnessStateStopped: return @"stopped";
    }
    return @"?";
}

@interface OMHHarness ()
@property (nonatomic) id<OMHGuestProcessLauncher> launcher;
@property (nonatomic, readwrite) OMHHarnessState state;
@property (nonatomic, readwrite) uint16_t port;
@property (nonatomic, readwrite) OMHLogBuffer *log;
@property (nonatomic, readwrite) NSUInteger restartCount;
@property (nonatomic, readwrite, nullable) NSString *lastError;
@property (nonatomic, readwrite) int guestPid;
@property (nonatomic, readwrite) NSTimeInterval lastStartupDuration;
@property (nonatomic) NSUInteger consecutiveCrashes;
@property (nonatomic, readwrite) NSUInteger launchGeneration;
#if TARGET_OS_SIMULATOR
@property (nonatomic) BOOL didStartHealthControl;
@property (nonatomic, nullable) OMHReadinessProbe *healthControlProbe;
#endif
@property (nonatomic) NSTimeInterval lastMCPRecoveryUptime;
@property (nonatomic, nullable) OMHReadinessProbe *probe;
@property (nonatomic) BOOL userStopped;
@property (nonatomic) NSDate *lastLaunchAt;
@property (nonatomic) BOOL healthCheckInFlight;
@property (nonatomic) NSMutableArray<void (^)(BOOL)> *healthCheckCompletions;
@property (nonatomic) BOOL tracksPersistentFailures;
@property (nonatomic, copy) NSString *startupKey;
@property (nonatomic, copy) NSString *failureKey;
- (instancetype)initWithLauncher:(id<OMHGuestProcessLauncher>)launcher dashboard:(BOOL)dashboard;
@end

@implementation OMHHarness

+ (instancetype)shared {
    static OMHHarness *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[OMHHarness alloc] initWithLauncher:[OMHGuestLauncher new]];
    });
    return shared;
}

+ (instancetype)dashboard {
    static OMHHarness *dashboard;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dashboard = [[OMHHarness alloc] initWithLauncher:[OMHGuestLauncher new] dashboard:YES];
    });
    return dashboard;
}

- (instancetype)initWithLauncher:(id<OMHGuestProcessLauncher>)launcher {
    return [self initWithLauncher:launcher dashboard:NO];
}

- (instancetype)initWithLauncher:(id<OMHGuestProcessLauncher>)launcher dashboard:(BOOL)dashboard {
    if (self = [super init]) {
        _launcher = launcher;
        _log = dashboard ? [[OMHLogBuffer alloc] initWithCapacity:200] : [[OMHLogBuffer alloc] initPersistentWithCapacity:1000];
        _startupKey = dashboard ? @"OMHDashboardStartupDuration" : kExpectedStartupKey;
        _failureKey = dashboard ? @"OMHDashboardRecentFailures.1" : kRecentFailuresKey;
        _serverExecutable = dashboard ? @"/usr/local/bin/omh-dashboard" : @"/usr/local/bin/opencode-serve";
        _extraEnvironment = @{};
        _preferredPort = dashboard ? 4177 : 3080;
        _startupTimeout = 240;
        _maxConsecutiveCrashes = 4;
        _state = OMHHarnessStateIdle;
        _healthCheckCompletions = [NSMutableArray array];
        _tracksPersistentFailures = [launcher isKindOfClass:OMHGuestLauncher.class];
    }
    return self;
}

- (NSTimeInterval)expectedStartupDuration {
    double stored = [NSUserDefaults.standardUserDefaults doubleForKey:self.startupKey];
    return stored > 1 ? stored : kDefaultExpectedStartup;
}

- (NSDate *)launchStartedAt {
    return self.state == OMHHarnessStateStarting ? self.lastLaunchAt : nil;
}

- (NSURL *)baseURL {
    if (self.port == 0)
        return nil;
    return [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%u/", self.port]];
}

- (void)setState:(OMHHarnessState)state {
    if (_state == state)
        return;
    _state = state;
    [self.log append:[NSString stringWithFormat:@"[openmind-harness] state -> %@", OMHHarnessStateName(state)]];
    [NSNotificationCenter.defaultCenter postNotificationName:OMHHarnessStateDidChangeNotification object:self];
}

#pragma mark - Control

- (void)start {
    NSAssert(NSThread.isMainThread, @"start on main");
    self.userStopped = NO;
    if (self.state == OMHHarnessStateStarting || self.state == OMHHarnessStateReady)
        return;
    if (self.recentPersistentFailureCount >= self.maxConsecutiveCrashes) {
        self.lastError = @"The harness failed repeatedly across recent launches. Use Restart Harness to try again, or Repair Linux Environment if it continues.";
        [self.log append:@"[openmind-harness] persistent crash-loop fuse is open"];
        self.state = OMHHarnessStateFailed;
        return;
    }
    self.consecutiveCrashes = 0;
    [self launch];
}

- (void)stop {
    NSAssert(NSThread.isMainThread, @"stop on main");
    self.userStopped = YES;
    [self retireGuestProcess];
    self.state = OMHHarnessStateStopped;
}

- (void)retireGuestProcess {
    self.launchGeneration++;
    [self.probe cancel];
    self.probe = nil;
    if (self.guestPid > 0) {
        [self.launcher killProcess:self.guestPid signal:SIGTERM];
        self.guestPid = 0;
    }
}

- (BOOL)recoverMCPRuntimeForGeneration:(NSUInteger)generation {
    NSAssert(NSThread.isMainThread, @"MCP recovery on main");
    if (![self.serverExecutable hasSuffix:@"/opencode-serve"] ||
        self.state != OMHHarnessStateReady || generation != self.launchGeneration || self.userStopped)
        return NO;
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (self.lastMCPRecoveryUptime > 0 && now - self.lastMCPRecoveryUptime < 600)
        return NO;
    self.lastMCPRecoveryUptime = now;
    [self.log append:@"[openmind-harness] recovering OpenCode after two MCP health timeouts"];
    [self retireGuestProcess];
    [self scheduleRelaunchAfterFailure];
    return YES;
}

- (void)restart {
    NSAssert(NSThread.isMainThread, @"restart on main");
    [self.log append:@"[openmind-harness] restart requested"];
    [self retireGuestProcess];
    self.userStopped = NO;
    self.consecutiveCrashes = 0;
    [self clearPersistentFailures];
    self.restartCount++;
    NSUInteger generation = self.launchGeneration;
    self.state = OMHHarnessStateRestarting;
    // Give the old process a moment to release the port.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!self.userStopped && self.launchGeneration == generation)
            [self launch];
    });
}

#if TARGET_OS_SIMULATOR
// XCTest control: same supervised guest, only the global health route.
// Never restart the process or touch the workspace from this observer.
- (void)sampleHealthControl:(NSURL *)url generation:(NSUInteger)generation
                        pid:(int)pid start:(NSTimeInterval)start index:(NSUInteger)index {
    if (generation != self.launchGeneration || self.state != OMHHarnessStateReady || self.guestPid != pid) {
        [self.log append:@"[openmind-harness] health-only control: original OpenCode launch changed"];
        return;
    }
    self.healthControlProbe = [[OMHReadinessProbe alloc] initWithURL:url interval:1 timeout:8];
    __weak typeof(self) weakSelf = self;
    [self.healthControlProbe startWithHandler:^(BOOL ready, NSTimeInterval elapsed) {
        typeof(self) self = weakSelf;
        if (!self) return;
        self.healthControlProbe = nil;
        if (generation != self.launchGeneration || self.guestPid != pid) {
            [self.log append:@"[openmind-harness] health-only control: original OpenCode launch changed"];
            return;
        }
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        [self.log append:[NSString stringWithFormat:
            @"[openmind-harness] health-only control: sample=%lu pid=%d age=%.1fs healthy=%@",
            (unsigned long)index, pid, now - start, ready ? @"yes" : @"no"]];
        if (index == 5) return;
        NSTimeInterval next = start + 48.0 * (index + 1);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MAX(0, next - now) * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf sampleHealthControl:url generation:generation pid:pid start:start index:index + 1];
        });
    }];
}
#endif

- (void)launch {
    self.launchGeneration++;
    NSUInteger generation = self.launchGeneration;

    // Keep the previous port if it is still free so a restart lands on the
    // same URL; otherwise pick a fresh one.
    uint16_t port = self.port;
    if (port == 0 || ![OMHPortAllocator isLoopbackPortFree:port])
        port = [OMHPortAllocator freeLoopbackPortStartingAt:self.preferredPort span:20];
    if (port == 0) {
        self.lastError = [NSString stringWithFormat:@"No free loopback port between %u and %u.", self.preferredPort, self.preferredPort + 19];
        [self.log append:[@"[openmind-harness] " stringByAppendingString:self.lastError]];
        self.state = OMHHarnessStateFailed;
        return;
    }
    self.port = port;
    self.lastError = nil;
    self.lastLaunchAt = NSDate.date;
    self.state = OMHHarnessStateStarting;

    NSMutableDictionary *env = [self.extraEnvironment mutableCopy];
    // Only pass credentials to the guest process at launch; never log the values.
    [env addEntriesFromDictionary:[OMHProviderCredentials environment]];
    env[@"OMH_PORT"] = [NSString stringWithFormat:@"%u", port];
    [self.log append:[NSString stringWithFormat:@"[openmind-harness] launching %@ on port %u", self.serverExecutable, port]];

    __weak typeof(self) weakSelf = self;
    int pid = [self.launcher launchExecutable:self.serverExecutable
                                    arguments:@[]
                                  environment:env
                                         line:^(NSString *line, BOOL isStdErr) {
        [weakSelf.log append:line];
    } exit:^(int exitCode) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf processExitedWithCode:exitCode generation:generation];
        });
    }];
    if (pid < 0) {
        self.lastError = [NSString stringWithFormat:@"Could not start %@ (error %d).", self.serverExecutable, pid];
        [self.log append:[@"[openmind-harness] " stringByAppendingString:self.lastError]];
        self.guestPid = 0;
        [self scheduleRelaunchAfterFailure];
        return;
    }
    self.guestPid = pid;
    [self.log append:[NSString stringWithFormat:@"[openmind-harness] guest pid %d", pid]];

    // A shorter interval trims up to 250 ms from the visible startup tail
    // without adding meaningful work during the roughly 20-second guest boot.
    // The dashboard is only ready when the real runtime state API answers
    // successfully, not merely when an unrelated loopback listener returns 405.
    NSURL *readinessURL = self.baseURL;
    BOOL probingOpenCode = [self.serverExecutable hasSuffix:@"/opencode-serve"];
    if (probingOpenCode)
        readinessURL = [NSURL URLWithString:@"global/health" relativeToURL:self.baseURL].absoluteURL;
    else if ([self.serverExecutable hasSuffix:@"/omh-dashboard"])
        readinessURL = [NSURL URLWithString:@"api/state" relativeToURL:self.baseURL].absoluteURL;
    self.probe = [[OMHReadinessProbe alloc] initWithURL:readinessURL interval:0.25 timeout:self.startupTimeout];
    [self.probe startWithHandler:^(BOOL ready, NSTimeInterval elapsed) {
        typeof(self) self = weakSelf;
        if (self == nil || generation != self.launchGeneration)
            return;
        if (ready) {
            self.lastStartupDuration = elapsed;
            // Smooth the estimate for next time (EMA, weight on the new sample).
            double prev = [NSUserDefaults.standardUserDefaults doubleForKey:self.startupKey];
            double next = prev > 1 ? prev * 0.5 + elapsed * 0.5 : elapsed;
            [NSUserDefaults.standardUserDefaults setDouble:next forKey:self.startupKey];
            self.consecutiveCrashes = 0;
            [self clearPersistentFailures];
            [self.log append:[NSString stringWithFormat:@"[openmind-harness] server answered after %.1fs", elapsed]];
            if (probingOpenCode)
                [self.log append:@"[openmind-harness] OpenCode global health verified before MCP access"];
            [OMHStartupMetrics.shared mark:@"harness_ready"];
            self.state = OMHHarnessStateReady;
#if TARGET_OS_SIMULATOR
            // Only the first launch is the control. Never confuse a
            // later successful auto-restart with continuous health.
            if (probingOpenCode && !self.didStartHealthControl &&
                [NSProcessInfo.processInfo.arguments containsObject:@"--omh-test-health-control"]) {
                self.didStartHealthControl = YES;
                [self sampleHealthControl:readinessURL generation:generation pid:pid
                                    start:NSProcessInfo.processInfo.systemUptime index:0];
            }
#endif
        } else if (self.state == OMHHarnessStateStarting) {
            self.lastError = [NSString stringWithFormat:@"The harness did not answer within %.0f seconds.", self.startupTimeout];
            [self.log append:[@"[openmind-harness] " stringByAppendingString:self.lastError]];
            self.launchGeneration++;   // the kill below must not count as a second failure
            if (self.guestPid > 0)
                [self.launcher killProcess:self.guestPid signal:SIGKILL];
            self.guestPid = 0;
            [self scheduleRelaunchAfterFailure];
        }
    }];
}

- (void)processExitedWithCode:(int)exitCode generation:(NSUInteger)generation {
    if (generation != self.launchGeneration)
        return; // an older incarnation; already superseded
    self.guestPid = 0;
    // Retire this launch before cancelling its probe so the probe's handler
    // does not count the same death as a startup timeout too.
    self.launchGeneration++;
    [self.probe cancel];
    self.probe = nil;
    if (self.userStopped) {
        self.state = OMHHarnessStateStopped;
        return;
    }
    self.lastError = [NSString stringWithFormat:@"%@ exited with code %d.", self.serverExecutable, exitCode];
    [self.log append:[@"[openmind-harness] " stringByAppendingString:self.lastError]];
    // A long-lived server that dies is a fresh incident, not a crash loop.
    if (-self.lastLaunchAt.timeIntervalSinceNow > 120)
        self.consecutiveCrashes = 0;
    [self scheduleRelaunchAfterFailure];
}

- (void)scheduleRelaunchAfterFailure {
    self.consecutiveCrashes++;
    [self recordPersistentFailure];
    if (self.consecutiveCrashes > self.maxConsecutiveCrashes) {
        [self.log append:@"[openmind-harness] giving up after repeated failures"];
        self.state = OMHHarnessStateFailed;
        return;
    }
    NSTimeInterval delay = MIN(pow(2, (double) (self.consecutiveCrashes - 1)), 30);
    [self.log append:[NSString stringWithFormat:@"[openmind-harness] relaunching in %.0fs (attempt %lu/%lu)", delay,
                      (unsigned long) self.consecutiveCrashes, (unsigned long) self.maxConsecutiveCrashes]];
    self.state = OMHHarnessStateRestarting;
    self.restartCount++;
    NSUInteger generation = self.launchGeneration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t) (delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.userStopped || generation != self.launchGeneration)
            return;
        [self launch];
    });
}

- (NSArray<NSDate *> *)recentPersistentFailures {
    if (!self.tracksPersistentFailures) return @[];
    NSArray *raw = [NSUserDefaults.standardUserDefaults arrayForKey:self.failureKey] ?: @[];
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-kPersistentFailureWindow];
    return [raw filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id value, NSDictionary *bindings) {
        return [value isKindOfClass:NSDate.class] && [value compare:cutoff] != NSOrderedAscending;
    }]];
}

- (NSUInteger)recentPersistentFailureCount {
    return self.recentPersistentFailures.count;
}

- (void)recordPersistentFailure {
    if (!self.tracksPersistentFailures) return;
    NSMutableArray *failures = [self.recentPersistentFailures mutableCopy];
    [failures addObject:NSDate.date];
    [NSUserDefaults.standardUserDefaults setObject:failures forKey:self.failureKey];
}

- (void)clearPersistentFailures {
    if (self.tracksPersistentFailures)
        [NSUserDefaults.standardUserDefaults removeObjectForKey:self.failureKey];
}

- (void)verifyAliveWithCompletion:(void (^)(BOOL))completion {
    if (self.state != OMHHarnessStateReady || self.baseURL == nil) {
        if (completion) completion(NO);
        return;
    }
    // Both UIApplicationDelegate and UISceneDelegate report foregrounding.
    // Coalesce them so one resume cannot race two failed probes into two
    // restarts (or make the loopback server do duplicate work while waking).
    if (completion)
        [self.healthCheckCompletions addObject:[completion copy]];
    if (self.healthCheckInFlight)
        return;
    self.healthCheckInFlight = YES;
    NSUInteger generation = self.launchGeneration;
    NSURL *url = self.baseURL;
    __weak typeof(self) weakSelf = self;
    [OMHReadinessProbe checkURL:url timeout:5 completion:^(BOOL alive) {
        typeof(self) self = weakSelf;
        if (self == nil)
            return;
        self.healthCheckInFlight = NO;
        NSArray<void (^)(BOOL)> *completions = [self.healthCheckCompletions copy];
        [self.healthCheckCompletions removeAllObjects];
        BOOL stillCurrent = generation == self.launchGeneration && self.state == OMHHarnessStateReady;
        if (!alive && stillCurrent) {
            [self.log append:@"[openmind-harness] health check failed; restarting server"];
            [self restart];
        }
        for (void (^callback)(BOOL) in completions)
            callback(alive && stillCurrent);
    }];
}

@end
