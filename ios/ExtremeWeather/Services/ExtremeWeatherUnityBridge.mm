#import "ExtremeWeatherUnityBridge.h"

#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>

#if __has_include(<UnityFramework/UnityFramework.h>)
#import <UnityFramework/UnityFramework.h>
#define EXTREME_WEATHER_HAS_UNITY_FRAMEWORK 1
#else
#define EXTREME_WEATHER_HAS_UNITY_FRAMEWORK 0
#endif

static NSString *const ExtremeWeatherUnityDidDismissNotificationName =
    @"ExtremeWeatherUnityDidDismiss";

@interface ExtremeWeatherUnityBridge ()
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
<UnityFrameworkListener>
@property(nonatomic, strong, nullable) UnityFramework *unityFramework;
#endif
@property(nonatomic, strong, nullable) UIWindow *nativeWindow;
@property(nonatomic, strong, nullable) UIButton *closeButton;
@property(nonatomic, copy) NSString *activeMode;
@property(nonatomic, copy, nullable, readwrite) NSString *lastErrorMessage;
@end

@implementation ExtremeWeatherUnityBridge

+ (instancetype)shared
{
    static ExtremeWeatherUnityBridge *bridge;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        bridge = [[ExtremeWeatherUnityBridge alloc] init];
    });
    return bridge;
}

- (instancetype)init
{
    self = [super init];
    if (self) {
        _activeMode = @"live3d";
    }
    return self;
}

- (BOOL)isAvailable
{
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
    NSString *path = [[NSBundle mainBundle].bundlePath
        stringByAppendingPathComponent:@"Frameworks/UnityFramework.framework"];
    return [[NSFileManager defaultManager] fileExistsAtPath:path];
#else
    return NO;
#endif
}

- (BOOL)presentMode:(NSString *)mode
{
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
    NSAssert([NSThread isMainThread], @"Unity must be presented on the main thread.");
    if (![self isAvailable]) {
        self.lastErrorMessage = @"UnityFrameworkがアプリに組み込まれていません。";
        return NO;
    }

    self.lastErrorMessage = nil;
    self.activeMode = mode.length > 0 ? mode : @"live3d";
    self.nativeWindow = [self activeApplicationWindow];

    if (self.unityFramework == nil) {
        NSString *frameworkPath = [[NSBundle mainBundle].bundlePath
            stringByAppendingPathComponent:@"Frameworks/UnityFramework.framework"];
        NSBundle *frameworkBundle = [NSBundle bundleWithPath:frameworkPath];
        NSError *loadError = nil;
        if (frameworkBundle == nil ||
            (![frameworkBundle isLoaded] &&
             ![frameworkBundle loadAndReturnError:&loadError])) {
            self.lastErrorMessage = loadError.localizedDescription
                ?: @"UnityFrameworkを読み込めませんでした。";
            return NO;
        }

        Class frameworkClass = frameworkBundle.principalClass;
        UnityFramework *framework = [frameworkClass getInstance];
        if (framework == nil) {
            self.lastErrorMessage = @"Unityランタイムを初期化できませんでした。";
            return NO;
        }

        self.unityFramework = framework;
        // Xcode's Debug Dylib moves app code out of the Mach-O executable, so
        // directly referring to _mh_execute_header can become an unresolved
        // symbol. dyld always exposes the real host executable header.
        [framework setExecuteHeader:(const MachHeader *)_dyld_get_image_header(0)];
        [framework setDataBundleId:"com.unity3d.framework"];
        [framework registerFrameworkListener:self];
        char *arguments[] = {(char *)"ExtremeWeather", NULL};
        [framework runEmbeddedWithArgc:1
                                  argv:arguments
                         appLaunchOpts:@{}];
    } else {
        [self.unityFramework showUnityWindow];
    }

    [self installCloseButtonWhenReady];
#if TARGET_OS_SIMULATOR
    NSString *visibleMode = @"visible-simulator";
#else
    NSString *visibleMode = @"visible-device";
#endif
    [self sendHostVisibility:visibleMode afterDelay:0.12];
    [self sendHostVisibility:visibleMode afterDelay:0.65];
    [self sendActiveModeAfterDelay:0.35];
    [self sendActiveModeAfterDelay:1.2];
    [self sendActiveModeAfterDelay:2.8];
    return YES;
#else
    self.lastErrorMessage = @"このビルドにはUnity統合が含まれていません。";
    return NO;
#endif
}

