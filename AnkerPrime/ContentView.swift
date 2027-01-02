import SwiftUI
import UIKit
import PhotosUI
import Charts

// MARK: - 主题（复刻官方浅蓝灰底 + 青色强调，卡片白、圆角大、留白多）
enum Theme {
    // 强调色可在实验室里调（存 theme_accent_r/g/b，默认官方青）
    static var cyan: Color {
        let d = UserDefaults.standard
        guard d.object(forKey: "theme_accent_r") != nil else {
            return Color(red: 0x12 / 255, green: 0xb5 / 255, blue: 0xe5 / 255)
        }
        return Color(red: d.double(forKey: "theme_accent_r"),
                     green: d.double(forKey: "theme_accent_g"),
                     blue: d.double(forKey: "theme_accent_b"))
    }
    static let blue = Color(red: 0x38 / 255, green: 0x69 / 255, blue: 0xb8 / 255)
    static let bg = Color(red: 0xf4 / 255, green: 0xf7 / 255, blue: 0xfa / 255)
    static let portColors: [Color] = [
        Color(red: 0x12 / 255, green: 0xb5 / 255, blue: 0xe5 / 255),
        Color(red: 0xe8 / 255, green: 0x8b / 255, blue: 0x2e / 255),
        Color(red: 0x7c / 255, green: 0x5c / 255, blue: 0xd6 / 255),
    ]
}

extension Color {
    // 颜色浓度：像调色盘横轴，0% 是这个颜色最不饱和的一端（接近灰白），
    // 100% 是最饱和的一端（最绿/最浓）。浓度直接等于饱和度，色相和明度不变。
    // 与发光亮度（发光强弱）分开。
    func concentrated(_ amount: Double) -> Color {
        let a = min(max(amount, 0), 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        UIColor(self).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(hue: Double(hue),
                     saturation: a,
                     brightness: Double(brightness),
                     opacity: Double(alpha))
    }
}

extension View {
    // 玻璃只贴开关本身，不拉长整行
    @ViewBuilder func liquidGlassCompact() -> some View {
        if #available(iOS 26.0, *) {
            self.padding(.horizontal, 4).padding(.vertical, 2)
                .glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.padding(.horizontal, 4).padding(.vertical, 2)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.25), lineWidth: 0.5))
        }
    }
    // 官方白卡片（自定义背景开启时半透明，让背景图透出来）
    func officialCard() -> some View { modifier(OfficialCardModifier()) }
    // 每页全屏背景：二级页也透出同一张图，导航栏不遮
    func pageBackground() -> some View {
        self.background { AppBackgroundView() }
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .tabBar)
    }
}



// 长滑杆：不要整条液态底栏，只有滑块本身是液态玻璃水珠。
// 静止时是按压放大版的缩小版（小水珠），按住拖动时放大成大水珠，松手缩回。
struct LiquidSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    var tint: Color = Theme.cyan
    var onEditingChanged: ((Bool) -> Void)? = nil
    @State private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fraction: Double {
        min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    var body: some View {
        GeometryReader { geo in
            let restWidth: CGFloat = 50
            let usable = max(1, geo.size.width - restWidth)
            let centerX = restWidth / 2 + CGFloat(fraction) * usable
            ZStack {
                Capsule().fill(Color.gray.opacity(0.25))
                    .frame(width: usable, height: 6)
                    .position(x: geo.size.width / 2, y: 18)
                Capsule().fill(tint)
                    .frame(width: max(0, centerX - restWidth / 2), height: 6)
                    .position(x: restWidth / 2 + max(0, centerX - restWidth / 2) / 2, y: 18)
                thumb
                    .position(x: centerX, y: 18)
            }
            .frame(width: geo.size.width, height: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        if !dragging {
                            dragging = true
                            onEditingChanged?(true)
                        }
                        update(locationX: gesture.location.x, usable: usable, restWidth: restWidth)
                    }
                    .onEnded { _ in
                        dragging = false
                        onEditingChanged?(false)
                    }
            )
        }
        .frame(height: 36)
        .accessibilityElement(children: .ignore)
        .accessibilityValue("\(Int(fraction * 100))%")
        .accessibilityAdjustableAction { direction in
            let delta = step ?? (range.upperBound - range.lowerBound) / 100
            switch direction {
            case .increment: setValue(value + delta)
            case .decrement: setValue(value - delta)
            @unknown default: break
            }
        }
    }

    @ViewBuilder private var thumb: some View {
        let width: CGFloat = dragging ? 74 : 50
        let height: CGFloat = dragging ? 38 : 26
        Group {
            if #available(iOS 26.0, *) {
                Capsule().fill(Color.white.opacity(0.08))
                    .frame(width: width, height: height)
                    .glassEffect(dragging ? .regular.interactive() : .clear.interactive(), in: Capsule())
            } else {
                Capsule().fill(.ultraThinMaterial)
                    .frame(width: width, height: height)
            }
        }
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: dragging ? 8 : 4, y: 2)
        .animation(reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.72), value: dragging)
    }

    private func update(locationX: CGFloat, usable: CGFloat, restWidth: CGFloat) {
        let f = min(1, max(0, Double((locationX - restWidth / 2) / usable)))
        setValue(range.lowerBound + f * (range.upperBound - range.lowerBound))
    }

    private func setValue(_ newValue: Double) {
        var v = min(range.upperBound, max(range.lowerBound, newValue))
        if let step, step > 0 {
            v = (v / step).rounded() * step
            v = min(range.upperBound, max(range.lowerBound, v))
        }
        value = v
    }
}

// 深夜/浅夜模式：右上角一键切换，记住选择（默认跟随系统，点一次切深夜，再点切浅夜）
@MainActor
final class AppearanceStore: ObservableObject {
    @Published var dark: Bool? {
        didSet {
            if let dark { UserDefaults.standard.set(dark, forKey: "appearance_dark") }
            else { UserDefaults.standard.removeObject(forKey: "appearance_dark") }
        }
    }
    init() {
        if UserDefaults.standard.object(forKey: "appearance_dark") != nil {
            dark = UserDefaults.standard.bool(forKey: "appearance_dark")
        } else { dark = nil }
    }
    var scheme: ColorScheme? { dark.map { $0 ? .dark : .light } }
    func toggle(current: ColorScheme) {
        withAnimation(.easeInOut(duration: 0.45)) {
            dark = !(dark ?? (current == .dark))
        }
    }
}

// 页面大标题（仿苹果设置）：必须放在 ScrollView 内容的最上面，
// 往上滑时标题和下面的卡片是一个整体，一起被往上推走。
// 不要用 safeAreaInset 把它固定悬浮在顶部，否则卡片滚动时
// 会从透明的标题底下穿过去叠在一起（穿模），标题还留在原地。
// 用它的页面同时要 .toolbar(.hidden, for: .navigationBar) 藏掉系统导航栏。
struct ScrollingPageHeader: View {
    let title: String
    // 深浅色开关只在设置页「我的账号」卡片里，标题行不再放
    // 中文短标题用 34 的大标题字号；功率页英文长标题单独调小，一行放下
    var fontSize: CGFloat = 34
    var body: some View {
        Text(title)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// 大标题滑走后，顶部留一个小标题（仿苹果设置折叠后的导航栏）：
// 往上滑约 28pt 开始淡入，滑到约 48pt（大标题基本推走）时完全显示；
// 滑回顶部时反过来淡出。背景是毛玻璃，卡片从它底下穿过会被模糊，
// 不会再和标题叠在一起穿模。加在每页的 ScrollView 上。
struct CollapsingInlineTitle: ViewModifier {
    let title: String
    @State private var progress: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Int.self) { geometry in
                // 静止时 contentOffset.y 是负的安全区高度，加上它归一到 0
                let offset = geometry.contentOffset.y + geometry.contentInsets.top
                let value = min(1, max(0, (offset - 28) / 20))
                // 量化成 0...20 步，滚动时只在步数变化时刷新，避免每帧重绘整页
                return Int((value * 20).rounded())
            } action: { _, steps in
                progress = CGFloat(steps) / 20
            }
            .overlay(alignment: .top) {
                // overlay 的顶边在状态栏下方。毛玻璃栏 = 状态栏高度的
                // 留白 + 44 的小标题行，再整体上移一个状态栏高度，
                // 这样毛玻璃正好盖住状态栏区域，小标题紧贴在时间/
                // 电池图标下方，不会空出一大片，也不会顶到状态栏里。
                // 注意不能用 ignoresSafeArea，那样 safeAreaInsets.top
                // 会变成 0，留白被算没，小标题就顶进状态栏了。
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Color.clear.frame(height: geo.safeAreaInsets.top)
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .offset(y: (1 - progress) * 6)
                    }
                    .background(.ultraThinMaterial)
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.25))
                            .frame(height: 0.5)
                    }
                    .offset(y: -geo.safeAreaInsets.top)
                    .opacity(progress)
                    .animation(.easeOut(duration: 0.15), value: progress)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}
extension View {
    func collapsingInlineTitle(_ title: String) -> some View {
        modifier(CollapsingInlineTitle(title: title))
    }
}

struct AppearanceToggle: View {
    @EnvironmentObject var appearance: AppearanceStore
    @Environment(\.colorScheme) var scheme
    var isDark: Bool { appearance.dark ?? (scheme == .dark) }
    var body: some View {
        Button { appearance.toggle(current: scheme) } label: {
            ZStack {
                // 轨道
                Capsule()
                    .fill(LinearGradient(
                        colors: isDark
                            ? [Color(red: 0.02, green: 0.03, blue: 0.07), Color(red: 0.08, green: 0.10, blue: 0.18)]
                            : [Color(red: 0.93, green: 0.94, blue: 0.96), Color(red: 0.85, green: 0.89, blue: 0.94)],
                        startPoint: .leading, endPoint: .trailing))
                    
                    .shadow(color: isDark ? Theme.cyan.opacity(0.45) : .black.opacity(0.12),
                            radius: isDark ? 10 : 5, y: 3)
                // 星点（深夜）
                if isDark {
                    ForEach(0..<14, id: \.self) { i in
                        Circle().fill(.white.opacity(0.85))
                            .frame(width: i % 3 == 0 ? 2.2 : 1.3, height: i % 3 == 0 ? 2.2 : 1.3)
                            .offset(x: CGFloat((i * 37) % 62) - 31,
                                    y: CGFloat((i * 23) % 24) - 12)
                    }
                }
                // 太阳（右侧）+ 放射光芒
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [.white, Color(red: 1, green: 0.85, blue: 0.35),
                                                      Color.orange],
                                             center: .center, startRadius: 1, endRadius: 14))
                        .frame(width: 26, height: 26)
                        .shadow(color: .orange.opacity(isDark ? 0.95 : 0.65),
                                radius: isDark ? 12 : 7)
                    // 日冕光环（被月球遮住时露出）
                    Circle().stroke(Color(red: 1, green: 0.9, blue: 0.55).opacity(isDark ? 0.95 : 0),
                                    lineWidth: 2)
                        .frame(width: 30, height: 30)
                        .blur(radius: 1.2)
                }
                .offset(x: 19)
                // 月球：浅色在左，深色滑到右遮住太阳 = 日全食
                ZStack {
                    Circle()
                        .fill(RadialGradient(colors: [Color(white: 0.92), Color(white: 0.62),
                                                      Color(white: 0.42)],
                                             center: UnitPoint(x: 0.35, y: 0.35),
                                             startRadius: 1, endRadius: 15))
                        .frame(width: 27, height: 27)
                        .shadow(color: .black.opacity(0.35), radius: 4, x: 2, y: 2)
                    Circle().fill(Color(white: 0.55).opacity(0.7)).frame(width: 6, height: 6).offset(x: -5, y: -4)
                    Circle().fill(Color(white: 0.5).opacity(0.65)).frame(width: 4.5, height: 4.5).offset(x: 5, y: 3)
                    Circle().fill(Color(white: 0.58).opacity(0.6)).frame(width: 3.4, height: 3.4).offset(x: -2, y: 7)
                    Circle().fill(Color(white: 0.52).opacity(0.55)).frame(width: 2.6, height: 2.6).offset(x: 7, y: -6)
                }
                .offset(x: isDark ? 19 : -19)
            }
            .frame(width: 78, height: 38)
            .animation(.spring(response: 0.55, dampingFraction: 0.78), value: isDark)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isDark ? "切换到浅夜模式" : "切换到深夜模式")
    }
}

struct OfficialCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("card_opacity") private var cardOpacity = 0.55
    @AppStorage("card_bg_r") private var cardBgR = -1.0
    @AppStorage("card_bg_g") private var cardBgG = 0.0
    @AppStorage("card_bg_b") private var cardBgB = 0.0
    var cardBase: Color { cardBgR < 0 ? (scheme == .dark ? Color(white: 0.16) : Color.white) : Color(red: cardBgR, green: cardBgG, blue: cardBgB) }
    @ViewBuilder func body(content: Content) -> some View {
        let base = content.padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        if #available(iOS 26.0, *) {
            base.background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(cardBase.opacity(1 - cardOpacity))
            )
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        } else {
            base.background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .stroke(LinearGradient(colors: [.white.opacity(0.8), .white.opacity(0.15),
                                                    .black.opacity(0.08)],
                                           startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        }
    }
}

/// 首页轻量模块：柔和白底 + 发丝边框 + 极轻阴影，避免厚重卡片感。
struct LightCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("card_opacity") private var cardOpacity = 0.55
    @AppStorage("card_bg_r") private var cardBgR = -1.0
    @AppStorage("card_bg_g") private var cardBgG = 0.0
    @AppStorage("card_bg_b") private var cardBgB = 0.0
    var cardBase: Color { cardBgR < 0 ? (scheme == .dark ? Color(white: 0.14) : Color.white) : Color(red: cardBgR, green: cardBgG, blue: cardBgB) }
    var verticalPadding: CGFloat = 14
    func body(content: Content) -> some View {
        content.padding(.horizontal, 14).padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(cardBase.opacity(1 - cardOpacity))
            )
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.05), lineWidth: 0.7))
            .shadow(color: .black.opacity(0.03), radius: 8, y: 2)
    }
}

