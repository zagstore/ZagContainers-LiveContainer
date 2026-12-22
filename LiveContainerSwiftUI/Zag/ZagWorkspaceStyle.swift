// SPDX-License-Identifier: AGPL-3.0-or-later
//
//  ZagWorkspaceStyle.swift — Zag Containers workspace (Build 85)
//
//  The visual vocabulary of the approved Build 85 designs, built from Zag
//  Store's own: the Your Sources pane (material, theme glow, light edge,
//  hairline), heavy rounded hero numerals with the theme gradient, capsule
//  chips, and the Zag gradient. Pure SwiftUI: no runtime state is read here
//  except the Store's theme colour preference.
//

import SwiftUI
import UIKit

// MARK: Theme

@available(iOS 16.0, *)
enum ZagWorkspaceTheme {
	/// Zag Store's theme colour (Settings › Appearance), read as Display P3
	/// components exactly as the Store reads it. Default #3F8EF7.
	static func color(hex: String?) -> Color {
		let value = (hex ?? "#3F8EF7").trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "#", with: "")
		guard value.count == 6, let rgb = UInt32(value, radix: 16) else {
			return Color(uiColor: UIColor(displayP3Red: 63 / 255, green: 142 / 255, blue: 247 / 255, alpha: 1))
		}
		return Color(uiColor: UIColor(displayP3Red: CGFloat((rgb >> 16) & 0xFF) / 255,
									  green: CGFloat((rgb >> 8) & 0xFF) / 255,
									  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1))
	}

	static let green = Color(red: 0.19, green: 0.82, blue: 0.35)
	static let orange = Color(red: 1.0, green: 0.62, blue: 0.04)
	static let red = Color(red: 1.0, green: 0.27, blue: 0.23)

	/// Profile monogram colours, chosen by a stable hash of the profile's
	/// folder name, so a profile keeps its colour when renamed or reordered.
	static let profilePalette: [Color] = [
		Color(red: 0.25, green: 0.56, blue: 0.97), Color(red: 0.91, green: 0.35, blue: 0.05),
		Color(red: 0.44, green: 0.28, blue: 0.91), Color(red: 0.05, green: 0.62, blue: 0.48),
		Color(red: 0.84, green: 0.20, blue: 0.52), Color(red: 0.96, green: 0.62, blue: 0.0),
		Color(red: 0.10, green: 0.55, blue: 0.68), Color(red: 0.55, green: 0.40, blue: 0.30)
	]

	static func profileColor(_ key: String) -> Color {
		var hash: UInt32 = 2166136261
		for byte in key.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
		return profilePalette[Int(hash % UInt32(profilePalette.count))]
	}
}

@available(iOS 16.0, *)
struct ZagThemeKey: EnvironmentKey { static let defaultValue: Color = ZagWorkspaceTheme.color(hex: nil) }
@available(iOS 16.0, *)
extension EnvironmentValues {
	/// The Store's theme colour for workspace views.
	var zagTheme: Color {
		get { self[ZagThemeKey.self] }
		set { self[ZagThemeKey.self] = newValue }
	}
}

/// Reads the Store's theme preference and passes it down, live.
@available(iOS 16.0, *)
struct ZagThemeReader<Content: View>: View {
	@AppStorage("Feather.userTintColor") private var hex = "#3F8EF7"
	@ViewBuilder let content: () -> Content
	var body: some View { content().environment(\.zagTheme, ZagWorkspaceTheme.color(hex: hex)) }
}

// MARK: Pane

/// The Your Sources pane: regular material, theme glow from the top-leading
/// corner, a light top edge and a hairline. Reduce Transparency: opaque.
@available(iOS 16.0, *)
struct ZagPane: ViewModifier {
	var radius: CGFloat = 26
	var glow = false
	var tint: Color? = nil
	@Environment(\.zagTheme) private var theme
	@Environment(\.colorScheme) private var scheme
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency

