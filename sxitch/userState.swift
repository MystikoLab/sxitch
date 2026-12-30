//
//  userState.swift
//  sxitch
//
//  Created by Umang on 26/6/26.
//

import SwiftUI

@Observable
final class userState {
    static let shared = userState()

    /// Whether Sxitch is usable at all: a valid license or an active trial.
    /// There is no free tier, so without this the switcher is locked.
    var isPro: Bool {
        hasValidLicense || isTrialActive
    }

    private var isTrialActive: Bool {
        if case .active = trialStatus { true } else { false }
    }

    /// "7 days left" on a new trial, "1 day left" on the last day; nil without
    /// an active trial or when the server didn't report the time left.
    var trialTimeLeft: String? {
        guard case let .active(secondsLeft?) = trialStatus else { return nil }
        let remaining = Double(secondsLeft) - secondsSinceTrialCheck
        let days = max(1, Int((remaining / 86400).rounded(.up)))
        return days == 1 ? "1 day left" : "\(days) days left"
    }

    /// True once a license has been validated this session (launch check or
    /// activation) and the device hasn't been deactivated.
    var hasValidLicense: Bool = false
    private(set) var trialStatus: TrialStatus = .unknown
    private(set) var isCheckingLicense: Bool = false
    /// Fetched once on startup (with the license check) and via the refresh
    /// button on the Account page.
    var licenseInfo: LicenseInfo?
    var isRefreshingLicenseInfo: Bool = false

    /// Set by the onboarding layout page: while true, the summon hotkey
    /// toggles the real switcher (demo) instead of being suppressed.
    var layoutDemoActive = false
    /// Tracks whether the onboarding demo switcher is currently on screen.
    var demoSwitcherVisible = false

    /// Sxitch stays running for weeks, so an active trial is re-checked on
    /// summon once the last answer is older than this.
    private static let trialRecheckInterval: TimeInterval = 60 * 60
    /// Keeps running during sleep and ignores changes to the Mac's clock.
    @ObservationIgnored private var lastTrialCheck = ContinuousClock.now
    private var secondsSinceTrialCheck: TimeInterval {
        TimeInterval(lastTrialCheck.duration(to: .now).components.seconds)
    }

    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    private init() {}

    /// Short label for the current access state.
    var accessTitle: String {
        if hasValidLicense { return "Sxitch Pro" }
        switch trialStatus {
        case .unknown: return "Checking license…"
        case .active: return trialTimeLeft.map { "Free trial · \($0)" } ?? "\(TRIAL_DAYS)-day free trial"
        case .expired: return "Trial ended"
        case .unverified: return "Trial not verified"
        }
    }

    /// Validates the stored license, then the trial if there is no valid
    /// license. Concurrent callers share one check.
    func refreshAccess() async {
        if let refreshTask {
            await refreshTask.value
            return
        }
        let task = Task { await performRefresh() }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    /// Re-checks an active trial in the background so it can't outlive its
    /// expiry just because the app was never relaunched.
    func recheckTrialIfStale() {
        guard !hasValidLicense, case let .active(secondsLeft) = trialStatus,
              secondsSinceTrialCheck >= min(Self.trialRecheckInterval, secondsLeft.map(Double.init) ?? .infinity)
        else { return }
        Task { await refreshAccess() }
    }

    private func performRefresh() async {
        isCheckingLicense = true
        defer { isCheckingLicense = false }

        if !hasValidLicense, await validateStoredLicense() {
            hasValidLicense = true
        }
        if hasValidLicense {
            Task { await refreshLicenseInfo() }
            return
        }
        let status = await Trial.check()
        lastTrialCheck = .now
        trialStatus = status
    }

    /// Validates the stored activation with the license server. When the server can't
    /// be reached, falls back to the last confirmed result within the grace
    /// period.
    private func validateStoredLicense() async -> Bool {
        guard let (activationId, keyId) = try? getCredentials() else { return false }
        do {
            let isValid = try await validateKey(key: keyId, activationId: activationId)
            recordValidation(granted: isValid)
            return isValid
        } catch {
            return isConnectivityError(error) && hasRecentValidation()
        }
    }

    /// Refreshes email + activation usage for the stored license key.
    func refreshLicenseInfo() async {
        guard let (_, keyId) = try? getCredentials(), !keyId.isEmpty else { return }
        let key = keyId

        await MainActor.run { isRefreshingLicenseInfo = true }

        do {
            let info = try await fetchLicenseInfo(key: key)
            await MainActor.run {
                licenseInfo = info
                isRefreshingLicenseInfo = false
            }
        } catch {
            await MainActor.run { isRefreshingLicenseInfo = false }
        }
    }
}
