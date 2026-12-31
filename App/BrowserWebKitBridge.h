#import <WebKit/WebKit.h>

NS_ASSUME_NONNULL_BEGIN
void PBExitQuietFullscreen(WKWebView *view, WKFrameInfo *frame)
    NS_SWIFT_NAME(exitQuietFullscreen(_:frame:));
void PBConfigureBackgroundAudio(WKWebView *view, WKFrameInfo * _Nullable frame, BOOL enabled, BOOL foreground)
    NS_SWIFT_NAME(configureBackgroundAudio(_:frame:enabled:foreground:));
void PBSetBackgroundAudioPolicy(WKWebView *view, BOOL enabled)
    NS_SWIFT_NAME(setBackgroundAudioPolicy(_:enabled:));
void PBArmBackgroundAudio(WKWebView *view, WKFrameInfo *frame, NSString *document, NSString *video, NSString *token)
    NS_SWIFT_NAME(armBackgroundAudio(_:frame:document:video:token:));
void PBCommandBackgroundAudio(WKWebView *view, WKFrameInfo *frame, NSString *document, NSString *token, NSString *action)
    NS_SWIFT_NAME(commandBackgroundAudio(_:frame:document:token:action:));
void PBStopBackgroundAudio(WKWebView *view, WKFrameInfo *frame)
    NS_SWIFT_NAME(stopBackgroundAudio(_:frame:));
/// Secrets are passed as arguments, never embedded in JavaScript source.
void PBRunPasswordCommand(WKWebView *view, WKFrameInfo *frame, NSDictionary<NSString *, id> *command,
    void (^completion)(id _Nullable result, NSError * _Nullable error))
    NS_SWIFT_NAME(runPasswordCommand(_:frame:command:completion:));
void PBSetPasswordSaveOffers(WKWebView *view, BOOL enabled)
    NS_SWIFT_NAME(setPasswordSaveOffers(_:enabled:));
void PBSetPasswordAppleHints(WKWebView *view, WKFrameInfo * _Nullable frame, BOOL enabled)
    NS_SWIFT_NAME(setPasswordAppleHints(_:frame:enabled:));
void PBApplyAppPromotionPolicy(WKWebView *view, BOOL enabled)
    NS_SWIFT_NAME(applyAppPromotionPolicy(_:enabled:));
/// Calls the documented Objective-C API without the optional Swift overlay.
void PBApplyAudioMixingPolicy(WKWebView *view, BOOL enabled, BOOL pictureInPicture, BOOL foreground)
    NS_SWIFT_NAME(applyAudioMixingPolicy(_:enabled:pictureInPicture:foreground:));
/// JSON is produced by JSONSerialization, never interpolated from page text.
void PBRunAudioMixerCommand(WKWebView *view, WKFrameInfo *frame, NSString *json)
    NS_SWIFT_NAME(runAudioMixerCommand(_:frame:json:));
void PBConfigureVideoOrientation(WKWebView *view, WKFrameInfo * _Nullable frame, BOOL enabled, BOOL active)
    NS_SWIFT_NAME(configureVideoOrientation(_:frame:enabled:active:));
void PBEnterVideoFullscreen(WKWebView *view, WKFrameInfo *frame, NSString *document, NSString *video)
    NS_SWIFT_NAME(enterVideoFullscreen(_:frame:document:video:));
void PBCheckBrowserWarning(WKWebView *view, NSString *script, void (^completion)(BOOL found))
    NS_SWIFT_NAME(checkBrowserWarning(_:script:completion:));
NS_ASSUME_NONNULL_END