// 简洁磨砂面板：实一点的毛玻璃材质，无玻璃描边、无明显阴影，与曲线区液态玻璃拉开主次
struct FrostedCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("card_opacity") private var cardOpacity = 0.55
    @AppStorage("card_bg_r") private var cardBgR = -1.0
    @AppStorage("card_bg_g") private var cardBgG = 0.0
    @AppStorage("card_bg_b") private var cardBgB = 0.0
    var cardBase: Color { cardBgR < 0 ? (scheme == .dark ? Color(white: 0.16) : Color.white) : Color(red: cardBgR, green: cardBgG, blue: cardBgB) }
    func body(content: Content) -> some View {
        content.padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(cardBase.opacity(1 - cardOpacity))
            )
    }
}

// 低亮度半透明磨砂玻璃：淡灰蓝底 + 低高光清透玻璃 + 低对比细描边，避免整块发白
struct SoftGlassCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(scheme == .dark
                          ? Color(red: 0.16, green: 0.19, blue: 0.24).opacity(0.55)
                          : Color(red: 0.84, green: 0.88, blue: 0.93).opacity(0.42))
            )
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 0.6))
    }
}
extension View {
    func lightCard(verticalPadding: CGFloat = 14) -> some View { modifier(LightCardModifier(verticalPadding: verticalPadding)) }
    func frostedCard() -> some View { modifier(FrostedCardModifier()) }
    func softGlassCard() -> some View { modifier(SoftGlassCardModifier()) }
}

// 全屏背景图：铺满整个 App（状态栏到页签栏），透明度滑杆控制浓淡
/// 图片解码缓存：壁纸/头像同一份数据只解码一次。
/// 之前每次刷新都重新解码，展开动画逐帧重绘时直接掉帧。
enum WallpaperCache {
    private static let cache = NSCache<NSData, UIImage>()
    static func image(for data: Data) -> UIImage? {
        let key = data as NSData
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = UIImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

struct AppBackgroundView: View {
    @AppStorage("custom_background_transparency") private var backgroundTransparency = 0.1
    @AppStorage("custom_background_image") private var backgroundImageData = Data()
    @AppStorage("bg_use_wallpaper") private var useWallpaper = true
    @AppStorage("bg_color_r") private var bgR = -1.0
    @AppStorage("bg_color_g") private var bgG = 0.0
    @AppStorage("bg_color_b") private var bgB = 0.0
    @Environment(\.colorScheme) var scheme
    var body: some View {
        GeometryReader { geo in
            ZStack {
                if !useWallpaper && bgR >= 0 {
                    // 二选一：关掉自定义壁纸时，背景颜色垫在最底层，小组件都在它上层
                    Color(red: bgR, green: bgG, blue: bgB)
                } else if scheme == .dark {
                    LinearGradient(colors: [Color(red: 0.03, green: 0.05, blue: 0.09),
                                            Color(red: 0.06, green: 0.10, blue: 0.16)],
                                   startPoint: .top, endPoint: .bottom)
                } else {
                    Theme.bg
                }
                if useWallpaper, let ui = WallpaperCache.image(for: backgroundImageData) {
                    Image(uiImage: ui).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(min(max(backgroundTransparency, 0), 1))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .ignoresSafeArea()
    }
}



// 原版样子 + 滑动选择：滑块外观与原来一致，拖到哪格选哪格
struct SlideSegmented: View {
    enum Style { case glass, lightGlass, track }
    let options: [String]
    @Binding var selection: Int
    var big: Bool = false
    var style: Style = .glass
    @State private var dragX: CGFloat? = nil
    @Environment(\.colorScheme) private var scheme
    @AppStorage("card_opacity") private var cardOpacity = 0.55
    var body: some View {
        if style != .glass {
            simpleBody
        } else {
            glassBody
        }
    }
    private var simpleBody: some View {
        GeometryReader { geo in
            let w = geo.size.width / CGFloat(options.count)
            let baseX = dragX ?? CGFloat(selection) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(style == .track ? 0.08 : 0.04))
                Group {
                    if style == .lightGlass {
                        Capsule().fill(Color(red: 0.88, green: 0.90, blue: 0.94).opacity(0.85))
                            .glassEffect(.clear.interactive(), in: Capsule())
                    } else if scheme == .dark {
                        Capsule().fill(Color.white.opacity(0.08))
                            .glassEffect(.clear.interactive(), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5))
                    } else {
                        Capsule().fill(Color.white.opacity(0.92 - 0.55 * cardOpacity))
                            .glassEffect(.clear.interactive(), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                    }
                }
                .frame(width: w - 6, height: (big ? 38 : 34) - 6)
                .opacity(selection < 0 ? 0 : 1)
                .shadow(color: .black.opacity(style == .lightGlass ? 0.04 : 0.08), radius: 3, y: 1)
                .offset(x: baseX + 3)
                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.offset) { i, name in
                        Text(name)
                            .font(.system(size: big ? 15 : 12, weight: selection == i ? .semibold : .regular))
                            .foregroundStyle(selection == i ? .primary : .secondary)
                            .frame(width: w, height: big ? 38 : 34)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.spring(response: 0.42, dampingFraction: 0.75)) { selection = i }
                            }
                    }
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in dragX = min(max(v.location.x - w / 2, 0), geo.size.width - w) }
                .onEnded { v in
                    let idx = min(max(Int(v.location.x / w), 0), options.count - 1)
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.75)) {
                        selection = idx; dragX = nil
                    }
                })
        }.frame(height: big ? 38 : 34)
    }
    private var glassBody: some View {
        GeometryReader { geo in
            let w = geo.size.width / CGFloat(options.count)
            // 玻璃滑块与文字一起靠边：首格贴左、末格贴右、中间居中，
            // 底栏恢复整条，滑到两端时玻璃贴住底栏边缘不留灰边
            let baseX = dragX ?? CGFloat(selection) * w
            let progress = options.count > 1 ? baseX / (CGFloat(options.count - 1) * w) : 0
            let glassMargin = 4 + progress * (w * 0.40 - 8)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.10))
                    .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                Group {
                    if #available(iOS 26.0, *) {
                        Capsule()
                            .fill(Color.clear)
                            .glassEffect(.clear.interactive(), in: Capsule())
                    } else {
                        Capsule()
                            .fill(.ultraThinMaterial)
                    }
                }
                    // 只用位移+缩放变换，不改尺寸/阴影，避免拖动时逐帧重算玻璃
                    .frame(width: w * 0.60, height: big ? 32 : 28)
                    .scaleEffect(x: dragX == nil ? 1 : 1.18, y: dragX == nil ? 1 : 1.22)
                    .offset(x: baseX + glassMargin)
                    .animation(.spring(response: 0.32, dampingFraction: 0.72), value: dragX == nil)
                HStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.offset) { i, name in
                        Text(name)
                            .font(big ? .system(size: 15, weight: .bold)
                                      : .system(size: 12, weight: selection == i ? .bold : .regular))
                            .foregroundStyle(selection == i ? .primary : .secondary)
                            .frame(width: w * 0.60, height: big ? 38 : 34)
                            .offset(x: i == 0 ? 4 - w * 0.20 : (i == options.count - 1 ? w * 0.20 - 4 : 0))
                            .frame(width: w, height: big ? 38 : 34)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                withAnimation(.spring(response: 0.42, dampingFraction: 0.75)) { selection = i }
                            }
                    }
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in dragX = min(max(v.location.x - w / 2, 0), geo.size.width - w) }
                .onEnded { v in
                    let idx = min(max(Int(v.location.x / w), 0), options.count - 1)
                    withAnimation(.spring(response: 0.42, dampingFraction: 0.75)) {
                        selection = idx; dragX = nil
                    }
                })
        }.frame(height: big ? 38 : 34)
    }
}


struct GlassSwitch: View {
    @Binding var isOn: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            Capsule().fill(isOn ? Theme.cyan : (scheme == .dark ? Color.white.opacity(0.18) : Color.gray.opacity(0.25)))
            Capsule().fill(Color.clear)
                .glassEffect(.clear.interactive(), in: Capsule())
                .frame(width: 42, height: 26)
                .offset(x: isOn ? 10 : -10)
        }
        .frame(width: 64, height: 31)
        .contentShape(Capsule())
        .onTapGesture { withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) { isOn.toggle() } }
        .simultaneousGesture(DragGesture(minimumDistance: 6).onEnded { v in
            withAnimation(.spring(response: 0.32, dampingFraction: 0.75)) {
                if v.translation.width > 8 { isOn = true }
                else if v.translation.width < -8 { isOn = false }
            }
        })
        .accessibilityElement(children: .ignore)
        .accessibilityValue(isOn ? "开" : "关")
        .accessibilityAddTraits(.isButton)
    }
}

struct GlassToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack {
            Text(title)
            Spacer()
            GlassSwitch(isOn: $isOn)
        }
    }
}

// 官方选中圈：青底白勾 / 灰描边空圈
struct CheckCircle: View {
    let checked: Bool
    var body: some View {
        ZStack {
            Circle().fill(checked ? Theme.cyan : Color.clear)
                .overlay(Circle().stroke(checked ? Theme.cyan : Color.secondary.opacity(0.35), lineWidth: 1.2))
            if checked {
                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
            }
        }.frame(width: 26, height: 26)
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text).font(.title3.weight(.medium)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ContentView: View {
    @StateObject var ble = BLEManager()
    @StateObject var account = AnkerAccount()
    @StateObject var appearance = AppearanceStore()
    @State private var tab = 0
    @AppStorage("theme_accent_r") private var themeR = -1.0
    @AppStorage("theme_accent_g") private var themeG = 0.0
    @AppStorage("theme_accent_b") private var themeB = 0.0
    var body: some View {
        ZStack {
            AppBackgroundView()
            TabView(selection: $tab) {
                DeviceView(ble: ble)
                    .toolbarBackground(.hidden, for: .tabBar)
                    .tabItem { Label("功率", systemImage: "bolt.fill") }.tag(0)
                NavigationStack { ModeContentView(ble: ble, account: account) }
                    .toolbarBackground(.hidden, for: .tabBar)
                    .tabItem { Label("控制", systemImage: "slider.horizontal.3") }.tag(1)
                ExperimentalView()
                    .toolbarBackground(.hidden, for: .tabBar)
                    .tabItem { Label("温度", systemImage: "thermometer.medium") }.tag(3)
                SettingsView(ble: ble, account: account)
                    .toolbarBackground(.hidden, for: .tabBar)
                    .tabItem { Label("设置", systemImage: "gearshape.fill") }.tag(2)
            }
            .tint(Theme.cyan)
        }
        .environmentObject(appearance)
            .id("\(themeR)-\(themeG)-\(themeB)")
        .preferredColorScheme(appearance.scheme)
    }
}

// 呼吸灯相位：0...1 正弦循环，周期约 3.2 秒。亮度和范围都乘上
// 由相位算出的系数，峰值正好等于用户设定的百分比，不会超过。
// 只在插上电开始充电（总功率 > 0）时呼吸，没充电时光效静止常亮。
func glowBreathPhase(_ date: Date) -> Double {
    (sin(date.timeIntervalSinceReferenceDate * 2 * Double.pi / 3.2) + 1) / 2
}

// MARK: - 充电头造型（用户提供的官方图抠图，charger.png）
struct ChargerHeadView: View {
    @ObservedObject var ble: BLEManager
    @AppStorage("lab_glow") private var glow = true
    @AppStorage("glow_breathing") private var breathing = true
    @AppStorage("glow_range_pct") private var glowRange = 0.25
    @AppStorage("glow_bright") private var glowBright = 0.75
    @AppStorage("glow_concentration") private var glowConcentration = 0.9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(spacing: 10) {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !glow || !breathing || glowRange <= 0 || reduceMotion || ble.totalWatts <= 0.05)) { context in
                let phase = !breathing || reduceMotion || ble.totalWatts <= 0.05 ? 1.0 : glowBreathPhase(context.date)
                let brightFactor = 0.5 + 0.5 * phase
                let rangeFactor = 0.8 + 0.2 * phase
                ZStack {
                    // 柔和环境光晕：给产品空间层次，不抢数据
                    RadialGradient(colors: [Theme.cyan.opacity(ble.totalWatts > 0.05 ? 0.16 : 0.07), .clear],
                                   center: .center, startRadius: 10, endRadius: 105)
                        .frame(height: 228)
                    Ellipse().fill(Color.black.opacity(0.10))
                        .frame(width: 170, height: 22).blur(radius: 10)
                        .offset(y: 98)
                    if let ui = chargerImageForPorts(ble.ports.map(\.plugged)) {
                        Image(uiImage: ui).resizable().scaledToFit()
                            .frame(height: 216)
                            .shadow(color: glow && glowRange > 0 ? (ble.totalWatts < 1 && ble.ports.contains(where: \.plugged) ? Color.green : Theme.cyan).concentrated(glowConcentration).opacity(0.85 * min(max(glowBright, 0), 1) * brightFactor) : .black.opacity(0.18), radius: glow && glowRange > 0 ? 2 + min(max(glowRange, 0), 1) * rangeFactor * 80 : 16, y: 10)
                            .shadow(color: glow && glowRange > 0 ? Theme.cyan.concentrated(glowConcentration).opacity(0.7 * min(max(glowBright, 0), 1) * brightFactor) : .clear, radius: glow && glowRange > 0 ? 1 + min(max(glowRange, 0), 1) * rangeFactor * 28 : 0)
                    }
                }
            }
            HStack(spacing: 8) {
                if ble.ports.reduce(0, { $0 + $1.watts }) > 0.05 {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up").font(.caption2.bold())
                        Text("正在输出").font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Color(red: 0.22, green: 0.58, blue: 0.34))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Theme.cyan.opacity(0.12), in: Capsule())
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(ble.connected ? Theme.cyan : Color.secondary.opacity(0.45))
                        .frame(width: 6, height: 6)
                    BluetoothIcon(size: 13)
                    Text(ble.connected ? "已连接" : "未连接").font(.caption.weight(.semibold))
                }
                .foregroundStyle(ble.connected ? .primary : .secondary)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.secondary.opacity(0.08), in: Capsule())
            }.padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    var pluggedText: String {
        let names = ble.ports.filter(\.plugged).map { "C\($0.id)" }
        return names.isEmpty ? "未接入数据线" : "已插入：\(names.joined(separator: "、"))"
    }
}

