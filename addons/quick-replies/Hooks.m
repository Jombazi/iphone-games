#import "Hooks.h"
#import <Security/Security.h>
#import <objc/runtime.h>

@implementation HQRServer
@end

// MARK: Sign-in reuse. Remembers in memory only how the app calls its own server.

static NSMutableDictionary<NSString *, HQRServer *> *servers;
static NSHashTable<NSURLSession *> *sessions;
static void (*originalResume)(id, SEL);
static NSURLSession *(*originalSession)(id, SEL, NSURLSessionConfiguration *);
static NSURLSession *(*originalDelegateSession)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *);

static BOOL isSignIn(NSString *header) {
    NSString *key = header.lowercaseString;
    return [key isEqual:@"authorization"] || [key isEqual:@"cookie"] || [key containsString:@"token"];
}

static BOOL hasSignInHeaders(NSDictionary *headers) {
    for (id name in headers) if ([name isKindOfClass:NSString.class] && isSignIn(name)) return YES;
    return NO;
}

static BOOL hasSignIn(HQRServer *server) {
    return hasSignInHeaders(server.headers);
}

static void remember(NSURLSessionTask *task) {
    NSURLRequest *request = task.originalRequest;
    NSString *address = request.URL.absoluteString;
    if (!request.URL.host || ![request.URL.scheme hasPrefix:@"http"]) return;
    NSRange api = [address rangeOfString:@"/api/"];
    if (api.location == NSNotFound) return;
    // Checks made before or without signing in say nothing about how to call the server.
    NSString *path = [address substringFromIndex:api.location];
    for (NSString *other in @[@"/api/plugins/quick-replies/", @"/api/status", @"/api/auth/"])
        if ([path hasPrefix:other]) return;

    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    for (NSString *name in request.allHTTPHeaderFields) {
        NSString *key = name.lowercaseString;
        if ([key hasPrefix:@"content-"] || [key hasPrefix:@"accept"] || [key hasPrefix:@"if-"] || [key isEqual:@"range"]) continue;
        headers[name] = request.allHTTPHeaderFields[name];
    }
    HQRServer *server = [HQRServer new];
    server.base = [address substringToIndex:api.location];
    server.headers = headers;
    if ([task respondsToSelector:NSSelectorFromString(@"session")]) {
        @try {
            id session = [task valueForKey:@"session"];
            if ([session isKindOfClass:NSURLSession.class]) server.configuration = [session configuration];
        } @catch (NSException *) {}
    }
    NSString *host = request.URL.host.lowercaseString;
    @synchronized (servers) {
        HQRServer *known = servers[host];
        // The newest request wins, except one that is less secure or drops the sign-in.
        if ([known.base hasPrefix:@"https:"] && ![server.base hasPrefix:@"https:"]) return;
        BOOL upgrade = [server.base hasPrefix:@"https:"] && ![known.base hasPrefix:@"https:"];
        if (known && !upgrade && hasSignIn(known) && !hasSignIn(server)) return;
        servers[host] = server;
    }
}

static void hookedResume(NSURLSessionTask *self, SEL command) {
    remember(self);
    originalResume(self, command);
}

static NSURLSession *keep(NSURLSession *session) {
    if (session) @synchronized (sessions) { [sessions addObject:session]; }
    return session;
}

static NSURLSession *hookedSession(id self, SEL command, NSURLSessionConfiguration *configuration) {
    return keep(originalSession(self, command, configuration));
}

static NSURLSession *hookedDelegateSession(id self, SEL command, NSURLSessionConfiguration *configuration, id delegate,
                                           NSOperationQueue *queue) {
    return keep(originalDelegateSession(self, command, configuration, delegate, queue));
}

/// The app may keep its sign-in cookie in a session's cookie store instead of the request headers.
static NSURLSessionConfiguration *signedInConfiguration(NSString *base) {
    NSURL *url = [NSURL URLWithString:[base stringByAppendingString:@"/api/plugins/quick-replies/"]];
    if (!url) return nil;
    NSArray<NSURLSession *> *all;
    @synchronized (sessions) { all = sessions.allObjects; }
    for (NSURLSession *session in [all arrayByAddingObject:NSURLSession.sharedSession]) {
        NSURLSessionConfiguration *configuration = session.configuration;
        if ([configuration.HTTPCookieStorage cookiesForURL:url].count) return configuration;
    }
    return nil;
}

HQRServer *HQRServerForHost(NSString *host) {
    HQRServer *server;
    @synchronized (servers) {
        server = host ? servers[host.lowercaseString] : servers.count == 1 ? servers.allValues.firstObject : nil;
    }
    if (!server || hasSignIn(server)) return server;
    NSURLSessionConfiguration *signedIn = signedInConfiguration(server.base);
    if (signedIn) server.configuration = signedIn;
    // A plain http address the app never signed in to is usually one that only redirects. Wait for the real one.
    else if (![server.base hasPrefix:@"https:"] && !hasSignInHeaders(server.configuration.HTTPAdditionalHeaders)) return nil;
    return server;
}