	func body(content: Content) -> some View {
		content.background {
			let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
			ZStack {
				if reduceTransparency {
					shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
				} else {
					shape.fill(.regularMaterial)
				}
				if glow || tint != nil {
					shape.fill(RadialGradient(colors: [(tint ?? theme).opacity(scheme == .dark ? 0.26 : 0.16), .clear],
											  center: .topLeading, startRadius: 0, endRadius: 320))
				}
				shape.strokeBorder(LinearGradient(colors: [.white.opacity(scheme == .dark ? 0.2 : 0.75), .white.opacity(0)],
												  startPoint: .top, endPoint: .center), lineWidth: 0.75)
				shape.strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.75)
			}
		}
	}
}

@available(iOS 16.0, *)
extension View {
	func zagPane(radius: CGFloat = 26, glow: Bool = false, tint: Color? = nil) -> some View {
		modifier(ZagPane(radius: radius, glow: glow, tint: tint))
	}
}

/// The workspace ground: a theme glow at the top over the Store's own surface.
/// Transparent below, so custom wallpapers and themes keep showing through.
@available(iOS 16.0, *)
struct ZagWorkspaceGround: View {
	var tint: Color? = nil
	var secondary: Color? = nil
	@Environment(\.zagTheme) private var theme
	@Environment(\.colorScheme) private var scheme
	var body: some View {
		GeometryReader { proxy in
			ZStack(alignment: .top) {
				RadialGradient(colors: [(tint ?? theme).opacity(scheme == .dark ? 0.30 : 0.18), .clear],
							   center: UnitPoint(x: 0.2, y: 0), startRadius: 0, endRadius: max(proxy.size.width, 420))
				RadialGradient(colors: [(secondary ?? Color(red: 0.42, green: 0.18, blue: 1.0)).opacity(scheme == .dark ? 0.22 : 0.10), .clear],
							   center: UnitPoint(x: 1, y: 0.04), startRadius: 0, endRadius: max(proxy.size.width * 0.8, 320))
			}
			.frame(height: min(proxy.size.height, 620))
			.frame(maxHeight: .infinity, alignment: .top)
		}
		.ignoresSafeArea()
		.allowsHitTesting(false)
		.accessibilityHidden(true)
	}
}

// MARK: Type

@available(iOS 16.0, *)
extension Font {
	/// Zag Store's rounded display face (the Your Sources title).
	static func zagRounded(_ style: Font.TextStyle, weight: Font.Weight = .bold) -> Font {
		.system(style, design: .rounded, weight: weight)
	}
}

/// Heavy rounded numerals that catch the theme colour, as in Your Sources.
@available(iOS 16.0, *)
struct ZagHeroNumber: View {
	let text: String
	var size: CGFloat = 52
	@Environment(\.zagTheme) private var theme
	@Environment(\.colorScheme) private var scheme
	var body: some View {
		Text(text)
			.font(.system(size: size, weight: .heavy, design: .rounded))
			.monospacedDigit()
			.lineLimit(1)
			.minimumScaleFactor(0.5)
			.foregroundStyle(LinearGradient(colors: [.primary, theme.opacity(scheme == .dark ? 0.9 : 0.8)],
											startPoint: .topLeading, endPoint: .bottomTrailing))
	}
}

@available(iOS 16.0, *)
struct ZagEyebrow: View {
	let text: String
	var body: some View {
		Text(text.uppercased())
			.font(.caption.weight(.semibold))
			.tracking(0.6)
			.foregroundStyle(.secondary)
	}
}

/// A section title: 22 pt bold rounded, with an optional trailing control.
@available(iOS 16.0, *)
struct ZagSectionTitle<Trailing: View>: View {
	let title: String
	var subtitle: String? = nil
	@ViewBuilder var trailing: () -> Trailing
	var body: some View {
		HStack(alignment: .firstTextBaseline) {
			VStack(alignment: .leading, spacing: 2) {
				Text(title).font(.zagRounded(.title2)).accessibilityAddTraits(.isHeader)
				if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(.secondary) }
			}
			Spacer(minLength: 8)
			trailing()
		}
		.padding(.horizontal, 20)
		.padding(.top, 26)
		.padding(.bottom, 10)
	}
}

