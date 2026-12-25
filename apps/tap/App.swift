import SwiftUI
import UIKit

@main
struct TapApp: App {
    var body: some Scene {
        WindowGroup { CounterView() }
    }
}

struct CounterView: View {
    @AppStorage("count") private var count = 0

    var body: some View {
        VStack(spacing: 40) {
            Spacer()
            Text("\(count)")
                .font(.system(size: 110, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .accessibilityLabel("Count \(count)")
            Button {
                count += 1
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } label: {
                Text("Tap")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .frame(width: 210, height: 210)
                    .background(Circle().fill(Color.indigo))
            }
            Spacer()
            Button("Reset") { count = 0 }
                .font(.title3)
                .disabled(count == 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