// MARK: - 单曲线图（Pulse Area：面积折线，拖动定位，读数同步）
struct SingleSeriesChart: View {
    let samples: [PowerSample]
    let values: [Double]
    let color: Color
    let unit: String
    var fixedMax: Double? = nil
    var height: CGFloat = 190
    var volts: [Double]? = nil
    var amps: [Double]? = nil
    @State private var selectedDate: Date?

    var maxValue: Double {
        // 动态轴：从小档起步，超过就升档，降下来跟着降；fixedMax 是封顶
        let cap = fixedMax ?? 200
        let peak = min(values.max() ?? 0, cap)
        let tiers: [Double] = unit == "W" ? [30, 50, 80, 120, 160, 200]
            : unit == "A" ? [1, 2, 4, 7] : [5, 10, 15, 20, 28]
        return tiers.first { peak <= $0 * 0.92 } ?? cap
    }
    var clampedValues: [Double] { values.map { min(max($0, 0), maxValue) } }
    var selectedIndex: Int {
        guard let selectedDate, !samples.isEmpty else { return max(samples.count - 1, 0) }
        return samples.enumerated().min {
            abs($0.element.date.timeIntervalSince(selectedDate)) < abs($1.element.date.timeIntervalSince(selectedDate))
        }?.offset ?? 0
    }

    var body: some View {
        Canvas { ctx, size in
            // 弱网格：只有 4 条横向虚线，像系统数据面板
            for i in 0...4 {
                let y = size.height * CGFloat(i) / 4
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: size.width, y: y)) },
                           with: .color(Color.gray.opacity(0.10)),
                           style: StrokeStyle(lineWidth: 0.7, dash: [3, 4]))
            }
            for i in [0, 2, 4] {
                let v = maxValue * Double(i) / 4
                let y = size.height * (1 - CGFloat(i) / 4)
                ctx.draw(Text(unit == "W" ? "\(Int(v)) W" : String(format: "%.1f %@", v, unit)).font(.caption2).foregroundStyle(.tertiary), at: CGPoint(x: size.width - 20, y: max(y - 7, 7)))
            }
            guard clampedValues.count > 1 else { return }
            let pts: [CGPoint] = clampedValues.enumerated().map { i, v in
                CGPoint(x: size.width * CGFloat(i) / CGFloat(clampedValues.count - 1),
                        y: size.height * (1 - CGFloat(v / maxValue)))
            }
            // Catmull-Rom 平滑曲线
            var line = Path()
            line.move(to: pts[0])
            for i in 0..<(pts.count - 1) {
                let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
                let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
                let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                line.addCurve(to: p2, control1: c1, control2: c2)
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            ctx.fill(area, with: .linearGradient(
                Gradient(colors: [color.opacity(0.16), color.opacity(0.02)]),
                startPoint: CGPoint(x: 0, y: 0), endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(color),
                       style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
            if let last = pts.last {
                ctx.fill(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)),
                         with: .color(color))
                ctx.stroke(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)),
                           with: .color(.white), lineWidth: 1.6)
            }
        }
        .frame(height: height)
    }
}

struct SelectedGlass: ViewModifier {
    let selected: Bool
    func body(content: Content) -> some View {
        content
            .glassEffect(.clear.interactive(), in: Capsule())
            // 选中时贴着玻璃外围一圈极细黑环，准确表示正在应用这个功能区
            .overlay {
                if selected {
                    Capsule().stroke(Color.black.opacity(0.75), lineWidth: 1).padding(-1)
                }
            }
            .animation(.easeInOut(duration: 0.18), value: selected)
    }
}


// 标准蓝牙符号（SF Symbols 无此图标，手绘）
struct BluetoothGlyph: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let cx = w * 0.46
            var path = Path()
            // 标准蓝牙符号：竖线 + 上下两个三角
            path.move(to: CGPoint(x: cx, y: h * 0.06))
            path.addLine(to: CGPoint(x: cx, y: h * 0.94))
            path.move(to: CGPoint(x: w * 0.16, y: h * 0.30))
            path.addLine(to: CGPoint(x: w * 0.84, y: h * 0.68))
            path.addLine(to: CGPoint(x: cx, y: h * 0.94))
            path.move(to: CGPoint(x: w * 0.16, y: h * 0.70))
            path.addLine(to: CGPoint(x: w * 0.84, y: h * 0.32))
            path.addLine(to: CGPoint(x: cx, y: h * 0.06))
            ctx.stroke(path, with: .color(.primary.opacity(0.75)),
                       style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        }
    }
}

// MARK: - 环形充电监测组件（参考 PETL Circular Charging Dashboard）
// 电量/状态走 iOS 原生 UIDevice，速度与充满时间由持续采样估算并标注估算；
// 充电器输出功率用现有蓝牙数据，不等同于手机实际吸收功率。拿不到的数据显示 –。


struct ChargingRingWidget: View {
    @ObservedObject var ble: BLEManager
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var level: Double = -1          // 0...1，-1 未知
    @State private var state: UIDevice.BatteryState = .unknown
    @State private var samples: [(Date, Double)] = []
    @State private var glowBreath = false
    @AppStorage("lab_glow") private var glow = true
    @AppStorage("glow_range_pct") private var glowRange = 0.25
    @AppStorage("glow_bright") private var glowBright = 0.75
    @AppStorage("glow_concentration") private var glowConcentration = 0.9
    private let timer = Timer.publish(every: 10, on: .main, in: .common).autoconnect()

    private var percent: Double? { level >= 0 ? level * 100 : nil }
    private var charging: Bool { state == .charging || state == .full }
    // 速度 %/min：近期采样与输出功率估算互相校准，避免旧样本把速度拖到离谱
    private var speedPerMin: Double? {
        guard charging, state == .charging else { return nil }
        let watts = ble.ports.reduce(0) { $0 + $1.watts }
        // 功率估算：约 19.5Wh 电池、综合效率约 55%（含机身耗电与涓流）
        let powerRate: Double? = watts > 0.3 ? min(watts * 0.55 / 19.5 * 100 / 60, 3.2) : nil
        var sampleRate: Double? = nil
        if samples.count >= 2, let first = samples.first, let last = samples.last {
            let minutes = last.0.timeIntervalSince(first.0) / 60
            if minutes >= 1.5, minutes <= 9 {
                let v = (last.1 - first.1) * 100 / minutes
                if v >= 0.02, v <= 4 { sampleRate = v }
            }
        }
        switch (sampleRate, powerRate) {
        case let (a?, b?): return (a + b) / 2
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }
    private var etaMinutes: Int? {
        guard let pct = percent, let speed = speedPerMin, pct < 100 else { return nil }
        // 80% 后进入涓流，速度按 45% 算，避免低估尾段
        let fast = max(0, min(pct, 80) == pct ? 80 - pct : 0)
        let slow = 100 - max(pct, 80)
        return Int((fast / speed + slow / (speed * 0.45)).rounded())
    }
    private var statusText: String {
        switch state {
        case .charging: return "充电中"
        case .full: return "已充满"
        case .unplugged: return "未充电"
        default: return "–"
        }
    }
    private func sample() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        level = Double(UIDevice.current.batteryLevel)
        state = UIDevice.current.batteryState
        if state != .charging { samples.removeAll() }
        if level >= 0 {
            if samples.isEmpty {
                // 载入上次持久化样本，避免每次打开都要等电量涨 1% 才能估算
                let t = UserDefaults.standard.double(forKey: "ring_sample_time")
                let l = UserDefaults.standard.double(forKey: "ring_sample_level")
                if t > 0, l > 0, Date().timeIntervalSince1970 - t < 300 {
                    samples.append((Date(timeIntervalSince1970: t), l))
                }
            }
            samples.append((Date(), level))
            samples.removeAll { Date().timeIntervalSince($0.0) > 540 }
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "ring_sample_time")
            UserDefaults.standard.set(level, forKey: "ring_sample_level")
        }
    }
    var body: some View {
        // 悬浮式：无卡片背景/边框/圆角，圆环直接浮在页面背景上
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
              ZStack {
                Circle().stroke(Color.secondary.opacity(0.14), lineWidth: 12)
                Circle()
                    .trim(from: 0, to: max(0.001, min(1, level >= 0 ? level : 0)))
                    .stroke(LinearGradient(colors: [Color(red: 0.40, green: 0.92, blue: 0.48),
                                                   Color(red: 0.08, green: 0.72, blue: 0.30)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: Color(red: 0.20, green: 0.82, blue: 0.38).opacity(charging ? 0.35 : 0.10),
                            radius: 12)
                    .animation(.easeInOut(duration: 0.8), value: level)
                // 微光粒子环：呼吸光晕 + 内侧细亮线 + 粒子沿环流动（参考图）
                if charging && !reduceMotion {
                    // 光晕恢复原形态（两层 blur 呼吸），只用透明度动画不逐帧重绘；
                    // 粒子单独 Canvas 按屏幕刷新率连续循环。
                    ZStack {
                        Circle().stroke(Color(red: 0.30, green: 0.92, blue: 0.52), lineWidth: 18)
                            .blur(radius: 20).opacity(glowBreath ? 0.40 : 0.22)
                        Circle().stroke(Color(red: 0.40, green: 0.95, blue: 0.58), lineWidth: 7)
                            .blur(radius: 7).opacity(glowBreath ? 0.52 : 0.30)
                    }
                    .frame(width: 212, height: 212)
                    .animation(.easeInOut(duration: 1.8).repeatForever(autoreverses: true), value: glowBreath)
                    .onAppear { glowBreath = true }
                    .allowsHitTesting(false)
                    TimelineView(.animation) { tl in
                        let t = tl.date.timeIntervalSinceReferenceDate
                        Canvas { ctx, size in
                            let cx = size.width / 2, cy = size.height / 2
                            let r = size.width / 2 - 14
                            for i in 0..<16 {
                                let speed = 0.05 + Double(i % 5) * 0.012
                                let ang = Double(i) * 2.39996 + t * speed * 2 * Double.pi
                                let rad = r + CGFloat(sin(Double(i) * 3.7)) * 13
                                let x = cx + CGFloat(cos(ang)) * rad
                                let y = cy + CGFloat(sin(ang)) * rad
                                let tw = 0.55 + 0.45 * sin(t * (1.2 + Double(i % 4) * 0.5) + Double(i) * 1.7)
                                let pr = 1.0 + Double(i % 4) * 0.65
                                ctx.fill(Path(ellipseIn: CGRect(x: x - pr * 2.2, y: y - pr * 2.2, width: pr * 4.4, height: pr * 4.4)),
                                         with: .color(Color(red: 0.35, green: 0.95, blue: 0.55).opacity(0.18 * tw)))
                                ctx.fill(Path(ellipseIn: CGRect(x: x - pr, y: y - pr, width: pr * 2, height: pr * 2)),
                                         with: .color(Color(red: 0.25, green: 0.90, blue: 0.48).opacity(0.95 * tw)))
                            }
                        }
                    }
                    .frame(width: 224, height: 224)
                    .allowsHitTesting(false)
                }
                // 末端白色进度指示点
                if level > 0 {
                    GeometryReader { geo in
                        let r = geo.size.width / 2
                        let angle = (level * 360 - 90) * Double.pi / 180
                        Circle().fill(.white)
                            .frame(width: 13, height: 13)
                            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                            .position(x: r + CGFloat(cos(angle)) * r,
                                      y: r + CGFloat(sin(angle)) * r)
                    }
                    .animation(.easeInOut(duration: 0.8), value: level)
                }
                VStack(spacing: 2) {
                    if state == .full {
                        Text("已充满").font(.system(size: 34, weight: .bold, design: .rounded))
                    } else if let eta = etaMinutes {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text(eta >= 120 ? String(format: "%.1f", Double(eta) / 60) : "\(eta)")
                                .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                            Text(eta >= 120 ? "h" : "min").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                        }
                        Text("预计充满").font(.subheadline).foregroundStyle(.secondary)
                        Text(speedPerMin.map { $0 < 0.1 ? String(format: "+%.2f%%/min", $0) : String(format: "+%.1f%%/min", $0) } ?? "–%/min")
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary).monospacedDigit()
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("–").font(.system(size: 56, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                            Text("min").font(.title3.weight(.medium)).foregroundStyle(.secondary)
                        }
                        Text(charging ? "正在估算充满时间" : "预计充满")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 196, height: 196)
            .background {
                if glow && glowRange > 0 {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion || ble.totalWatts <= 0.05)) { context in
                        let phase = reduceMotion || ble.totalWatts <= 0.05 ? 1.0 : glowBreathPhase(context.date)
                        RadialGradient(
                            colors: [(ble.totalWatts < 1 && ble.ports.contains(where: \.plugged) ? Color.green : Theme.cyan)
                                        .concentrated(glowConcentration)
                                        .opacity(0.55 * min(max(glowBright, 0), 1) * (0.5 + 0.5 * phase)),
                                     .clear],
                            center: .center,
                            startRadius: 40,
                            endRadius: 40 + min(max(glowRange, 0), 1) * (0.8 + 0.2 * phase) * 300)
                        .frame(width: 700, height: 700)
                        .allowsHitTesting(false)
                    }
                }
            }
            .padding(.vertical, 4)
              if ble.connected {
                HStack(spacing: 4) {
                    Circle().fill(Color(red: 0.20, green: 0.75, blue: 0.35)).frame(width: 6, height: 6)
                    BluetoothIcon(size: 12)
                    Text("蓝牙").font(.caption.weight(.medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(scheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.85), in: Capsule())
                .shadow(color: .black.opacity(0.06), radius: 4, y: 1)
                .offset(x: 86, y: 0)
              }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .onAppear { sample() }
        .onReceive(timer) { _ in sample() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryStateDidChangeNotification)) { _ in sample() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.batteryLevelDidChangeNotification)) { _ in sample() }
    }
}

