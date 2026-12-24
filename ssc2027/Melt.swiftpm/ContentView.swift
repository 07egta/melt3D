import SwiftUI

struct ContentView: View {
    @State private var scene = MeltScene()

    var body: some View {
        VStack(spacing: 20) {
            Text("Melt").font(.largeTitle.bold())

            MeltView(scene: scene)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .accessibilityLabel("A 3D sphere next to a 3D ring")

            LabeledContent("Distance") {
                Slider(value: $scene.distance, in: 0...2.5)
                    .accessibilityLabel("Distance between shapes")
            }
            LabeledContent("Melt") {
                Slider(value: $scene.melt, in: 0...1)
                    .accessibilityLabel("Melt amount")
            }
            // TASK 3: guide the visitor through your story here.
        }
        .padding(24)
    }
}
