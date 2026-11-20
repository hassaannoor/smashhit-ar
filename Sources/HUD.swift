// Glassy neon score panel at the bottom of the screen: "25  x1".

import UIKit

final class ScorePanel: UIView {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let blurMask = CAShapeLayer()
    private let tint = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let underline = CAShapeLayer()
    private let leftWing = CAGradientLayer()
    private let rightWing = CAGradientLayer()
    private let countLabel = UILabel()
    private let multLabel = UILabel()
    private let scoreLabel = UILabel()

    static let cyan = UIColor(red: 0.4, green: 0.92, blue: 1, alpha: 1)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        blur.layer.mask = blurMask
        addSubview(blur)

        tint.fillColor = UIColor(red: 0.02, green: 0.08, blue: 0.14, alpha: 0.45).cgColor
        layer.addSublayer(tint)

        for l in [outline, underline] {
            l.fillColor = nil
            l.strokeColor = Self.cyan.cgColor
            l.shadowColor = Self.cyan.cgColor
            l.shadowOffset = .zero
            l.shadowOpacity = 1
            l.lineJoin = .round
            l.lineCap = .round
            layer.addSublayer(l)
        }
        outline.lineWidth = 1.5
        outline.shadowRadius = 5
        underline.lineWidth = 3
        underline.shadowRadius = 8

        for (wing, flip) in [(leftWing, false), (rightWing, true)] {
            let c = Self.cyan
            wing.colors = flip ? [c.cgColor, c.withAlphaComponent(0).cgColor] : [c.withAlphaComponent(0).cgColor, c.cgColor]
            wing.startPoint = CGPoint(x: 0, y: 0.5)
            wing.endPoint = CGPoint(x: 1, y: 0.5)
            layer.addSublayer(wing)
        }

        countLabel.font = .monospacedDigitSystemFont(ofSize: 38, weight: .semibold)
        multLabel.font = .systemFont(ofSize: 19, weight: .medium)
        scoreLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        scoreLabel.textColor = Self.cyan.withAlphaComponent(0.85)
        for l in [countLabel, multLabel] {
            l.textColor = .white
            l.layer.shadowColor = Self.cyan.cgColor
            l.layer.shadowRadius = 8
            l.layer.shadowOpacity = 0.9
            l.layer.shadowOffset = .zero
        }
        [countLabel, multLabel, scoreLabel].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: CGSize { CGSize(width: 340, height: 84) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        let top: CGFloat = 8, mid = h - 26, bottom = h - 6
        let tab = UIBezierPath()
        tab.move(to: CGPoint(x: w * 0.2, y: mid))
        tab.addLine(to: CGPoint(x: w * 0.31, y: top))
        tab.addLine(to: CGPoint(x: w * 0.69, y: top))
        tab.addLine(to: CGPoint(x: w * 0.8, y: mid))
        tab.addLine(to: CGPoint(x: w * 0.71, y: bottom))
        tab.addLine(to: CGPoint(x: w * 0.29, y: bottom))
        tab.close()

        blur.frame = bounds
        blurMask.path = tab.cgPath
        tint.path = tab.cgPath
        outline.path = tab.cgPath

        let line = UIBezierPath()
        line.move(to: CGPoint(x: w * 0.4, y: bottom - 7))
        line.addLine(to: CGPoint(x: w * 0.6, y: bottom - 7))
        underline.path = line.cgPath

        leftWing.frame = CGRect(x: 0, y: mid - 0.75, width: w * 0.2, height: 1.5)
        rightWing.frame = CGRect(x: w * 0.8, y: mid - 0.75, width: w * 0.2, height: 1.5)

        countLabel.sizeToFit()
        multLabel.sizeToFit()
        let gap: CGFloat = 8
        let total = countLabel.bounds.width + gap + multLabel.bounds.width
        let cy = (top + bottom - 10) / 2
        countLabel.center = CGPoint(x: w / 2 - total / 2 + countLabel.bounds.width / 2, y: cy)
        multLabel.center = CGPoint(x: countLabel.center.x + countLabel.bounds.width / 2 + gap + multLabel.bounds.width / 2,
                                   y: cy + 6)
        scoreLabel.sizeToFit()
        scoreLabel.frame.origin = CGPoint(x: w * 0.8 - scoreLabel.bounds.width / 2 + 10, y: mid + 4)
    }

    func update(balls: Int, multiplier: Int, score: Int) {
        let old = Int(countLabel.text ?? "") ?? balls
        countLabel.text = "\(balls)"
        multLabel.text = "x\(multiplier)"
        scoreLabel.text = "SCORE \(score)"
        setNeedsLayout()
        if balls > old { pulse(countLabel, color: Self.cyan) }
    }

    func pulseMultiplier() { pulse(multLabel, color: Self.cyan, scale: 1.6) }

    func damage() {
        pulse(countLabel, color: .systemRed, scale: 1.3)
        let red = UIColor.systemRed.cgColor
        outline.strokeColor = red
        outline.shadowColor = red
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            self.outline.strokeColor = Self.cyan.cgColor
            self.outline.shadowColor = Self.cyan.cgColor
        }
    }

    private func pulse(_ label: UILabel, color: UIColor, scale: CGFloat = 1.25) {
        label.layer.shadowColor = color.cgColor
        UIView.animate(withDuration: 0.08, animations: {
            label.transform = CGAffineTransform(scaleX: scale, y: scale)
        }, completion: { _ in
            UIView.animate(withDuration: 0.25) { label.transform = .identity }
            label.layer.shadowColor = Self.cyan.cgColor
        })
    }
}
