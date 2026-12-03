import SwiftUI

/// Video mode. Placeholder for step 1; the ad-blocking browser arrives in step 3.
struct VideoHomeView: View {
    let onExit: () -> Void

    var body: some View {
        NavigationStack {
            PlaceholderBody(
                symbol: "play.rectangle.fill",
                tint: Color(red: 0.95, green: 0.25, blue: 0.30),
                message: "The ad-free video browser goes here."
            )
            .navigationTitle("Watch")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    SwitchModeButton(action: onExit)
                }
            }
        }
    }
}

/// Shared pieces used by both mode screens.
struct SwitchModeButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Switch mode", systemImage: "square.grid.2x2")
        }
    }
}

struct PlaceholderBody: View {
    let symbol: String
    let tint: Color
    let message: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 60))
                .foregroundStyle(tint)
            Text(message)
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Coming in a later build.")
                .foregroundStyle(.secondary)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
