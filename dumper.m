// dumper.m — iOS dylib, OPTIMIZED filtered dump + multi-path delivery
// Delivery: document picker → share sheet → alert → Filza → clipboard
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
            @"coin", @"coins", @"token", @"tokens",
            @"gem", @"gems", @"diamond", @"diamonds",
            @"crystal", @"crystals", @"ingot", @"ingots",
            @"gold", @"silver", @"bronze",
            @"currency", @"currencies", @"money", @"cash",
            @"balance", @"wallet", @"wallets",
            @"credit", @"credits", @"point", @"points",
            @"voucher", @"vouchers", @"coupon", @"coupons",
            @"gift", @"gifts", @"present", @"presents",
            @"reward", @"rewards", @"bonus", @"bonuses",
            @"prize", @"prizes", @"loot", @"drop", @"drops",
            @"store", @"stores", @"shop", @"shops",
            @"purchase", @"purchases", @"iap",
            @"paywall", @"paywalls", @"sku", @"skus",
            @"product", @"products", @"price", @"prices",
            @"account", @"accounts",
            @"transaction", @"transactions",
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

// ---------- Log buffer ----------
static NSMutableString *gLog = nil;
static void logLine(NSString *fmt, ...) {
    if (!gLog) gLog = [NSMutableString string];
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    [gLog appendFormat:@"%@\n", s];
    NSLog(@"[appdumper] %@", s);
}

// ---------- Paths ----------
static NSString *appDocumentsDumpPath(void) {
    NSArray *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docs = paths.firstObject;
    if (!docs) docs = NSTemporaryDirectory();
    return [docs stringByAppendingPathComponent:@"app_dump.txt"];
}

static NSArray<NSString *> *candidateDumpPaths(void) {
    NSMutableArray *a = [NSMutableArray array];
    [a addObject:@"/tmp/app_dump.txt"];
    [a addObject:@"/var/mobile/Documents/app_dump.txt"];
    [a addObject:appDocumentsDumpPath()];
    [a addObject:[NSTemporaryDirectory() stringByAppendingPathComponent:@"app_dump.txt"]];
    return a;
}

// ---------- Class detail (optimizer) ----------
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
    for (NSString *l in ivLines) { if (emitted >= memberCap) break; [out appendFormat:@"%@\n", l]; emitted++; }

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
    for (NSString *l in propLines) { if (emitted >= memberCap) break; [out appendFormat:@"%@\n", l]; emitted++; }

    NSMutableArray<NSString *> *selNames = [NSMutableArray array];
    Method *methods = class_copyMethodList(cls, &cnt);
    for (unsigned int i = 0; i < cnt; i++)
        [selNames addObject:NSStringFromSelector(method_getName(methods[i]))];
    free(methods);
    [selNames sortUsingSelector:@selector(compare:)];
    for (NSString *sel in selNames) {
        if (emitted >= memberCap) break;
        if (includeAllMembers || matchesFilter(sel)) { [out appendFormat:@"  - %@\n", sel]; emitted++; }
    }

    NSMutableArray<NSString *> *clsNames = [NSMutableArray array];
    methods = class_copyMethodList(object_getClass(cls), &cnt);
    for (unsigned int i = 0; i < cnt; i++)
        [clsNames addObject:NSStringFromSelector(method_getName(methods[i]))];
    free(methods);
    [clsNames sortUsingSelector:@selector(compare:)];
    for (NSString *sel in clsNames) {
        if (emitted >= memberCap) break;
        if (includeAllMembers || matchesFilter(sel)) { [out appendFormat:@"  + %@\n", sel]; emitted++; }
    }

    if (emitted >= memberCap)
        [out appendFormat:@"  ... (capped at %lu)\n", (unsigned long)memberCap];
}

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
        if (matchesFilter(name)) { [p1Names addObject:name]; continue; }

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
        if (hits.count > 0) [p2Names addObject:@{@"name": name, @"hits": [hits copy]}];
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
        if (matchesFilter(rel) && rel.length <= kMaxStringLen) [resOut addObject:rel];
    }
    [resOut sortUsingSelector:@selector(compare:)];
    if (resOut.count > kMaxResources)
        [resOut removeObjectsInRange:NSMakeRange(kMaxResources, resOut.count - kMaxResources)];
}