// MARK: - 设备首页
struct DeviceView: View {
    @ObservedObject var ble: BLEManager
    @State private var curvePort = 0   // 首页曲线显示的口
    @State private var portControlTab = 0
    @State private var homeMetric = 0   // 0功率 1电流 2电压（首页总曲线）
    @State private var ifacePort = 0
    @State private var powerDragX: CGFloat? = nil
    @State private var powerPort = -1   // 功率卡选中的口 0/1/2
    @State private var ifaceMetric = 0
    @State private var curveNavPort: Int? = nil   // 点按钮进对应口二级曲线图
    @AppStorage("card_opacity") private var cardOpacity = 0.55
    @AppStorage("home_show_ring_widget") private var showRingWidget = false
    @AppStorage("lab_glow") private var glow = true
    @AppStorage("glow_range_pct") private var glowRange = 0.25
    @AppStorage("glow_bright") private var glowBright = 0.75
    @AppStorage("glow_concentration") private var glowConcentration = 0.9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 10) {
                    ScrollingPageHeader(title: "160W Prime Charger", fontSize: 24)
                    if showRingWidget {
                        ChargingRingWidget(ble: ble)
                    } else {
                        ChargerHeadView(ble: ble)
                    }
                    // 功率区：标题 + C1/C2/C3 滑动栏，大数字为选中口功率（不显示 V/A）
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
HStack(spacing: 4) {
                                Circle().fill(Color(red: 0.30, green: 0.62, blue: 0.40).opacity(0.8)).frame(width: 6, height: 6)
                                Text("实时").font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color(red: 0.26, green: 0.52, blue: 0.34))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Color(red: 0.30, green: 0.62, blue: 0.40).opacity(0.08), in: Capsule())
                            GeometryReader { geo in
                                let totalW = geo.size.width
                                let segW: [CGFloat] = [72, 63, 63, 63]
                                let starts: [CGFloat] = [0, totalW - 190, totalW - 127, totalW - 64]
                                let selX = powerDragX ?? starts[ifacePort]
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.secondary.opacity(0.08))
                                        .frame(width: totalW - starts[0], height: 34)
                                        .offset(x: starts[0])
                                    Group {
                                        if scheme == .dark {
                                            Capsule().fill(Color.white.opacity(0.08))
                                                .glassEffect(.clear.interactive(), in: Capsule())
                                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.55), lineWidth: 0.5))
                                        } else {
                                            Capsule().fill(Color.white.opacity(0.92 - 0.55 * cardOpacity))
                                                .glassEffect(.clear.interactive(), in: Capsule())
                                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                                        }
                                    }
                                        .frame(width: segW[ifacePort] - 6, height: 28)
                                        .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                                        .offset(x: selX + 3)
                                    ForEach(Array(["总功率", "C1", "C2", "C3"].enumerated()), id: \.offset) { i, name in
                                        Text(name)
                                            .font(.system(size: i == 0 ? 15 : 12, weight: ifacePort == i ? .semibold : .regular))
                                            .foregroundStyle(ifacePort == i ? .primary : .secondary)
                                            .frame(width: segW[i], height: 34)
                                            .offset(x: starts[i])
                                            .allowsHitTesting(false)
                                    }
                                }
                                .contentShape(Rectangle())
                                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                                    guard abs(v.translation.width) > 12 else { return }
                                    let x = min(max(v.location.x - segW[ifacePort] / 2, starts[0]), starts[3])
                                    powerDragX = x
                                }.onEnded { v in
                                    let centers = (0..<4).map { starts[$0] + segW[$0] / 2 }
                                    let nearest = centers.enumerated().min(by: { abs($0.element - v.location.x) < abs($1.element - v.location.x) })?.offset ?? 0
                                    withAnimation(.spring(response: 0.42, dampingFraction: 0.75)) { ifacePort = nearest; powerDragX = nil }
                                })
                            }
                            .frame(height: 34)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                // 总功率锁死显示三口合计，不随 C1/C2/C3 选中口变化
                                let w = ble.totalWatts
                                Text(w > 0.05 ? "\(w, specifier: "%.1f")" : "--")
                                    .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(w > 0.05 ? .primary : .secondary)
                                Text("W").font(.caption.weight(.medium)).foregroundStyle(w > 0.05 ? .primary : .secondary)
                            }
                            .padding(.leading, 68)
                            Spacer()
                            HStack(alignment: .center, spacing: 0) {
                                ForEach(ble.ports) { p in
                                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                                        Text(p.watts > 0.05 ? "\(Int(p.watts.rounded()))" : "--")
                                            .font(.system(size: 20, weight: .semibold, design: .rounded).monospacedDigit())
                                            .foregroundStyle(p.watts > 0.05 ? .primary : .secondary)
                                        Text("W").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .overlay(alignment: .leading) {
                                        if p.id > 1 {
                                            Rectangle().fill(Color.secondary.opacity(0.18))
                                                .frame(width: 0.7, height: 26)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .onTapGesture { ifacePort = p.id }
                                }
                            }
                            .frame(width: 190)                        }
                        .padding(.top, 4)
                    }
                    .lightCard(verticalPadding: 10)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
HStack(spacing: 4) {
                                Circle().fill(Color(red: 0.30, green: 0.62, blue: 0.40).opacity(0.8)).frame(width: 6, height: 6)
                                Text("实时").font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(Color(red: 0.26, green: 0.52, blue: 0.34))
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(Color(red: 0.30, green: 0.62, blue: 0.40).opacity(0.08), in: Capsule())
                            Text("曲线图").font(.headline).padding(.leading, 14)
                            Spacer()
                            SlideSegmented(options: ["功率", "电流", "电压"], selection: $homeMetric, style: .track)
                                .frame(width: 190)
                        }
                        if ble.powerHistory.count < 2 {
                            Text("连接后开始采样，曲线马上出现").font(.system(size: 13)).foregroundStyle(.secondary).frame(height: 148)
                        } else {
                            SingleSeriesChart(
                                samples: ble.powerHistory,
                                values: ble.powerHistory.map { s in
                                    let arr = homeMetric == 0 ? s.ports : homeMetric == 1 ? s.amps : s.volts
                                    return ifacePort == 0 ? arr.reduce(0, +) : (ifacePort - 1 < arr.count ? arr[ifacePort - 1] : 0)
                                },
                                color: Theme.cyan, unit: ["W", "A", "V"][homeMetric],
                                fixedMax: homeMetric == 0 ? 160 : homeMetric == 1 ? 7 : 28, height: 148)
                        }
                    }.lightCard()
                    // 端口控制（官方样式，不含充电模式行）
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(spacing: 10) {
                            SlideSegmented(options: ["C1", "C2", "C3"], selection: $portControlTab, big: true, style: .track)
                            HStack(spacing: 10) {
                                Image(systemName: "power.circle").font(.title3).foregroundStyle(.secondary)
                                    .frame(width: 22, alignment: .center)
                                Text("端口开关").font(.system(size: 15))
                                Spacer()
                                Menu {
                                    Button("关闭定时") { ble.setCountdown(portControlTab, seconds: 0) }
                                    Button("1 小时") { ble.setCountdown(portControlTab, seconds: 3600) }
                                    Button("2 小时") { ble.setCountdown(portControlTab, seconds: 7200) }
                                    Button("3 小时") { ble.setCountdown(portControlTab, seconds: 10800) }
                                } label: {
                                    Image(systemName: "timer")
                                        .font(.title3).foregroundStyle(ble.ports[portControlTab].countdownSec > 0 ? .red : .secondary)
                                        .frame(width: 44, height: 44)
                                        .background(ble.ports[portControlTab].countdownSec > 0 ? Color.red.opacity(0.12) : Color.white.opacity(0.55 - 0.30 * cardOpacity), in: Circle())
                                        .glassEffect(.clear.interactive(), in: Circle())
                                        .shadow(color: .black.opacity(0.05), radius: 5, y: 1)
                                }
                                Button {
                                    let p = ble.ports[portControlTab]
                                    ble.setPort(portControlTab, on: !p.enabled)
                                } label: {
                                    Image(systemName: "power")
                                        .font(.title3.bold()).foregroundStyle(ble.ports[portControlTab].enabled ? .white : .secondary)
                                        .frame(width: 44, height: 44)
                                        .background(ble.ports[portControlTab].enabled
                                            ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.30, green: 0.85, blue: 0.42), Color(red: 0.13, green: 0.68, blue: 0.30)], startPoint: .top, endPoint: .bottom))
                                            : AnyShapeStyle(Color.secondary.opacity(0.08)),
                                                    in: Circle())
                                        .shadow(color: ble.ports[portControlTab].enabled ? Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.35) : .clear, radius: 6, y: 2)
                                }.buttonStyle(.plain)
                            }.padding(.leading, 16)
                            HStack(spacing: 10) {
                                Image(systemName: "bolt").font(.subheadline).foregroundStyle(.secondary)
                                    .frame(width: 22, alignment: .center)
                                Text("充电协议").font(.system(size: 14))
                                Spacer()
                                Text(ble.ports[portControlTab].chargeText).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.75))
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .background(Color.secondary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            HStack(spacing: 10) {
                                Image(systemName: "chart.bar").font(.subheadline).foregroundStyle(.secondary)
                                    .frame(width: 22, alignment: .center)
                                Text("数据线信息").font(.system(size: 14))
                                Spacer()
                                Text(ble.ports[portControlTab].cableCode >= 3 ? "—" : ble.ports[portControlTab].cableText).font(.system(size: 13)).foregroundStyle(.primary.opacity(0.75))
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .background(Color.secondary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        }.frostedCard()
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
            }
            .collapsingInlineTitle("160W Prime Charger")
            .navigationDestination(item: $curveNavPort) { i in
                PortCurveView(ble: ble, portId: i + 1)
            }
            .pageBackground()
            .onAppear {
                if curvePort >= ble.ports.count || !ble.ports[curvePort].plugged,
                   let plugged = ble.ports.first(where: \.plugged) {
                    curvePort = plugged.id - 1
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

// MARK: - 单口二级曲线图（点 C1/C2/C3 按钮进入）

struct PortCurveView: View {
    @ObservedObject var ble: BLEManager
    let portId: Int
    @State private var metric = 0   // 0功率 1电流 2电压
    var port: PortState { ble.ports[portId - 1] }
    var values: [Double] {
        ble.powerHistory.map { s in
            switch metric {
            case 1: return portId - 1 < s.amps.count ? s.amps[portId - 1] : 0
            case 2: return portId - 1 < s.volts.count ? s.volts[portId - 1] : 0
            default: return portId - 1 < s.ports.count ? s.ports[portId - 1] : 0
            }
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(text: "C\(portId) 接口输出")
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 10) {
                        ForEach(Array(["功率", "电流", "电压"].enumerated()), id: \.offset) { i, name in
                            Button {
                                withAnimation(.easeInOut(duration: 0.4)) { metric = i }
                            } label: {
                                Text(name)
                                    .font(.subheadline.weight(metric == i ? .bold : .regular))
                                    .foregroundStyle(metric == i ? .primary : .secondary)
                                    .padding(.horizontal, 18).padding(.vertical, 9)
                                    .background(Color(.secondarySystemGroupedBackground).opacity(0.6),
                                                in: RoundedRectangle(cornerRadius: 10))
                                    .overlay(RoundedRectangle(cornerRadius: 10)
                                        .stroke(metric == i ? Color.secondary.opacity(0.6) : .clear, lineWidth: 1))
                            }.buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    if ble.powerHistory.count < 2 {
                        Text("连接后开始采样").foregroundStyle(.secondary)
                    } else {
                        SingleSeriesChart(samples: ble.powerHistory, values: values,
                                          color: Theme.cyan, unit: ["W", "A", "V"][metric],
                                          fixedMax: metric == 0 ? 160 : metric == 1 ? 7 : 28, height: 240)
                    }
                    LabeledContent("实时功率", value: "\(String(format: "%.1f", port.watts)) W")
                    LabeledContent("电压 / 电流",
                                   value: "\(String(format: "%.1f", port.volts))V / \(String(format: "%.2f", port.amps))A")
                    LabeledContent("充电协议", value: port.chargeText)
                    LabeledContent("线缆信息", value: port.cableText)
                }.officialCard()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .pageBackground()
        .navigationTitle("C\(portId) 曲线")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct PortDetailView: View {
    @ObservedObject var ble: BLEManager
    let portId: Int
    var port: PortState { ble.ports[portId - 1] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
            SectionTitle(text: "充电信息")
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("实时功率", value: "\(String(format: "%.1f", port.watts)) W")
                LabeledContent("电压 / 电流",
                               value: "\(String(format: "%.1f", port.volts))V / \(String(format: "%.2f", port.amps))A")
                LabeledContent("充电协议", value: port.chargeText)
                LabeledContent("线缆信息", value: port.cableText)
                LabeledContent("线缆状态", value: port.plugged ? "已插入" : "未插入")
                LabeledContent("输出状态", value: port.enabled ? "已激活" : "未激活")
            }.officialCard()
            SectionTitle(text: "端口开关")
            VStack(alignment: .leading, spacing: 12) {
                GlassToggleRow(title: "C\(portId) 输出", isOn: Binding(
                    get: { port.enabled },
                    set: { ble.setPort(portId - 1, on: $0) }))
            }.officialCard()
            SectionTitle(text: "定时关闭")
            VStack(alignment: .leading, spacing: 14) {
                Button("关闭定时") { ble.setCountdown(portId - 1, seconds: 0) }
                Button("1 小时") { ble.setCountdown(portId - 1, seconds: 3600) }
                Button("2 小时") { ble.setCountdown(portId - 1, seconds: 7200) }
                Button("3 小时") { ble.setCountdown(portId - 1, seconds: 10800) }
            }.officialCard()
            }.padding(16)
        }
        .pageBackground()
        .navigationTitle("C\(portId) 端口")
    }
}

// MARK: - 充电模式（照官方卡片：AI模式 / 标准 / 自定义）
struct ModeContentView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    @State private var customWatts: [Double] = [65, 65, 30]
    @State private var customSynced = false
    @State private var overLimitAlert = false
    @State private var customExpanded = false
    @State private var standardExpanded = false
    @State private var editingSlider: Int? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ScrollingPageHeader(title: "控制")
                if !ble.connected {
                    Text("未连接充电器，连接后才能切换模式")
                        .foregroundStyle(Theme.cyan).officialCard()
                }
                if ble.modePending {
                    HStack { ProgressView(); Text(ble.modeStatus).foregroundStyle(.secondary) }
                        .officialCard()
                } else if !ble.modeStatus.isEmpty {
                    Text(ble.modeStatus).font(.subheadline).foregroundStyle(.secondary).officialCard()
                }
                VStack(spacing: 0) {
                modeCard(icon: "cpu", iconColor: .purple, title: "AI模式",
                         desc: "",
                         checked: ble.selectedMode == 0 || ble.modeAA == 0) {
                    ble.selectMode(0)
                }
                Divider().padding(.leading, 42)
                // 标准模式
                VStack(alignment: .leading, spacing: 12) {
                    Button { ble.selectMode(ble.selectedMode == 2 ? 2 : 1) } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                modeIcon("rectangle.3.group", .blue)
                                Text("标准模式").font(.system(size: 15, weight: .regular)).foregroundStyle(.primary)
                                Spacer()
                                Button {
                                    withAnimation(.snappy(duration: 0.32)) { standardExpanded.toggle() }
                                } label: {
                                    Image(systemName: standardExpanded ? "chevron.down" : "chevron.right")
                                        .font(.caption.bold()).foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                CheckCircle(checked: ble.selectedMode == 1 || ble.selectedMode == 2 || ble.modeAA == 1)
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(!ble.connected || ble.modePending)
                    if standardExpanded {
                    NavigationLink { StandardModeView(ble: ble) } label: {
                        HStack {
                            Text(ble.selectedMode == 2 ? "C1端口优先" : "双笔电模式")
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 13)
                        .frame(maxWidth: .infinity)
                        .background(Color(.secondarySystemGroupedBackground).opacity(0.6),
                                    in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    }
                }.padding(.vertical, 10)
                Divider().padding(.leading, 42)
                // 自定义模式
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        ble.applyCustomSplit(profile: 1, autoExit: false,
                                             watts: customWatts.map { Int($0) })
                    } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 12) {
                                modeIcon("slider.horizontal.3", .orange)
                                Text("自定义模式").font(.system(size: 15, weight: .regular)).foregroundStyle(.primary)
                                Spacer()
                                Button {
                                    withAnimation(.snappy(duration: 0.32)) { customExpanded.toggle() }
                                } label: {
                                    Image(systemName: customExpanded ? "chevron.down" : "chevron.right")
                                        .font(.caption.bold()).foregroundStyle(.secondary)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                CheckCircle(checked: ble.selectedMode == 3 || ble.modeAA == 2 || ble.modeAA == 4)
                            }
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .disabled(!ble.connected || ble.modePending || customWatts.reduce(0, +) > 160)
                    if customExpanded {
                    HStack(alignment: .center) {
                        Spacer()
                        Button {
                            if customWatts.reduce(0, +) > 160 { overLimitAlert = true } else {
                                ble.applyCustomSplit(profile: 1, autoExit: false,
                                                     watts: customWatts.map { Int($0) })
                            }
                        } label: {
                            Text(ble.modePending && ble.selectedMode == 3 ? "正在应用…" : "应用更改")
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                .padding(.horizontal, 20).padding(.vertical, 9)
                                .background(Theme.cyan, in: Capsule())
                                .glassEffect(.clear.interactive(), in: Capsule())
                                .shadow(color: Theme.cyan.opacity(0.35), radius: 6, y: 2)
                        }.buttonStyle(.plain)
                        .disabled(!ble.connected || ble.modePending)
                    }
                    Text("三口合计：\(Int(customWatts.reduce(0, +)))W / 160W")
                        .font(.system(size: 15, weight: .bold).monospacedDigit())
                        .foregroundStyle(customWatts.reduce(0, +) > 160 ? .red : .primary)
                    Divider()
                    ForEach(0..<3, id: \.self) { i in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("C\(i + 1) 上限").font(.system(size: 13))
                                Text("\(Int(customWatts[i]))W")
                                    .font(.system(size: 13, weight: .bold).monospacedDigit())
                                    .foregroundStyle(editingSlider == i ? Theme.blue : .primary)
                                    .contentTransition(.numericText(value: customWatts[i]))
                                    .animation(reduceMotion || editingSlider == i ? nil : .easeInOut(duration: 0.4),
                                               value: customWatts[i])
                                Spacer()
                                // 微调：点一下加减 1W
                                HStack(spacing: 8) {
                                    Button { customWatts[i] = max(0, customWatts[i] - 1) } label: {
                                        Image(systemName: "minus")
                                            .font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.cyan)
                                            .frame(width: 28, height: 28)
                                            .background(Theme.cyan.opacity(0.12), in: Circle()).glassEffect(.clear.interactive(), in: Circle())
                                    }.buttonStyle(.plain)
                                    Button { customWatts[i] = min(140, customWatts[i] + 1) } label: {
                                        Image(systemName: "plus")
                                            .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                            .frame(width: 28, height: 28)
                                            .background(Theme.cyan, in: Circle()).glassEffect(.clear.interactive(), in: Circle())
                                    }.buttonStyle(.plain)
                                }
                            }
                            LiquidSlider(value: $customWatts[i], range: 0...140, step: 1, tint: Theme.blue) { editing in
                                editingSlider = editing ? i : nil
                            }
                            Text("0W（关闭）或 1W–140W · 每次微调 1W")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    }
                }.padding(.vertical, 10)
                }.officialCard()
                ProtocolContentView(ble: ble, account: account, collapsible: true)
                    .officialCard()
            }
            .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
        }
        .collapsingInlineTitle("控制")
        .pageBackground()
        .onChange(of: ble.deviceCustomWatts) { _, watts in
            if let watts, watts.count == 3, editingSlider == nil {
                customWatts = watts.map { Double($0) }
                customSynced = true
            }
        }
        .onAppear {
            if let watts = ble.deviceCustomWatts, watts.count == 3 {
                customWatts = watts.map { Double($0) }
            }
        }
        .alert("当前总功率已经超过 160W 了", isPresented: $overLimitAlert) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("三口合计 \(Int(customWatts.reduce(0, +)))W，请把任意一口调低后再应用。")
        }
        .toolbar(.hidden, for: .navigationBar)
    }

    func modeIcon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    func modeCard(icon: String, iconColor: Color, title: String, desc: String,
                  checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    modeIcon(icon, iconColor)
                    Text(title).font(.system(size: 15, weight: .regular)).foregroundStyle(.primary)
                    Spacer()
                    CheckCircle(checked: checked)
                }
                if !desc.isEmpty {
                    Text(desc).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(.vertical, 13)
        }
        .buttonStyle(.plain)
        .disabled(!ble.connected || ble.modePending)
    }
    static func modeName(aa: Int, selected: Int?) -> String {
        switch aa {
        case 0: return "AI模式"
        case 1: return selected == 1 ? "双笔电模式" : (selected == 2 ? "C1端口优先" : "标准模式")
        case 2, 4: return "自定义模式"
        default: return "未知模式"
        }
    }
}

