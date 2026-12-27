#import "InkFlowNative.h"

@interface IMKCandidates (InkFlowFontCompatibility)
- (void)setFontSize:(double)size;
@end

@protocol IFNativeCandidateLayout <NSObject>
- (id<IFNativeCandidateLayout>)candidateWindowController;
- (id<IFNativeCandidateLayout>)layoutTraits;
- (void)setLineDefaultLength:(double)length;
@end

@interface IMKCandidates (InkFlowWidthCompatibility)
- (id<IFNativeCandidateLayout>)if_candidateController;
- (void)if_applyMinimumVerticalWidth;
@end

@implementation IMKCandidates (InkFlowWidthCompatibility)
- (id<IFNativeCandidateLayout>)if_candidateController {
    id<IFNativeCandidateLayout> implementation=(id)_private;
    if (![implementation respondsToSelector:@selector(candidateWindowController)]) return nil;
    return [implementation candidateWindowController];
}

- (void)if_applyMinimumVerticalWidth {
    if (self.panelType!=kIMKSingleColumnScrollingCandidatePanel) return;
    id<IFNativeCandidateLayout> controller=[self if_candidateController];
    if (![controller respondsToSelector:@selector(layoutTraits)]) return;
    id<IFNativeCandidateLayout> traits=[controller layoutTraits];
    if ([traits respondsToSelector:@selector(setLineDefaultLength:)]) [traits setLineDefaultLength:150.0];
}
@end

NSWindow *IFCandidateWindow(IMKCandidates *panel) {
    NSWindowController *controller=(id)[panel if_candidateController];
    if (![controller isKindOfClass:NSWindowController.class] || !controller.isWindowLoaded) return nil;
    return controller.window;
}

void IFApplyCandidateFont(IMKCandidates *panel, double size) {
    if ([panel respondsToSelector:@selector(setFontSize:)]) [panel setFontSize:size];
}

void IFApplyMinimumVerticalWidth(IMKCandidates *panel) {
    [panel if_applyMinimumVerticalWidth];
}