// ---------- Multi-path write ----------
static NSArray<NSString *> *writeDumpToDisk(NSString *content) {
    NSMutableArray<NSString *> *written = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];

    for (NSString *p in candidateDumpPaths()) {
        NSString *dir = [p stringByDeletingLastPathComponent];
        if (![fm fileExistsAtPath:dir]) {
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        }
        NSError *err = nil;
        BOOL ok = [content writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:&err];
        if (ok) {
            [written addObject:p];
            logLine(@"WROTE %@ (%lu bytes)", p, (unsigned long)content.length);
        } else {
            logLine(@"FAILED %@: %@", p, err.localizedDescription ?: @"unknown");
        }
    }

    // pointer file so Filza can find the best path instantly
    if (written.count > 0) {
        NSString *ptr = [NSString stringWithFormat:
            @"best_path=%@\nall_paths=\n%@\n",
            written.firstObject,
            [written componentsJoinedByString:@"\n"]];
        for (NSString *p in @[@"/tmp/app_dumper_path.txt",
                              @"/var/mobile/Documents/app_dumper_path.txt"]) {
            [ptr writeToFile:p atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
    }

    return written;
}

// ---------- UI: overlay window + delivery ----------
static UIWindow *gOverlayWindow = nil;
static UIViewController *gOverlayVC = nil;
static UIWindow *gPrevKeyWindow = nil;

@interface DumperPickerDelegate : NSObject <UIDocumentPickerDelegate>
@property (nonatomic, copy) void (^onFinish)(BOOL saved);
@end
@implementation DumperPickerDelegate
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    if (self.onFinish) self.onFinish(NO);
}
- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (self.onFinish) self.onFinish(YES);
}
@end

static DumperPickerDelegate *gPickerDelegate = nil;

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
    return fallback;
}

static UIWindow *createOverlayWindow(void) {
    UIWindow *w = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        w = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
        break;
    }
    if (!w) return nil;

    gPrevKeyWindow = findKeyWindow();
    w.windowLevel = UIWindowLevelAlert + 100;
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor clearColor];
    w.rootViewController = vc;
    [w makeKeyAndVisible];
    gOverlayWindow = w;
    gOverlayVC = vc;
    logLine(@"overlay window created (level=%f)", (double)w.windowLevel);
    return w;
}

static void cleanupOverlay(void) {
    if (gOverlayWindow) {
        gOverlayWindow.hidden = YES;
        gOverlayWindow = nil;
        gOverlayVC = nil;
        logLine(@"overlay window cleaned up");
    }
    if (gPrevKeyWindow) {
        [gPrevKeyWindow makeKeyWindow];
        gPrevKeyWindow = nil;
    }
}

static void showFallbackAlert(NSString *path, NSString *content) {
    if (!gOverlayVC) return;

    NSString *msg = [NSString stringWithFormat:
        @"Dump saved to:\n\n%@\n\nAlso copied to clipboard. You can also open it in Filza.",
        path];

    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:@"Dump Ready"
                          message:msg
                   preferredStyle:UIAlertControllerStyleAlert];

    [alert addAction:[UIAlertAction actionWithTitle:@"Copy Path"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        UIPasteboard.generalPasteboard.string = path;
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"Open in Filza"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *a) {
        NSString *urlStr = [NSString stringWithFormat:@"filza://view%@", path];
        NSURL *u = [NSURL URLWithString:urlStr];
        if (u && [UIApplication.sharedApplication canOpenURL:u]) {
            [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil];
        }
    }]];

    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *a) {
        cleanupOverlay();
    }]];

    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            [gOverlayVC presentViewController:alert animated:YES completion:nil];
            logLine(@"fallback alert presented");
        } @catch (NSException *e) {
            logLine(@"alert exception: %@", e);
            cleanupOverlay();
        }
    });
}

