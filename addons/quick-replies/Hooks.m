#import "Hooks.h"
#import <Security/Security.h>
#import <objc/runtime.h>

@implementation HQRServer
@end

// MARK: Sign-in reuse. Remembers in memory only how the app calls its own server.

static NSMutableDictionary<NSString *, HQRServer *> *servers;
static void (*originalResume)(id, SEL);

static void remember(NSURLSessionTask *task) {
    NSURLRequest *request = task.originalRequest;
    NSString *address = request.URL.absoluteString;
    if (!request.URL.host || ![request.URL.scheme hasPrefix:@"http"]) return;
    NSRange api = [address rangeOfString:@"/api/"];
    if (api.location == NSNotFound || [address containsString:@"/api/plugins/quick-replies/"]) return;

    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    BOOL signedIn = NO;
    for (NSString *name in request.allHTTPHeaderFields) {
        NSString *key = name.lowercaseString;
        if ([key hasPrefix:@"content-"] || [key hasPrefix:@"accept"] || [key hasPrefix:@"if-"] || [key isEqual:@"range"]) continue;
        headers[name] = request.allHTTPHeaderFields[name];
        if ([key isEqual:@"authorization"] || [key isEqual:@"cookie"] || [key containsString:@"token"]) signedIn = YES;
    }
    NSURLSessionConfiguration *configuration = nil;
    if ([task respondsToSelector:NSSelectorFromString(@"session")]) {
        @try {
            id session = [task valueForKey:@"session"];
            if ([session isKindOfClass:NSURLSession.class]) configuration = [session configuration];
        } @catch (NSException *) {}
    }
    HQRServer *server = [HQRServer new];
    server.base = [address substringToIndex:api.location];
    server.headers = headers;
    server.configuration = configuration;
    NSString *host = request.URL.host.lowercaseString;
    @synchronized (servers) {
        // A request without sign-in details never replaces one that has them.
        if (signedIn || !servers[host]) servers[host] = server;
    }
}

static void hookedResume(NSURLSessionTask *self, SEL command) {
    remember(self);
    originalResume(self, command);
}

HQRServer *HQRServerForHost(NSString *host) {
    @synchronized (servers) {
        if (host) return servers[host.lowercaseString];
        return servers.count == 1 ? servers.allValues.firstObject : nil;
    }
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
}

// MARK: A re-signed copy has no access to the original app's keychain or shared folder.
// Use this copy's own instead.

static CFDictionaryRef ownKeychain(CFDictionaryRef query) CF_RETURNS_RETAINED {
    CFMutableDictionaryRef copy = CFDictionaryCreateMutableCopy(NULL, 0, query);
    CFDictionaryRemoveValue(copy, kSecAttrAccessGroup);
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
    CFDictionaryRef own = ownKeychain(query), ownChanges = ownKeychain(changes);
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
        hookRequests();
        Method container = class_getInstanceMethod(NSFileManager.class,
                                                   @selector(containerURLForSecurityApplicationGroupIdentifier:));
        originalContainer = (NSURL *(*)(id, SEL, NSString *))method_getImplementation(container);
        method_setImplementation(container, (IMP)hookedContainer);
    }
}
