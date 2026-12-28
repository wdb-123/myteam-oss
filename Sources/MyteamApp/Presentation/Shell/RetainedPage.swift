import SwiftUI

/// Redraws on its own when something it reads changes, without its parent.
struct Scope<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

extension View {
    func pageVisible(_ active: Bool) -> some View {
        opacity(active ? 1 : 0)
            .allowsHitTesting(active)
            .accessibilityHidden(!active)
    }
}

/// Keep frequently revisited pages alive after their first visit.
/// Reports and sensitive device details are deliberately not kept here.
struct RetainedPage<Content: View>: View {
    let active: Bool
    @ViewBuilder var content: () -> Content
    @State private var visited = false

    var body: some View {
        if active || visited {
            GeometryReader { area in
                content().frame(width: area.size.width, height: area.size.height, alignment: .topLeading)
            }
            .pageVisible(active)
            .onAppear { visited = true }
        }
    }
}
