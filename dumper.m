// dumper.m — iOS dylib, filtered dump (coins / currency / gifts) → Documents + share sheet
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <UIKit/UIKit.h>

// ---------- Keyword filter ----------
// Case-insensitive substring match. Edit this list to widen/narrow the net.
static NSArray<NSString *> *filterKeywords(void) {
    static NSArray<NSString *> *kws;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kws = @[
            // coins
            @"coin", @"coins", @"token", @"tokens", @"gem", @"gems", @"diamond",
            @"crystal", @"ingot", @"gold", @"silver", @"bronze",
            // currency / money
            @"currency", @"money", @"cash", @"balance", @"wallet", @"credit",
            @"credits", @"point", @"points", @"voucher", @"coupon",
            // gifts
            @"gift", @"gifts", @"present", @"reward", @"rewards", @"bonus",
            @"prize", @"loot", @"drop",
            // store / purchase plumbing (where these live)
            @"store", @"shop", @"purchase", @"iap", @"paywall", @"sku",
            @"product", @"price", @"wallet", @"account", @"transaction",
            // generic
            @"bundle", @"pack", @"chest", @"box", @"spin", @"wheel",
        ];
    });
    return kws;
}

static BOOL matchesFilter(NSString *s) {
    if (s.length == 0) return NO;
    NSString *low = s.lowercaseString;
    for (NSString *kw in filterKeywords()) {
        if ([low containsString:kw]) return YES;
    }
    return NO;
}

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

// ---------- Dumpers (all filtered) ----------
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

    [out appendString:@"\n========================================\n FILTERED CLASSES (coins/currency/gifts)\n========================================\n"];

    NSInteger classHits = 0;
    for (NSString *name in names) {
        Class cls = NSClassFromString(name);
        if (!cls) continue;

        // Decide if this class survives: either its name matches,
        // or any of its members/props/ivars do.
        BOOL classMatches = matchesFilter(name);
        NSMutableArray<NSString *> *keptMethods = [NSMutableArray array];
        NSMutableArray<NSString *> *keptClassMethods = [NSMutableArray array];
        NSMutableArray<NSString *> *keptIvars = [NSMutableArray array];
        NSMutableArray<NSString *> *keptProps = [NSMutableArray array];

        unsigned int cnt;
        Method *methods = class_copyMethodList(cls, &cnt);
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *sel = NSStringFromSelector(method_getName(methods[i]));
            if (classMatches || matchesFilter(sel)) {
                [keptMethods addObject:[NSString stringWithFormat:@"  - %@", sel]];
            }
        }
        free(methods);

        methods = class_copyMethodList(object_getClass(cls), &cnt);
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *sel = NSStringFromSelector(method_getName(methods[i]));
            if (classMatches || matchesFilter(sel)) {
                [keptClassMethods addObject:[NSString stringWithFormat:@"  + %@", sel]];
            }
        }
        free(methods);

        Ivar *ivars = class_copyIvarList(cls, &cnt);
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *iv = [NSString stringWithUTF8String:ivar_getName(ivars[i])] ?: @"?";
            if (classMatches || matchesFilter(iv)) {
                [keptIvars addObject:[NSString stringWithFormat:@"  ivar: %@ : %s",
                    iv, ivar_getTypeEncoding(ivars[i])]];
            }
        }
        free(ivars);

        objc_property_t *props = class_copyPropertyList(cls, &cnt);
        for (unsigned int i = 0; i < cnt; i++) {
            NSString *pn = [NSString stringWithUTF8String:property_getName(props[i])] ?: @"?";
            if (classMatches || matchesFilter(pn)) {
                [keptProps addObject:[NSString stringWithFormat:@"  prop: %@ : %s",
                    pn, property_getAttributes(props[i])]];
            }
        }
        free(props);

        BOOL anyMembers = (keptMethods.count || keptClassMethods.count ||
                           keptIvars.count || keptProps.count);
        if (!classMatches && !anyMembers) continue;

        classHits++;
        [out appendFormat:@"\n=== %@ ===\n", name];
        Class sup = class_getSuperclass(cls);
        if (sup) [out appendFormat:@"  super: %@\n", NSStringFromClass(sup)];

        for (NSString *l in keptMethods)      [out appendFormat:@"%@\n", l];
        for (NSString *l in keptClassMethods) [out appendFormat:@"%@\n", l];
        for (NSString *l in keptIvars)        [out appendFormat:@"%@\n", l];
        for (NSString *l in keptProps)        [out appendFormat:@"%@\n", l];
    }
    free(classes);

    if (classHits == 0)
        [out appendString:@"\n(nothing matched)\n"];
}

