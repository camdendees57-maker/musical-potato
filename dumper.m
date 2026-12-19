// dumper.m — iOS dylib, dumps app internals to Documents + share sheet → Downloads
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <UIKit/UIKit.h>

static NSString *documentsDumpPath(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docs = paths.firstObject;
    if (!docs) docs = NSTemporaryDirectory();
    return [docs stringByAppendingPathComponent:@"app_dump.txt"];
}

static UIWindow *findKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow) return w;
            if (!fallback && w.isMainWindow) fallback = w;
        }
    }
    if (fallback) return fallback;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        if (ws.windows.firstObject) return ws.windows.firstObject;
    }
    return nil;
}

static UIViewController *topViewController(UIViewController *root) {
    UIViewController *vc = root;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void dumpClasses(NSMutableString *out) {
    int numClasses = objc_getClassList(NULL, 0);
    if (numClasses <= 0) return;
    Class *classes = (Class *)malloc(sizeof(Class) * numClasses);
    objc_getClassList(classes, numClasses);

    NSMutableArray *names = [NSMutableArray arrayWithCapacity:numClasses];
    for (int i = 0; i < numClasses; i++) {
        NSString *n = NSStringFromClass(classes[i]);
        if (n) [names addObject:n];
    }
    [names sortUsingSelector:@selector(compare:)];

    [out appendString:@"\n========================================\n OBJECTIVE-C CLASSES\n========================================\n"];

    for (NSString *name in names) {
        Class cls = NSClassFromString(name);
        if (!cls) continue;
        [out appendFormat:@"\n=== %@ ===\n", name];

        Class sup = class_getSuperclass(cls);
        if (sup) [out appendFormat:@"  super: %@\n", NSStringFromClass(sup)];

        unsigned int cnt;
        Method *methods = class_copyMethodList(cls, &cnt);
        for (unsigned int i = 0; i < cnt; i++)
            [out appendFormat:@"  - %s\n", sel_getName(method_getName(methods[i]))];
        free(methods);

        methods = class_copyMethodList(object_getClass(cls), &cnt);
        for (unsigned int i = 0; i < cnt; i++)
            [out appendFormat:@"  + %s\n", sel_getName(method_getName(methods[i]))];
        free(methods);

        Ivar *ivars = class_copyIvarList(cls, &cnt);
        for (unsigned int i = 0; i < cnt; i++)
            [out appendFormat:@"  ivar: %s : %s\n",
                ivar_getName(ivars[i]), ivar_getTypeEncoding(ivars[i])];
        free(ivars);

        objc_property_t *props = class_copyPropertyList(cls, &cnt);
        for (unsigned int i = 0; i < cnt; i++)
            [out appendFormat:@"  prop: %s : %s\n",
                property_getName(props[i]), property_getAttributes(props[i])];
        free(props);
    }
    free(classes);
}

static void dumpLoadedImages(NSMutableString *out) {
    [out appendString:@"\n========================================\n LOADED IMAGES\n========================================\n"];
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name) [out appendFormat:@"  %s\n", name];
    }
}

static void dumpStrings(NSMutableString *out) {
    NSString *exec = [[NSBundle mainBundle] executablePath];
    if (!exec) return;
    NSData *data = [NSData dataWithContentsOfFile:exec];
    if (!data) return;

    [out appendString:@"\n========================================\n STRINGS (>=6 chars)\n========================================\n"];
    const unsigned char *bytes = data.bytes;
    NSUInteger len = data.length;
    NSMutableString *cur = [NSMutableString string];
    for (NSUInteger i = 0; i < len; i++) {
        unsigned char c = bytes[i];
        if (c >= 32 && c < 127) [cur appendFormat:@"%c", c];
        else {
            if (cur.length >= 6) [out appendFormat:@"%@\n", cur];
            [cur setString:@""];
        }
    }
    if (cur.length >= 6) [out appendFormat:@"%@\n", cur];
}

static void dumpResources(NSMutableString *out) {
    NSBundle *b = [NSBundle mainBundle];
    NSString *resPath = [b resourcePath];
    if (!resPath) return;
    [out appendFormat:@"\n========================================\n RESOURCES (%@)\n========================================\n", resPath];
    NSDirectoryEnumerator *en = [[NSFileManager defaultManager] enumeratorAtPath:resPath];
    NSString *rel;
    while ((rel = [en nextObject])) [out appendFormat:@"  %@\n", rel];
}

static void presentShareSheet(NSString *path) {
    UIWindow *window = findKeyWindow();
    if (!window) {
        NSLog(@"[appdumper] no window — skipping share sheet");
        return;
    }
    UIViewController *root = topViewController(window.rootViewController);
    if (!root) {
        NSLog(@"[appdumper] no root VC — skipping share sheet");
        return;
    }

    UIActivityViewController *vc = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    vc.popoverPresentationController.sourceView = window;
    vc.popoverPresentationController.sourceRect = CGRectMake(window.bounds.size.width / 2,
                                                             window.bounds.size.height / 2, 1, 1);

    dispatch_async(dispatch_get_main_queue(), ^{
        [root presentViewController:vc animated:YES completion:nil];
    });
}

static void dumpAll(void) {
    @try {
        NSMutableString *out = [NSMutableString string];
        NSBundle *b = [NSBundle mainBundle];

        [out appendString:@"========================================\n APP DUMP (iOS)\n========================================\n"];
        [out appendFormat:@"App:        %@\n", [b objectForInfoDictionaryKey:@"CFBundleName"] ?: @"?"];
        [out appendFormat:@"Bundle:     %@\n", [b bundlePath]];
        [out appendFormat:@"Executable: %@\n", [b executablePath]];
        [out appendFormat:@"Identifier: %@\n", [b bundleIdentifier] ?: @"?"];
        [out appendFormat:@"Version:    %@ (%@)\n",
            [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?",
            [b objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?"];
        [out appendFormat:@"Device:     %@ iOS %@\n",
            [[UIDevice currentDevice] model], [[UIDevice currentDevice] systemVersion]];
        [out appendFormat:@"Date:       %@\n\n", [NSDate date]];

        dumpClasses(out);
        dumpLoadedImages(out);
        dumpStrings(out);
        dumpResources(out);

        NSString *path = documentsDumpPath();
        NSError *err = nil;
        BOOL ok = [out writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err];
        NSLog(@"[appdumper] wrote %lu bytes to %@ (ok=%d err=%@)",
              (unsigned long)out.length, path, ok, err);

        if (ok) presentShareSheet(path);
    } @catch (NSException *e) {
        NSLog(@"[appdumper] exception: %@", e);
    }
}

__attribute__((constructor))
static void appdumper_init(void) {
    NSLog(@"[appdumper] loaded into %@", [[NSBundle mainBundle] bundlePath]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ dumpAll(); });
}
