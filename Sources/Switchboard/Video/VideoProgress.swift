import SwiftUI

/// Over a video that waits for its bytes: a ring that fills with the download (a spinner while its
/// size isn't known), and how much of it is here.
struct VideoProgress: View {
    let received: Int64
    let total: Int64
    var text: String?
    var ring: CGFloat = 56

    var body: some View {
        let line = text ?? BlobDownload.progressText(received, of: total)
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(.black.opacity(0.55))
                if total > 0 {
                    Circle().stroke(.white.opacity(0.25), lineWidth: 3).padding(5)
                    Circle().trim(from: 0, to: max(0.02, min(1, Double(received) / Double(total))))
                        .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90)).padding(5)
                        .animation(.linear(duration: 0.1), value: received)
                } else {
                    ProgressView().controlSize(.small).tint(.white).environment(\.colorScheme, .dark)
                }
            }
            .frame(width: ring, height: ring)
            if !line.isEmpty {
                Text(line).font(.callout).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.isEmpty ? "Loading the video" : "Loading the video, \(line)")
    }
}
