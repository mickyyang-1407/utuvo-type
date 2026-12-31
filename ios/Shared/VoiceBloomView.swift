import UIKit

/// 錄音鍵和教學共用同一朵花。花瓣只建一次，講話時只調整圖層位置與亮度。
final class VoiceBloomView: UIView {
    private let halo = CAGradientLayer()
    private let inner = (0..<5).map { _ in CAGradientLayer() }
    private let outer = (0..<5).map { _ in CAGradientLayer() }
    private let centerLight = CAGradientLayer()
    private var energy: CGFloat = 0
    private var reducedMotion = false
    var isEditingSelection = false {
        didSet { if oldValue != isEditingSelection { updatePalette() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        halo.type = .radial
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(halo)

        // 花瓣根部是旋轉軸。外層用圓弧收尾，內層的花尖留一個櫻花缺口。
        for petal in outer { install(petal, back: true) }
        for petal in inner { install(petal, back: false) }
        updatePalette()
        centerLight.bounds = CGRect(x: 0, y: 0, width: 7, height: 7)
        centerLight.cornerRadius = 3.5
        centerLight.type = .radial
        centerLight.startPoint = CGPoint(x: 0.5, y: 0.5)
        centerLight.endPoint = CGPoint(x: 1, y: 1)
        centerLight.colors = [UIColor.white.cgColor, UIColor(red: 0.8, green: 0.97, blue: 1, alpha: 1).cgColor,
                              UIColor(red: 0.34, green: 0.8, blue: 1, alpha: 1).cgColor]
        centerLight.locations = [0, 0.6, 1]
        centerLight.shadowColor = UIColor.cyan.cgColor
        centerLight.shadowOffset = .zero
        centerLight.shadowRadius = 3
        centerLight.shadowOpacity = 0.75
        layer.addSublayer(centerLight)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func install(_ petal: CAGradientLayer, back: Bool) {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 10, y: 22))
        if back {
            path.addCurve(to: CGPoint(x: 10, y: 0), controlPoint1: CGPoint(x: 0, y: 14), controlPoint2: CGPoint(x: 3, y: 0))
            path.addCurve(to: CGPoint(x: 10, y: 22), controlPoint1: CGPoint(x: 17, y: 0), controlPoint2: CGPoint(x: 20, y: 14))
        } else {
            path.addCurve(to: CGPoint(x: 7.5, y: 0.6), controlPoint1: CGPoint(x: 1, y: 16), controlPoint2: CGPoint(x: -3, y: 2))
            path.addQuadCurve(to: CGPoint(x: 10, y: 3.5), controlPoint: CGPoint(x: 8.7, y: 0.5))
            path.addQuadCurve(to: CGPoint(x: 12.5, y: 0.6), controlPoint: CGPoint(x: 11.3, y: 0.5))
            path.addCurve(to: CGPoint(x: 10, y: 22), controlPoint1: CGPoint(x: 23, y: 2), controlPoint2: CGPoint(x: 19, y: 16))
        }
        path.close()
        petal.bounds = CGRect(x: 0, y: 0, width: 20, height: 22)
        petal.anchorPoint = CGPoint(x: 0.5, y: 1)
        let mask = CAShapeLayer()
        mask.frame = petal.bounds
        mask.path = path.cgPath
        petal.mask = mask
        petal.startPoint = CGPoint(x: 0.14, y: 0)
        petal.endPoint = CGPoint(x: 0.74, y: 1)
        petal.locations = [0, 0.3, 0.75, 1]
        layer.addSublayer(petal)
    }

    private func updatePalette() {
        // 藍色只在花瓣和光暈上。選取文字改寫時維持原本的薰衣草色提示。
        let hue: CGFloat = isEditingSelection ? 0.72 : 0.625
        func color(_ offset: CGFloat, _ saturation: CGFloat, _ brightness: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
            UIColor(hue: hue + offset, saturation: saturation, brightness: brightness, alpha: alpha).cgColor
        }
        let front = [color(-0.068, 0.64, 1), color(-0.01, 0.89, 1),
                     color(0.016, 0.98, 0.82), color(-0.045, 0.77, 1)]
        let back = [color(-0.1, 0.26, 1), color(-0.07, 0.74, 1),
                    color(-0.01, 0.95, 1), color(0, 0.98, 0.85)]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for petal in inner { petal.colors = front }
        for petal in outer { petal.colors = back }
        halo.colors = [color(-0.1, 0.4, 1), color(-0.065, 0.75, 1, 0.72), color(0, 0.9, 1, 0)]
        halo.locations = [0, 0.52, 1]
        CATransaction.commit()
    }

    func display(energy: Float, reduceMotion: Bool) {
        let level = CGFloat(min(1, max(0, energy)))
        guard self.energy != level || reducedMotion != reduceMotion else { return }
        self.energy = level
        reducedMotion = reduceMotion
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let origin = CGPoint(x: bounds.midX, y: bounds.midY + 1)
        let scale = min(bounds.width, bounds.height) / 56
        let bloom = reducedMotion ? 0 : energy
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        halo.bounds = CGRect(x: 0, y: 0, width: 72 * scale, height: 72 * scale)
        halo.position = origin
        halo.opacity = Float(energy * (reducedMotion ? 0.55 : 1))
        for i in inner.indices {
            let angle = CGFloat(i) * 2 * .pi / 5
            let front = inner[i]
            let back = outer[i]
            front.position = origin
            back.position = origin
            let open = min(1, max(0, (bloom - CGFloat(i) * 0.035) * 1.25))
            // 音節起來時，外瓣從兩片內瓣之間向外長出來。
            let rise = scale * (0.54 + 0.50 * open)
            back.setAffineTransform(CGAffineTransform(rotationAngle: angle + .pi / 5)
                .scaledBy(x: scale * (0.50 + 0.35 * open), y: rise))
            back.opacity = Float(min(1, open * 2))
            front.setAffineTransform(CGAffineTransform(rotationAngle: angle + 0.13 * bloom)
                .scaledBy(x: scale * (0.85 + 0.12 * bloom), y: scale * (0.94 + 0.10 * bloom)))
        }
        centerLight.position = origin
        centerLight.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
    }
}
