import SwiftUI

/// Work42 hosts a custom header (`Work42WidgetCustomHeader.makeHeaderView()`) as its own 30 pt remote scene, and the
/// scene's `NSHostingView` negotiates its window's minimum and maximum size from the root view. A root whose size depends
/// on its own content (a baseline-aligned `HStack` of two labels, an unbounded `Spacer`) can keep reporting a new size
/// during that negotiation; AppKit then raises "window needs another Update Constraints pass" and the extension dies.
///
/// `headerRoot()` gives every header root one stable policy that does not depend on its content:
/// - the height is exactly `headerRootHeight`, whatever the labels are and whatever height is proposed;
/// - the minimum width is 0 and the maximum is unbounded, so the width follows the scene and never the text;
/// - content is clipped to that box, and `lineLimit(1)` keeps the labels from asking for a second line.
///
/// Do not add `minimumScaleFactor` inside a header root: it makes the label's size depend on the proposal.
let headerRootHeight: CGFloat = 30

extension View {
    func headerRoot() -> some View {
        self
            .lineLimit(1)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .frame(height: headerRootHeight, alignment: .center)
            .fixedSize(horizontal: false, vertical: true)
            .clipped()
    }
}
