import Foundation

@main
struct ScrollReverserDecisionTests {
    static func main() {
        // 1. Only discrete scroll wheel events should be reversed.
        precondition(
            ScrollReverserDecision.shouldReverse(isContinuous: false),
            "Discrete wheel events (mouse) must be reversed"
        )
        precondition(
            !ScrollReverserDecision.shouldReverse(isContinuous: true),
            "Continuous events (trackpad / Magic Mouse / smooth scrolling) must pass through"
        )

        // 2. Reversing negates all six delta fields and preserves zeros.
        let input = ScrollWheelDeltas(
            axis1: 3, axis2: -2,
            pointAxis1: 30, pointAxis2: -20,
            fixedAxis1: 3.5, fixedAxis2: -2.5
        )
        let output = ScrollReverserDecision.reversed(input)
        precondition(output == ScrollWheelDeltas(
            axis1: -3, axis2: 2,
            pointAxis1: -30, pointAxis2: 20,
            fixedAxis1: -3.5, fixedAxis2: 2.5
        ))

        let zero = ScrollWheelDeltas(
            axis1: 0, axis2: 0,
            pointAxis1: 0, pointAxis2: 0,
            fixedAxis1: 0, fixedAxis2: 0
        )
        precondition(ScrollReverserDecision.reversed(zero) == zero, "Zero must remain zero")

        // 3. Int64.min must not overflow.
        let boundary = ScrollWheelDeltas(
            axis1: .min, axis2: .max,
            pointAxis1: .min, pointAxis2: 1,
            fixedAxis1: 0, fixedAxis2: 0
        )
        let reversedBoundary = ScrollReverserDecision.reversed(boundary)
        precondition(reversedBoundary.axis1 == .max)
        precondition(reversedBoundary.axis2 == -Int64.max)
        precondition(reversedBoundary.pointAxis1 == .max)
        precondition(reversedBoundary.pointAxis2 == -1)

        // 4. Circuit-breaker policy allows 3 reenables within 60 seconds, then fuses on the 4th.
        var policy = ScrollEventTapRecoveryPolicy()
        precondition(policy.recordDisable(at: 10))
        precondition(policy.recordDisable(at: 20))
        precondition(policy.recordDisable(at: 30))
        precondition(!policy.recordDisable(at: 40), "4th disable within 60s must fuse")
        precondition(policy.isFused)
        precondition(!policy.recordDisable(at: 200), "Fused policy must stay fused")

        // 5. Old disable timestamps outside the 60-second window expire.
        var expiringPolicy = ScrollEventTapRecoveryPolicy()
        precondition(expiringPolicy.recordDisable(at: 0))
        precondition(expiringPolicy.recordDisable(at: 10))
        precondition(expiringPolicy.recordDisable(at: 20))
        precondition(expiringPolicy.recordDisable(at: 61), "Event at t=0 should have expired at t=61")
        precondition(!expiringPolicy.isFused)

        print("PASS: discrete-only filtering; 6-field delta negation; zero preservation; Int64.min overflow guard; circuit-breaker recovery policy")
    }
}
