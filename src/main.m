#import "krw.h"
// Bring-up diagnostic for the A14-native carrier; see docs in a14_capture.h.
#import "a14_capture.h"

#import <UIKit/UIKit.h>
#import <sys/sysctl.h>

static NSString *SystemValue(const char *name)
{
    size_t size = 0;
    if (sysctlbyname(name, NULL, &size, NULL, 0) != 0 || size < 2) {
        return @"?";
    }

    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (sysctlbyname(name, data.mutableBytes, &size, NULL, 0) != 0) {
        return @"?";
    }
    return [NSString stringWithUTF8String:data.bytes] ?: @"?";
}

@interface TerminusViewController : UIViewController
@property(nonatomic) UITextView *output;
@property(nonatomic) UIButton *runButton;
@property(nonatomic) UIButton *captureButton;
@property(nonatomic) NSMutableArray<NSString *> *pendingLogs;
@property(nonatomic) BOOL logFlushPending;
@property(nonatomic) BOOL running;
@property(nonatomic) BOOL autoStarted;
@end

@implementation TerminusViewController

- (NSString *)headerText
{
    return [NSString stringWithFormat:
        @"Terminus\n%@ / %@\n\nTap RUN TESTS to initialize and verify kernel I/O.\n",
        SystemValue("hw.machine"), SystemValue("kern.osversion")];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.blackColor;

    self.output = [UITextView new];
    self.output.translatesAutoresizingMaskIntoConstraints = NO;
    self.output.backgroundColor = UIColor.blackColor;
    self.output.textColor = UIColor.whiteColor;
    self.output.font = [UIFont monospacedSystemFontOfSize:12
                                                   weight:UIFontWeightRegular];
    self.output.editable = NO;
    self.output.alwaysBounceVertical = YES;
    self.output.text = self.headerText;
    self.pendingLogs = [NSMutableArray array];

    self.runButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.runButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.runButton.backgroundColor = UIColor.whiteColor;
    self.runButton.tintColor = UIColor.blackColor;
    self.runButton.titleLabel.font = [UIFont monospacedSystemFontOfSize:14
                                                               weight:UIFontWeightSemibold];
    [self.runButton setTitle:@"RUN TESTS" forState:UIControlStateNormal];
    [self.runButton addTarget:self action:@selector(run)
             forControlEvents:UIControlEventTouchUpInside];

    // A sideloaded app cannot be given a launch argument from the home screen,
    // so --a14-capture needs a button. Kept separate from RUN TESTS on
    // purpose: that stays a pure verification path and must not mix a
    // bring-up diagnostic into its pass/fail.
    self.captureButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.captureButton.translatesAutoresizingMaskIntoConstraints = NO;
    self.captureButton.backgroundColor = UIColor.darkGrayColor;
    self.captureButton.tintColor = UIColor.whiteColor;
    self.captureButton.titleLabel.font = [UIFont monospacedSystemFontOfSize:13
                                                                    weight:UIFontWeightSemibold];
    [self.captureButton setTitle:@"CAPTURE A14 CARRIER"
                        forState:UIControlStateNormal];
    [self.captureButton addTarget:self action:@selector(capture)
                 forControlEvents:UIControlEventTouchUpInside];

    [self.view addSubview:self.output];
    [self.view addSubview:self.captureButton];
    [self.view addSubview:self.runButton];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.output.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.output.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor
                                                  constant:12],
        [self.output.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor
                                                   constant:-12],
        [self.output.bottomAnchor constraintEqualToAnchor:self.captureButton.topAnchor],
        [self.captureButton.leadingAnchor constraintEqualToAnchor:self.output.leadingAnchor],
        [self.captureButton.trailingAnchor constraintEqualToAnchor:self.output.trailingAnchor],
        [self.captureButton.heightAnchor constraintEqualToConstant:36],
        [self.runButton.topAnchor constraintEqualToAnchor:self.captureButton.bottomAnchor
                                                 constant:8],
        [self.runButton.leadingAnchor constraintEqualToAnchor:self.output.leadingAnchor],
        [self.runButton.trailingAnchor constraintEqualToAnchor:self.output.trailingAnchor],
        [self.runButton.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor
                                                    constant:-10],
        [self.runButton.heightAnchor constraintEqualToConstant:44],
    ]];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (self.autoStarted ||
        ![NSProcessInfo.processInfo.arguments containsObject:@"--auto"]) {
        return;
    }
    self.autoStarted = YES;
    [self run];
}

- (void)appendNow:(NSString *)line
{
    self.output.text = [self.output.text stringByAppendingFormat:@"%@\n", line];
    [self.output scrollRangeToVisible:NSMakeRange(self.output.text.length, 0)];
}

- (void)flushLogs
{
    if (!self.pendingLogs.count) return;
    [self appendNow:[self.pendingLogs componentsJoinedByString:@"\n"]];
    [self.pendingLogs removeAllObjects];
}

