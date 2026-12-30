//
//  license.swift
//  sxitch
//
//  Created by Umang on 26/6/26.
//

import Foundation
import Security

let APP_NAME = "Sxitch"
private let POLAR_API_BASE = "https://api.polar.sh/v1/customer-portal/license-keys"
let LICENSE_INFO_URL = "https://sxitch.app/api/license-info"
private let ORGANIZATION_ID = "a2f08c52-6a41-4dc1-9b56-a5ea683b37b3"

struct PolarKeyActivationReq: Encodable {
    let key: String
    let organizationId: String
    let label: UUID

    enum CodingKeys: String, CodingKey {
        case key
        case organizationId = "organization_id"
        case label
    }
}

struct LicenseKey: Decodable {
    let status: String
    let key: String
}

struct PolarKeyActivationRes: Decodable {
    let id: String
    let licenseKeyId: String
    let label: String
    let licenseKey: LicenseKey

    enum CodingKeys: String, CodingKey {
        case id
        case licenseKeyId = "license_key_id"
        case label
        case licenseKey = "license_key"
    }
}

struct PolarKeyValidateReq: Encodable {
    let key: String
    let organizationId: String
    let activationId: String

    enum CodingKeys: String, CodingKey {
        case key
        case organizationId = "organization_id"
        case activationId = "activation_id"
    }
}

struct Activation: Decodable {
    let id: String
    let licenseKeyId: String

    enum CodingKeys: String, CodingKey {
        case id
        case licenseKeyId = "license_key_id"
    }
}

struct PolarKeyValidateRes: Decodable {
    let id: String
    let organizationId: String
    let benefitId: String
    let status: String
    let limitActivations: UInt32?
    let usage: UInt32
    let limitUsage: UInt32?
    let validations: UInt32
    let lastValidatedAt: String?
    let expiresAt: String?
    let activation: Activation?

    enum CodingKeys: String, CodingKey {
        case id
        case organizationId = "organization_id"
        case benefitId = "benefit_id"
        case status
        case limitActivations = "limit_activations"
        case usage
        case limitUsage = "limit_usage"
        case validations
        case lastValidatedAt = "last_validated_at"
        case expiresAt = "expires_at"
        case activation
    }
}

struct LicenseInfoReq: Encodable {
    let licenseKey: String
}

struct LicenseInfo: Decodable {
    let email: String
    let activationsUsed: Int
    let activationLimit: Int
}

func activateKey(key: String) async throws -> Bool {
    let reqBody = PolarKeyActivationReq(
        key: key,
        organizationId: ORGANIZATION_ID,
        label: UUID()
    )

    guard let url = URL(string: "\(POLAR_API_BASE)/activate") else {
        return false
    }

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(reqBody)

    let (data, response) = try await URLSession.shared.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse, (200 ... 299).contains(httpResponse.statusCode) else {
        return false
    }

    let body = try JSONDecoder().decode(PolarKeyActivationRes.self, from: data)

    let actId = body.id
    let licenseKeyId = body.licenseKey.key

    do {
        try storeCredentials(activationId: actId, keyId: licenseKeyId)
        print("Credentials stored successfully") // Replace with your preferred Swift logger
    } catch {
        print("Failed to store credentials: \(error)")
    }

    let granted = body.licenseKey.status == "granted"
    recordValidation(granted: granted)
    return granted
}

func validateKey(key: String, activationId: String) async throws -> Bool {
    let reqBody = PolarKeyValidateReq(
        key: key.trimmingCharacters(in: .whitespacesAndNewlines),
        organizationId: ORGANIZATION_ID,
        activationId: activationId
    )

    guard let url = URL(string: "\(POLAR_API_BASE)/validate") else {
        return false
    }

    // Short: a locked summon waits on this before it can show anything.
    var request = URLRequest(url: url, timeoutInterval: 10)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(reqBody)

    let (data, response) = try await URLSession.shared.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse else { return false }
    // An outage or rate limit says nothing about the key. Treating it as a
    // rejection would lock a paying user out of the app.
    if httpResponse.statusCode >= 500 || httpResponse.statusCode == 429 {
        throw URLError(.badServerResponse)
    }
    guard (200 ... 299).contains(httpResponse.statusCode) else { return false }

    let body = try JSONDecoder().decode(PolarKeyValidateRes.self, from: data)
    return body.status == "granted"
}

