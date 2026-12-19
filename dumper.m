// dumper.m — iOS dylib, OPTIMIZED filtered dump + ROBUST share sheet
// Output: prioritized, compact, coin/currency/gift-related internals only
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <UIKit/UIKit.h>

// ---------- Tunable caps ----------
static const NSUInteger kMaxP1Classes  = 150;
static const NSUInteger kMaxP2Classes  = 300;
static const NSUInteger kMaxMembersP1  = 80;
static const NSUInteger kMaxMembersP2  = 30;
static const NSUInteger kMaxStrings    = 300;
static const NSUInteger kMaxResources  = 100;
static const NSUInteger kMaxStringLen  = 80;

// ---------- Keywords (exact token match, case-insensitive) ----------
static NSArray<NSString *> *filterKeywords(void) {
    static NSArray<NSString *> *kws;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kws = @[
            // coins
            @"coin", @"coins", @"token", @"tokens",
            @"gem", @"gems", @"diamond", @"diamonds",
            @"crystal", @"crystals", @"ingot", @"ingots",
            @"gold", @"silver", @"bronze",
            // currency
            @"currency", @"currencies", @"money", @"cash",
            @"balance", @"wallet", @"wallets",
            @"credit", @"credits", @"point", @"points",
            @"voucher", @"vouchers", @"coupon", @"coupons",
            // gifts
            @"gift", @"gifts", @"present", @"presents",
            @"reward", @"rewards", @"bonus", @"bonuses",
            @"prize", @"prizes", @"loot", @"drop", @"drops",
            // store plumbing
            @"store", @"stores", @"shop", @"shops",
            @"purchase", @"purchases", @"iap",
            @"paywall", @"paywalls", @"sku", @"skus",
            @"product", @"products", @"price", @"prices",
            @"account", @"accounts",
            @"transaction", @"transactions",
            // containers
            @"bundle", @"bundles", @"pack", @"packs",
            @"chest", @"chests", @"box", @"boxes",
            @"spin", @"spins", @"wheel", @"wheels",
        ];
    });
    return kws;
}

// ---------- Tokenization ----------
static NSArray<NSString *> *tokenize(NSString *s) {
    NSMutableArray *tokens = [NSMutableArray array];
    NSUInteger len = s.length;
    NSMutableString *cur = [NSMutableString string];
    for (NSUInteger i = 0; i < len; i++) {
        unichar c = [s characterAtIndex:i];
        if (c == '_' || c == '.' || c == '-' || c == '/' || c == ':' || c == ' ') {
            if (cur.length > 0) { [tokens addObject:cur.copy]; [cur setString:@""]; }
            continue;
        }
        if (c >= 'A' && c <= 'Z' && cur.length > 0) {
            unichar prev = [s characterAtIndex:i - 1];
            if (prev >= 'a' && prev <= 'z') {
                [tokens addObject:cur.copy];
                [cur setString:@""];
            }
        }
        [cur appendFormat:@"%C", c];
    }
    if (cur.length > 0) [tokens addObject:cur.copy];
    return tokens;
}

static BOOL matchesFilter(NSString *s) {
    if (s.length == 0) return NO;
    for (NSString *tok in tokenize(s)) {
        NSString *tlow = tok.lowercaseString;
        for (NSString *kw in filterKeywords()) {
            if ([tlow isEqualToString:kw]) return YES;
        }
    }
    return NO;
}

static BOOL looksLikeIdentifier(NSString *s) {
    if (s.length < 3 || s.length > kMaxStringLen) return NO;
    NSUInteger spaceCount = 0;
    for (NSUInteger i = 0; i < s.length; i++)
        if ([s characterAtIndex:i] == ' ') spaceCount++;
    if (spaceCount > 3) return NO;
    if ([s rangeOfCharacterFromSet:
         [NSCharacterSet characterSetWithCharactersInString:@"_.:/-"]].location != NSNotFound)
        return YES;
    for (NSUInteger i = 1; i < s.length; i++) {
        unichar c = [s characterAtIndex:i];
        if (c >= 'A' && c <= 'Z') {
            unichar prev = [s characterAtIndex:i - 1];
            if (prev >= 'a' && prev <= 'z') return YES;
        }
    }
    if (s.length <= 30) return YES;
    return NO;
}

