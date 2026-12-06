import SwiftUI

/// Two mutually exclusive tap actions on one view: a single tap is delivered
/// after a short delay so a double tap can cancel it, avoiding the classic
/// single-then-double firing on a double-click.
struct SingleDoubleTapModifier: ViewModifier {
    let onSingle: () -> Void
    let onDouble: () -> Void

    @State private var singleWork: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onTapGesture(count: 2) {
                singleWork?.cancel()
                singleWork = nil
                onDouble()
            }
            .onTapGesture {
                singleWork?.cancel()
                let work = DispatchWorkItem {
                    onSingle()
                    singleWork = nil
                }
                singleWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
    }
}

extension View {
    func singleDoubleTap(onSingle: @escaping () -> Void,
                         onDouble: @escaping () -> Void) -> some View {
        modifier(SingleDoubleTapModifier(onSingle: onSingle, onDouble: onDouble))
    }
}