- (void)append:(NSString *)line
{
    if (!line.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self flushLogs];
        [self appendNow:line];
    });
}

- (void)appendLog:(NSString *)line
{
    if (!line.length) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.pendingLogs addObject:line];
        if (self.logFlushPending) return;
        self.logFlushPending = YES;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            self.logFlushPending = NO;
            [self flushLogs];
        });
    });
}

- (void)appendStage:(NSString *)title
{
    [self append:[NSString stringWithFormat:@"\n== %@ ==", title]];
}

- (void)setRunTitle:(NSString *)title
{
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.runButton setTitle:title forState:UIControlStateNormal];
    });
}

- (void)finish:(int)status
{
    dispatch_async(dispatch_get_main_queue(), ^{
        self.running = NO;
        self.runButton.enabled = status != KRWStatusOK;
        [self.runButton setTitle:status == KRWStatusOK ? @"PASS" : @"TRY AGAIN"
                         forState:UIControlStateNormal];
        self.captureButton.enabled = YES;
    });
}

// Log the ANE device properties the kernel publishes. Shared by the button and
// by --ane-properties; must run off the main thread.
- (void)performDeviceArchitectureLog
{
    [self appendStage:@"ANE PROPERTIES"];
    [self append:@"Reading the ANE device properties the kernel publishes. \
This is the value the A14 carrier question turns on."];
    NSError *propertyError = nil;
    BOOL read = KRWA14LogDeviceArchitecture(^(NSString *line) {
        [self appendLog:line];
    }, &propertyError);
    [self append:read
        ? @"Read complete. Compare TypeANEArchitectureTypeStr and \
ANECPUSubType against the iphone13,1-24B156 row (hwxCPUSubtype = 3, i.e. H12)."
        : [NSString stringWithFormat:@"Property read failed: %@",
            propertyError.localizedDescription ?: @"unknown"]];
    [self finish:read ? KRWStatusOK : KRWStatusPrimitiveFailed];
}

- (void)capture
{
    if (self.running) return;
    self.running = YES;
    self.runButton.enabled = NO;
    self.captureButton.enabled = NO;
    self.output.text = self.headerText;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        // Step 1: read what the kernel says the ANE is. Cheap, no side
        // effects, and it decides how to read step 2.
        [self appendStage:@"ANE PROPERTIES"];
        NSError *propertyError = nil;
        BOOL read = KRWA14LogDeviceArchitecture(^(NSString *line) {
            [self appendLog:line];
        }, &propertyError);
        if (!read) {
            [self append:[NSString stringWithFormat:
                @"Property read failed: %@",
                propertyError.localizedDescription ?: @"unknown"]];
        }

        // Step 2: ask the compiler for an artifact per candidate token.
        [self appendStage:@"A14 CAPTURE"];
        NSError *captureError = nil;
        BOOL captured = KRWA14CaptureNativeCarrier(
            nil, ^(NSString *line) {
                [self appendLog:line];
            }, &captureError);
        [self append:captured
            ? @"Captured. Pull the a14-capture-*.hwx files from this app's \
Documents folder (Files app / AFC) and inspect them with \
tools/model_building/inspect_desc_extended."
            : [NSString stringWithFormat:@"Capture failed: %@",
                captureError.localizedDescription ?: @"unknown"]];
        [self finish:(read || captured) ? KRWStatusOK : KRWStatusPrimitiveFailed];
    });
}

