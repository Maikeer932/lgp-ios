import SwiftUI

struct LgSwitch: View {
    @Binding var isOn: Bool
    var enabled: Bool = true

    var body: some View {
        Toggle(isOn: $isOn) { Text("开关") }
            .labelsHidden()
            .toggleStyle(.switch)
            .fixedSize()
            .frame(minHeight: LgSpacing.minTouchTarget)
            .disabled(!enabled)
    }
}
