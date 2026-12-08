import QuartzCore
import UIKit

/// The spring every move in the message list follows, so rows, the keyboard and a bubble's own content travel
/// together: Telegram's list spring on iOS 26 (mass 1, stiffness 555.027, damping 47.118), which is critically
/// damped, so a displacement has a closed form and a move that is interrupted carries on at the speed it had.
enum ChatListSpring {
    static let stiffness: Double = 555.027
    static let damping: Double = 47.118
    static let omega: Double = stiffness.squareRoot()
    /// By when a displacement has decayed to nothing visible (under a ten-thousandth of where it started).
    static let duration: Double = 0.5

    /// Animates views' own properties on the same spring, such as a bubble growing as its row does.
    static func animator() -> UIViewPropertyAnimator {
        let timing = UISpringTimingParameters(mass: 1, stiffness: stiffness, damping: damping, initialVelocity: .zero)
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.isUserInteractionEnabled = true
        return animator
    }
}

/// A row's distance from where it belongs, decaying to zero: the list writes a row's settled position at once and
/// shows it on its way there.
struct ChatListTrack {
    /// Points from the settled position when the track started, and points per second then.
    var displacement: Double
    var velocity: Double
    var start: CFTimeInterval

    private var coefficient: Double {
        velocity + ChatListSpring.omega * displacement
    }

    func value(at time: CFTimeInterval) -> Double {
        let elapsed = max(0, time - start)
        guard elapsed < ChatListSpring.duration else { return 0 }
        return (displacement + coefficient * elapsed) * exp(-ChatListSpring.omega * elapsed)
    }

    func velocity(at time: CFTimeInterval) -> Double {
        let elapsed = max(0, time - start)
        guard elapsed < ChatListSpring.duration else { return 0 }
        return (coefficient - ChatListSpring.omega * (displacement + coefficient * elapsed)) * exp(-ChatListSpring.omega * elapsed)
    }

    func isFinished(at time: CFTimeInterval) -> Bool {
        time - start >= ChatListSpring.duration
    }

    /// The rest of the track as an additive animation of a layer's vertical position, sampled from the same
    /// function the list reads, so what is drawn and what the list believes never differ.
    func animation(from time: CFTimeInterval) -> CAKeyframeAnimation? {
        let remaining = ChatListSpring.duration - (time - start)
        guard remaining > 0.001 else { return nil }
        let steps = max(2, Int((remaining * 120).rounded(.up)))
        var values = (0 ..< steps).map { step in
            value(at: time + remaining * Double(step) / Double(steps))
        }
        values.append(0)
        let animation = CAKeyframeAnimation(keyPath: "position.y")
        animation.isAdditive = true
        animation.values = values
        animation.calculationMode = .linear
        animation.duration = remaining
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        return animation
    }
}
