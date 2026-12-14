// Split.swift (v28): resizable panels. Marko, 14.12.2026: "Please, in the Talk Mode, make resizable panels."
// A divider that is a handle: a hairline with a grip in the middle, orange under the pointer and while dragged, the resize
// cursor; the value it moves is kept by the caller (@AppStorage), so the split stays between launches. Used between Talk Mode
// and the messenger (axis .horizontal: drag left/right) and above the typing box (axis .vertical: drag up/down).
import AppKit
import SwiftUI

struct SplitHandle: View {
    let axis: Axis                     // the direction it is dragged
    @Binding var value: Double         // the size it changes (points)
    let range: ClosedRange<Double>
    var sign: Double = 1               // -1: dragging toward the start makes the value bigger (the box under the divider)
    let id: String
    @State private var hover = false
    @State private var start: Double?

    var body: some View {
        let lit = hover || start != nil
        let across: CGFloat = 9
        ZStack {
            Rectangle().fill(lit ? Ink.orange.opacity(0.9) : Ink.line)
                .frame(width: axis == .horizontal ? (lit ? 2 as CGFloat : 1) : nil, height: axis == .vertical ? (lit ? 2 as CGFloat : 1) : nil)
            Capsule().fill(lit ? Ink.orange : Ink.grey.opacity(0.55))
                .frame(width: axis == .horizontal ? 4 as CGFloat : 34, height: axis == .horizontal ? 34 as CGFloat : 4)
        }
        .frame(width: axis == .horizontal ? across : nil, height: axis == .vertical ? across : nil)
        .frame(maxWidth: axis == .vertical ? .infinity : nil, maxHeight: axis == .horizontal ? .infinity : nil)
        .contentShape(Rectangle())
        .onHover { h in
            hover = h
            if h { (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { g in
                if start == nil { start = value }
                let d = Double(axis == .horizontal ? g.translation.width : g.translation.height) * sign
                value = min(range.upperBound, max(range.lowerBound, (start ?? value) + d))
            }
            .onEnded { _ in start = nil })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Divider")
        .accessibilityIdentifier(id)
        .accessibilityValue(String(format: "%.0f", value))
        .accessibilityAdjustableAction { dir in
            let step = dir == .increment ? 20.0 : -20.0
            value = min(range.upperBound, max(range.lowerBound, value + step))
        }
        .help("Drag to resize")
    }
}