@available(iOS 16.0, *)
extension ZagSectionTitle where Trailing == EmptyView {
	init(title: String, subtitle: String? = nil) {
		self.init(title: title, subtitle: subtitle) { EmptyView() }
	}
}

// MARK: Chips and dots

@available(iOS 16.0, *)
struct ZagDot: View {
	let color: Color
	var size: CGFloat = 8
	var dashed = false
	var body: some View {
		Group {
			if dashed { Circle().strokeBorder(color, style: StrokeStyle(lineWidth: 1.5, dash: [2, 1.5])) }
			else { Circle().fill(color) }
		}
		.frame(width: size, height: size)
		.accessibilityHidden(true)
	}
}

@available(iOS 16.0, *)
struct ZagChip: View {
	let text: String
	var dot: Color? = nil
	var symbol: String? = nil
	/// Tinted chips (status) use the colour for text and a light fill.
	var tint: Color? = nil
	@Environment(\.dynamicTypeSize) private var typeSize
	var body: some View {
		// Accessibility sizes: the chip wraps its text instead of running off.
		let large = typeSize.isAccessibilitySize
		HStack(alignment: large ? .firstTextBaseline : .center, spacing: 6) {
			if let dot { ZagDot(color: dot) }
			if let symbol { Image(systemName: symbol).font(.caption.weight(.bold)) }
			Text(text).lineLimit(large ? nil : 1).fixedSize(horizontal: false, vertical: large)
		}
		.font(.footnote.weight(.semibold))
		.foregroundStyle(tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.primary))
		.padding(.horizontal, 10)
		.padding(.vertical, large ? 6 : 0)
		.frame(minHeight: 28)
		.background((tint ?? .primary).opacity(tint == nil ? 0.08 : 0.16), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
	}
}

/// A row that becomes a column at accessibility text sizes, so labels keep
/// the full width instead of truncating.
@available(iOS 16.0, *)
struct ZagAdaptiveStack<Content: View>: View {
	var spacing: CGFloat = 12
	var alignment: VerticalAlignment = .center
	@ViewBuilder let content: () -> Content
	@Environment(\.dynamicTypeSize) private var typeSize
	var body: some View {
		let layout = typeSize.isAccessibilitySize
			? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
			: AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
		layout(content)
	}
}

/// A profile's monogram: its initial on its stable colour.
@available(iOS 16.0, *)
struct ZagMonogram: View {
	let name: String
	let key: String
	var size: CGFloat = 32
	var body: some View {
		Text(String(name.trimmingCharacters(in: .whitespaces).first.map { String($0) } ?? "?").uppercased())
			.font(.system(size: size * 0.44, weight: .heavy, design: .rounded))
			.foregroundStyle(.white)
			.frame(width: size, height: size)
			.background(ZagWorkspaceTheme.profileColor(key), in: Circle())
			.accessibilityHidden(true)
	}
}

// MARK: Buttons

@available(iOS 16.0, *)
enum ZagWorkspaceButtonKind { case primary, tonal, plain, danger, glass }

/// The design's buttons. The visible capsule may be compact (34 pt), but the
/// touch target is always at least 44 pt.
@available(iOS 16.0, *)
struct ZagWorkspaceButtonStyle: ButtonStyle {
	var kind: ZagWorkspaceButtonKind = .primary
	var compact = false
	var fill = false
	@Environment(\.zagTheme) private var theme
	@Environment(\.isEnabled) private var enabled
	@Environment(\.colorScheme) private var scheme

	func makeBody(configuration: Configuration) -> some View {
		let height: CGFloat = compact ? 34 : 50
		configuration.label
			.font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
			.lineLimit(1)
			.minimumScaleFactor(0.8)
			.foregroundStyle(foreground)
			.padding(.horizontal, compact ? 14 : 18)
			.frame(maxWidth: fill ? .infinity : nil, minHeight: height)
			.background { background.clipShape(Capsule()) }
			.frame(minHeight: 44)
			.contentShape(Rectangle())
			.opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
	}

