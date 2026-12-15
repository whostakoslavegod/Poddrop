import SwiftUI
import AppKit

// The command-line SDK can predate macOS 26. Resolve the public AppKit class
// where it is present without requiring a new Xcode installation to build.
private struct SystemGlass: NSViewRepresentable {
    let radius: CGFloat
    static var glassType: NSView.Type? {
        guard let type = NSClassFromString("NSGlassEffectView") as? NSView.Type,
              type.instancesRespond(to: NSSelectorFromString("setCornerRadius:")) else { return nil }
        return type
    }

    func makeNSView(context: Context) -> NSView {
        guard let type = Self.glassType else { return NSView() }
        return type.init(frame: .zero)
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.responds(to: NSSelectorFromString("setCornerRadius:")) {
            view.setValue(NSNumber(value: Double(radius)), forKey: "cornerRadius")
        }
    }
}

private struct GlassSurface: View {
    let radius: CGFloat
    let sidebar: Bool
    @Environment(\.colorScheme) var scheme
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceTransparency) var opaque

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let strong = contrast == .increased
        let dark = scheme == .dark
        ZStack {
            if opaque || strong {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                if SystemGlass.glassType != nil {
                    SystemGlass(radius: radius)
                } else {
                    shape.fill(.regularMaterial)
                }
                // A subtle highlight keeps the edge visible even on an inactive
                // window or when macOS suppresses backdrop rendering.
                shape.fill(LinearGradient(colors: [
                    Color.white.opacity(dark ? 0.075 : 0.34), Color.white.opacity(dark ? 0.025 : 0.12)
                ], startPoint: .topLeading, endPoint: .bottomTrailing))
                shape.strokeBorder(LinearGradient(colors: [
                    Color.white.opacity(dark ? 0.24 : 0.85), Color.white.opacity(0.06),
                    Color.white.opacity(dark ? 0.11 : 0.55)
                ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            }
            shape.strokeBorder(Color.primary.opacity(strong ? 0.48 : dark ? 0.10 : 0.08), lineWidth: strong ? 1 : 0.6)
        }
        .shadow(color: .black.opacity(opaque || strong ? 0 : dark ? 0.16 : 0.065),
                radius: sidebar ? 8 : 3, y: sidebar ? 3 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    func podGlass(_ radius: CGFloat = 18, sidebar: Bool = false) -> some View {
        background { GlassSurface(radius: radius, sidebar: sidebar) }
    }
}

/// Also works for the prominent buttons in a sheet or a narrow toolbar.
struct PodPrimary: ButtonStyle {
    var large = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: large ? 14 : 13, weight: .semibold))
            .lineLimit(1).fixedSize()
            .padding(.horizontal, large ? 21 : 15)
            .frame(height: large ? 42 : 34)
            .foregroundStyle(.white)
            .background {
                Capsule().fill(LinearGradient(colors: [Color(red: 0.025, green: 0.40, blue: 0.85),
                                                        Color(red: 0.015, green: 0.30, blue: 0.75)],
                                              startPoint: .top, endPoint: .bottom))
                    .overlay { Capsule().fill(.black.opacity(configuration.isPressed ? 0.17 : 0)) }
                    .overlay { Capsule().strokeBorder(.white.opacity(contrast == .increased ? 0.65 : 0.28), lineWidth: 1) }
                    .shadow(color: .blue.opacity(configuration.isPressed ? 0.06 : 0.18), radius: 4, y: 2)
            }
            .opacity(enabled ? 1 : 0.45)
            .contentShape(Capsule())
    }
}

struct PodSearch: View {
    let prompt: String
    @Binding var text: String
    let focus: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(prompt, text: $text).textFieldStyle(.plain)
                .focused(focus).onExitCommand { text = ""; focus.wrappedValue = false }
                .accessibilityLabel(prompt)
            if !text.isEmpty {
                Button { text = ""; focus.wrappedValue = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        .frame(width: 20, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(tr("Очистить поиск", "Clear search"))
            }
        }
        .padding(.horizontal, 12).frame(height: 34)
        .podGlass(17)
        .overlay { Capsule().strokeBorder(focus.wrappedValue ? Color.accentColor : .clear, lineWidth: 2).allowsHitTesting(false) }
        .background { Button(tr("Искать", "Find")) { focus.wrappedValue = true }.keyboardShortcut("f").opacity(0).accessibilityHidden(true) }
    }
}

struct PodSidebarStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        SidebarItem(label: configuration.label, selected: selected, pressed: configuration.isPressed)
    }

    private struct SidebarItem: View {
        let label: ButtonStyleConfiguration.Label
        let selected, pressed: Bool
        @State var hovered = false
        @Environment(\.colorSchemeContrast) var contrast
        @Environment(\.isEnabled) var enabled
        var body: some View {
            label
                .background {
                    Capsule()
                        .fill(selected ? Color.accentColor.opacity(pressed ? 0.25 : hovered ? 0.20 : 0.15)
                                       : Color.primary.opacity(pressed ? 0.12 : hovered ? 0.065 : 0))
                        .overlay { Capsule().strokeBorder(selected && contrast == .increased ? Color.primary : .clear) }
                }
                .contentShape(Capsule())
                .onHover { hovered = $0 }
                .opacity(enabled ? 1 : 0.48)
        }
    }
}

struct SidebarUtilityStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary.opacity(configuration.isPressed ? 1 : 0.72))
            .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
            .padding(.horizontal, 10)
            .contentShape(Capsule())
            .background(configuration.isPressed ? Color.primary.opacity(0.10) : .clear, in: Capsule())
    }
}
