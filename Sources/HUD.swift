// Heads-up display, at the top of the screen in the player's line of sight:
// a glassy neon panel ("STAGE 2 | 25 x1 | 120 SCORE") with a stage progress bar, a glow round
// the screen edges, and a big ghosted ball count that appears near the aim point when running low.

import UIKit

enum BallAlert: Int {
    case none, low, critical
    init(balls: Int) { self = balls <= 3 ? .critical : (balls <= 8 ? .low : .none) }
    /// Pulses per second. Kept under 3 Hz so the flashing is safe for photosensitive players.
    var rate: Float { self == .critical ? 2.0 : 1.1 }
}

final class ScorePanel: UIView {
    private let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialDark))
    private let blurMask = CAShapeLayer()
    private let tint = CAShapeLayer()
    private let outline = CAShapeLayer()
    private let track = CAShapeLayer()
    private let progressLine = CAShapeLayer()
    private let leftWing = CAGradientLayer()
    private let rightWing = CAGradientLayer()
    private let countLabel = UILabel()
    private let multLabel = UILabel()
    private let warnLabel = UILabel()
    private let stageCaption = UILabel(), stageLabel = UILabel()
    private let scoreCaption = UILabel(), scoreLabel = UILabel()

    static let cyan = UIColor(red: 0.4, green: 0.92, blue: 1, alpha: 1)
    static let danger = UIColor(red: 1, green: 0.16, blue: 0.2, alpha: 1)

    private var accent = ScorePanel.cyan
    private var alert = BallAlert.none
    private var damaged = false
    private var balls = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear

        blur.layer.mask = blurMask
        addSubview(blur)
        layer.addSublayer(tint)

        for l in [outline, track, progressLine] {
            l.fillColor = nil
            l.lineJoin = .round
            l.lineCap = .round
            layer.addSublayer(l)
        }
        for l in [outline, progressLine] { l.shadowOffset = .zero; l.shadowOpacity = 1 }
        outline.lineWidth = 1.5
        outline.shadowRadius = 5
        track.lineWidth = 3
        track.strokeColor = UIColor(white: 1, alpha: 0.18).cgColor
        progressLine.lineWidth = 3
        progressLine.shadowRadius = 8
        progressLine.strokeEnd = 0

        for wing in [leftWing, rightWing] {
            wing.startPoint = CGPoint(x: 0, y: 0.5)
            wing.endPoint = CGPoint(x: 1, y: 0.5)
            layer.addSublayer(wing)
        }

        countLabel.font = .monospacedDigitSystemFont(ofSize: 42, weight: .semibold)
        multLabel.font = .systemFont(ofSize: 20, weight: .medium)
        stageCaption.text = "STAGE"
        scoreCaption.text = "SCORE"
        warnLabel.font = .systemFont(ofSize: 14, weight: .heavy)
        warnLabel.textAlignment = .center
        for l in [stageCaption, scoreCaption] { l.font = .systemFont(ofSize: 11, weight: .semibold) }
        for l in [stageLabel, scoreLabel] { l.font = .monospacedDigitSystemFont(ofSize: 22, weight: .semibold) }
        for l in [countLabel, multLabel, stageLabel, scoreLabel, stageCaption, scoreCaption, warnLabel] {
            l.textColor = .white
            l.layer.shadowRadius = 6
            l.layer.shadowOpacity = 0.9
            l.layer.shadowOffset = .zero
            addSubview(l)
        }
        applyColors(pulse: 0)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h: CGFloat = 84
        let top: CGFloat = 4, mid = h - 28, bottom = h - 6
        let tab = UIBezierPath()
        tab.move(to: CGPoint(x: w * 0.23, y: mid))
        tab.addLine(to: CGPoint(x: w * 0.31, y: top))
        tab.addLine(to: CGPoint(x: w * 0.69, y: top))
        tab.addLine(to: CGPoint(x: w * 0.77, y: mid))
        tab.addLine(to: CGPoint(x: w * 0.70, y: bottom))
        tab.addLine(to: CGPoint(x: w * 0.30, y: bottom))
        tab.close()

        blur.frame = CGRect(x: 0, y: 0, width: w, height: h)
        blurMask.path = tab.cgPath
        tint.path = tab.cgPath
        outline.path = tab.cgPath

        let line = UIBezierPath()
        line.move(to: CGPoint(x: w * 0.35, y: bottom - 8))
        line.addLine(to: CGPoint(x: w * 0.65, y: bottom - 8))
        track.path = line.cgPath
        progressLine.path = line.cgPath

        leftWing.frame = CGRect(x: 0, y: mid - 0.75, width: w * 0.23, height: 1.5)
        rightWing.frame = CGRect(x: w * 0.77, y: mid - 0.75, width: w * 0.23, height: 1.5)

        let gap: CGFloat = 8
        let cs = countLabel.intrinsicContentSize, ms = multLabel.intrinsicContentSize
        countLabel.bounds.size = cs
        multLabel.bounds.size = ms
        let left = w / 2 - (cs.width + gap + ms.width) / 2, cy = (top + bottom - 10) / 2
        countLabel.center = CGPoint(x: left + cs.width / 2, y: cy)
        multLabel.center = CGPoint(x: left + cs.width + gap + ms.width / 2, y: cy + 7)

        for (caption, value, x) in [(stageCaption, stageLabel, w * 0.115), (scoreCaption, scoreLabel, w * 0.885)] {
            caption.bounds.size = caption.intrinsicContentSize
            value.bounds.size = value.intrinsicContentSize
            value.center = CGPoint(x: x, y: mid - 16)
            caption.center = CGPoint(x: x, y: mid - 36)
        }
        warnLabel.frame = CGRect(x: 0, y: h + 2, width: w, height: 20)
    }

    func update(balls: Int, multiplier: Int, score: Int, stage: Int) {
        let gained = balls > self.balls
        self.balls = balls
        countLabel.text = "\(balls)"
        multLabel.text = "x\(multiplier)"
        scoreLabel.text = "\(score)"
        stageLabel.text = "\(stage)"
        setNeedsLayout()
        if gained { bump(countLabel) }
    }

    /// Called every frame, but the line and its glow are only redrawn when the change is visible.
    func setProgress(_ p: Float) {
        guard abs(CGFloat(p) - progressLine.strokeEnd) > 0.004 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        progressLine.strokeEnd = CGFloat(p)
        CATransaction.commit()
    }

    func setAccent(_ color: UIColor) {
        accent = color
        applyColors(pulse: 0)
    }

    /// `pulse` runs 0…1…0; called every frame while the alert is active.
    func setAlert(_ alert: BallAlert, pulse: Float) {
        if alert == .none && self.alert == .none { return }
        self.alert = alert
        applyColors(pulse: CGFloat(pulse))
    }

    private func applyColors(pulse: CGFloat) {
        let red = alert != .none || damaged
        let c = red ? Self.danger : accent
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.fillColor = red
            ? UIColor(red: 0.75, green: 0, blue: 0.05, alpha: 0.35 + 0.5 * pulse).cgColor
            : UIColor(red: 0.02, green: 0.06, blue: 0.12, alpha: 0.5).cgColor
        for l in [outline, progressLine] {
            l.strokeColor = c.cgColor
            l.shadowColor = c.cgColor
        }
        outline.lineWidth = red ? 2 + 2 * pulse : 1.5
        outline.shadowRadius = 5 + 10 * pulse
        leftWing.colors = [c.withAlphaComponent(0).cgColor, c.cgColor]
        rightWing.colors = [c.cgColor, c.withAlphaComponent(0).cgColor]
        for l in [countLabel, multLabel, stageLabel, scoreLabel, stageCaption, scoreCaption, warnLabel] {
            l.layer.shadowColor = c.cgColor
        }
        stageCaption.textColor = red ? .white : accent
        scoreCaption.textColor = red ? .white : accent
        warnLabel.text = alert == .critical ? "ALMOST OUT OF BALLS" : (alert == .low ? "LOW ON BALLS" : nil)
        warnLabel.alpha = 0.55 + 0.45 * pulse
        CATransaction.commit()
    }

    func pulseMultiplier() { bump(multLabel, scale: 1.6) }

    func damage() {
        damaged = true
        applyColors(pulse: 1)
        bump(countLabel, scale: 1.4)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            self.damaged = false
            self.applyColors(pulse: 0)
        }
    }

    private func bump(_ label: UILabel, scale: CGFloat = 1.25) {
        UIView.animate(withDuration: 0.08, animations: {
            label.transform = CGAffineTransform(scaleX: scale, y: scale)
        }, completion: { _ in
            UIView.animate(withDuration: 0.25) { label.transform = .identity }
        })
    }
}

