import CryptoKit
import Foundation
import IOKit

let TRIAL_URL = "https://sxitch.app/api/trial"
let PRICING_URL = "https://sxitch.app/#pricing"

/// Length of the free trial, for display only: the server decides when it ends.
let TRIAL_DAYS = 7

/// How long the last server-confirmed active trial keeps working while the
/// server can't be reached.
let TRIAL_GRACE_PERIOD: TimeInterval = 24 * 60 * 60

private let TRIAL_CONFIRMED_ACCOUNT = "trial_last_confirmed_at"

enum TrialStatus: Equatable {
    /// Not checked yet this session.
    case unknown
    /// `secondsLeft` is as of the check, not a live countdown; nil when the
    /// server didn't report it.
    case active(secondsLeft: Int?)
    case expired
    /// The server couldn't be reached and the grace period has run out.
    case unverified
}

private struct TrialReq: Encodable {
    let id: String
}

private struct TrialRes: Decodable {
    let expired: Bool
    /// Optional so a response without it only hides the countdown instead of
    /// locking out trial users.
    let secondsLeft: Int?
}

enum Trial {
    /// Stable per-Mac ID: a salted hash of the hardware UUID, so the trial
    /// survives reinstalls without the raw hardware ID leaving the device.
    /// The derivation must never change, or every Mac gets a new trial.
    static let deviceID: String? = {
        guard let hardwareUUID = hardwareUUID() else { return nil }
        let digest = SHA256.hash(data: Data("app.sxitch.trial:\(hardwareUUID)".utf8))
        var bytes = Array(digest.prefix(16))
        // Version 8 (custom) and RFC 9562 variant bits, so it's a valid UUID.
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return bytes.withUnsafeBytes { NSUUID(uuidBytes: $0.baseAddress!).uuidString }
    }()

    /// Asks the server for the trial state, falling back to the grace period
    /// when it doesn't give a usable answer.
    static func check() async -> TrialStatus {
        guard let deviceID else { return .unverified }
        do {
            let trial = try await fetchTrial(id: deviceID)
            guard !trial.expired else {
                try? deleteKeychainSecret(account: TRIAL_CONFIRMED_ACCOUNT)
                return .expired
            }
            try? saveKeychainSecret(
                account: TRIAL_CONFIRMED_ACCOUNT,
                secret: "\(Date().timeIntervalSince1970) \(trial.secondsLeft.map(String.init) ?? "")"
            )
            return .active(secondsLeft: trial.secondsLeft)
        } catch {
            return statusFromLastConfirmation()
        }
    }

    /// Active while the last confirmation is within the grace period and the
    /// time it reported hasn't run out, so being offline can't extend a trial.
    /// A confirmation in the future (clock rolled back) is treated as invalid.
    private static func statusFromLastConfirmation() -> TrialStatus {
        guard let raw = try? readKeychainSecret(account: TRIAL_CONFIRMED_ACCOUNT) else { return .unverified }
        let parts = raw.split(separator: " ")
        guard let first = parts.first, let stamp = TimeInterval(first) else { return .unverified }
        let elapsed = Date().timeIntervalSince1970 - stamp
        guard elapsed >= 0, elapsed <= TRIAL_GRACE_PERIOD else { return .unverified }
        guard parts.count > 1, let secondsLeft = Int(parts[1]) else { return .active(secondsLeft: nil) }
        guard elapsed < Double(secondsLeft) else { return .unverified }
        return .active(secondsLeft: secondsLeft - Int(elapsed))
    }

    private static func fetchTrial(id: String) async throws -> TrialRes {
        guard let url = URL(string: TRIAL_URL) else { throw URLError(.badURL) }

        var request = URLRequest(url: url, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(TrialReq(id: id))

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse, (200 ... 299).contains(httpResponse.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(TrialRes.self, from: data)
    }

    private static func hardwareUUID() -> String? {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice")
        )
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(
            service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0
        )?.takeRetainedValue() as? String
    }
}