// ---------- Window / VC helpers (robust) ----------
static UIWindow *findKeyWindow(void) {
    UIWindow *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow && !w.isHidden) return w;
            if (!fallback && !w.isHidden) fallback = w;
        }
    }
    if (fallback) return fallback;

    // Pre-UISceneDelegate fallback
    id<UIApplicationDelegate> del = UIApplication.sharedApplication.delegate;
    if ([del respondsToSelector:@selector(window)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"
        UIWindow *w = (UIWindow *)[del performSelector:@selector(window)];
#pragma clang diagnostic pop
        if (w) return w;
    }
    return nil;
}

// Walk presentedViewController chain AND verify view is in a window
static UIViewController *topVisibleViewController(void) {
    UIWindow *w = findKeyWindow();
    if (!w) return nil;
    UIViewController *vc = w.rootViewController;
    if (!vc) return nil;

    // Walk presented chain
    for (int i = 0; i < 32; i++) {
        UIViewController *p = vc.presentedViewController;
        if (!p || p.isBeingDismissed) break;
        vc = p;
    }

    // If the view isn't in a window, try presenting from the window's root instead
    if (!vc.isViewLoaded || vc.view.window == nil) {
        UIViewController *root = w.rootViewController;
        if (root && root.isViewLoaded && root.view.window != nil) return root;
        return root;  // present anyway, we're out of options
    }
    return vc;
}

// ---------- Class detail ----------
static void appendClassDetail(NSMutableString *out, Class cls, NSString *name,
                              BOOL includeAllMembers, NSString *matchedNote) {
    [out appendFormat:@"\n[%@]", name];
    Class sup = class_getSuperclass(cls);
    if (sup) [out appendFormat:@" super=%@", NSStringFromClass(sup)];
    if (matchedNote.length) [out appendFormat:@"  (%@)", matchedNote];
    [out appendString:@"\n"];

    NSUInteger memberCap = includeAllMembers ? kMaxMembersP1 : kMaxMembersP2;
    NSUInteger emitted = 0;
    unsigned int cnt;

    // ivars
    NSMutableArray<NSString *> *ivLines = [NSMutableArray array];
    Ivar *ivars = class_copyIvarList(cls, &cnt);
    for (unsigned int i = 0; i < cnt; i++) {
        NSString *n = [NSString stringWithUTF8String:ivar_getName(ivars[i])] ?: @"?";
        if (includeAllMembers || matchesFilter(n)) {
            NSString *t = [NSString stringWithUTF8String:ivar_getTypeEncoding(ivars[i])] ?: @"?";
            [ivLines addObject:[NSString stringWithFormat:@"  ivar %@:%@", n, t]];
        }
    }
    free(ivars);
    [ivLines sortUsingSelector:@selector(compare:)];
    for (NSString *l in ivLines) {
        if (emitted >= memberCap) break;
        [out appendFormat:@"%@\n", l];
        emitted++;
    }

    // properties
    objc_property_t *props = class_copyPropertyList(cls, &cnt);
    NSMutableArray<NSString *> *propLines = [NSMutableArray array];
    for (unsigned int i = 0; i < cnt; i++) {
        NSString *n = [NSString stringWithUTF8String:property_getName(props[i])] ?: @"?";
        if (includeAllMembers || matchesFilter(n)) {
            [propLines addObject:[NSString stringWithFormat:@"  prop %@:%s",
                n, property_getAttributes(props[i])]];
        }
    }
    free(props);
    [propLines sortUsingSelector:@selector(compare:)];
    for (NSString *l in propLines) {
        if (emitted >= memberCap) break;
        [out appendFormat:@"%@\n", l];
        emitted++;
    }

    // instance methods
    NSMutableArray<NSString *> *selNames = [NSMutableArray array];
    Method *methods = class_copyMethodList(cls, &cnt);
    for (unsigned int i = 0; i < cnt; i++)
        [selNames addObject:NSStringFromSelector(method_getName(methods[i]))];
    free(methods);
    [selNames sortUsingSelector:@selector(compare:)];
    for (NSString *sel in selNames) {
        if (emitted >= memberCap) break;
        if (includeAllMembers || matchesFilter(sel)) {
            [out appendFormat:@"  - %@\n", sel];
            emitted++;
        }
    }

    // class methods
    NSMutableArray<NSString *> *clsNames = [NSMutableArray array];
    methods = class_copyMethodList(object_getClass(cls), &cnt);
    for (unsigned int i = 0; i < cnt; i++)
        [clsNames addObject:NSStringFromSelector(method_getName(methods[i]))];
    free(methods);
    [clsNames sortUsingSelector:@selector(compare:)];
    for (NSString *sel in clsNames) {
        if (emitted >= memberCap) break;
        if (includeAllMembers || matchesFilter(sel)) {
            [out appendFormat:@"  + %@\n", sel];
            emitted++;
        }
    }

    if (emitted >= memberCap)
        [out appendFormat:@"  ... (capped at %lu)\n", (unsigned long)memberCap];
}