	private var foreground: Color {
		switch kind {
		case .primary: return .white
		case .tonal: return scheme == .dark ? theme.mix(with: .white, by: 0.35) : theme
		case .plain, .glass: return .primary
		case .danger: return scheme == .dark ? Color(red: 1, green: 0.48, blue: 0.44) : ZagWorkspaceTheme.red
		}
	}

	@ViewBuilder private var background: some View {
		switch kind {
		case .primary: theme
		case .tonal: theme.opacity(0.18)
		case .plain: Color.primary.opacity(0.08)
		case .danger: ZagWorkspaceTheme.red.opacity(0.16)
		case .glass: ZagGlassFill()
		}
	}
}

@available(iOS 16.0, *)
extension Color {
	/// Linear mix in sRGB; iOS 16 compatible (Color.mix is iOS 18).
	func mix(with other: Color, by amount: Double) -> Color {
		let a = UIColor(self), b = UIColor(other)
		var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
		var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
		a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
		b.getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
		let t = CGFloat(max(0, min(1, amount)))
		return Color(red: r1 + (r2 - r1) * t, green: g1 + (g2 - g1) * t, blue: b1 + (b2 - b1) * t, opacity: a1 + (a2 - a1) * t)
	}
}

/// Native Liquid Glass on iOS 26, thin material before it, opaque with
/// Reduce Transparency.
@available(iOS 16.0, *)
struct ZagGlassFill: View {
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
	var body: some View {
		if reduceTransparency {
			Color(uiColor: .secondarySystemBackground)
		} else if #available(iOS 26.0, *) {
			Color.clear.glassEffect(.regular.interactive(), in: .rect)
		} else {
			Rectangle().fill(.thinMaterial)
		}
	}
}

@available(iOS 16.0, *)
extension View {
	/// Glass in a shape: native glass on iOS 26, material before it.
	@ViewBuilder func zagGlass<S: Shape>(_ shape: S) -> some View {
		if #available(iOS 26.0, *) {
			modifier(ZagGlassModifier(shape: shape))
		} else {
			modifier(ZagMaterialGlassModifier(shape: shape))
		}
	}
}

@available(iOS 26.0, *)
private struct ZagGlassModifier<S: Shape>: ViewModifier {
	let shape: S
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
	func body(content: Content) -> some View {
		if reduceTransparency {
			content.background(Color(uiColor: .secondarySystemBackground), in: shape)
				.overlay(shape.stroke(Color(uiColor: .separator), lineWidth: 0.5))
		} else {
			content.glassEffect(.regular.interactive(), in: shape)
		}
	}
}

@available(iOS 16.0, *)
private struct ZagMaterialGlassModifier<S: Shape>: ViewModifier {
	let shape: S
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency
	func body(content: Content) -> some View {
		if reduceTransparency {
			content.background(Color(uiColor: .secondarySystemBackground), in: shape)
				.overlay(shape.stroke(Color(uiColor: .separator), lineWidth: 0.5))
		} else {
			content.background(.thinMaterial, in: shape)
				.overlay(shape.stroke(Color.primary.opacity(0.1), lineWidth: 0.5))
		}
	}
}

/// A 44 pt glass circle with a symbol (navigation and window controls).
@available(iOS 16.0, *)
struct ZagCircleButton: View {
	let symbol: String
	let label: String
	var action: () -> Void
	var body: some View {
		Button(action: action) {
			Image(systemName: symbol)
				.font(.system(size: 17, weight: .semibold))
				.foregroundStyle(.primary)
				.frame(width: 44, height: 44)
				.zagGlass(Circle())
		}
		.buttonStyle(.plain)
		.accessibilityLabel(Text(label))
	}
}

// MARK: Meters

