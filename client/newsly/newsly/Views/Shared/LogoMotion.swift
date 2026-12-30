import Foundation
import simd

/// Frame-rate-independent motion in scene units, kept separate from the renderer.
struct LogoMotion {
    /// One idle lap, front to front.
    static let idleLapSeconds: Float = 20
    /// How much the idle turn slows at the front and speeds up at the back. At 0.5 Buddy faces
    /// the reader for about two thirds of each lap.
    private static let frontEasing: Float = 0.5
    /// Speed that makes `idleTurnRate` add up to one lap in `idleLapSeconds`.
    private static let idleBaseRate = 2 * Float.pi / (idleLapSeconds * (1 - frontEasing * frontEasing).squareRoot())
    /// After a release the idle turn eases back in, so it never starts at full speed from still.
    static let idleEaseInSeconds: Float = 0.6

    var angle = SIMD2<Float>(-0.16, -0.65)
    var angularVelocity = SIMD2<Float>.zero
    var offset = SIMD2<Float>.zero
    var velocity = SIMD2<Float>.zero
    private(set) var elapsed: Float = 0
    var isDragging = false
    private var dragOrigin = SIMD2<Float>.zero
    /// 0 while held, rising to 1 over `idleEaseInSeconds` after a release.
    private var idleEaseIn: Float = 1

    mutating func beginDrag() {
        dragOrigin = offset
        isDragging = true
        idleEaseIn = 0
        angularVelocity = .zero
        velocity = .zero
    }

    mutating func drag(delta: SIMD2<Float>, translation: SIMD2<Float>) {
        isDragging = true
        idleEaseIn = 0
        angularVelocity = .zero
        angle += SIMD2(delta.y, delta.x) * 0.009
        offset = simd_clamp(
            dragOrigin + SIMD2(tanh(translation.x / 180), -tanh(translation.y / 180)) * 0.22,
            SIMD2(repeating: -0.22), SIMD2(repeating: 0.22)
        )
        velocity = .zero
    }

    mutating func release(pointsPerSecond: SIMD2<Float>) {
        isDragging = false
        angularVelocity = simd_clamp(
            SIMD2(pointsPerSecond.y, pointsPerSecond.x) * 0.005,
            SIMD2(repeating: -7), SIMD2(repeating: 7)
        )
    }

    mutating func step(_ interval: Float) {
        // Cap resume/slow-frame gaps; substeps keep the spring stable at low frame rates.
        let duration = min(max(interval, 0), 1 / 15)
        let steps = max(1, Int(ceil(duration / (1 / 120))))
        let dt = duration / Float(steps)
        for _ in 0..<steps {
            elapsed += dt
            guard !isDragging else { continue }
            velocity += (-offset * 45 - velocity * 11) * dt
            offset += velocity * dt
            angle += angularVelocity * dt
            angularVelocity *= exp(-1.65 * dt)
            // The idle turn runs under any flick momentum, so a flick hands over without a jump.
            idleEaseIn = min(1, idleEaseIn + dt / Self.idleEaseInSeconds)
            let easing = idleEaseIn * idleEaseIn * (3 - 2 * idleEaseIn)
            angle.y = atan2(sin(angle.y), cos(angle.y))
            angle.y += Self.idleTurnRate(at: angle.y) * easing * dt
            // Let fast flicks complete a tumble before the tilt settles again.
            if simd_length(angularVelocity) < 0.45 {
                angle.x = atan2(sin(angle.x), cos(angle.x))
                angle.x += (-0.08 - angle.x) * (1 - exp(-1.8 * dt))
            }
        }
    }

    /// Radians per second of the idle turn at a yaw, slowest when Buddy faces the reader (yaw 0).
    static func idleTurnRate(at yaw: Float) -> Float {
        idleBaseRate * (1 - frontEasing * cos(yaw))
    }
}
