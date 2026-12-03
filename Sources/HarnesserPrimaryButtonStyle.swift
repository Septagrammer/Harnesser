import SwiftUI

struct HarnesserPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    static let color = Color(red: 0.25, green: 0.20, blue: 0.75)

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Color.white)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .background(Self.color.opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45),
                        in: RoundedRectangle(cornerRadius: 14))
            .contentShape(RoundedRectangle(cornerRadius: 14))
    }
}
