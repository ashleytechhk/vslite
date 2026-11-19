import AppKit

enum SplitAxis: String, Codable {
    case horizontal, vertical

    func length(_ size: CGSize) -> CGFloat {
        self == .horizontal ? size.width : size.height
    }
}

// Each group owns its proportions. Leaves keep the same live Pane when moved.
final class LayoutNode {
    static let gap: CGFloat = 6
    let pane: Pane?
    let axis: SplitAxis
    weak var parent: LayoutNode?
    private(set) var children: [LayoutNode] = []
    var frame = CGRect.zero
    var weight: CGFloat = 1
    var bars: [Divider] = []

    init(_ pane: Pane) { self.pane = pane; axis = .horizontal }
    init(axis: SplitAxis) { self.axis = axis; pane = nil }

    func insert(_ child: LayoutNode, at i: Int) {
        children.insert(child, at: i)
        child.parent = self
        equalizeChildren()
    }

    func remove(_ child: LayoutNode) {
        children.removeAll { $0 === child }
        child.parent = nil
        equalizeChildren()
    }

    // A replacement occupies the same slot in the outer group.
    func replace(_ old: LayoutNode, with new: LayoutNode) {
        guard let index = children.firstIndex(where: { $0 === old }) else { return }
        new.weight = old.weight
        children[index] = new
        old.parent = nil
        new.parent = self
    }

    private func equalizeChildren() {
        for child in children { child.weight = 1 }
    }

    var minimum: CGSize {
        if pane != nil { return CGSize(width: 260, height: 140) }
        let sizes = children.map(\.minimum)
        let gaps = CGFloat(max(0, children.count - 1)) * Self.gap
        if axis == .horizontal {
            return CGSize(width: sizes.map(\.width).reduce(gaps,+), height: sizes.map(\.height).max() ?? 0)
        }
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(gaps,+))
    }

    func arrange(in rect: CGRect) {
        frame = rect
        if let pane { pane.frame = rect; return }
        var remaining = axis.length(rect.size) - CGFloat(max(0, children.count - 1)) * Self.gap
        let minima = children.map { axis.length($0.minimum) }
        var sizes = minima
        var active = Array(children.indices)
        while !active.isEmpty {
            let total = active.reduce(CGFloat.zero) { $0 + children[$1].weight }
            for i in active { sizes[i] = remaining * children[i].weight / total }
            let limited = active.filter { sizes[$0] < minima[$0] }
            if limited.isEmpty { break }
            for i in limited { sizes[i] = minima[i]; remaining -= minima[i] }
            active.removeAll { limited.contains($0) }
        }
        var rest = rect
        let edge: CGRectEdge = axis == .horizontal ? .minXEdge : .minYEdge
        for i in children.indices {
            let split = rest.divided(atDistance: sizes[i], from: edge)
            children[i].arrange(in: split.slice)
            rest = split.remainder
            if i < bars.count {
                let divider = rest.divided(atDistance: Self.gap, from: edge)
                bars[i].frame = divider.slice
                rest = divider.remainder
            }
        }
    }

    func resize(after i: Int, by delta: CGFloat) {
        let left = children[i], right = children[i+1]
        for child in children { child.weight = axis.length(child.frame.size) }
        let movement = max(axis.length(left.minimum) - left.weight,
                           min(delta, right.weight - axis.length(right.minimum)))
        left.weight += movement
        right.weight -= movement
    }
}
