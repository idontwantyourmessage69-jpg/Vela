import SwiftUI

/// Music mode. Placeholder for step 1; the local-file player arrives in step 2.
struct MusicHomeView: View {
    let onExit: () -> Void

    var body: some View {
        NavigationStack {
            PlaceholderBody(
                symbol: "music.note",
                tint: Color(red: 0.55, green: 0.35, blue: 1.00),
                message: "Your music library and player go here."
            )
            .navigationTitle("Listen")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    SwitchModeButton(action: onExit)
                }
            }
        }
    }
}
