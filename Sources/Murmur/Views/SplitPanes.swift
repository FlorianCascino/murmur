import AppKit
import SwiftUI

/// Two panes side by side with a divider you can drag. Used instead of HSplitView, whose AppKit
/// panes can keep an old height when their content changes, which pushed the transcript and
/// summary down the window when a summary or accurate pass started.
struct SplitPanes<Left: View, Right: View>: View {
    @ViewBuilder var left: Left
    @ViewBuilder var right: Right
    @AppStorage("transcriptShare") private var share = 0.5
    @State private var shareAtStart: Double?

    var body: some View {
        GeometryReader { geo in
            let total = max(1, geo.size.width)
            HStack(spacing: 0) {
                left.frame(width: leftWidth(total), height: geo.size.height, alignment: .top)
                divider(total)
                right.frame(width: total - leftWidth(total) - 1, height: geo.size.height, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func leftWidth(_ total: CGFloat) -> CGFloat {
        let low = min(320, total * 0.45), high = total - min(340, total * 0.5)
        return min(max(total * share, low), high)
    }

    private func divider(_ total: CGFloat) -> some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1)
            .overlay {
                Color.clear.frame(width: 9).contentShape(Rectangle())
                    .onHover { $0 ? NSCursor.resizeLeftRight.set() : NSCursor.arrow.set() }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { g in
                            let start = shareAtStart ?? Double(leftWidth(total) / total)
                            shareAtStart = start
                            share = Double(leftWidthClamped(start * total + g.translation.width, total) / total)
                        }
                        .onEnded { _ in shareAtStart = nil })
            }
            .zIndex(1)
    }

    private func leftWidthClamped(_ width: CGFloat, _ total: CGFloat) -> CGFloat {
        min(max(width, min(320, total * 0.45)), total - min(340, total * 0.5))
    }
}
