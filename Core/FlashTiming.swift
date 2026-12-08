import Foundation

struct FlashTiming {
    struct Sample: Codable {
        let exposure: Double
        let captureDelay: Double
    }

    struct Plan {
        let dispatchAfter: Double
        let latestDispatch: Double
    }

    private(set) var samples: [Sample] = []

    init(restoring data: Data? = nil) {
        if let data, let entries = try? JSONDecoder().decode([Sample].self, from: data) {
            samples = Array(entries.filter { Self.isValid($0.exposure, $0.captureDelay) }.suffix(15))
        }
    }

    mutating func record(exposure: Double, captureDelay: Double) -> Bool {
        guard Self.isValid(exposure, captureDelay) else { return false }
        samples.append(Sample(exposure: exposure, captureDelay: captureDelay))
        if samples.count > 15 { samples.removeFirst() }
        return true
    }

    func serialized() -> Data? { try? JSONEncoder().encode(samples) }

    func estimate(exposure: Double) -> Double? {
        guard exposure.isFinite, exposure > 0 else { return nil }
        func ratio(_ sample: Sample) -> Double {
            max(sample.exposure, exposure) / min(sample.exposure, exposure)
        }
        let candidates = samples.reversed().filter { ratio($0) <= 4 }
        let close = candidates.filter { ratio($0) <= 2 }
        let nearest = (close.isEmpty ? candidates : close).sorted { ratio($0) < ratio($1) }.prefix(7)
        let delays = nearest.map(\.captureDelay).sorted()
        return delays.isEmpty ? nil : delays[delays.count / 2]
    }

    func plan(exposure: Double, radioMilliseconds: Double, trimMilliseconds: Double) -> Plan? {
        guard let delay = estimate(exposure: exposure), (0...120).contains(radioMilliseconds),
              (-100...100).contains(trimMilliseconds) else { return nil }
        // The photo timestamp does not expose the first sensor row or rolling-shutter skew.
        // This is a starting point for optical calibration, not an exact flash-sync window.
        let radio = radioMilliseconds / 1_000
        let target = delay + exposure * 0.60 + trimMilliseconds / 1_000 - radio
        let latest = delay + exposure - 0.002 - radio
        guard target >= 0, target <= latest, target <= 1 else { return nil }
        return Plan(dispatchAfter: target, latestDispatch: latest)
    }

    private static func isValid(_ exposure: Double, _ captureDelay: Double) -> Bool {
        exposure.isFinite && exposure > 0 && exposure <= 2 &&
            captureDelay.isFinite && (0...0.8).contains(captureDelay)
    }
}
