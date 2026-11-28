// A custom header is hosted as a 30 pt scene whose NSHostingView negotiates the window's size from the root view, so the
// root must report a size that does not depend on its content. These tests lay the real header roots out in an
// NSHostingView, which is the same sizing path (without the window): they cannot reproduce the crash itself.

#if canImport(AppKit)
import AppKit
import Foundation
import SwiftUI
import Testing
import Work42PluginKit
@testable import Meet42PluginWidgets

/// Written from `Layout.sizeThatFits` (nonisolated) and read on the main actor after layout, never concurrently.
private final class SizeBox: @unchecked Sendable {
    nonisolated(unsafe) var size = CGSize(width: -1, height: -1)
}

/// Records the size its content reports for a zero proposal, then lays the content out normally.
private struct MinimumProbe<Content: View>: View {
    let box: SizeBox
    @ViewBuilder let content: Content

    var body: some View { ProbeLayout(box: box) { content } }

    private struct ProbeLayout: Layout {
        let box: SizeBox
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let child = subviews.first else { return .zero }
            box.size = child.sizeThatFits(.zero)
            return child.sizeThatFits(proposal)
        }
        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

@MainActor
@Suite("Header roots keep a fixed size")
struct HeaderRootTests {
    private func fitting<V: View>(_ view: V, width: CGFloat? = nil) -> CGSize {
        let hosting = NSHostingView(rootView: view)
        if let width { hosting.frame = NSRect(x: 0, y: 0, width: width, height: 30) }
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    private func label(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(text).font(.system(size: 13, weight: .semibold))
            Text(text).font(.system(size: 11))
            Spacer(minLength: 0)
        }
    }

    @Test func heightIsFixedWhateverTheContent() {
        let short = fitting(label("May").headerRoot())
        let long = fitting(label(String(repeating: "October 2026 · Oct 25 — Oct 31 · 67 events ", count: 12)).headerRoot())
        let multiline = fitting(label("a\nb\nc\nd").headerRoot())
        #expect(short.height == headerRootHeight)
        #expect(long.height == headerRootHeight)
        #expect(multiline.height == headerRootHeight)
    }

    /// What the root answers when it is offered no room at all: the minimum size the hosting view reads.
    private func minimumSize<V: View>(_ view: V) -> CGSize {
        let box = SizeBox()
        let hosting = NSHostingView(rootView: MinimumProbe(box: box) { view })
        hosting.layoutSubtreeIfNeeded()
        return box.size
    }

    @Test func minimumSizeDoesNotFollowTheText() {
        let short = minimumSize(label("May").headerRoot())
        let long = minimumSize(label(String(repeating: "October 2026 · Oct 25 — Oct 31 · 67 events ", count: 12)).headerRoot())
        #expect(short == long)
        #expect(short.width == 0)
        #expect(short.height == headerRootHeight)
    }

    @Test func heightHoldsAtEveryHostedWidth() {
        for width in [40, 120, 420, 2000] as [CGFloat] {
            let size = fitting(label(String(repeating: "wide ", count: 40)).headerRoot(), width: width)
            #expect(size.height == headerRootHeight, "width \(width)")
        }
    }

    @Test func calendarHeaderUsesTheFixedRoot() {
        #expect(fitting(CalendarWidget().makeHeaderView()).height == headerRootHeight)
    }

    @Test func permissionsHeaderUsesTheFixedRoot() {
        #expect(fitting(PermissionsWidget().makeHeaderView()).height == headerRootHeight)
    }
}
#endif
