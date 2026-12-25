#import <Foundation/Foundation.h>

/// What the app itself last used to call a server: base address, request headers, session settings.
@interface HQRServer : NSObject
@property (nonatomic, copy, nonnull) NSString *base;
@property (nonatomic, copy, nonnull) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, strong, nullable) NSURLSessionConfiguration *configuration;
@end

/// Latest signed-in server for a host, or nil until the app has made a request to it.
HQRServer *_Nullable HQRServerForHost(NSString *_Nullable host);
/// Forget a server whose sign-in was refused; the app's next request supplies a fresh one.
void HQRForgetServer(HQRServer *_Nonnull server);