/// Coloured glow creeping in from all four screen edges, with an optional solid border.
final class EdgeGlow: UIView {
    private let sides = (0..<4).map { _ in CAGradientLayer() }
    private let border = CAShapeLayer()
    var depth: CGFloat = 120 { didSet { setNeedsLayout() } }

    init(borderWidth: CGFloat) {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        let points: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 0.5, y: 0), CGPoint(x: 0.5, y: 1)), (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)),
            (CGPoint(x: 0, y: 0.5), CGPoint(x: 1, y: 0.5)), (CGPoint(x: 1, y: 0.5), CGPoint(x: 0, y: 0.5)),
        ]
        for (l, p) in zip(sides, points) {
            l.startPoint = p.0
            l.endPoint = p.1
            layer.addSublayer(l)
        }
        border.fillColor = nil
        border.lineWidth = borderWidth
        border.isHidden = borderWidth == 0
        layer.addSublayer(border)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setColor(_ c: UIColor, strength: CGFloat, duration: CFTimeInterval = 0) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(duration)
        if duration == 0 { CATransaction.setDisableActions(true) }
        for l in sides { l.colors = [c.withAlphaComponent(strength).cgColor, c.withAlphaComponent(0).cgColor] }
        border.strokeColor = c.cgColor
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        sides[0].frame = CGRect(x: 0, y: 0, width: w, height: depth)
        sides[1].frame = CGRect(x: 0, y: h - depth, width: w, height: depth)
        sides[2].frame = CGRect(x: 0, y: 0, width: depth, height: h)
        sides[3].frame = CGRect(x: w - depth, y: 0, width: depth, height: h)
        // Rounded to sit inside the iPhone's own screen corners.
        border.path = UIBezierPath(roundedRect: bounds.insetBy(dx: border.lineWidth / 2, dy: border.lineWidth / 2),
                                   cornerRadius: 46).cgPath
    }
}