// MARK: - 标准模式二级页（照官方两卡）
struct StandardModeView: View {
    @ObservedObject var ble: BLEManager

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !ble.connected {
                    Text("未连接充电器，连接后才能切换模式")
                        .foregroundStyle(Theme.cyan).officialCard()
                }
                if ble.modePending {
                    HStack { ProgressView(); Text(ble.modeStatus).foregroundStyle(.secondary) }
                        .officialCard()
                } else if !ble.modeStatus.isEmpty {
                    Text(ble.modeStatus).font(.subheadline).foregroundStyle(.secondary).officialCard()
                }
                standardCard(selection: 2, icon: "rectangle.3.group", iconColor: Theme.blue,
                             title: "C1端口优先",
                             desc: "C1端口将拥有最高的充电优先级。",
                             allocation: "单口 140W · 双口 100W + 60W（C1 100W）\n三口 C1 100W + C2 30W + C3 30W")
                standardCard(selection: 1, icon: "laptopcomputer", iconColor: .green,
                             title: "双笔电模式",
                             desc: "此模式将优先为两台笔记本电脑充电。",
                             allocation: "单口 140W · 双口 70W + 70W\n三口 70W + 70W + 20W")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .pageBackground()
        .navigationTitle("标准模式")
        .navigationBarTitleDisplayMode(.inline)
    }

    func standardCard(selection: Int, icon: String, iconColor: Color, title: String,
                      desc: String, allocation: String) -> some View {
        Button { ble.selectMode(selection) } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: icon).font(.headline).foregroundStyle(iconColor)
                        .frame(width: 38, height: 38)
                        
                    Text(title).font(.title3.bold()).foregroundStyle(.primary)
                    Spacer()
                    CheckCircle(checked: ble.selectedMode == selection)
                }
                if !desc.isEmpty {
                    Text(desc).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text(allocation).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.officialCard()
        }
        .buttonStyle(.plain)
        .disabled(!ble.connected || ble.modePending)
    }
}


// 登录悬浮弹窗卡片（带保持登录开关）
struct LoginCardView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    var onClose: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("我的账号").font(.title3.bold())
                Spacer()
                Button { onClose() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3).foregroundStyle(.secondary)
                }.buttonStyle(.plain)
            }
            Text(account.loggedIn ? "已登录 · 区域 CN" : "未登录（匿名只读）")
                .font(.subheadline).foregroundStyle(.secondary)
            if !account.loggedIn {
                TextField("手机号（我的账号）", text: $account.phone)
                    .keyboardType(.phonePad).textContentType(.telephoneNumber)
                    .padding(12).background(Color(.secondarySystemGroupedBackground).opacity(0.7),
                                            in: RoundedRectangle(cornerRadius: 12))
                HStack {
                    TextField("短信验证码", text: $account.code)
                        .keyboardType(.numberPad).textContentType(.oneTimeCode)
                        .padding(12).background(Color(.secondarySystemGroupedBackground).opacity(0.7),
                                                in: RoundedRectangle(cornerRadius: 12))
                    Button(account.countdown > 0 ? "重新发送（\(account.countdown)s)" : "获取验证码") {
                        account.sendCode()
                    }.disabled(account.sendingCode || account.countdown > 0)
                        .foregroundStyle(Theme.cyan)
                }
            }
            if !account.loggedIn {
                Button {
                    account.login { uid in ble.applyLogin(userId: uid); onClose() }
                } label: {
                    Text(account.busy ? "登录中…" : "登录")
                        .font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(Theme.cyan, in: Capsule())
                        .contentShape(Capsule())
                }.disabled(account.busy)
                    .buttonStyle(.plain)
            } else {
                Button("退出登录", role: .destructive) {
                    account.logout(); ble.applyLogout(); onClose()
                }.frame(maxWidth: .infinity)
            }
            if !account.message.isEmpty {
                Text(account.message).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(20)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous)
            .stroke(Color.white.opacity(0.5), lineWidth: 1))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
    }
}

// MARK: - 设置（分组整理：连接与账号 / 显示 / 功能）
// MARK: - 关于（引用与致谢）
struct AboutView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("安克 Prime").font(.title3.bold())
                    Text("个人开发的非官方应用，用于连接 160W Prime Charger 查看端口功率、协议与设备温度。与 Anker 官方无关。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.officialCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("引用与致谢").font(.headline)
                    Text("温度页的传感器读取、温度状态与温度示意图参考并移植自开源项目 MiniWatts（作者 ResistanceTo），遵循 Apache License 2.0。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Link("MiniWatts · github.com/ResistanceTo/MiniWatts",
                         destination: URL(string: "https://github.com/ResistanceTo/MiniWatts")!)
                        .font(.subheadline)
                    Link("Apache License 2.0",
                         destination: URL(string: "https://www.apache.org/licenses/LICENSE-2.0")!)
                        .font(.subheadline)
                }.officialCard()
            }
            .padding(16)
        }
        .pageBackground()
        .navigationTitle("关于")
    }
}

struct SettingsView: View {
    @Environment(\.colorScheme) private var scheme
    @AppStorage("card_opacity") private var cardOpacity = 0.55
    @AppStorage("card_bg_r") private var cardBgR = -1.0
    @AppStorage("card_bg_g") private var cardBgG = 0.0
    @AppStorage("card_bg_b") private var cardBgB = 0.0
    var cardBase: Color { cardBgR < 0 ? (scheme == .dark ? Color(white: 0.16) : Color.white) : Color(red: cardBgR, green: cardBgG, blue: cardBgB) }
    @AppStorage("bg_use_wallpaper") private var useWallpaper = true
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    @AppStorage("home_show_ring_widget") private var showRingWidget = false
    @AppStorage("screen_off_level") private var screenOffLevel = 0
    @AppStorage("screen_direction") private var direction = 1
    @AppStorage("custom_background_transparency") private var backgroundTransparency = 0.1
    @State private var showConnectMenu = false
    @State private var showLoginSheet = false
    @AppStorage("local_nickname") private var nickname = ""
    @AppStorage("local_avatar") private var avatarData = Data()