- (void)dismiss
{
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
    // UnityPause currently dereferences a null PlayerConnection pointer in
    // the translated x86_64 iOS Simulator runtime. Keep UaaL loaded, but stop
    // rendering before hiding its window; SetHostVisibility also throttles
    // the hidden runtime to 5 fps.
    [self.unityFramework
        sendMessageToGOWithName:"ArcGIS Live Weather Map"
                    functionName:"SetHostVisibility"
                         message:"hidden"];
    UIWindow *unityWindow = self.unityFramework.appController.window;
    unityWindow.hidden = YES;
#endif
    [self.closeButton removeFromSuperview];
    self.closeButton = nil;
    self.nativeWindow.hidden = NO;
    [self.nativeWindow makeKeyAndVisible];
    [NSNotificationCenter.defaultCenter
        postNotificationName:ExtremeWeatherUnityDidDismissNotificationName
                      object:nil];
}

- (void)sendDiagnosticCommand:(NSString *)command
{
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
    if (self.unityFramework == nil || command.length == 0) {
        return;
    }
    [self.unityFramework
        sendMessageToGOWithName:"ArcGIS Live Weather Map"
                    functionName:"SetDiagnosticCommand"
                         message:command.UTF8String];
#endif
}

- (void)sendHostVisibility:(NSString *)visibility afterDelay:(NSTimeInterval)delay
{
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (strongSelf.unityFramework == nil) {
                return;
            }
            [strongSelf.unityFramework
                sendMessageToGOWithName:"ArcGIS Live Weather Map"
                            functionName:"SetHostVisibility"
                                 message:visibility.UTF8String];
        });
#endif
}

- (UIWindow *)activeApplicationWindow
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) {
            continue;
        }
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        for (UIWindow *window in windowScene.windows) {
            if (window.isKeyWindow) {
                return window;
            }
        }
    }
    return UIApplication.sharedApplication.windows.firstObject;
}

- (void)installCloseButtonWhenReady
{
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.45 * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            UIView *rootView = strongSelf.unityFramework.appController.rootViewController.view;
            if (strongSelf == nil || rootView == nil) {
                return;
            }

            [strongSelf.closeButton removeFromSuperview];
            UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
            button.translatesAutoresizingMaskIntoConstraints = NO;
            button.backgroundColor = [UIColor colorWithWhite:0.02 alpha:0.82];
            button.layer.cornerRadius = 27.0;
            button.layer.borderWidth = 1.0;
            button.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.24].CGColor;
            [button setTitle:@"×" forState:UIControlStateNormal];
            [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            button.titleLabel.font = [UIFont systemFontOfSize:35.0 weight:UIFontWeightLight];
            button.accessibilityLabel = @"ExtremeWeatherへ戻る";
            [button addTarget:strongSelf
                       action:@selector(dismiss)
             forControlEvents:UIControlEventTouchUpInside];
            [rootView addSubview:button];
            [NSLayoutConstraint activateConstraints:@[
                [button.leadingAnchor constraintEqualToAnchor:rootView.safeAreaLayoutGuide.leadingAnchor
                                                     constant:14.0],
                [button.topAnchor constraintEqualToAnchor:rootView.safeAreaLayoutGuide.topAnchor
                                                 constant:10.0],
                [button.widthAnchor constraintEqualToConstant:54.0],
                [button.heightAnchor constraintEqualToConstant:54.0],
            ]];
            strongSelf.closeButton = button;
        });
#endif
}

- (void)sendActiveModeAfterDelay:(NSTimeInterval)delay
{
#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
    NSString *mode = [self.activeMode copy];
    __weak typeof(self) weakSelf = self;
    dispatch_after(
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
        dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (strongSelf.unityFramework == nil) {
                return;
            }
            [strongSelf.unityFramework
                sendMessageToGOWithName:"ArcGIS Live Weather Map"
                            functionName:"SetPresentationMode"
                                 message:mode.UTF8String];
        });
#endif
}

#if EXTREME_WEATHER_HAS_UNITY_FRAMEWORK
- (void)unityDidUnload:(NSNotification *)notification
{
    [self.unityFramework unregisterFrameworkListener:self];
    self.unityFramework = nil;
    [self dismiss];
}

- (void)unityDidQuit:(NSNotification *)notification
{
    self.unityFramework = nil;
    [self dismiss];
}
#endif

@end
