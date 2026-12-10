import SwiftUI
// Temporary stub: replaced by the dock panels work.
struct DockInspector: View { var body: some View { Text("Dock") } }
struct ReadOnlyDiffList: View { let files: [JSON]; var body: some View { Text("Diff") } }
enum DiffParse { static func counts(_ files: [JSON]) -> (Int, Int) { (0, 0) } }