    var screenOffText: String { ["30秒", "1分钟", "5分钟", "30分钟", "12小时"][min(max(screenOffLevel, 0), 4)] }
    var directionText: String { ["向上", "向左", "向下", "向右"][min(max(direction, 0), 3)] }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ScrollingPageHeader(title: "设置")
                    // 「我的账号」卡片：深浅色开关放在卡片右边；
                    // 进账号设置的交互区只留最左边头像+名字那一块，
                    // 点右边开关（和中间空白）不会误触进账号设置。
                    HStack(spacing: 14) {
                        NavigationLink { AccountSettingsView(ble: ble, account: account) } label: {
                            HStack(spacing: 14) {
                                if let ui = WallpaperCache.image(for: avatarData) {
                                    Image(uiImage: ui).resizable().scaledToFill()
                                        .frame(width: 58, height: 58).clipShape(Circle())
                                } else {
                                    ZStack {
                                        Circle().fill(LinearGradient(colors: [Theme.cyan, Theme.blue],
                                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                        Image(systemName: "person.fill").font(.system(size: 28)).foregroundStyle(.white)
                                    }.frame(width: 58, height: 58)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(nickname.isEmpty ? "我的账号" : nickname)
                                        .font(.title3.bold()).foregroundStyle(.primary).lineLimit(1)
                                    Text(account.loggedIn ? "已登录" : "未登录，点按登录")
                                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Spacer(minLength: 12)
                        AppearanceToggle()
                    }.officialCard()
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.snappy(duration: 0.32)) { showConnectMenu.toggle() }
                        } label: {
                            HStack(spacing: 12) {
                                settingsIcon("antenna.radiowaves.left.and.right", .blue)
                                Text("连接设备").font(.body).foregroundStyle(.primary)
                                Spacer()
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(ble.connected ? Theme.cyan : ((ble.connecting || ble.scanning) ? Color.blue : Color.secondary.opacity(0.5)))
                                        .frame(width: 7, height: 7)
                                    Text(ble.connected ? "已连接" : (ble.connecting ? "连接中" : (ble.scanning ? "扫描中" : "未连接")))
                                        .font(.subheadline)
                                }
                                .foregroundStyle(ble.connected ? Theme.cyan : .secondary)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background((ble.connected ? Theme.cyan : Color.secondary).opacity(0.12), in: Capsule())
                                Image(systemName: "chevron.right")
                                    .font(.caption).foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(showConnectMenu ? 90 : 0))
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if showConnectMenu {
                            Divider().padding(.leading, 44).padding(.top, 12)
                            if ble.connected {
                                HStack(spacing: 12) {
                                    Image(systemName: "bolt.circle.fill")
                                        .font(.title2).foregroundStyle(Theme.cyan)
                                        .frame(width: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Anker Prime 160W").foregroundStyle(.primary)
                                        Text(ble.chargerSerial.isEmpty ? "已连接" : ble.chargerSerial)
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button { ble.disconnect() } label: {
                                        Text("断开")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.red)
                                            .padding(.horizontal, 14).padding(.vertical, 6)
                                            .background(Color.red.opacity(0.1), in: Capsule())
                                            .contentShape(Capsule())
                                    }.buttonStyle(.plain)
                                }.padding(.top, 12)
                            } else {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(ble.devices, id: \.identifier) { d in
                                        HStack(spacing: 12) {
                                            Image(systemName: "bolt.circle.fill")
                                                .font(.title2).foregroundStyle(.secondary)
                                                .frame(width: 32)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(d.name ?? "A2687").foregroundStyle(.primary)
                                                Text("Anker Prime 充电器")
                                                    .font(.caption).foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            Button { ble.connect(d) } label: {
                                                HStack(spacing: 5) {
                                                    if ble.connecting { ProgressView().controlSize(.small) }
                                                    Text(ble.connecting ? "连接中" : "连接")
                                                }
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(Theme.cyan)
                                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                                    .background(Theme.cyan.opacity(0.12), in: Capsule())
                                                    .contentShape(Capsule())
                                            }.buttonStyle(.plain)
                                            .disabled(ble.connecting)
                                            .opacity(ble.connecting ? 0.75 : 1)
                                        }.padding(.top, 12)
                                    }
                                    HStack(spacing: 8) {
                                        if ble.connecting {
                                            ProgressView().controlSize(.small)
                                            Text("正在连接充电器…")
                                                .font(.subheadline).foregroundStyle(.secondary)
                                            Spacer()
                                        } else if ble.scanning {
                                            ProgressView().controlSize(.small)
                                            Text("正在扫描附近的充电器…")
                                                .font(.subheadline).foregroundStyle(.secondary)
                                            Spacer()
                                            Button { ble.stopScan() } label: {
                                                Text("停止")
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.secondary)
                                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                                    .background(Color.secondary.opacity(0.12), in: Capsule())
                                                    .contentShape(Capsule())
                                            }.buttonStyle(.plain)
                                        } else {
                                            Text(ble.devices.isEmpty ? (["未连接", "已断开"].contains(ble.status) ? "还没有发现设备" : ble.status) : "没找到你的充电器？")
                                                .font(.subheadline).foregroundStyle(.secondary)
                                            Spacer()
                                            Button {
                                                // 蓝牙权限被关时系统不会再弹窗，只能跳系统设置手动开
                                                if ble.status.contains("缺少蓝牙权限"),
                                                   let url = URL(string: UIApplication.openSettingsURLString) {
                                                    UIApplication.shared.open(url)
                                                } else { ble.scan() }
                                            } label: {
                                                Text(ble.status.contains("缺少蓝牙权限") ? "去开启蓝牙" : (ble.devices.isEmpty ? "开始扫描" : "重新扫描"))
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 14).padding(.vertical, 6)
                                                    .background(Theme.cyan, in: Capsule())
                                                    .contentShape(Capsule())
                                            }.buttonStyle(.plain)
                                        }
                                    }.padding(.top, 14)
                                }
                            }
                        }
                    }.officialCard()
                    settingsGroup {
                        settingsRow("屏保", icon: "photo", color: .purple, value: ble.screensaverEnabled ? "已开启" : "已关闭") {
                            ScreensaverSettingsView(ble: ble, account: account)
                        }
                        Divider().padding(.leading, 44)
                        settingsRow("屏幕亮度", icon: "sun.max", color: .orange, value: "\(Int(ble.brightness))%") { BrightnessView(ble: ble) }
                        Divider().padding(.leading, 44)
                        settingsRow("自动锁屏", icon: "lock", color: .gray, value: screenOffText) { ScreenOffView(ble: ble) }
                        Divider().padding(.leading, 44)
                        settingsRow("屏幕旋转", icon: "rotate.right", color: .blue, value: directionText) { RotationView(ble: ble) }
                    }
                    settingsGroup {
                        settingsRow("充电组件", icon: "circle.dotted.circle", color: .green, value: showRingWidget ? "已开启" : "已关闭") {
                            ChargingWidgetSettingsView(ble: ble)
                        }
                    }
                    settingsGroup {
                        settingsRow("主题颜色", icon: "paintpalette", color: .pink, value: "") { LabView(ble: ble, section: "主题颜色") }
                        Divider().padding(.leading, 44)
                        settingsRow("背景壁纸", icon: "photo.on.rectangle", color: .green, value: "") { LabView(ble: ble, section: "背景壁纸") }
                    }
                    settingsGroup {
                        settingsRow("蓝牙", icon: "antenna.radiowaves.left.and.right", color: .blue, value: "") { LabView(ble: ble, section: "蓝牙") }
                        Divider().padding(.leading, 44)
                        settingsRow("灵动岛", icon: "capsule", color: .black, value: "") { LabView(ble: ble, section: "灵动岛") }
                    }
                    settingsGroup {
                        settingsRow("日志", icon: "list.bullet.rectangle", color: .gray, value: "") { LabView(ble: ble, section: "日志") }
                        Divider().padding(.leading, 44)
                        settingsRow("关于", icon: "info.circle", color: .blue, value: "") { AboutView() }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
            }
            .collapsingInlineTitle("设置")
            .pageBackground()
            .onChange(of: ble.connected) { _, connected in
                if connected {
                    withAnimation(.snappy(duration: 0.32)) { showConnectMenu = false }
                }
            }
            .overlay {
                if showLoginSheet {
                    ZStack {
                        Color.clear.ignoresSafeArea()
                            .onTapGesture { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { showLoginSheet = false } }
                        LoginCardView(ble: ble, account: account) {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { showLoginSheet = false }
                        }
                        .padding(.horizontal, 24)
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                }
            }
            // 标题已在 ScrollView 里跟随滚动，这里只藏掉系统导航栏。
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    @ViewBuilder func settingsGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        let base = VStack(spacing: 0) { content() }
            .padding(.horizontal, 12).padding(.vertical, 6)
            .frame(maxWidth: .infinity)
        if #available(iOS 26.0, *) {
            base.background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(cardBase.opacity(1 - cardOpacity))
            )
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        } else {
            base.background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        }
    }

    func settingsIcon(_ icon: String, _ color: Color) -> some View {
        Image(systemName: icon)
            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    func settingsRow<Destination: View>(_ title: String, icon: String, color: Color = .blue, value: String,
                                        @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink { destination() } label: {
            HStack(spacing: 12) {
                settingsIcon(icon, color)
                Text(title).font(.body).foregroundStyle(.primary)
                Spacer()
                if !value.isEmpty { Text(value).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 13).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct BrightnessView: View {
    @ObservedObject var ble: BLEManager
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("屏幕亮度").font(.title2.bold())
            VStack(alignment: .leading, spacing: 10) {
                Text("\(Int(ble.brightness))%").font(.title3.bold()).foregroundStyle(Theme.cyan)
                    .frame(maxWidth: .infinity, alignment: .center)
                LiquidSlider(value: $ble.brightness, range: 25...100, step: 1) { isEditing in
                    if !isEditing { ble.setBrightness(Int(ble.brightness)) }
                }
                HStack {
                    Image(systemName: "sun.min")
                    Spacer()
                    Image(systemName: "sun.max.fill")
                }.foregroundStyle(.secondary)
                Text("调节充电器屏幕的显示亮度，松开滑杆后生效。")
                    .font(.caption).foregroundStyle(.secondary)
            }.officialCard()
            Spacer()
        }
        .padding(16)
        .pageBackground()
        .navigationTitle("屏幕亮度").navigationBarTitleDisplayMode(.inline)
    }
}

struct ScreenOffView: View {
    @ObservedObject var ble: BLEManager
    @AppStorage("screen_off_level") private var level = 0
    let options = ["30 秒", "1 分钟", "5 分钟", "30 分钟", "12 小时"]
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("自动锁屏").font(.title2.bold())
                VStack(spacing: 0) {
                    ForEach(Array(options.enumerated()), id: \.offset) { i, name in
                        Button {
                            level = i; ble.setScreenOff(i)
                        } label: {
                            HStack {
                                Text(name).foregroundStyle(.primary)
                                Spacer()
                                CheckCircle(checked: level == i)
                            }.padding(.vertical, 15).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if i < options.count - 1 { Divider() }
                    }
                }
                .padding(.horizontal, 18)
                .background(Color(.systemBackground).opacity(0.55),
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                Text("无操作达到所选时间后，充电器屏幕自动熄灭；开启屏保时将进入屏保显示。")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(16)
        }
        .pageBackground()
        .navigationTitle("自动锁屏").navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 屏幕旋转（照官方 2×2 方向卡）
struct RotationView: View {
    @ObservedObject var ble: BLEManager
    @AppStorage("screen_direction") private var direction = 1
    @AppStorage("custom_background_transparency") private var backgroundTransparency = 0.1
    @State private var showConnectMenu = false
    @State private var showLoginSheet = false
    @AppStorage("local_nickname") private var nickname = ""
    @AppStorage("local_avatar") private var avatarData = Data()
    @AppStorage("auto_rotate") private var gyro = false
    let names = ["向上", "向左", "向下", "向右"]   // 0上 1左 2下 3右

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    GlassToggleRow(title: "自动旋转", isOn: $gyro)
                        .font(.headline)
                        .onChange(of: gyro) { _, v in ble.setGyro(v) }
                    Text("打开此开关后，设备会根据自身的放置朝向自动调整屏幕的显示方向。")
                        .foregroundStyle(.secondary)
                    Divider()
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                        ForEach([1, 3, 0, 2], id: \.self) { d in
                            Button {
                                direction = d; ble.setDirection(d)
                            } label: {
                                VStack(spacing: 8) {
                                    MiniChargerView(rotation: rotationAngle(d))
                                        .frame(maxWidth: .infinity).frame(height: 150)
                                        .background(Color(.systemBackground).opacity(0.45), in: RoundedRectangle(cornerRadius: 20))
                                    Text(names[d]).foregroundStyle(.primary)
                                    CheckCircle(checked: direction == d)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }.officialCard()
            }.padding(16)
        }
        .pageBackground()
        .navigationTitle("屏幕旋转").navigationBarTitleDisplayMode(.inline)
    }
    func rotationAngle(_ d: Int) -> Double {
        switch d { case 1: return -90; case 3: return 90; case 2: return 180; default: return 0 }
    }
}

struct MiniChargerView: View {
    let rotation: Double
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(LinearGradient(colors: [.gray.opacity(0.35), .gray.opacity(0.65)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: 74, height: 128)
            VStack(spacing: 6) {
                ZStack {
                    Circle().stroke(Theme.cyan, lineWidth: 4).frame(width: 46, height: 46)
                    Text("160W").font(.caption.bold()).foregroundStyle(.white)
                }.rotationEffect(.degrees(rotation))
                Circle().stroke(.white.opacity(0.4), lineWidth: 1.2).frame(width: 18, height: 18)
            }
            .frame(width: 62, height: 116)
            .background(Color(red: 0.08, green: 0.1, blue: 0.13),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

// MARK: - 协议管理（照官方：C1/C2/C3 页签 + 已开启计数 + 双保存按钮）
struct ProtocolView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    var body: some View {
        ScrollView {
            ProtocolContentView(ble: ble, account: account)
                .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .pageBackground()
        .navigationTitle("协议管理").navigationBarTitleDisplayMode(.inline)
    }
}

struct ProtocolContentView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    // 控制页内嵌时可收放（和上面标准/自定义模式一样的箭头开关）；
    // 独立的协议管理页不收放，一直展开
    var collapsible = false
    @State private var port = 0
    // 收放状态存下来：手动打开就一直开着，切页面/重开 APP 都不自动收，
    // 只有再点一次箭头才关
    @AppStorage("protocol_expanded") private var expanded = false
    var isExpanded: Bool { !collapsible || expanded }

    var enabledCount: Int {
        BLEManager.protocolNames.indices.filter {
            ble.draftProtocolMasks[port] & (1 << $0) != 0
        }.count
    }

    var body: some View {
            VStack(alignment: .leading, spacing: 16) {
                Button {
                    if collapsible {
                        withAnimation(.snappy(duration: 0.32)) { expanded.toggle() }
                    }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bolt.horizontal")
                            .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(Color.green.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        Text("协议管理").font(.system(size: 15, weight: .regular))
                            .foregroundStyle(.primary)
                        Spacer()
                        if collapsible {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.caption.bold()).foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                        }
                    }
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                if isExpanded {
                // 和功率页端口控制一样的滑动分段选择（造型/滑动都一致）
                SlideSegmented(options: ["C1", "C2", "C3"], selection: $port, big: true, style: .track)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("已开启协议").font(.headline)
                        Spacer()
                        Text("\(enabledCount)/\(BLEManager.protocolNames.count)")
                            .foregroundStyle(.secondary).monospacedDigit()
                    }.padding(.bottom, 8)
                    ForEach(Array(BLEManager.protocolNames.enumerated()), id: \.offset) { bit, name in
                        GlassToggleRow(title: name, isOn: Binding(
                            get: { ble.draftProtocolMasks[port] & (1 << bit) != 0 },
                            set: { ble.toggleProtocol(port: port, bit: bit, on: $0) }))
                            .padding(.vertical, 9)
                    }
                }
                Text("功能介绍：您可为每个端口独立配置充电协议，通过关闭不常用的协议，可以优化充电速度和兼容性。")
                    .foregroundStyle(.secondary)
                Text("注意事项：\n1. 成功保存协议设置后，对应端口会断充，请谨慎开启。")
                    .foregroundStyle(.secondary)
                if !ble.connected {
                    Text("未连接充电器，连接后可保存").font(.caption).foregroundStyle(Theme.cyan)
                }
                if !ble.protocolStatus.isEmpty {
                    Text(ble.protocolStatus).font(.subheadline).foregroundStyle(ble.protocolStatus.contains("已修改，未保存") ? Color.red : Theme.cyan)
                }
                if !account.protocolCloudMessage.isEmpty {
                    Text(account.protocolCloudMessage).font(.caption).foregroundStyle(.secondary)
                }
                Button {
                    ble.saveProtocol(port: port)
                    account.saveProtocolMasks(serial: ble.chargerSerial, masks: ble.draftProtocolMasks)
                } label: {
                    Text("保存所有设置").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(Theme.cyan.opacity(0.75), in: Capsule())
                }.buttonStyle(.plain).disabled(!ble.connected)
                Button {
                    ble.saveProtocolToAllPorts(port: port)
                    account.saveProtocolMasks(serial: ble.chargerSerial, masks: ble.draftProtocolMasks)
                } label: {
                    Text("保存并应用至所有端口").font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 16)
                        .background(Theme.cyan.opacity(0.75), in: Capsule())
                }.buttonStyle(.plain).disabled(!ble.connected)
                }
            }
        .onAppear {
            account.fetchProtocolMasks(serial: ble.chargerSerial) { masks in
                if let masks {
                    ble.protocolMasks = masks
                    ble.draftProtocolMasks = masks
                    ble.protocolStatus = "已从云端同步当前协议状态"
                }
            }
        }
    }
}

// MARK: - 屏保设置 / 屏保样式（照官方）
struct ChargingWidgetSettingsView: View {
    @ObservedObject var ble: BLEManager
    @AppStorage("home_show_ring_widget") private var showRingWidget = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("充电组件").font(.largeTitle.bold())
                HStack(spacing: 12) {
                    Image(systemName: "circle.dotted.circle").font(.body)
                        .foregroundStyle(.white).frame(width: 30, height: 30)
                        .background(Color.green, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("首页环形充电组件").font(.body)
                        Text("开启后替代首页充电头图片").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    GlassSwitch(isOn: $showRingWidget)
                }.lightCard()
                NavigationLink {
                    LabFeaturesView(ble: ble)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").font(.body)
                            .foregroundStyle(.white).frame(width: 30, height: 30)
                            .background(Color.pink, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Text("动画").font(.body).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }.lightCard()
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .pageBackground()
        .navigationTitle("充电组件").navigationBarTitleDisplayMode(.inline)
    }
}

struct ScreensaverSettingsView: View {
    @AppStorage("selected_local_screensaver") private var localCover = Data()
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount

    var current: AnkerAccount.CloudScreensaver? {
        account.cloudGallery.first { $0.id == ble.currentScreensaverId } ?? account.cloudGallery.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("屏保").font(.largeTitle.bold())
                VStack(alignment: .leading, spacing: 0) {
                    GlassToggleRow(title: "屏保显示", isOn: Binding(
                        get: { ble.screensaverEnabled },
                        set: { ble.setScreensaverEnabled($0) }))
                        .font(.headline)
                    Divider().padding(.vertical, 14)
                    NavigationLink { ScreensaverStyleView(ble: ble, account: account) } label: {
                        HStack(spacing: 14) {
                            if let ui = UIImage(data: localCover), !localCover.isEmpty {
                                Image(uiImage: ui).resizable().scaledToFill().frame(width: 64, height: 64).clipped().clipShape(RoundedRectangle(cornerRadius: 16))
                            } else if let current {
                                AsyncImage(url: URL(string: current.imageURL)) { img in
                                    img.resizable().scaledToFill()
                                } placeholder: { Color.gray.opacity(0.3) }
                                .frame(width: 64, height: 64).clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                            } else {
                                Image(systemName: "photo").font(.title3).foregroundStyle(.secondary)
                                    .frame(width: 64, height: 64)
                                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("屏保样式").font(.headline).foregroundStyle(.primary)
                                Text("当前样式，点击更换").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if !ble.screensaverStatus.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(ble.screensaverStatus).font(.caption).foregroundStyle(.secondary)
                        }.padding(.top, 14)
                    }
                }.lightCard()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .pageBackground()
        .navigationTitle("屏保").navigationBarTitleDisplayMode(.inline)
        .onAppear { if account.cloudGallery.isEmpty { account.fetchGallery(serial: ble.chargerSerial) } }
    }
}

struct ScreensaverStyleView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var pickedImage: UIImage? = nil
    @State private var selectedCloudId: Int? = { if UserDefaults.standard.data(forKey: "selected_local_screensaver") != nil { return nil }; let v = UserDefaults.standard.integer(forKey: "selected_screensaver_id"); return v == 0 ? nil : v }()
    @State private var localGallery: [Data] = (UserDefaults.standard.array(forKey: "local_screensavers") as? [Data]) ?? []
    @State private var selectedLocal: Data? = UserDefaults.standard.data(forKey: "selected_local_screensaver")

    var current: AnkerAccount.CloudScreensaver? {
        account.cloudGallery.first { $0.id == (selectedCloudId ?? ble.currentScreensaverId) }
            ?? account.cloudGallery.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                SectionTitle(text: "当前屏保")
                if let selectedLocal, let ui = UIImage(data: selectedLocal) {
                    Image(uiImage: ui).resizable().scaledToFill()
                        .frame(width: 210, height: 210).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 10)
                        .frame(maxWidth: .infinity)
                } else if let current {
                    AsyncImage(url: URL(string: current.imageURL)) { img in
                        img.resizable().scaledToFill()
                    } placeholder: { Color.gray.opacity(0.3) }
                    .frame(width: 210, height: 210).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                        .shadow(color: .black.opacity(0.18), radius: 16, y: 10)
                    .frame(maxWidth: .infinity)
                } else if let pickedImage {
                    Image(uiImage: pickedImage).resizable().scaledToFill()
                        .frame(width: 210, height: 210).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 36, style: .continuous))
                        .frame(maxWidth: .infinity)
                } else {
                    Text("暂无屏保图片，选择下方图片或上传新图片。")
                        .foregroundStyle(.secondary).officialCard()
                }
                SectionTitle(text: "屏保样式")
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("自定义屏保").font(.headline)
                        Spacer()
                        Text("(\(min(8, account.cloudGallery.count + localGallery.count))/8)").foregroundStyle(.secondary)
                        Button(account.galleryLoading ? "拉取中…" : "刷新") {
                            account.fetchGallery(serial: ble.chargerSerial)
                        }.disabled(account.galleryLoading).tint(Theme.cyan)
                    }
                    if !account.cloudGallery.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .top, spacing: 16) {
                                ForEach(account.cloudGallery) { pic in
                                    let checked = selectedLocal == nil && pic.id == (selectedCloudId ?? ble.currentScreensaverId)
                                    Button {
                                        selectedCloudId = pic.id; selectedLocal = nil
                                        ble.selectScreensaver(pictureId: pic.id, hash: pic.hash,
                                                             imageURL: pic.imageURL)
                                    } label: {
                                        VStack(spacing: 8) {
                                            AsyncImage(url: URL(string: pic.imageURL)) { img in
                                                img.resizable().scaledToFill()
                                            } placeholder: { Color.gray.opacity(0.3) }
                                            .frame(width: 132, height: 132).clipped()
                                            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                                            Text("自定义图片").foregroundStyle(.primary)
                                            CheckCircle(checked: checked)
                                        }
                                    }.buttonStyle(.plain)
                                }
                                ForEach(localGallery, id: \.self) { jpeg in
                                    Button {
                                        selectedLocal = jpeg; selectedCloudId = nil
                                        UserDefaults.standard.set(jpeg, forKey: "selected_local_screensaver")
                                        UserDefaults.standard.removeObject(forKey: "selected_screensaver_id")
                                        ble.uploadScreensaver(jpeg: jpeg)
                                    } label: {
                                        VStack(spacing: 8) {
                                            if let ui = UIImage(data: jpeg) {
                                                Image(uiImage: ui).resizable().scaledToFill()
                                                    .frame(width: 132, height: 132).clipped()
                                                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                                            }
                                            Text("自定义图片").foregroundStyle(.primary)
                                            CheckCircle(checked: selectedLocal == jpeg)
                                        }
                                    }.buttonStyle(.plain)
                                }
                            }.padding(.vertical, 2)
                        }
                    }
                    if !account.galleryMessage.isEmpty {
                        Text(account.galleryMessage).font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack(spacing: 12) {
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("选择图片", systemImage: "photo")
                                .font(.headline).foregroundStyle(.white)
                                .frame(maxWidth: .infinity).frame(height: 48)
                                .background(Theme.cyan, in: Capsule())
                        }
                        Button {
                            guard let img = pickedImage else {
                                ble.screensaverStatus = "先选择一张图片，再上传"; return
                            }
                            guard ble.connected else {
                                ble.screensaverStatus = "未连接充电器，连接成功后再上传"; return
                            }
                            if let jpeg = Self.screensaverJPEG(img) {
                                ble.uploadScreensaver(jpeg: jpeg)
                                if !localGallery.contains(jpeg) {
                                    localGallery.append(jpeg)
                                    UserDefaults.standard.set(localGallery, forKey: "local_screensavers")
                                }
                                selectedLocal = jpeg; selectedCloudId = nil
                                UserDefaults.standard.set(jpeg, forKey: "selected_local_screensaver")
                                UserDefaults.standard.removeObject(forKey: "selected_screensaver_id")
                            }
                            else { ble.screensaverStatus = "图片处理失败，换一张试试" }
                        } label: {
                            Label("上传屏保", systemImage: "arrow.up.circle")
                                .font(.headline).foregroundStyle(Theme.cyan)
                                .frame(maxWidth: .infinity).frame(height: 48)
                                .background(Color(.systemBackground).opacity(0.7), in: Capsule())
                                .overlay(Capsule().strokeBorder(Theme.cyan.opacity(0.6), lineWidth: 1.2))
                        }.buttonStyle(.plain)
                    }
                    if let pickedImage {
                        Image(uiImage: pickedImage).resizable().scaledToFill()
                            .frame(width: 150, height: 150).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 20))
                            .frame(maxWidth: .infinity)
                    }
                    Text("上传的图片会裁剪为方形并写入充电器，作为屏保显示。")
                        .font(.caption).foregroundStyle(.secondary)
                    if !ble.screensaverStatus.isEmpty {
                        Text(ble.screensaverStatus).font(.caption).foregroundStyle(.secondary)
                    }
                }.officialCard()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
        }
        .pageBackground()
        .navigationTitle("屏保样式").navigationBarTitleDisplayMode(.inline)
        .onAppear { if account.cloudGallery.isEmpty { account.fetchGallery(serial: ble.chargerSerial) } }
        .onChange(of: photoItem) { _, item in
            Task {
                if let data = try? await item?.loadTransferable(type: Data.self),
                   let img = UIImage(data: data) { pickedImage = img }
            }
        }
    }
    static func screensaverJPEG(_ img: UIImage) -> Data? {
        let size = CGSize(width: 240, height: 240)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1 // 必须真 240x240，默认按屏幕倍率会出 720 图，充电器末片拒收
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let out = renderer.image { _ in
            let scale = max(size.width / img.size.width, size.height / img.size.height)
            let w = img.size.width * scale, h = img.size.height * scale
            img.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
        var q: CGFloat = 0.6
        var data = out.jpegData(compressionQuality: q)
        while let d = data, d.count > 35000, q > 0.2 {
            q -= 0.1
            data = out.jpegData(compressionQuality: q)
        }
        return data
    }
}


