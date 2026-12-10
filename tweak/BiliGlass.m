//
//  BiliGlass.m
//  注入到哔哩哔哩的实验性 dylib：让 App 以为自己在宽屏 / 折叠设备上。
//
//  这不是"打开某个开关"，而是改运行时判定：
//    1. sysctl("hw.machine") → 返回 iPhone19,4（iPhone Duo 的机型标识）
//    2. -[UITraitCollection horizontalSizeClass] → 恒为 Regular（宽屏）
//
//  风险：size class 是全进程级的，UI 可能错位；如果崩溃，把注入的包删掉重装即可。
//

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <string.h>
#import <sys/sysctl.h>

#define BiliLog(fmt, ...) NSLog(@"[BiliGlass] " fmt, ##__VA_ARGS__)

static NSString *const kFakeMachine = @"iPhone19,4";

/// 是否连 idiom 一起伪装成 iPad。默认关闭，先只试宽屏。
static const BOOL kSpoofIdiomAsPad = NO;

/// 是否伪装 size class。全进程级改动，启动阶段容易把 UIKit 搞崩，
/// 第一版默认关闭——先确认 dylib 本身能加载、能改机型。
static const BOOL kSpoofSizeClass = NO;

#pragma mark - sysctl 拦截

static int (*gOrigSysctlByName)(const char *, void *, size_t *, void *, size_t) = NULL;

static int BiliHookedSysctlByName(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (name != NULL && oldp != NULL && oldlenp != NULL && strcmp(name, "hw.machine") == 0) {
        const char *fake = kFakeMachine.UTF8String;
        size_t length = strlen(fake) + 1;
        if (*oldlenp < length) {
            *oldlenp = length;
            return 0;
        }
        memcpy(oldp, fake, length);
        *oldlenp = length;
        BiliLog("hw.machine → %s", fake);
        return 0;
    }

    if (gOrigSysctlByName == NULL) {
        gOrigSysctlByName = (int (*)(const char *, void *, size_t *, void *, size_t))
                            dlsym(RTLD_NEXT, "sysctlbyname");
    }
    if (gOrigSysctlByName == NULL) {
        return -1;
    }
    return gOrigSysctlByName(name, oldp, oldlenp, newp, newlen);
}

__attribute__((used)) static struct {
    const void *replacement;
    const void *replacee;
} interpose_sysctlbyname __attribute__((section("__DATA,__interpose"))) = {
    (const void *)&BiliHookedSysctlByName,
    (const void *)&sysctlbyname
};

#pragma mark - Trait collection 伪装

static UIUserInterfaceSizeClass (*gOrigHorizontalSizeClass)(id, SEL) = NULL;

static UIUserInterfaceSizeClass BiliHookedHorizontalSizeClass(id self, SEL _cmd) {
    UIUserInterfaceSizeClass original = gOrigHorizontalSizeClass ? gOrigHorizontalSizeClass(self, _cmd)
                                                                 : UIUserInterfaceSizeClassCompact;
    return UIUserInterfaceSizeClassRegular;
}

static UIUserInterfaceSizeClass (*gOrigVerticalSizeClass)(id, SEL) = NULL;

static UIUserInterfaceSizeClass BiliHookedVerticalSizeClass(id self, SEL _cmd) {
    return UIUserInterfaceSizeClassRegular;
}

static UIUserInterfaceIdiom (*gOrigIdiom)(id, SEL) = NULL;

static UIUserInterfaceIdiom BiliHookedIdiom(id self, SEL _cmd) {
    if (kSpoofIdiomAsPad) {
        return UIUserInterfaceIdiomPad;
    }
    return gOrigIdiom ? gOrigIdiom(self, _cmd) : UIUserInterfaceIdiomPhone;
}

#pragma mark - 安装

static BOOL BiliSwap(Class cls, SEL sel, IMP newIMP, IMP *outOld) {
    Method method = class_getInstanceMethod(cls, sel);
    if (method == NULL) {
        BiliLog("找不到方法 %@ -%@", NSStringFromClass(cls), NSStringFromSelector(sel));
        return NO;
    }
    if (outOld != NULL) {
        *outOld = method_getImplementation(method);
    }
    return class_addMethod(cls, sel, newIMP, method_getTypeEncoding(method)) ||
           method_setImplementation(method, newIMP) != NULL;
}

__attribute__((constructor))
static void BiliGlassInstall(void) {
    BiliLog("loaded");

    Class traitClass = NSClassFromString(@"UITraitCollection");
    if (traitClass != NULL && kSpoofSizeClass) {
        BiliSwap(traitClass,
                 @selector(horizontalSizeClass),
                 (IMP)BiliHookedHorizontalSizeClass,
                 (IMP *)&gOrigHorizontalSizeClass);
        BiliSwap(traitClass,
                 @selector(verticalSizeClass),
                 (IMP)BiliHookedVerticalSizeClass,
                 (IMP *)&gOrigVerticalSizeClass);
        BiliLog("trait swizzle done");
    }

    Class deviceClass = NSClassFromString(@"UIDevice");
    if (deviceClass != NULL) {
        BiliSwap(deviceClass,
                 @selector(userInterfaceIdiom),
                 (IMP)BiliHookedIdiom,
                 (IMP *)&gOrigIdiom);
    }
}
