import WidgetKit
import SwiftUI

@main
struct ConcenterWidgetsBundle: WidgetBundle {
    var body: some Widget {
        #if os(iOS)
        MedicationLiveActivityWidget()
        #endif
    }
}
