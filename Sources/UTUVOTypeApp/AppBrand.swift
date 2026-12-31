import AppKit
import SwiftUI

enum AppBrand {
    static let displayName = "UTUVO Type"
    static let subtitle = "快速、本機優先的語音輸入"

    /// 由 AppPreferences 在 init 與 didSet 同步。Views 都 observe preferences，
    /// 主題一改就整體重繪，重繪時讀到新 palette。
    /// MAC1（2026-09-11）：改 @MainActor —— 執行緒安全從「靠約定」升級成「靠型別」。
    @MainActor static var themeChoice: AppThemeChoice = .system

    @MainActor static var isDark: Bool {
        switch themeChoice {
        case .dark: return true
        case .light: return false
        case .system:
            return NSApplication.shared.effectiveAppearance
                .bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.41, green: 0.66, blue: 1, alpha: 1)
            : accentNSColor
    })
    static let accentNSColor = NSColor(srgbRed: 0.125, green: 0.290, blue: 0.910, alpha: 1)
    static let lavender = Color(red: 0.68, green: 0.60, blue: 0.95)          // 薰衣草（次要動畫色）
    static let skyBlue = Color(red: 0.24, green: 0.66, blue: 1.0)              // 天藍（漸層亮端）

    static var accentGradient: LinearGradient {
        LinearGradient(colors: [skyBlue, accent], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    @MainActor static var retroBackground: Color {
        isDark ? Color(red: 0.033, green: 0.060, blue: 0.14)                // 深藍底
               : Color(red: 0.946, green: 0.965, blue: 1.0)                  // 冰藍底
    }
    @MainActor static var retroPanel: Color {
        isDark ? Color(red: 0.08, green: 0.12, blue: 0.22)
               : Color(red: 0.87, green: 0.92, blue: 1.0)                  // 淺藍面板
    }
    @MainActor static var retroPanelRaised: Color {
        isDark ? Color(red: 0.13, green: 0.20, blue: 0.35)
               : Color(red: 0.79, green: 0.86, blue: 1.0)
    }
    @MainActor static var retroText: Color {
        isDark ? Color(red: 0.92, green: 0.95, blue: 1.0)
               : Color(red: 0.06, green: 0.12, blue: 0.29)                   // 深藍主文字
    }
    @MainActor static var retroMuted: Color {
        isDark ? Color(red: 0.64, green: 0.72, blue: 0.87)
               : Color(red: 0.30, green: 0.38, blue: 0.54)
    }
    @MainActor static var retroGreen: Color {
        isDark ? Color(red: 0.50, green: 0.80, blue: 0.58)
               : Color(red: 0.42, green: 0.75, blue: 0.52)                   // 抹茶綠
    }

    @MainActor static var colorScheme: ColorScheme { isDark ? .dark : .light }

    /// Popover／視窗 chrome 要跟內容同一套深淺：內容透明之後，NSPopover 自己的玻璃若還是
    /// 系統外觀，使用者選「深色」時會變成白玻璃上白字。
    @MainActor static var nsAppearance: NSAppearance? {
        NSAppearance(named: isDark ? .darkAqua : .aqua)
    }

    // 名稱保留 mono 以免大改呼叫點；實際字體已改為圓體（rounded）。
    static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }

    /// macOS 26／27 介面字：SF Pro 系統字，圓體只留給品牌字樣與小徽章。
    static func ui(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    /// 小尺寸重畫波形與 U 形收音弧，讓 1x 選單列也能辨認。
    static func menuBarImage() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            accentNSColor.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4.5, yRadius: 4.5).fill()
            NSColor.white.setStroke()
            let strokes = NSBezierPath()
            strokes.lineWidth = 1.65
            strokes.lineCapStyle = .round
            for (x, h) in [(6.0, 3.0), (9.0, 8.0), (12.0, 5.0)] {
                strokes.move(to: NSPoint(x: x, y: 10 - h / 2))
                strokes.line(to: NSPoint(x: x, y: 10 + h / 2))
            }
            strokes.move(to: NSPoint(x: 3, y: 9))
            strokes.appendArc(withCenter: NSPoint(x: 9, y: 9), radius: 6, startAngle: 180, endAngle: 360)
            strokes.stroke()
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = displayName
        return image
    }
}

/// 錄音脈衝光暈（2026-08-23 視覺升級）：套在錄音中要「呼吸」的元素上。
struct PulseGlow: ViewModifier {
    var isActive: Bool
    var color: Color
    @State private var pulsing = false

    func body(content: Content) -> some View {
        content
            .shadow(color: isActive ? color.opacity(0.55) : color.opacity(0.18),
                    radius: isActive ? (pulsing ? 22 : 12) : 6)
            .onAppear { pulsing = true }
            .animation(isActive ? .easeInOut(duration: 1.1).repeatForever(autoreverses: true) : .default,
                       value: pulsing)
    }
}

extension View {
    func pulseGlow(active: Bool, color: Color = AppBrand.accent) -> some View {
        modifier(PulseGlow(isActive: active, color: color))
    }
}