// ---------- Scanners ----------
static void scanClasses(NSMutableArray *p1Names, NSMutableArray *p2Names) {
    int numClasses = objc_getClassList(NULL, 0);
    if (numClasses <= 0) return;
    Class *classes = (Class *)malloc(sizeof(Class) * numClasses);
    objc_getClassList(classes, numClasses);

    NSMutableArray *all = [NSMutableArray arrayWithCapacity:numClasses];
    for (int i = 0; i < numClasses; i++) {
        NSString *n = NSStringFromClass(classes[i]);
        if (n) [all addObject:n];
    }
    [all sortUsingSelector:@selector(compare:)];
    free(classes);

    for (NSString *name in all) {
        Class cls = NSClassFromString(name);
        if (!cls) continue;

        if (matchesFilter(name)) {
            [p1Names addObject:name];
            continue;
        }

        NSMutableArray *hits = [NSMutableArray array];
        unsigned int cnt;
        Ivar *ivars = class_copyIvarList(cls, &cnt);
        for (unsigned int i = 0; i < cnt && hits.count < 5; i++) {
            NSString *n = [NSString stringWithUTF8String:ivar_getName(ivars[i])] ?: @"";
            if (matchesFilter(n)) [hits addObject:n];
        }
        free(ivars);
        objc_property_t *props = class_copyPropertyList(cls, &cnt);
        for (unsigned int i = 0; i < cnt && hits.count < 5; i++) {
            NSString *n = [NSString stringWithUTF8String:property_getName(props[i])] ?: @"";
            if (matchesFilter(n)) [hits addObject:n];
        }
        free(props);
        Method *methods = class_copyMethodList(cls, &cnt);
        for (unsigned int i = 0; i < cnt && hits.count < 5; i++) {
            NSString *sel = NSStringFromSelector(method_getName(methods[i]));
            if (matchesFilter(sel)) [hits addObject:sel];
        }
        free(methods);

        if (hits.count > 0)
            [p2Names addObject:@{@"name": name, @"hits": [hits copy]}];
    }
}

static void scanStrings(NSMutableArray<NSString *> *stringOut) {
    NSString *exec = [[NSBundle mainBundle] executablePath];
    if (!exec) return;
    NSData *data = [NSData dataWithContentsOfFile:exec];
    if (!data) return;

    const unsigned char *bytes = data.bytes;
    NSUInteger len = data.length;
    NSMutableString *cur = [NSMutableString string];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    void (^flush)(void) = ^{
        if (cur.length >= 3 && cur.length <= kMaxStringLen) {
            NSString *s = cur.copy;
            if (matchesFilter(s) && looksLikeIdentifier(s) && ![seen containsObject:s]) {
                [seen addObject:s];
                [stringOut addObject:s];
            }
        }
        [cur setString:@""];
    };

    for (NSUInteger i = 0; i < len; i++) {
        unsigned char c = bytes[i];
        if (c >= 32 && c < 127) [cur appendFormat:@"%c", c];
        else flush();
    }
    flush();

    [stringOut sortUsingSelector:@selector(compare:)];
    if (stringOut.count > kMaxStrings)
        [stringOut removeObjectsInRange:NSMakeRange(kMaxStrings, stringOut.count - kMaxStrings)];
}

static void scanResources(NSMutableArray<NSString *> *resOut) {
    NSBundle *b = [NSBundle mainBundle];
    NSString *resPath = [b resourcePath];
    if (!resPath) return;
    NSDirectoryEnumerator *en = [[NSFileManager defaultManager] enumeratorAtPath:resPath];
    NSString *rel;
    while ((rel = [en nextObject])) {
        if (matchesFilter(rel) && rel.length <= kMaxStringLen)
            [resOut addObject:rel];
    }
    [resOut sortUsingSelector:@selector(compare:)];
    if (resOut.count > kMaxResources)
        [resOut removeObjectsInRange:NSMakeRange(kMaxResources, resOut.count - kMaxResources)];
}

