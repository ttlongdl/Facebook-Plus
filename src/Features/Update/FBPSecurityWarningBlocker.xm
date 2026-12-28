// Experimental, audited against Facebook 591.0.0.
// Restrict interception to the two OS upgrade promotion filters; never touch
// the generic QuickPromotion base class, OS reporting or security enforcement.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

// Both concrete classes declare one instance method with encoding
// B48@0:8@16@24^@32@40. The relative method lists in the IPA point to the
// same selector reference. Resolve it from the runtime rather than guessing
// a selector name or hard-coding an unslid Mach-O address.
typedef BOOL (*FBPOSUpgradeFilterIMP)(id, SEL, id, id, void *, id);

static FBPOSUpgradeFilterIMP gOriginalInterstitial = NULL;
static FBPOSUpgradeFilterIMP gOriginalMegaphone = NULL;

static BOOL FBPInterstitialFilter(id receiver, SEL command, id first, id second,
                                  void *outValue, id fourth) {
    FBPTraceFire("osupgrade.interstitial.invoked");
    BOOL eligible = gOriginalInterstitial(receiver, command, first, second, outValue, fourth);
    if (eligible && FBPEnabled(FBPKeyHideOSUpgradeInterstitial)) {
        FBPTraceFire("osupgrade.interstitial.suppressed");
        return NO;
    }
    return eligible;
}

static BOOL FBPMegaphoneFilter(id receiver, SEL command, id first, id second,
                               void *outValue, id fourth) {
    FBPTraceFire("osupgrade.megaphone.invoked");
    BOOL eligible = gOriginalMegaphone(receiver, command, first, second, outValue, fourth);
    if (eligible && FBPEnabled(FBPKeyHideOSUpgradeMegaphone)) {
        FBPTraceFire("osupgrade.megaphone.suppressed");
        return NO;
    }
    return eligible;
}

static Method FBPVerifiedOSUpgradeMethod(Class cls, Class expectedBase) {
    if (!cls || !expectedBase || class_getSuperclass(cls) != expectedBase) return NULL;
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method result = NULL;
    if (methods && count == 1) {
        Method candidate = methods[0];
        const char *encoding = method_getTypeEncoding(candidate);
        if (encoding && strcmp(encoding, "B48@0:8@16@24^@32@40") == 0 &&
            method_getNumberOfArguments(candidate) == 6) {
            result = candidate;
        }
    }
    free(methods);
    return result;
}

void FBPInitSecurityWarningBlocker(void) {
    // Until a new host build has been audited, pass through on other versions.
    NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    if (![version isEqualToString:@"591.0.0"]) return;

    Class base = objc_getClass("FBQuickPromotionFilter");
    Class full = objc_getClass("FBQuickPromotionFBOSUpgradeInterstitialFilter");
    Class banner = objc_getClass("FBQuickPromotionFBOSUpgradeMegaphoneFilter");
    if (!base || !full || !banner) return;

    FBP_ONCE(gOSUpgradeFilters) {
        Method fullMethod = FBPVerifiedOSUpgradeMethod(full, base);
        Method bannerMethod = FBPVerifiedOSUpgradeMethod(banner, base);
        if (!fullMethod || !bannerMethod ||
            method_getName(fullMethod) != method_getName(bannerMethod)) {
            FBPTraceLine(@"osupgrade: class or shared method ABI differs; leaving filters unchanged");
            return;
        }

        gOriginalInterstitial = (FBPOSUpgradeFilterIMP)method_getImplementation(fullMethod);
        gOriginalMegaphone = (FBPOSUpgradeFilterIMP)method_getImplementation(bannerMethod);
        if (!gOriginalInterstitial || !gOriginalMegaphone ||
            (IMP)gOriginalInterstitial == (IMP)FBPInterstitialFilter ||
            (IMP)gOriginalMegaphone == (IMP)FBPMegaphoneFilter) {
            FBPTraceLine(@"osupgrade: invalid or already-installed IMP; leaving filters unchanged");
            return;
        }

        method_setImplementation(fullMethod, (IMP)FBPInterstitialFilter);
        method_setImplementation(bannerMethod, (IMP)FBPMegaphoneFilter);
        FBPTraceLine(@"osupgrade: installed two opt-in filters for %@",
                     NSStringFromSelector(method_getName(fullMethod)));
    }
}
