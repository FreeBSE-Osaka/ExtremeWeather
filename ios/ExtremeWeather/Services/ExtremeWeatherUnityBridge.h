#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Starts the generated Unity runtime inside the ExtremeWeather process.
/// The class remains available when UnityFramework is not linked so the app
/// can fall back to the standalone Build Week target.
@interface ExtremeWeatherUnityBridge : NSObject

+ (instancetype)shared;

@property(nonatomic, readonly, getter=isAvailable) BOOL available;
@property(nonatomic, copy, readonly, nullable) NSString *lastErrorMessage;

- (BOOL)presentMode:(NSString *)mode;

- (void)sendDiagnosticCommand:(NSString *)command;

- (void)dismiss;

@end

NS_ASSUME_NONNULL_END