/// Frees this device's activation slot on Polar. Uses the public
/// customer-portal endpoint (no access token); the key + activation ID are
/// what authorise it. Returns true on 2xx (Polar answers 204).
func deactivateKey(key: String, activationId: String) async throws -> Bool {
    let reqBody = PolarKeyValidateReq(
        key: key.trimmingCharacters(in: .whitespacesAndNewlines),
        organizationId: ORGANIZATION_ID,
        activationId: activationId
    )

    guard let url = URL(string: "\(POLAR_API_BASE)/deactivate") else {
        return false
    }

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(reqBody)

    let (_, response) = try await URLSession.shared.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse else { return false }
    return (200 ... 299).contains(httpResponse.statusCode)
}

// MARK: - Offline Grace Period

/// How long a successful validation keeps Pro alive while the device can't
/// reach the license server.
let OFFLINE_GRACE_PERIOD: TimeInterval = 14 * 24 * 60 * 60

private let LAST_VALIDATED_ACCOUNT = "last_validated_at"

/// Errors that mean "couldn't get an answer" (offline or a server outage), as
/// opposed to the server rejecting the key. Only these fall back to the cached validation.
func isConnectivityError(_ error: Error) -> Bool {
    guard let urlError = error as? URLError else { return false }
    switch urlError.code {
    case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
         .cannotConnectToHost, .timedOut, .dnsLookupFailed, .badServerResponse:
        return true
    default:
        return false
    }
}

/// Stamps a granted result with the current time; any other answer from the
/// server clears the stamp so a revoked key can't ride out the grace period.
func recordValidation(granted: Bool) {
    if granted {
        try? saveKeychainSecret(
            account: LAST_VALIDATED_ACCOUNT,
            secret: String(Date().timeIntervalSince1970)
        )
    } else {
        try? deleteKeychainSecret(account: LAST_VALIDATED_ACCOUNT)
    }
}

/// True when the last server-confirmed validation is within the grace period.
/// A stamp in the future (clock rolled back) is treated as invalid.
func hasRecentValidation() -> Bool {
    guard let raw = try? readKeychainSecret(account: LAST_VALIDATED_ACCOUNT),
          let stamp = TimeInterval(raw)
    else { return false }
    let elapsed = Date().timeIntervalSince1970 - stamp
    return elapsed >= 0 && elapsed <= OFFLINE_GRACE_PERIOD
}

func fetchLicenseInfo(key: String) async throws -> LicenseInfo {
    let reqBody = LicenseInfoReq(licenseKey: key)

    guard let url = URL(string: LICENSE_INFO_URL) else {
        throw URLError(.badURL)
    }

    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(reqBody)

    let (data, response) = try await URLSession.shared.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse, (200 ... 299).contains(httpResponse.statusCode) else {
        throw URLError(.badServerResponse)
    }

    return try JSONDecoder().decode(LicenseInfo.self, from: data)
}

// MARK: - Keychain Service Helpers (Keyring Alternative)

enum KeychainError: Error {
    case conversionError
    case unhandledStatus(OSStatus)
}

func storeCredentials(activationId: String, keyId: String) throws {
    try saveKeychainSecret(account: "activation_id", secret: activationId)
    try saveKeychainSecret(account: "key_id", secret: keyId)
}

func getCredentials() throws -> (String, String) {
    let activationId = try readKeychainSecret(account: "activation_id")
    let keyId = try readKeychainSecret(account: "key_id")
    return (activationId, keyId)
}

func deleteCredentials() throws {
    try deleteKeychainSecret(account: "activation_id")
    try deleteKeychainSecret(account: "key_id")
    try deleteKeychainSecret(account: LAST_VALIDATED_ACCOUNT)
}

// MARK: - Low-Level Keychain Operations

func saveKeychainSecret(account: String, secret: String) throws {
    guard let data = secret.data(withAllowedCharacters: .utf8) else {
        throw KeychainError.conversionError
    }

    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: APP_NAME,
        kSecAttrAccount as String: account,
        kSecValueData as String: data,
    ]

    // First try to delete existing item to handle updates cleanly
    SecItemDelete(query as CFDictionary)

    let status = SecItemAdd(query as CFDictionary, nil)
    guard status == errSecSuccess else {
        throw KeychainError.unhandledStatus(status)
    }
}

func readKeychainSecret(account: String) throws -> String {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: APP_NAME,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne,
    ]

    var dataTypeRef: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &dataTypeRef)

    guard status == errSecSuccess, let data = dataTypeRef as? Data else {
        throw KeychainError.unhandledStatus(status)
    }

    guard let secret = String(data: data, encoding: .utf8) else {
        throw KeychainError.conversionError
    }

    return secret
}

func deleteKeychainSecret(account: String) throws {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: APP_NAME,
        kSecAttrAccount as String: account,
    ]

    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
        throw KeychainError.unhandledStatus(status)
    }
}

/// Swift Data extension helper
private extension String {
    func data(withAllowedCharacters encoding: String.Encoding) -> Data? {
        return data(using: encoding)
    }
}
