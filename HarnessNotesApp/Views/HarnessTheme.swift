import AppKit
import SwiftUI

/// 自适应 macOS 深色 / 浅色模式的语义化表面色彩系统
/// 彻底避免 NSColor.underPageBackgroundColor 在浅色模式下发灰发暗的问题。
enum HarnessTheme {
    private static func dynamicColor(light: NSColor, dark: NSColor) -> Color {
        Color(
            nsColor: NSColor(name: nil) { appearance in
                let match = appearance.bestMatch(from: [.darkAqua, .aqua])
                return match == .darkAqua ? dark : light
            }
        )
    }

    /// 顶部标签栏背景（浅色：通透浅灰银；深色：沉静深炭）
    static let tabBarBackground = dynamicColor(
        light: NSColor(srgbRed: 0.915, green: 0.920, blue: 0.932, alpha: 1.0),
        dark: NSColor(srgbRed: 0.118, green: 0.120, blue: 0.126, alpha: 1.0)
    )

    /// 活动标签 & 书签栏背景（与写作纸张平滑衔接）
    static let toolbarBackground = dynamicColor(
        light: NSColor(srgbRed: 0.985, green: 0.986, blue: 0.988, alpha: 1.0),
        dark: NSColor(srgbRed: 0.152, green: 0.154, blue: 0.160, alpha: 1.0)
    )

    /// 主画布写作纸张背景（浅色纯白；深色柔和深灰）
    static let paperBackground = dynamicColor(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        dark: NSColor(srgbRed: 0.132, green: 0.134, blue: 0.140, alpha: 1.0)
    )

    /// 右侧 AI 交互侧边栏背景（浅色柔和雪白灰，深色克制石墨灰，高对比清晰可读）
    static let sidePanelBackground = dynamicColor(
        light: NSColor(srgbRed: 0.962, green: 0.965, blue: 0.972, alpha: 1.0),
        dark: NSColor(srgbRed: 0.114, green: 0.116, blue: 0.122, alpha: 1.0)
    )

    /// 侧边栏底部输入盒与代码块表面
    static let elevatedSurface = dynamicColor(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
        dark: NSColor(srgbRed: 0.162, green: 0.165, blue: 0.172, alpha: 1.0)
    )

    /// 细微卡片/快捷芯片背景
    static let subtleChip = dynamicColor(
        light: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.045),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.06)
    )

    /// 极细分割线
    static let hairline = dynamicColor(
        light: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.09),
        dark: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.09)
    )
}
