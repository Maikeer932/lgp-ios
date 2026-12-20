import SwiftUI
import UIKit

/// Local artwork only. The warm scene is the top middle cell of the original contact sheet.
struct LgCinemaArtwork: View {
    var warm: Bool
    @Environment(\.accessibilityReduceTransparency) private var solid
    private static let desert: UIImage? = {
        guard let source = UIImage(named: "CinemaFrames")?.cgImage else { return nil }
        let side = CGFloat(source.width / 3)
        guard let cell = source.cropping(to: CGRect(x: side + 2, y: 2, width: side - 4, height: side - 4)) else { return nil }
        return UIImage(cgImage: cell)
    }()

    var body: some View {
        GeometryReader { geo in
            let height = min(geo.size.width * 1.18, geo.size.height * 0.62)
            ZStack(alignment: .top) {
                LinearGradient(colors: [warm ? Color(red: 0.40, green: 0.19, blue: 0.08) : Color(red: 0.09, green: 0.21, blue: 0.28), LgColors.bg], startPoint: .top, endPoint: .bottom)
                if !solid, let image = warm ? Self.desert : UIImage(named: "CinemaSea") {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                        .frame(width: geo.size.width, height: height)
                        .clipped()
                        .overlay(Color.black.opacity(0.31))
                        .mask(LinearGradient(stops: [
                            .init(color: .black, location: 0.3),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct LgSubtitlePreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: SubtitlePreference
    @State private var previous: SubtitlePreference
    let onSelect: (SubtitlePreference) -> Void

    init(initial: SubtitlePreference, onSelect: @escaping (SubtitlePreference) -> Void) {
        _selection = State(initialValue: initial)
        _previous = State(initialValue: initial == .off ? .chinese : initial)
        self.onSelect = onSelect
    }

    private func select(_ value: SubtitlePreference) {
        guard value != selection else { return }
        if value != .off { previous = value }
        selection = value
        onSelect(value)
    }

    var body: some View {
        ZStack {
            LgCinemaArtwork(warm: false).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        LgLiquidGlassIconButton(systemName: "chevron.left") { dismiss() }
                            .accessibilityLabel("返回")
                        Spacer()
                        Toggle("启用字幕", isOn: Binding(get: { selection != .off }, set: { select($0 ? previous : .off) }))
                            .fixedSize().padding(.horizontal, 14).frame(minHeight: 46)
                            .lgGlassSurface(shape: Capsule())
                    }
                    Text("字幕").lgTextStyle(LgType.displayMedium)
                    VStack(spacing: 4) {
                        if selection == .chinese {
                            Text("潮水总会回到岸边。").lgTextStyle(LgType.headline)
                        }
                        if selection != .off {
                            Text("The tide always returns.").lgTextStyle(LgType.subhead)
                        }
                    }
                    .shadow(color: .black, radius: 3)
                    .frame(maxWidth: .infinity, minHeight: 125, alignment: .bottom)
                    Text("默认字幕").lgTextStyle(LgType.footnote).foregroundColor(LgColors.label2)
                    ForEach(SubtitlePreference.allCases, id: \.self) { value in
                        Button { select(value) } label: {
                            HStack(spacing: 14) {
                                Image(systemName: value == .off ? "captions.bubble" : "captions.bubble.fill")
                                Text(value.label).lgTextStyle(LgType.headline)
                                Spacer()
                                Image(systemName: value == selection ? "checkmark.circle.fill" : "circle")
                            }
                            .padding(18)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.white.opacity(value == selection ? 0.92 : 0.14), lineWidth: 1.25))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(value == selection ? .isSelected : [])
                    }
                    Text("仅作预览，实际字幕取决于片源提供的轨道。")
                        .lgTextStyle(LgType.footnote).foregroundColor(LgColors.label2)
                }
                .padding(18)
            }
        }
        .foregroundColor(LgColors.label)
    }
}