/// Full-screen end of run: the room goes dark, GAME OVER slams in, then the result and restart prompt.
final class GameOverView: UIView {
    private let shade = UIView()
    private let title = UILabel(), score = UILabel(), scoreCaption = UILabel(), detail = UILabel(), prompt = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        shade.backgroundColor = UIColor(red: 0.07, green: 0, blue: 0.02, alpha: 0.82)
        shade.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(shade)
        title.text = "GAME\nOVER"
        title.numberOfLines = 2
        title.font = .systemFont(ofSize: 92, weight: .black)
        title.textColor = ScorePanel.danger
        scoreCaption.text = "FINAL SCORE"
        scoreCaption.font = .systemFont(ofSize: 15, weight: .bold)
        scoreCaption.textColor = UIColor(white: 1, alpha: 0.7)
        score.font = .monospacedDigitSystemFont(ofSize: 72, weight: .bold)
        score.textColor = .white
        detail.font = .systemFont(ofSize: 18, weight: .semibold)
        prompt.text = "Tap to play again"
        prompt.font = .systemFont(ofSize: 22, weight: .bold)
        prompt.textColor = .white
        for l in [title, scoreCaption, score, detail, prompt] {
            l.textAlignment = .center
            l.layer.shadowOffset = .zero
            l.layer.shadowOpacity = 0.9
            l.layer.shadowRadius = 16
            l.layer.shadowColor = (l === title ? ScorePanel.danger : .black).cgColor
            addSubview(l)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        shade.frame = bounds
        let w = bounds.width, y = bounds.midY
        for (l, top, h) in [(title, y - 235, 220), (scoreCaption, y + 20, 22), (score, y + 40, 84),
                            (detail, y + 128, 26), (prompt, y + 200, 30)] as [(UILabel, CGFloat, CGFloat)] {
            l.bounds = CGRect(x: 0, y: 0, width: w, height: h)
            l.center = CGPoint(x: w / 2, y: top + h / 2)
        }
    }