/// Segmented meter: one segment per allowed session (or any count).
@available(iOS 16.0, *)
struct ZagSegmentMeter: View {
	let total: Int
	let filled: [Color]
	var height: CGFloat = 10
	var body: some View {
		HStack(spacing: 4) {
			ForEach(0..<max(total, 1), id: \.self) { index in
				Capsule().fill(index < filled.count ? filled[index] : Color.primary.opacity(0.08))
			}
		}
		.frame(height: height)
		.accessibilityHidden(true)
	}
}

/// A proportion bar (storage, memory).
@available(iOS 16.0, *)
struct ZagBar: View {
	let fraction: Double
	var color: Color
	var height: CGFloat = 6
	var body: some View {
		GeometryReader { proxy in
			ZStack(alignment: .leading) {
				Capsule().fill(Color.primary.opacity(0.08))
				Capsule().fill(color).frame(width: max(height, proxy.size.width * CGFloat(max(0, min(1, fraction)))))
			}
		}
		.frame(height: height)
		.accessibilityHidden(true)
	}
}

// MARK: Formatting

@available(iOS 16.0, *)
enum ZagWorkspaceFormat {
	static func bytes(_ value: Int64) -> String {
		ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
	}
	static func memory(_ value: Int64) -> String {
		ByteCountFormatter.string(fromByteCount: value, countStyle: .memory)
	}
	static func seconds(_ value: Double) -> String {
		value.formatted(.number.precision(.fractionLength(1))) + " s"
	}
	static func relativeDay(_ date: Date, now: Date = Date()) -> String {
		let calendar = Calendar.current
		if calendar.isDateInToday(date) { return ZagRuntimeTextBridge.text("today") }
		if calendar.isDateInYesterday(date) { return ZagRuntimeTextBridge.text("yesterday") }
		return date.formatted(.dateTime.day().month(.abbreviated))
	}
}

// MARK: Dismissal

/// Zag Store's sheet dismissal control, for Containers views the Store's
/// toolbar modifier can't reach (sheets presented from window controls).
/// Same rendering as ZagSetupToolbarAction.close: the system close button on
/// iOS 26, otherwise a 30 pt circular X.
@available(iOS 16.0, *)
struct ZagSheetCloseButton: View {
	let action: () -> Void
	var body: some View {
		if #available(iOS 26.0, *) {
			Button(role: .close, action: action)
		} else {
			Button(action: action) {
				Image(systemName: "xmark")
					.font(.system(size: 15, weight: .semibold))
					.foregroundStyle(.secondary)
					.frame(width: 30, height: 30)
					.background(Color(uiColor: .tertiarySystemFill), in: Circle())
					.frame(minWidth: 44, minHeight: 44)
					.contentShape(Rectangle())
			}
			.buttonStyle(.plain)
			.accessibilityLabel(Text(ZagRuntimeTextBridge.text("Close")))
		}
	}
}

/// Build 88: Zag Store's custom template symbols (zag.containers, zag.sliders),
/// loaded through UIKit. SwiftUI's Image("name") draws nothing for these
/// symbol assets in List rows and elsewhere (reproduced in the iOS 26.5
/// simulator); UIImage(named:) is the path the context menus already use.
enum ZagSymbol {
	static func image(_ name: String, textStyle: UIFont.TextStyle = .body, weight: UIImage.SymbolWeight = .regular) -> Image {
		let config = UIImage.SymbolConfiguration(textStyle: textStyle).applying(UIImage.SymbolConfiguration(weight: weight))
		guard let image = UIImage(named: name, in: .main, with: config) else { return Image(systemName: "questionmark.square.dashed") }
		return Image(uiImage: image.withRenderingMode(.alwaysTemplate))
	}
	static func image(_ name: String, pointSize: CGFloat, weight: UIImage.SymbolWeight = .regular) -> Image {
		guard let image = UIImage(named: name, in: .main, with: UIImage.SymbolConfiguration(pointSize: pointSize, weight: weight)) else {
			return Image(systemName: "questionmark.square.dashed")
		}
		return Image(uiImage: image.withRenderingMode(.alwaysTemplate))
	}
}