static void presentShareSheet(NSString *path) {
    if (!gOverlayVC) { showFallbackAlert(path, nil); return; }

    UIActivityViewController *vc = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];

    UIWindow *w = gOverlayWindow;
    if (w) {
        vc.popoverPresentationController.sourceView = w;
        vc.popoverPresentationController.sourceRect = CGRectMake(
            w.bounds.size.width / 2, w.bounds.size.height / 2, 1, 1);
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            [gOverlayVC presentViewController:vc animated:YES completion:^{
                logLine(@"share sheet presented");
            }];
        } @catch (NSException *e) {
            logLine(@"share sheet exception: %@", e);
            showFallbackAlert(path, nil);
        }
    });
}

static void presentDocumentPicker(NSString *path, void (^onFail)(void)) {
    if (!gOverlayVC) { if (onFail) onFail(); return; }

    NSURL *fileURL = [NSURL fileURLWithPath:path];
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc] initForExportingURLs:@[fileURL] asCopy:YES];
    picker.delegate = gPickerDelegate;
    picker.allowsMultipleSelection = NO;
    picker.shouldShowFileExtensions = YES;

    __block BOOL presented = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        @try {
            [gOverlayVC presentViewController:picker animated:YES completion:^{
                presented = YES;
                logLine(@"document picker presented");
            }];
        } @catch (NSException *e) {
            logLine(@"picker exception: %@", e);
            if (onFail) onFail();
        }
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (!presented) {
            logLine(@"picker did not present in time");
            if (onFail) onFail();
        }
    });
}

// ---------- Delivery orchestrator ----------
static void deliverDump(NSString *content, NSArray<NSString *> *paths) {
    if (paths.count == 0) {
        logLine(@"no writable path — cannot deliver");
        return;
    }

    // pick the best path: /tmp first, then Documents
    NSString *best = paths.firstObject;
    for (NSString *p in paths) {
        if ([p hasPrefix:@"/tmp/"]) { best = p; break; }
    }
    logLine(@"best path: %@", best);

    // clipboard always
    UIPasteboard.generalPasteboard.string = content;
    logLine(@"clipboard copy done (%lu chars)", (unsigned long)content.length);

    // overlay UI
    if (!createOverlayWindow()) {
        logLine(@"no window scene — skipping UI delivery");
        return;
    }

    // delegate for picker cleanup
    gPickerDelegate = [DumperPickerDelegate new];
    __weak DumperPickerDelegate *weakDel = gPickerDelegate;
    gPickerDelegate.onFinish = ^(BOOL saved) {
        DumperPickerDelegate *strongDel = weakDel;
        logLine(@"picker finished saved=%d", saved);
        if (strongDel) strongDel.onFinish = nil;
        cleanupOverlay();
        if (!saved) {
            // optional: show alert with path so user can still get it
            // (we already copied to clipboard)
        }
    };

    // 1) document picker → Save to Files / Downloads
    presentDocumentPicker(best, ^{
        // 2) fallback share sheet
        presentShareSheet(best);
    });

    // 3) hard fallback after 6s if nothing is presented
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (gOverlayVC && gOverlayVC.presentedViewController == nil) {
            logLine(@"nothing presented after 6s — falling back to alert");
            showFallbackAlert(best, content);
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
        deliverDump(out, paths);

        // write log next to dump
        NSString *logPath = @"/tmp/app_dumper_log.txt";
        [gLog writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSLog(@"[appdumper] log at %@", logPath);
    } @catch (NSException *e) {
        NSLog(@"[appdumper] exception: %@", e);
    }
}

__attribute__((constructor))
static void appdumper_init(void) {
    NSLog(@"[appdumper] loaded into %@", [[NSBundle mainBundle] bundlePath]);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ dumpAll(); });
}
