import Foundation
import SquatCore
import Testing
@testable import SquatPipeline

/// Self-test of the generator: tracking/selection tests are only meaningful if the scenes are what they claim.
@Suite("SyntheticCrowd self-test")
struct SyntheticCrowdSelfTests {
    private func crowd(order: SyntheticCrowd.Order = .natural, aspect: Double = 16.0 / 9.0, noise: Double = 0) -> SyntheticCrowd {
        SyntheticCrowd(
            people: [.bystander(), .squatter(), .bendingBystander(cx: 0.35), .walker(cx: 0.2)],
            frameCount: 330, aspect: aspect, order: order, noiseSigma: noise, seed: 42)
    }

    @Test func sameSeedGivesIdenticalOutput() {
        #expect(crowd(noise: 0.003).frames == crowd(noise: 0.003).frames)
        var other = crowd(noise: 0.003)
        other.seed = 43
        #expect(other.frames != crowd(noise: 0.003).frames)
    }

    @Test func orderKnobOnlyPermutesTheCandidates() {
        let natural = crowd(noise: 0.003)
        for order in [SyntheticCrowd.Order.reversed, .shuffled(seed: 1), .shuffled(seed: 2)] {
            let c = crowd(order: order, noise: 0.003)
            var anyDifferent = false
            for f in 0..<natural.frameCount {
                let a = natural.candidates(frame: f), b = c.candidates(frame: f)
                #expect(a.count == b.count)
                if a != b { anyDifferent = true }
                for det in a { #expect(b.contains(det)) }  // same multiset (all distinct people)
            }
            #expect(anyDifferent, "\(order) must reorder at least one frame")
        }
        #expect(crowd(order: .shuffled(seed: 1)).frames != crowd(order: .shuffled(seed: 2)).frames)
        #expect(crowd(order: .shuffled(seed: 5)).frames == crowd(order: .shuffled(seed: 5)).frames)
    }

    @Test func truthIsIndependentOfOrderAndMatchesCandidates() {
        let c = crowd(order: .shuffled(seed: 9), noise: 0.002)
        for f in stride(from: 0, to: 330, by: 17) {
            for det in c.candidates(frame: f) {
                #expect(c.personIndex(matching: det.joints, frame: f) != nil)
            }
        }
        #expect(crowd(noise: 0.002).truth(person: 1, frame: 40) == c.truth(person: 1, frame: 40))
    }

    @Test func bystanderIsStatic() {
        let c = SyntheticCrowd(people: [.bystander()], frameCount: 60)
        #expect(c.truth(person: 0, frame: 0) == c.truth(person: 0, frame: 59))
    }

    @Test func squatterSeparationGoesDownAndUpAboutOnePointFourThighs() throws {
        let c = SyntheticCrowd(people: [.squatter(hipKneeConfidence: nil)], frameCount: 330)
        let seps = (0..<330).compactMap { c.separation(person: 0, frame: $0) }
        try #require(seps.count == 330)
        #expect(abs(seps[0] - 1.0) < 0.05)
        let lo = seps.min() ?? 0, hi = seps.max() ?? 0
        #expect(lo < -0.3 && hi > 0.95)
        #expect(hi - lo > 1.3)
        // down then up, three times
        var crossings = 0
        for (a, b) in zip(seps, seps.dropFirst()) where (a > 0.5) != (b > 0.5) { crossings += 1 }
        #expect(crossings == 6)
    }

    @Test func bendingBystanderKeepsSeparationNearlyConstantButMovesShoulders() throws {
        let c = SyntheticCrowd(people: [.bendingBystander()], frameCount: 330)
        let seps = (0..<330).compactMap { c.separation(person: 0, frame: $0) }
        #expect((seps.max() ?? 0) - (seps.min() ?? 0) < 0.2)
        let sh = (0..<330).compactMap { c.truth(person: 0, frame: $0)?[.leftShoulder]?.y }
        #expect((sh.max() ?? 0) - (sh.min() ?? 0) > 0.15)
    }

    @Test func walkerDriftsMonotonicallyAndCoversTheFrame() {
        let c = SyntheticCrowd(people: [.walker(cx: 0.1, speed: 0.06)], frameCount: 300)
        let xs = (0..<300).compactMap { c.truth(person: 0, frame: $0)?[.leftHip]?.x }
        #expect(zip(xs, xs.dropFirst()).allSatisfy { $1 > $0 })
        #expect(abs((xs.last ?? 0) - (xs.first ?? 0) - 0.06 * 299.0 / 30.0) < 0.01)
    }

    @Test func hipKneeConfidenceStaysInRangeOthersConstant() {
        let c = SyntheticCrowd(people: [.squatter(hipKneeConfidence: 0.2...0.8, confidence: 0.85)], frameCount: 200)
        var seen: [Double] = []
        for f in 0..<200 {
            let kp = c.truth(person: 0, frame: f) ?? [:]
            for j in [Joint.leftHip, .rightHip, .leftKnee, .rightKnee] {
                let conf = kp[j]?.confidence ?? 0.5
                #expect((0.2...0.8).contains(conf))
                seen.append(conf)
            }
            #expect(kp[.leftAnkle]?.confidence == 0.85)
        }
        #expect((seen.min() ?? 1) < 0.35 && (seen.max() ?? 0) > 0.65, "range must actually be exercised")
    }

    @Test func presenceDropoutsAndMissingJoints() {
        var p = SyntheticCrowd.Person.bystander()
        p.firstFrame = 10
        p.lastFrame = 50
        p.dropouts = [20...29]
        p.missingJoints = [.leftHip, .rightHip]
        let c = SyntheticCrowd(people: [p], frameCount: 60)
        for f in 0..<60 {
            let present = f >= 10 && f <= 50 && !(20...29).contains(f)
            #expect((c.truth(person: 0, frame: f) != nil) == present)
            #expect(c.candidates(frame: f).count == (present ? 1 : 0))
            if present {
                let kp = c.truth(person: 0, frame: f) ?? [:]
                #expect(kp[.leftHip] == nil && kp[.rightHip] == nil && kp[.leftKnee] != nil)
            }
        }
    }

    @Test func sameSceneAtTwoAspectsIsPhysicallyIdentical() throws {
        let land = SyntheticCrowd(people: [.squatter()], frameCount: 120, aspect: 16.0 / 9.0)
        let port = SyntheticCrowd(people: [.squatter()], frameCount: 120, aspect: 9.0 / 16.0)
        for f in [0, 40, 77] {
            let a = try #require(land.truth(person: 0, frame: f)), b = try #require(port.truth(person: 0, frame: f))
            #expect(abs(a[.leftHip]!.y - b[.leftHip]!.y) < 1e-12)
            let dxL = (a[.leftKnee]!.x - a[.leftHip]!.x) * land.aspect
            let dxP = (b[.leftKnee]!.x - b[.leftHip]!.x) * port.aspect
            #expect(abs(dxL - dxP) < 1e-9)
        }
    }

    @Test func noiseIsBoundedAndSeedStable() throws {
        let clean = SyntheticCrowd(people: [.bystander()], frameCount: 50)
        let noisy = SyntheticCrowd(people: [.bystander()], frameCount: 50, noiseSigma: 0.003, seed: 3)
        var maxErr = 0.0
        for f in 0..<50 {
            let a = try #require(clean.truth(person: 0, frame: f)), b = try #require(noisy.truth(person: 0, frame: f))
            for (j, k) in a { maxErr = max(maxErr, abs(k.x - b[j]!.x), abs(k.y - b[j]!.y)) }
        }
        #expect(maxErr > 0 && maxErr < 0.03)
    }

    @Test func walkoutShiftsSmoothly() throws {
        var p = SyntheticCrowd.Person.squatter(hipKneeConfidence: nil)
        p.walkout = (start: 0.5, duration: 1.0, dx: 0.05)
        let c = SyntheticCrowd(people: [p], frameCount: 90)
        let x0 = try #require(c.truth(person: 0, frame: 0)?[.leftAnkle]?.x)
        let x1 = try #require(c.truth(person: 0, frame: 89)?[.leftAnkle]?.x)
        #expect(abs(x1 - x0 - 0.05) < 1e-9)
    }

    @Test func candidateSetShape() {
        let set = crowd().candidateSet()
        #expect(set.times.count == 330 && set.candidates.count == 330)
        #expect(set.candidates.allSatisfy { $0.count == 4 })
        #expect(set.imageAspectRatio == 16.0 / 9.0)
        #expect(abs(set.times[30] - 1.0) < 1e-12)
    }
}
