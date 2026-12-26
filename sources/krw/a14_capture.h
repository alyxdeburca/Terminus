#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^KRWA14CaptureLog)(NSString *line);

/// Compiles the A14 capture seed with the device's own ANE compiler targeting
/// A14's generation token and writes the resulting HWX to Documents.
///
/// This is a bring-up diagnostic, not part of the kernel primitive. The normal
/// clone transport deliberately discards compiler output (it only needs the
/// service to copy the sibling carrier into aned's trusted directory), so the
/// existing path cannot produce an A14-native artifact. This routine asks the
/// same compiler the same way, then keeps what it emits.
///
/// Returns YES only if a non-empty output file was written. On failure the
/// caller gets an error describing which stage did not complete; `error` is
/// always safe to pass.
FOUNDATION_EXPORT BOOL KRWA14CaptureNativeCarrier(
    NSString * _Nullable targetArchitecture,
    KRWA14CaptureLog _Nullable logger,
    NSError * _Nullable * _Nullable error);

/// The architecture token to request on the current device, or nil when the
/// device is not an A14 target. A14's own generation token is "h13g"; "h12g"
/// (the A13 clone token) does not appear anywhere in the A14 kernelcache.
FOUNDATION_EXPORT NSString * _Nullable KRWA14CaptureArchitectureForDevice(void);

NS_ASSUME_NONNULL_END
