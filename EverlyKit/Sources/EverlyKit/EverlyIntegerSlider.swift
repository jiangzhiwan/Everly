import SwiftUI

public struct EverlyIntegerSlider: View {
    @Binding private var value: Int64
    private let range: ClosedRange<Int64>
    private let label: String
    @Environment(\.isEnabled) private var isEnabled

    public init(value: Binding<Int64>, in range: ClosedRange<Int64>, label: String) {
        _value = value
        self.range = range
        self.label = label
    }

    public var body: some View {
        GeometryReader { geometry in
            let travel = max(1, geometry.size.width - 28)
            let distance = Double(range.upperBound - range.lowerBound)
            let progress = distance == 0 ? 0 : Double(clamp(value) - range.lowerBound) / distance
            ZStack(alignment: .leading) {
                Capsule().fill(EverlyKitTheme.roseSoft).frame(height: 7)
                Capsule().fill(EverlyKitTheme.rose).frame(width: 14 + travel * progress, height: 7)
                Circle()
                    .fill(EverlyKitTheme.canvas)
                    .overlay { Circle().strokeBorder(EverlyKitTheme.goldThread) }
                    .overlay { Image(systemName: "heart.fill").font(.system(size: 11)).foregroundStyle(EverlyKitTheme.rose) }
                    .frame(width: 28, height: 28)
                    .offset(x: travel * progress)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { gesture in
                guard isEnabled else { return }
                let fraction = min(1, max(0, (gesture.location.x - 14) / travel))
                value = clamp(range.lowerBound + Int64((distance * fraction).rounded()))
            })
        }
        .frame(height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(value.formatted())
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            switch direction {
            case .increment: if value < range.upperBound { value += 1 }
            case .decrement: if value > range.lowerBound { value -= 1 }
            @unknown default: break
            }
        }
    }

    private func clamp(_ number: Int64) -> Int64 {
        min(range.upperBound, max(range.lowerBound, number))
    }
}