// ---------- Multi-path write ----------
static NSArray<NSString *> *writeDumpToDisk(NSString *content) {
    NSMutableArray<NSString *> *written = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docs = paths.firstObject;
    if (docs) {
        if (![fm fileExistsAtPath:docs]) {
            [fm createDirectoryAtPath:docs withIntermediateDirectories:YES attributes:nil error:nil];
        }
        NSString *p = [docs stringByAppendingPathComponent:@"app_dump.txt"];
        NSError *err = nil;
        if ([content writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
            [written addObject:p];
            NSLog(@"[appdumper] wrote %@ (%lu bytes)", p, (unsigned long)content.length);
        } else {
            NSLog(@"[appdumper] FAILED %@: %@", p, err);
        }
    }

    // /tmp fallback
    NSString *tmpPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"app_dump.txt"];
    NSError *err = nil;
    if ([content writeToFile:tmpPath atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
        [written addObject:tmpPath];
        NSLog(@"[appdumper] wrote %@ (%lu bytes)", tmpPath, (unsigned long)content.length);
    } else {
        NSLog(@"[appdumper] FAILED %@: %@", tmpPath, err);
    }

    return written;
}

// ---------- Share sheet (robust with retry + fallback) ----------
static void showFallbackAlert(NSString *path) {
    UIViewController *top = topVisibleViewController();
    if (!top) {
        NSLog(@"[appdumper] fallback alert: no VC — path is %@", path);
        UIPasteboard.generalPasteboard.string = path;
        return;
    }

    NSString *msg = [NSString stringWithFormat:
        @"Dump saved to:\n\n%@\n\nPath copied to clipboard.", path];

    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"Dump Saved"
                          message:msg
                   preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Copy Path"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        UIPasteboard.generalPasteboard.string = path;
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];

    UIPasteboard.generalPasteboard.string = path;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            [top presentViewController:alert animated:YES completion:nil];
        } @catch (NSException *e) {
            NSLog(@"[appdumper] alert present threw: %@", e);
        }
    });
}

static void presentShareSheetRecursive(NSString *path, int attempt) {
    if (attempt > 3) {
        NSLog(@"[appdumper] share sheet failed 3x — falling back to alert");
        showFallbackAlert(path);
        return;
    }

    UIViewController *top = topVisibleViewController();
    if (!top) {
        NSLog(@"[appdumper] attempt %d: no top VC, retrying...", attempt);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            presentShareSheetRecursive(path, attempt + 1);
        });
        return;
    }

    if (!top.isViewLoaded || top.view.window == nil) {
        NSLog(@"[appdumper] attempt %d: top VC not in window, retrying...", attempt);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            presentShareSheetRecursive(path, attempt + 1);
        });
        return;
    }

    UIActivityViewController *vc = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];

    UIWindow *w = top.view.window;
    vc.popoverPresentationController.sourceView = w;
    vc.popoverPresentationController.sourceRect = CGRectMake(
        w.bounds.size.width / 2, w.bounds.size.height / 2, 1, 1);

    __block BOOL didPresent = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            [top presentViewController:vc animated:YES completion:^{
                didPresent = YES;
                NSLog(@"[appdumper] share sheet presented on attempt %d", attempt);
            }];
        } @catch (NSException *e) {
            NSLog(@"[appdumper] present threw: %@", e);
        }
    });

    // If presentation didn't happen within 3s, retry
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!didPresent) {
            NSLog(@"[appdumper] attempt %d did not present, retrying...", attempt);
            presentShareSheetRecursive(path, attempt + 1);
        }
    });
}

