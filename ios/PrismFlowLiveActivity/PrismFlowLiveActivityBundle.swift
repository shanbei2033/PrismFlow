import SwiftUI
import WidgetKit

@main
struct PrismFlowLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        #if canImport(ActivityKit)
        PrismFlowLiveActivityWidget()
        #endif
    }
}