// 蓝牙图标（SF Symbols 没有，手绘符文形）
struct BluetoothIcon: View {
    var size: CGFloat = 14
    var body: some View {
        Canvas { ctx, sz in
            var path = Path()
            let w = sz.width, h = sz.height
            path.move(to: CGPoint(x: w * 0.30, y: h * 0.25))
            path.addLine(to: CGPoint(x: w * 0.72, y: h * 0.62))
            path.addLine(to: CGPoint(x: w * 0.50, y: h * 0.82))
            path.addLine(to: CGPoint(x: w * 0.50, y: h * 0.18))
            path.addLine(to: CGPoint(x: w * 0.72, y: h * 0.38))
            path.addLine(to: CGPoint(x: w * 0.30, y: h * 0.75))
            ctx.stroke(path, with: .foreground, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round, lineJoin: .round))
        }
        .frame(width: size * 0.72, height: size)
    }
}

// MARK: - 实验室功能（外观背景 + 协议日志）
struct LabView: View {
    @ObservedObject var ble: BLEManager
    var section: String = "实验室功能"
    @State private var showLog = false
    @State private var backgroundPhotoItem: PhotosPickerItem? = nil
    @State private var showBackgroundPicker = false
    @AppStorage("custom_background_transparency") private var backgroundTransparency = 0.1
    @AppStorage("custom_background_image") private var backgroundImageData = Data()
    @AppStorage("live_activity_enabled") private var liveActivityEnabled = true
    @AppStorage("island_show_temp") private var islandShowTemp = true
    @AppStorage("island_show_watts") private var islandShowWatts = true
    @AppStorage("ble_auto_connect") private var bleAutoConnect = true
    @AppStorage("card_opacity") private var cardOpacity = 0.55
    @AppStorage("bg_use_wallpaper") private var useWallpaper = true
    @State private var backgroundMessage = ""
    @State private var accentColor = Theme.cyan
    @State private var widgetBgColor: Color = {
        let d = UserDefaults.standard
        return d.object(forKey: "card_bg_r") == nil ? .white
            : Color(red: d.double(forKey: "card_bg_r"),
                    green: d.double(forKey: "card_bg_g"),
                    blue: d.double(forKey: "card_bg_b"))
    }()
    @State private var bgColor: Color = {
        let d = UserDefaults.standard
        return d.object(forKey: "bg_color_r") == nil ? Theme.bg
            : Color(red: d.double(forKey: "bg_color_r"),
                    green: d.double(forKey: "bg_color_g"),
                    blue: d.double(forKey: "bg_color_b"))
    }()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 14) {
                if section == "灵动岛" {
                HStack {
                    Text("灵动岛")
                    Spacer()
                    GlassSwitch(isOn: $liveActivityEnabled)
                }
                Divider()
                GlassToggleRow(title: "温度", isOn: $islandShowTemp)
                Divider()
                GlassToggleRow(title: "瓦数", isOn: $islandShowWatts)
                Divider()
                HStack {
                    Text("状态").foregroundStyle(.secondary)
                    Spacer()
                    Text(ble.islandStatusText).foregroundStyle(.secondary)
                }
                Button("重新上岛") { ble.restartLiveActivity() }
                    .disabled(!ble.connected)
                }
                if section == "蓝牙" {
                HStack {
                    Text("蓝牙自动连接")
                    Spacer()
                    GlassSwitch(isOn: $bleAutoConnect)
                }
                }
                if section == "背景壁纸" {
                GlassToggleRow(title: "使用自定义壁纸", isOn: $useWallpaper)
                Text("自定义壁纸和背景颜色二选一：开=用壁纸，关=用背景颜色垫在小组件下面")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Button { showBackgroundPicker = true } label: {
                    Label(backgroundImageData.isEmpty ? "选择背景" : "更换背景", systemImage: "photo")
                        .font(.headline).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .background(Theme.cyan, in: Capsule()).glassEffect(.clear.interactive(), in: Capsule())
                }.buttonStyle(.plain)
                if !backgroundMessage.isEmpty {
                    Text(backgroundMessage).font(.caption).foregroundStyle(Theme.cyan)
                }
                if useWallpaper, let ui = WallpaperCache.image(for: backgroundImageData) {
                    Image(uiImage: ui).resizable().scaledToFill()
                        .frame(maxWidth: .infinity).frame(height: 120)
                        .clipped().cornerRadius(12)
                        .opacity(1)
                        .allowsHitTesting(false)
                        
                }
                VStack(alignment: .leading) {
                    Text("背景透明度 \(Int(backgroundTransparency * 100))%")
                    LiquidSlider(value: $backgroundTransparency, range: 0...1, step: 0.01)
                    Text("0% 背景消失，100% 背景最浓").font(.caption).foregroundStyle(.secondary)
                }
                }
                if section == "背景壁纸" {
                VStack(alignment: .leading) {
                    Text("卡片透明度 \(Int(cardOpacity * 100))%")
                    LiquidSlider(value: $cardOpacity, range: 0...1, step: 0.01)
                    Text("0% 卡片最白，100% 卡片最透").font(.caption).foregroundStyle(.secondary)
                }
                }
                if section == "主题颜色" {
                HStack {
                    Text("主题颜色")
                    Spacer()
                    Button("重置") {
                        UserDefaults.standard.removeObject(forKey: "theme_accent_r")
                        UserDefaults.standard.removeObject(forKey: "theme_accent_g")
                        UserDefaults.standard.removeObject(forKey: "theme_accent_b")
                        accentColor = Theme.cyan
                    }.font(.caption).foregroundStyle(.secondary)
                    ColorPicker("", selection: $accentColor, supportsOpacity: false)
                        .labelsHidden()
                        .onChange(of: accentColor) { _, c in
                            let ui = UIColor(c)
                            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                            ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                            UserDefaults.standard.set(Double(r), forKey: "theme_accent_r")
                            UserDefaults.standard.set(Double(g), forKey: "theme_accent_g")
                            UserDefaults.standard.set(Double(b), forKey: "theme_accent_b")
                        }
                }
                Divider()
                HStack {
                    Text("背景颜色")
                    Spacer()
                    Button("重置") {
                        UserDefaults.standard.removeObject(forKey: "bg_color_r")
                        UserDefaults.standard.removeObject(forKey: "bg_color_g")
                        UserDefaults.standard.removeObject(forKey: "bg_color_b")
                        bgColor = Theme.bg
                    }.font(.caption).foregroundStyle(.secondary)
                    ColorPicker("", selection: $bgColor, supportsOpacity: false)
                        .labelsHidden()
                        .onChange(of: bgColor) { _, c in
                            let ui = UIColor(c)
                            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                            ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                            UserDefaults.standard.set(Double(r), forKey: "bg_color_r")
                            UserDefaults.standard.set(Double(g), forKey: "bg_color_g")
                            UserDefaults.standard.set(Double(b), forKey: "bg_color_b")
                        }
                }
                Divider()
                HStack {
                    Text("卡片颜色")
                    Spacer()
                    Button("重置") {
                        UserDefaults.standard.removeObject(forKey: "card_bg_r")
                        UserDefaults.standard.removeObject(forKey: "card_bg_g")
                        UserDefaults.standard.removeObject(forKey: "card_bg_b")
                        widgetBgColor = .white
                    }.font(.caption).foregroundStyle(.secondary)
                    ColorPicker("", selection: $widgetBgColor, supportsOpacity: false)
                        .labelsHidden()
                        .onChange(of: widgetBgColor) { _, c in
                            let ui = UIColor(c)
                            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                            ui.getRed(&r, green: &g, blue: &b, alpha: &a)
                            UserDefaults.standard.set(Double(r), forKey: "card_bg_r")
                            UserDefaults.standard.set(Double(g), forKey: "card_bg_g")
                            UserDefaults.standard.set(Double(b), forKey: "card_bg_b")
                        }
                }
                }
                if section == "日志" {
                HStack {
                    Text("日志")
                    Spacer()
                    GlassSwitch(isOn: $showLog)
                }
                if showLog {
                    HStack {
                        Button("复制全部日志") {
                            UIPasteboard.general.string = ble.log.reversed().joined(separator: "\n")
                        }
                        Spacer()
                        Button("清空") { ble.log.removeAll() }
                    }
                    ForEach(Array(ble.log.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }
                }
            }.officialCard()
            
            .animation(.easeInOut(duration: 0.25), value: showLog)
            }.padding(16)
        }
        .pageBackground()
        .navigationTitle(section).navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if backgroundImageData.isEmpty {
                let f = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("custom_background.jpg")
                if let d = try? Data(contentsOf: f) { backgroundImageData = d }
            }
        }
        .photosPicker(isPresented: $showBackgroundPicker, selection: $backgroundPhotoItem, matching: .images)
        .onChange(of: backgroundPhotoItem) { _, item in
            guard let item else { return }
            Task { @MainActor in
                if let data = try? await item.loadTransferable(type: Data.self),
                   let img = UIImage(data: data),
                   let jpeg = Self.backgroundJPEG(img) {
                    backgroundImageData = jpeg
                    
                            backgroundMessage = "背景已更换"
                } else {
                    backgroundMessage = "图片读取失败，换一张试试"
                }
                backgroundPhotoItem = nil
            }
        }
    }
    static func backgroundJPEG(_ img: UIImage) -> Data? {
        let maxSide: CGFloat = 1600
        let scale = min(1, maxSide / max(img.size.width, img.size.height))
        let size = CGSize(width: img.size.width * scale, height: img.size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: size)
        let out = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return out.jpegData(compressionQuality: 0.75)
    }
}