// ---------- Master ----------
static void dumpAll(void) {
    @try {
        NSBundle *b = [NSBundle mainBundle];
        NSMutableArray *p1Names = [NSMutableArray array];
        NSMutableArray *p2Names = [NSMutableArray array];
        NSMutableArray<NSString *> *strings = [NSMutableArray array];
        NSMutableArray<NSString *> *resources = [NSMutableArray array];

        scanClasses(p1Names, p2Names);
        scanStrings(strings);
        scanResources(resources);

        if (p1Names.count > kMaxP1Classes)
            [p1Names removeObjectsInRange:NSMakeRange(kMaxP1Classes, p1Names.count - kMaxP1Classes)];
        if (p2Names.count > kMaxP2Classes)
            [p2Names removeObjectsInRange:NSMakeRange(kMaxP2Classes, p2Names.count - kMaxP2Classes)];

        NSMutableString *out = [NSMutableString string];

        [out appendString:@"# APP DUMP — FILTERED (coins/currency/gifts)\n"];
        [out appendString:@"# Format: P1=name match | P2=member match | strings | resources\n"];
        [out appendFormat:@"# App:        %@\n", [b objectForInfoDictionaryKey:@"CFBundleName"] ?: @"?"];
        [out appendFormat:@"# Bundle:     %@\n", [b bundleIdentifier] ?: @"?"];
        [out appendFormat:@"# Version:    %@ (%@)\n",
            [b objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?",
            [b objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?"];
        [out appendFormat:@"# Device:     %@ iOS %@\n",
            [[UIDevice currentDevice] model], [[UIDevice currentDevice] systemVersion]];
        [out appendFormat:@"# Date:       %@\n", [NSDate date]];
        [out appendString:@"#\n"];
        [out appendFormat:@"# P1 classes:  %lu\n", (unsigned long)p1Names.count];
        [out appendFormat:@"# P2 classes:  %lu\n", (unsigned long)p2Names.count];
        [out appendFormat:@"# Strings:     %lu\n", (unsigned long)strings.count];
        [out appendFormat:@"# Resources:   %lu\n", (unsigned long)resources.count];
        [out appendString:@"\n"];

        [out appendFormat:@"=== P1 CLASS NAMES (%lu) ===\n", (unsigned long)p1Names.count];
        for (NSString *n in p1Names) [out appendFormat:@"%@\n", n];
        [out appendString:@"\n"];

        [out appendFormat:@"=== P1 DETAIL (%lu) ===\n", (unsigned long)p1Names.count];
        for (NSString *n in p1Names) {
            Class cls = NSClassFromString(n);
            if (!cls) continue;
            appendClassDetail(out, cls, n, YES, nil);
        }
        [out appendString:@"\n"];

        [out appendFormat:@"=== P2 CLASS NAMES (%lu) ===\n", (unsigned long)p2Names.count];
        for (NSDictionary *d in p2Names) {
            [out appendFormat:@"%@  (%@)\n", d[@"name"],
                [d[@"hits"] componentsJoinedByString:@", "]];
        }
        [out appendString:@"\n"];

        [out appendFormat:@"=== P2 DETAIL (%lu) ===\n", (unsigned long)p2Names.count];
        for (NSDictionary *d in p2Names) {
            Class cls = NSClassFromString(d[@"name"]);
            if (!cls) continue;
            appendClassDetail(out, cls, d[@"name"], NO,
                              [d[@"hits"] componentsJoinedByString:@", "]);
        }
        [out appendString:@"\n"];

        [out appendFormat:@"=== STRINGS (%lu) ===\n", (unsigned long)strings.count];
        for (NSString *s in strings) [out appendFormat:@"%@\n", s];
        [out appendString:@"\n"];

        [out appendFormat:@"=== RESOURCES (%lu) ===\n", (unsigned long)resources.count];
        for (NSString *s in resources) [out appendFormat:@"%@\n", s];

        NSData *tmp = [out dataUsingEncoding:NSUTF8StringEncoding];
        [out appendFormat:@"\n# Total: %lu bytes (%.1f KB)\n",
            (unsigned long)tmp.length, (double)tmp.length / 1024.0];

        NSArray<NSString *> *paths = writeDumpToDisk(out);
        if (paths.count == 0) {
            NSLog(@"[appdumper] NO PATHS WRITABLE — aborting share");
            return;
        }

        // Prefer Documents path for sharing
        NSString *sharePath = paths.firstObject;
        for (NSString *p in paths) {
            if ([p rangeOfString:@"/Documents/"].location != NSNotFound) {
                sharePath = p;
                break;
            }
        }
        NSLog(@"[appdumper] sharing from: %@", sharePath);

        // Wait for the app to be fully active before presenting
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
            NSLog(@"[appdumper] app in background — waiting 3s");
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                presentShareSheetRecursive(sharePath, 1);
            });
        } else {
            presentShareSheetRecursive(sharePath, 1);
        }
    } @catch (NSException *e) {
        NSLog(@"[appdumper] exception: %@", e);
    }
}

__attribute__((constructor))
static void appdumper_init(void) {
    NSLog(@"[appdumper] loaded into %@", [[NSBundle mainBundle] bundlePath]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ dumpAll(); });
}