void HQRForgetServer(HQRServer *server) {
    @synchronized (servers) {
        for (NSString *host in [servers allKeysForObject:server]) [servers removeObjectForKey:host];
    }
}

static void hookRequests(void) {
    NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration];
    NSURLSessionTask *task = [session dataTaskWithURL:[NSURL URLWithString:@"http://127.0.0.1/"]];
    SEL resume = @selector(resume);
    // The class that really implements -resume is private; find it from a live task.
    Class owner = object_getClass(task);
    while (class_getSuperclass(owner) &&
           class_getInstanceMethod(owner, resume) == class_getInstanceMethod(class_getSuperclass(owner), resume))
        owner = class_getSuperclass(owner);
    Method method = class_getInstanceMethod(owner, resume);
    originalResume = (void (*)(id, SEL))method_getImplementation(method);
    method_setImplementation(method, (IMP)hookedResume);
    [task cancel];
    [session invalidateAndCancel];

    Class meta = object_getClass(NSURLSession.class);
    Method create = class_getInstanceMethod(meta, @selector(sessionWithConfiguration:));
    originalSession = (NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *))method_getImplementation(create);
    method_setImplementation(create, (IMP)hookedSession);
    create = class_getInstanceMethod(meta, @selector(sessionWithConfiguration:delegate:delegateQueue:));
    originalDelegateSession = (NSURLSession *(*)(id, SEL, NSURLSessionConfiguration *, id, NSOperationQueue *))
        method_getImplementation(create);
    method_setImplementation(create, (IMP)hookedDelegateSession);
}

// MARK: A re-signed copy has no access to the original app's keychain or shared folder.
// Use this copy's own instead.

/// Copies signed with one certificate share a keychain. A second copy marked HQRPrivateKeychain
/// in its Info.plist keeps its items under its own bundle ID, away from the first copy's.
static NSString *keychainPrefix;

static CFMutableDictionaryRef withoutGroup(CFDictionaryRef query) CF_RETURNS_RETAINED {
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, query);
    CFDictionaryRemoveValue(copy, kSecAttrAccessGroup);
    return copy;
}

static CFDictionaryRef ownKeychain(CFDictionaryRef query) CF_RETURNS_RETAINED {
    CFMutableDictionaryRef copy = withoutGroup(query);
    if (keychainPrefix) {
        NSString *service = (__bridge NSString *)CFDictionaryGetValue(copy, kSecAttrService);
        NSString *own = [keychainPrefix stringByAppendingString:service ?: @""];
        CFDictionarySetValue(copy, kSecAttrService, (__bridge CFStringRef)own);
    }
    return copy;
}

__attribute__((visibility("default"))) OSStatus hqrItemAdd(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef own = ownKeychain(query);
    OSStatus status = SecItemAdd(own, result);
    CFRelease(own);
    return status;
}

__attribute__((visibility("default"))) OSStatus hqrItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    CFDictionaryRef own = ownKeychain(query);
    OSStatus status = SecItemCopyMatching(own, result);
    CFRelease(own);
    return status;
}

__attribute__((visibility("default"))) OSStatus hqrItemUpdate(CFDictionaryRef query, CFDictionaryRef changes) {
    CFDictionaryRef own = ownKeychain(query), ownChanges = withoutGroup(changes);
    OSStatus status = SecItemUpdate(own, ownChanges);
    CFRelease(own);
    CFRelease(ownChanges);
    return status;
}

__attribute__((visibility("default"))) OSStatus hqrItemDelete(CFDictionaryRef query) {
    CFDictionaryRef own = ownKeychain(query);
    OSStatus status = SecItemDelete(own);
    CFRelease(own);
    return status;
}

static NSURL *(*originalContainer)(id, SEL, NSString *);

static NSURL *hookedContainer(NSFileManager *self, SEL command, NSString *group) {
    NSURL *shared = originalContainer(self, command, group);
    if (shared) return shared;
    NSURL *support = [self URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *own = [support URLByAppendingPathComponent:@"SharedContainer" isDirectory:YES];
    [self createDirectoryAtURL:own withIntermediateDirectories:YES attributes:nil error:nil];
    return own;
}

__attribute__((constructor)) static void start(void) {
    @autoreleasepool {
        servers = [NSMutableDictionary dictionary];
        sessions = [NSHashTable weakObjectsHashTable];
        if ([[NSBundle.mainBundle objectForInfoDictionaryKey:@"HQRPrivateKeychain"] boolValue])
            keychainPrefix = [NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@"|"];
        hookRequests();
        Method container = class_getInstanceMethod(NSFileManager.class,
                                                   @selector(containerURLForSecurityApplicationGroupIdentifier:));
        originalContainer = (NSURL *(*)(id, SEL, NSString *))method_getImplementation(container);
        method_setImplementation(container, (IMP)hookedContainer);
    }
}
