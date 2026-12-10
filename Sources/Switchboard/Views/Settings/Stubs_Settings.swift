import SwiftUI
// Temporary stub: replaced by the Settings work.
struct SettingsView: View { var body: some View { Text("Settings") } }
enum ServerUpdate {
    enum Offer { case none, update, byHand, package, appOlder, tooOld }
    @MainActor static func offer(_ store: AppStore) -> Offer { .none }
}