static void dumpLoadedImages(NSMutableString *out) {
    // Images are rarely keyword-relevant but keep it in case a framework name matches
    [out appendString:@"\n========================================\n FILTERED LOADED IMAGES\n========================================\n"];
    uint32_t count = _dyld_image_count();
    NSInteger hits = 0;
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        NSString *s = [NSString stringWithUTF8String:name];
        if (matchesFilter(s)) {
            [out appendFormat:@"  %@\n", s];
            hits++;
        }
    }
    if (hits == 0) [out appendString:@"\n(nothing matched)\n"];
}

static void dumpStrings(NSMutableString *out) {
    NSString *exec = [[NSBundle mainBundle] executablePath];
    if (!exec) return;
    NSData *data = [NSData dataWithContentsOfFile:exec];
    if (!data) return;

    [out appendString:@"\n========================================\n FILTERED STRINGS (>=4 chars, matching keywords)\n========================================\n"];
    const unsigned char *bytes = data.bytes;
    NSUInteger len = data.length;
    NSMutableString *cur = [NSMutableString string];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSInteger hits = 0;

    void (^flush)(void) = ^{
        if (cur.length < 4) { [cur setString:@""]; return; }
        NSString *s = cur.copy;
        if (matchesFilter(s) && ![seen containsObject:s]) {
            [seen addObject:s];
            [out appendFormat:@"  %@\n", s];
            hits++;
        }
        [cur setString:@""];
    };

    for (NSUInteger i = 0; i < len; i++) {
        unsigned char c = bytes[i];
        if (c >= 32 && c < 127) [cur appendFormat:@"%c", c];
        else flush();
    }
    flush();

    if (hits == 0) [out appendString:@"\n(nothing matched)\n"];
}

static void dumpResources(NSMutableString *out) {
    NSBundle *b = [NSBundle mainBundle];
    NSString *resPath = [b resourcePath];
    if (!resPath) return;

    [out appendFormat:@"\n========================================\n FILTERED RESOURCES (%@)\n========================================\n", resPath];
    NSDirectoryEnumerator *en = [[NSFileManager defaultManager] enumeratorAtPath:resPath];
    NSString *rel;
    NSInteger hits = 0;
    while ((rel = [en nextObject])) {
        if (matchesFilter(rel)) {
            [out appendFormat:@"  %@\n", rel];
            hits++;
        }
    }
    if (hits == 0) [out appendString:@"\n(nothing matched)\n"];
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

        [out appendString:@"========================================\n APP DUMP (iOS) — FILTERED\n"];
        [out appendString:@" keywords: coins / currency / gifts + store plumbing\n"];
        [out appendString:@"========================================\n"];
        [out appendFormat:@"App:        %@\n", [b objectForInfoDictionaryKey:@"CFBundleName"] ?: @"?"];
        [out appendFormat:@"Bundle:     %@\n", [b bundlePath]];
        [out appendFormat:@"Executable: %@\n", [b executablePath]];
        [out appendFormat:@"Identifier: %@\n", [b bundleIdentifier] ?: @"?"];
        [out appendFormat:@"Version:    %@ (%@)\n",
            [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?",
            [b objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?"];
        [out appendFormat:@"Device:     %@ iOS %@\n",
            [[UIDevice currentDevice] model], [[UIDevice currentDevice] systemVersion]];
        [out appendFormat:@"Date:       %@\n", [NSDate date]];
        [out appendFormat:@"Keywords:   %@\n\n", [filterKeywords() componentsJoinedByString:@", "]];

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
