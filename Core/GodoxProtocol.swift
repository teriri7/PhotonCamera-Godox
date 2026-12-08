import Foundation

enum GodoxProtocol {
    private static let epoch: Int64 = 1_483_228_800_000
    private static let offsets = [12, 31, 24, 6, 17, 5, 18, 29, 35, 3]

    static func milliseconds() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }

    static func validPIN(_ pin: String) -> Bool {
        pin.utf8.count == 6 && pin.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func challenge(pin: String, now: Int64, nonce: Int) -> Data? {
        guard validPIN(pin), (1...98).contains(nonce) else { return nil }
        let token = 1_000_000 - (Int64(nonce) * 10_000 + now / 1_000 % 10_000)
        return Data("\(token),Psub,\(pin)".utf8)
    }

    static func sync(now: Int64) -> Data { Data("\(now - epoch),Sync".utf8) }
    static func fire(now: Int64) -> Data { Data("\(now - epoch),Test".utf8) }

    static func accepts(_ response: Data, now: Int64) -> Bool {
        var bytes = Array(response)
        while let end = bytes.last, [0, 10, 13].contains(end) { bytes.removeLast() }
        guard (bytes.count == 10 || bytes.count == 11), bytes.starts(with: "PWOK,".utf8) else { return false }
        let digits = bytes.count - 4
        var selector = 99 - (Int(bytes[digits - 1]) - 48 - 11)
        if bytes.count == 11 { selector -= 10 * (Int(bytes[5]) - 48 - 23) }
        guard (0...99).contains(selector) else { return false }
        let offset = offsets[selector / 10] + offsets[selector % 10]
        var encodedTime = 0
        for value in bytes[digits...] {
            let digit = Int(value) - 48 - offset
            guard (0...9).contains(digit) else { return false }
            encodedTime = encodedTime * 10 + digit
        }
        let expected = (10_000 - encodedTime) % 10_000
        let delta = abs(Int(now / 1_000 % 10_000) - expected)
        return min(delta, 10_000 - delta) <= 20
    }
}
