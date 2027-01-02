#if os(iOS)
import SwiftUI

/// Keeps a dated page on the right day, and gives the Home root its sideways day swipe and its "tap the tab again to
/// go back to the top". A modifier of its own, so the page's own modifier chain does not grow.
struct PerformanceDayNavigation: ViewModifier {
    static let topID = "performance.top"

    @Binding var day: String
    let isRoot: Bool
    let swipesDays: Bool
    let refreshSeq: Int
    let earliestDay: String?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.scrollToTopSignal) private var scrollToTopSignal
    @State private var lastToday = Repository.logicalDayKey(Date())

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .simultaneousGesture(daySwipe, including: swipesDays ? .all : .subviews)
                .onChange(of: scrollToTopSignal) { _, _ in
                    withAnimation(.easeOut(duration: 0.35)) { proxy.scrollTo(Self.topID, anchor: .top) }
                }
        }
        .onAppear { followToday() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { followToday() } }
        .onChange(of: refreshSeq) { _, _ in followToday() }
    }

    private func followToday() {
        let today = Repository.logicalDayKey(Date())
        guard today != lastToday else { return }
        day = DayRollover.day(showing: day, previousToday: lastToday, today: today, isRoot: isRoot)
        lastToday = today
    }

    private var daySwipe: some Gesture {
        DragGesture(minimumDistance: 24).onEnded { value in
            let dx = value.translation.width, dy = value.translation.height
            guard abs(dx) > 60, abs(dx) > abs(dy) * 1.6 else { return }
            let next = DayRollover.swiped(from: day, by: -TodayView.daySwipeDelta(dx: dx),
                                          today: Repository.logicalDayKey(Date()), earliest: earliestDay)
            if next != day { day = next }
        }
    }
}
#endif
