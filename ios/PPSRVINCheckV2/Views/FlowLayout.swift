import SwiftUI

/// Horizontal flow layout that keeps each pill, badge, or metadata token intact
/// on a single line and wraps onto a new row whenever the next item would
/// exceed the available width.
nonisolated struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 5

    init(spacing: CGFloat = 8, lineSpacing: CGFloat = 5) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let rows = computeRows(proposal: proposal, subviews: subviews)
        guard !rows.isEmpty else { return .zero }

        var maxRowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0

        for (index, row) in rows.enumerated() {
            maxRowWidth = max(maxRowWidth, row.width)
            totalHeight += row.height
            if index > 0 {
                totalHeight += lineSpacing
            }
        }

        if let proposedWidth = proposal.width, proposedWidth.isFinite, proposedWidth > 0 {
            let resolvedWidth = rows.count > 1
                ? proposedWidth
                : min(proposedWidth, ceil(maxRowWidth))
            return CGSize(width: resolvedWidth, height: totalHeight)
        }
        return CGSize(width: ceil(maxRowWidth), height: totalHeight)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let rows = computeRows(
            proposal: ProposedViewSize(width: bounds.width, height: proposal.height),
            subviews: subviews
        )

        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for element in row.elements {
                let itemWidth = min(element.size.width, bounds.width)
                let itemY = y + (row.height - element.size.height) * 0.5
                element.subview.place(
                    at: CGPoint(x: x, y: itemY),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: itemWidth, height: element.size.height)
                )
                x += itemWidth + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct RowElement {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var elements: [RowElement] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(proposal: ProposedViewSize, subviews: Subviews) -> [Row] {
        let maxWidth: CGFloat = {
            if let w = proposal.width, w.isFinite, w > 0 {
                return w
            }
            return .greatestFiniteMagnitude
        }()

        let itemProposal = maxWidth < .greatestFiniteMagnitude
            ? ProposedViewSize(width: maxWidth, height: nil)
            : .unspecified

        var rows: [Row] = []
        var current = Row()

        for subview in subviews {
            let measured = subview.sizeThatFits(itemProposal)
            guard measured.width > 0 || measured.height > 0 else { continue }
            let clampedWidth = min(measured.width, maxWidth)
            let size = CGSize(width: clampedWidth, height: measured.height)

            let candidateWidth = current.elements.isEmpty
                ? size.width
                : current.width + spacing + size.width

            if !current.elements.isEmpty && (candidateWidth - maxWidth) > 0.5 {
                rows.append(current)
                current = Row(
                    elements: [RowElement(subview: subview, size: size)],
                    width: size.width,
                    height: size.height
                )
            } else {
                current.elements.append(RowElement(subview: subview, size: size))
                current.width = candidateWidth
                current.height = max(current.height, size.height)
            }
        }

        if !current.elements.isEmpty {
            rows.append(current)
        }

        return rows
    }
}