// MARK: - 登录
struct LoginView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
            Text(account.loggedIn ? "已登录 · 区域 CN" : "未登录（匿名只读）").officialCard()
            if !account.loggedIn {
                VStack(alignment: .leading, spacing: 14) {
                    Text("登录 我的账号（仅短信验证码，凭据只保存在本机）。登录后恢复真实身份、长连接与写入能力。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    TextField("手机号（我的账号）", text: $account.phone)
                        .keyboardType(.phonePad).textContentType(.telephoneNumber)
                        .padding(10).background(Color(.secondarySystemGroupedBackground).opacity(0.6),
                                                in: RoundedRectangle(cornerRadius: 10))
                    HStack {
                        TextField("短信验证码", text: $account.code)
                            .keyboardType(.numberPad).textContentType(.oneTimeCode)
                            .padding(10).background(Color(.secondarySystemGroupedBackground).opacity(0.6),
                                                    in: RoundedRectangle(cornerRadius: 10))
                        Button(account.countdown > 0 ? "重新发送验证码（\(account.countdown)s)" : "获取验证码") {
                            account.sendCode()
                        }.disabled(account.sendingCode || account.countdown > 0)
                    }
                    Button(account.busy ? "登录中…" : "登录") {
                        account.login { uid in ble.applyLogin(userId: uid) }
                    }.disabled(account.busy)
                }.officialCard()
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Button("退出登录", role: .destructive) {
                        account.logout(); ble.applyLogout()
                    }
                }.officialCard()
            }
            if !account.message.isEmpty {
                Text(account.message).font(.subheadline).officialCard()
            }
            }.padding(16)
        }
        .pageBackground()
        .navigationTitle("账号与连接")
    }
}

func chargerImageForPorts(_ p: [Bool]) -> UIImage? {
    switch p {
    case [true, false, false]: return ChargerImageC1.uiImage
    case [false, true, false]: return ChargerImageC2.uiImage
    case [false, false, true]: return ChargerImageC3.uiImage
    case [true, true, false]: return ChargerImageC12.uiImage
    case [true, false, true]: return ChargerImageC13.uiImage
    case [false, true, true]: return ChargerImageC23.uiImage
    case [true, true, true]: return ChargerImage3.uiImage
    default: return ChargerImage0.uiImage
    }
}

struct AccountSettingsView: View {
    @ObservedObject var ble: BLEManager
    @ObservedObject var account: AnkerAccount
    @AppStorage("local_nickname") private var nickname = ""
    @AppStorage("local_avatar") private var avatarData = Data()
    @State private var showLogin = false
    @State private var showNickname = false
    @State private var showPhone = false
    @AppStorage("local_phone") private var localPhone = ""
    @State private var avatarItem: PhotosPickerItem? = nil
    var body: some View {
        ZStack(alignment: .top) {
        ScrollView {
            VStack(spacing: 16) {
                PhotosPicker(selection: $avatarItem, matching: .images) {
                    if let ui = WallpaperCache.image(for: avatarData) {
                        Image(uiImage: ui).resizable().scaledToFill().frame(width: 96, height: 96).clipShape(Circle())
                    } else {
                        Circle().fill(Theme.cyan.opacity(0.15)).frame(width: 96, height: 96)
                            .overlay(Text(String((nickname.isEmpty ? "A" : nickname).prefix(1))).font(.largeTitle.bold()).foregroundStyle(Theme.cyan))
                    }
                }.buttonStyle(.plain)
                VStack(spacing: 0) {
                    Button { showNickname = true } label: {
                        HStack { Text("昵称").foregroundStyle(.primary); Spacer(); Text(nickname.isEmpty ? "未设置" : nickname).foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }.padding(.vertical, 14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                    Button { showPhone = true } label: {
                        HStack { Text("电话号码").foregroundStyle(.primary); Spacer(); Text(localPhone.isEmpty ? (account.phone.isEmpty ? "未设置" : account.phone) : localPhone).foregroundStyle(.secondary); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary) }.padding(.vertical, 14).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.padding(.horizontal, 16).officialCard()
                if account.loggedIn {
                    Button("登出", role: .destructive) { account.logout(); ble.applyLogout() }
                        .frame(maxWidth: .infinity).frame(height: 50).officialCard()
                } else {
                    Button { withAnimation(.easeInOut(duration: 0.25)) { showLogin = true } } label: {
                        Text("登录")
                            .font(.headline).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).frame(height: 50)
                            .background(Theme.cyan, in: Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }.padding(16)
        }
        if showLogin {
            Color.black.opacity(0.25).ignoresSafeArea()
                .onTapGesture { withAnimation(.easeInOut(duration: 0.25)) { showLogin = false } }
            LoginCardView(ble: ble, account: account) {
                withAnimation(.easeInOut(duration: 0.25)) { showLogin = false }
            }
            .padding(.horizontal, 16)
            .padding(.top, 110)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
        }
        .navigationTitle("账户设置")
        
        .alert("昵称", isPresented: $showNickname) { TextField("昵称", text: $nickname); Button("好", role: .cancel) {} }
        .alert("电话号码", isPresented: $showPhone) { TextField("电话号码", text: $localPhone).keyboardType(.phonePad); Button("好", role: .cancel) {} }
        .onChange(of: avatarItem) { _, item in
            Task { if let data = try? await item?.loadTransferable(type: Data.self) { avatarData = data } }
        }
    }
}