    func show(score value: Int, stage: Int, stageName: String, color: UIColor, promptDelay: TimeInterval) {
        score.text = "\(value)"
        detail.text = "Stage \(stage) · \(stageName)"
        detail.textColor = color
        isHidden = false
        setNeedsLayout()
        layoutIfNeeded()
        shade.alpha = 0
        title.alpha = 0
        title.transform = CGAffineTransform(scaleX: 2.4, y: 2.4)
        for l in [scoreCaption, score, detail, prompt] { l.alpha = 0 }
        UIView.animate(withDuration: 0.3) { self.shade.alpha = 1 }
        UIView.animate(withDuration: 0.45, delay: 0.1, usingSpringWithDamping: 0.6, initialSpringVelocity: 0) {
            self.title.alpha = 1
            self.title.transform = .identity
        }
        UIView.animate(withDuration: 0.4, delay: 0.8) { [scoreCaption, score, detail] in
            for l in [scoreCaption, score, detail] { l.alpha = 1 }
        }
        UIView.animate(withDuration: 0.4, delay: promptDelay) { self.prompt.alpha = 1 }
    }

    func hide() { isHidden = true }
}

/// Pause menu: the game stays visible, dimmed, behind three buttons.
final class PauseView: UIView {
    private let title = UILabel(), detail = UILabel()
    private let resume = UIButton(type: .system), restart = UIButton(type: .system), stats = UIButton(type: .system)
    var onResume: (() -> Void)?
    var onRestart: (() -> Void)?
    var onStats: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        backgroundColor = UIColor(red: 0.01, green: 0.03, blue: 0.07, alpha: 0.72)
        title.text = "PAUSED"
        title.font = .systemFont(ofSize: 52, weight: .black)
        title.textColor = .white
        detail.font = .systemFont(ofSize: 18, weight: .semibold)
        for l in [title, detail] { l.textAlignment = .center; addSubview(l) }
        for (b, text, action) in [(resume, "Resume", #selector(tapResume)), (restart, "Restart", #selector(tapRestart)),
                                  (stats, "", #selector(tapStats))] {
            b.setTitle(text, for: .normal)
            b.titleLabel?.font = .systemFont(ofSize: 22, weight: .bold)
            b.layer.cornerRadius = 14
            b.addTarget(self, action: action, for: .touchUpInside)
            addSubview(b)
        }
        stats.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        stats.setTitleColor(UIColor(white: 1, alpha: 0.75), for: .normal)
        restart.setTitleColor(.white, for: .normal)
        restart.layer.borderWidth = 1.5
        resume.setTitleColor(UIColor(red: 0.02, green: 0.06, blue: 0.12, alpha: 1), for: .normal)
        setStats(on: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func tapResume() { onResume?() }
    @objc private func tapRestart() { onRestart?() }
    @objc private func tapStats() { onStats?() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, y = bounds.midY, bw = min(260, w - 80)
        title.frame = CGRect(x: 0, y: y - 170, width: w, height: 60)
        detail.frame = CGRect(x: 0, y: y - 108, width: w, height: 26)
        resume.frame = CGRect(x: (w - bw) / 2, y: y - 50, width: bw, height: 58)
        restart.frame = CGRect(x: (w - bw) / 2, y: y + 24, width: bw, height: 58)
        stats.frame = CGRect(x: (w - bw) / 2, y: y + 100, width: bw, height: 44)
    }

    func setStats(on: Bool) { stats.setTitle(on ? "Hide performance stats" : "Show performance stats", for: .normal) }

    func show(stage: Int, stageName: String, color: UIColor) {
        detail.text = "Stage \(stage) · \(stageName)"
        detail.textColor = color
        resume.backgroundColor = color
        restart.layer.borderColor = color.cgColor
        isHidden = false
    }

    func hide() { isHidden = true }
}