- (void)run
{
    if (self.running) return;
    self.running = YES;
    self.runButton.enabled = NO;
    self.output.text = self.headerText;
    [self.runButton setTitle:@"INITIALIZING" forState:UIControlStateNormal];
    [self appendStage:@"1/2  Initialize"];
    [self append:@"Resolving KASLR and preparing the kernel primitive."];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
        // Log the ANE device properties before touching the kernel primitive.
        // This is a read, not a patch: the A14 refusal hinges on which ANE
        // generation the device reports, and the kernel publishes that
        // directly. Needs no KASLR, safe on any target.
        if ([arguments containsObject:@"--ane-properties"]) {
            [self performDeviceArchitectureLog];
            return;
        }
        // Capture an A14-native carrier before touching the kernel primitive.
        // This exists because the clone transport discards the compiler's
        // output, so an A14 artifact cannot be obtained from a normal run.
        // It needs no kernel primitive and is safe to run on any target.
        if ([arguments containsObject:@"--a14-capture"]) {
            NSError *propertyError = nil;
            KRWA14LogDeviceArchitecture(^(NSString *line) {
                [self appendLog:line];
            }, &propertyError);
            [self appendStage:@"A14 CAPTURE"];
            NSError *captureError = nil;
            BOOL captured = KRWA14CaptureNativeCarrier(
                nil, ^(NSString *line) {
                    [self appendLog:line];
                }, &captureError);
            [self append:captured
                ? @"Captured. Pull the a14-capture-*.hwx files from this app's \
Documents folder (Files app / AFC) and inspect them with \
tools/model_building/inspect_desc_extended."
                : [NSString stringWithFormat:@"Capture failed: %@",
                    captureError.localizedDescription ?: @"unknown"]];
            [self finish:captured ? KRWStatusOK : KRWStatusPrimitiveFailed];
            return;
        }
        BOOL kaslrOnly = [arguments containsObject:@"--kaslr-only"];
        BOOL standardProofDuringInit =
            [arguments containsObject:@"--krw-proof"];
        BOOL bulkProofDuringInit =
            [arguments containsObject:@"--fast-bulk-rw-proof"];
        BOOL proofDuringInit = standardProofDuringInit || bulkProofDuringInit;
        krw_log_block_t logger = ^(NSString *line) {
            [self appendLog:line];
        };
        int status = krw_init(logger);

        if (status == KRWStatusSlideStaged) {
            if (kaslrOnly) {
                [self appendStage:@"PASS"];
                [self append:@"KASLR slide resolved and cached for this boot."];
                [self finish:KRWStatusOK];
                return;
            }
            [self append:@"KASLR slide cached. Continuing initialization."];
            status = krw_init(logger);
        }
        if (status != KRWStatusOK) {
            [self appendStage:@"FAIL"];
            [self append:krw_last_error() ?: @"Initialization failed."];
            [self finish:status];
            return;
        }

        NSString *machine = [SystemValue("hw.machine") lowercaseString];
        NSString *build = SystemValue("kern.osversion");
        // A zero read guard is reported only after this session has opened
        // its socket carrier and stopped ANE. Select its cleanup path from
        // that live state rather than from a fixed device name.
        KRWInfo sessionInfo = krw_info();
        BOOL stableSocket = sessionInfo.primitiveReadSize == sizeof(uint64_t) &&
            sessionInfo.sourceGuardSize == 0;
        NSString *suite = @"kernel I/O conformance";
        if (stableSocket) {
            suite = @"stable socket regression";
        } else if (bulkProofDuringInit) {
            suite = @"bulk regression";
        } else if ([machine isEqualToString:@"iphone19,4"] &&
                   [build isEqualToString:@"24A94425"]) {
            suite = @"libkrw conformance";
        }
        if (stableSocket || !proofDuringInit) {
            [self setRunTitle:@"TESTING"];
            [self appendStage:[NSString stringWithFormat:@"2/2  %@", suite]];
            [self append:stableSocket ?
                @"Checking a kernel read, write, restore, and 128 socket reads." :
                @"Verifying read, write, allocation and exact restore."];
            status = krw_run_probe();
            if (status != KRWStatusOK) {
                NSString *proofError = [krw_last_error() copy];
                if (stableSocket) {
                    int closeStatus = krw_deinit();
                    if (closeStatus != KRWStatusOK) {
                        [self append:[NSString stringWithFormat:
                            @"Cleanup failed: %@", krw_last_error()]];
                    }
                }
                [self appendStage:@"FAIL"];
                [self append:proofError ?: @"Conformance failed."];
                [self finish:status];
                return;
            }
        }

        KRWInfo info = krw_info();
        if (stableSocket) {
            status = krw_deinit();
            if (status != KRWStatusOK) {
                [self appendStage:@"FAIL"];
                [self append:[NSString stringWithFormat:
                    @"Socket cleanup failed: %@", krw_last_error()]];
                [self finish:status];
                return;
            }
        }
        [self appendStage:@"PASS"];
        [self append:[NSString stringWithFormat:@"%@ passed.", suite]];
        [self append:[NSString stringWithFormat:
            @"Kernel base: %#llx\nKernel slide: %#llx\nCapabilities: %#llx",
            info.kernelBase, info.kernelSlide, info.capabilities]];
        [self finish:KRWStatusOK];
    });
}

@end


@interface TerminusSceneDelegate : UIResponder <UIWindowSceneDelegate>
@property(nonatomic) UIWindow *window;
@end

@implementation TerminusSceneDelegate

- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)options
{
    (void)session;
    (void)options;
    if (![scene isKindOfClass:UIWindowScene.class]) return;

    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    self.window.rootViewController = [TerminusViewController new];
    [self.window makeKeyAndVisible];
}

@end


@interface TerminusAppDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation TerminusAppDelegate

- (BOOL)application:(UIApplication *)application
    didFinishLaunchingWithOptions:(NSDictionary *)options
{
    (void)options;
    application.idleTimerDisabled = YES;
    return YES;
}

@end


int main(int argc, char *argv[])
{
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil,
            NSStringFromClass(TerminusAppDelegate.class));
    }
}
