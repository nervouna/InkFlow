#ifndef INKFLOW_NATIVE_MODULE_H
#define INKFLOW_NATIVE_MODULE_H
#import <InputMethodKit/InputMethodKit.h>

void IFApplyCandidateFont(IMKCandidates * _Nonnull panel, double size);
void IFApplyMinimumVerticalWidth(IMKCandidates * _Nonnull panel);
NSWindow * _Nullable IFCandidateWindow(IMKCandidates * _Nonnull panel);
#endif
