import AppTrackingTransparency
import GoogleMobileAds
import UIKit
import UserMessagingPlatform

/// Shows a full-screen AdMob ad before the recent capture sheet, when one is loaded.
@MainActor final class RecentCaptureAd: NSObject, FullScreenContentDelegate {
    #if DEBUG
    private let unitID = "ca-app-pub-3940256099942544/4411468910" // Google's test interstitial
    #else
    private let unitID = "ca-app-pub-4045474417631564/7164798781"
    #endif
    private let enabled = !ProcessInfo.processInfo.arguments.contains("--no-ads")
    private var ad: InterstitialAd?
    private var onDismiss: (() -> Void)?
    private var gathering = false
    /// Stays false for the rest of this launch when consent could not be settled.
    private var mayLoad = false

    /// Settles ad consent (Google UMP), then asks for tracking, then starts AdMob, once per launch.
    /// Call after the camera permission flow. Runs beside the camera and never holds it up.
    /// `isBusy` postpones the prompts, for example while a video is recording.
    func start(isBusy: @escaping () -> Bool) async {
        guard enabled, !gathering else { return }
        gathering = true
        guard await gatherConsent(isBusy) else { return }
        if ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
            await screenIsFree(isBusy)
            _ = await ATTrackingManager.requestTrackingAuthorization()
        }
        mayLoad = true
        MobileAds.shared.start(completionHandler: nil)
        load()
    }

    /// True when ads may be requested. An error or a missing answer means no ads until the next launch.
    private func gatherConsent(_ isBusy: () -> Bool) async -> Bool {
        let updated: Bool? = await answer(within: 10) { done in
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--consent-silent") { return } // Google never answers
            #endif
            ConsentInformation.shared.requestConsentInfoUpdate(with: Self.parameters()) { done($0 == nil) }
        }
        guard updated == true else { return false }
        if ConsentInformation.shared.consentStatus == .required {
            let loaded: ConsentForm? = await answer(within: 10) { done in
                ConsentForm.load { form, _ in done(form) }
            }
            guard let form = loaded else { return false }
            await screenIsFree(isBusy)
            // No time limit here: the person is reading the form.
            try? await form.present(from: nil)
        }
        return ConsentInformation.shared.canRequestAds
    }

    /// Waits until no system alert, sheet or recording would be covered or interrupted.
    private func screenIsFree(_ isBusy: () -> Bool) async {
        while isBusy() || UIApplication.shared.applicationState != .active || Self.rootController?.presentedViewController != nil {
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    private static var rootController: UIViewController? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.rootViewController
    }

    /// Google's callback, or nil when it does not come in time. A late callback is ignored.
    private func answer<T>(within seconds: Double, _ request: (@escaping (T?) -> Void) -> Void) async -> T? {
        await withCheckedContinuation { continuation in
            var waiting: CheckedContinuation<T?, Never>? = continuation
            let finish: (T?) -> Void = { value in
                DispatchQueue.main.async { waiting?.resume(returning: value); waiting = nil }
            }
            request(finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { finish(nil) }
        }
    }

    private static func parameters() -> RequestParameters {
        let parameters = RequestParameters()
        #if DEBUG
        // Launch arguments for tests; the simulator counts as a test device.
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--consent-reset") { ConsentInformation.shared.reset() }
        let settings = DebugSettings()
        if arguments.contains("--consent-eea") { settings.geography = .EEA }
        if arguments.contains("--consent-other") { settings.geography = .other }
        parameters.debugSettings = settings
        #endif
        return parameters
    }

    /// Whether Google requires an entry point to change the consent later.
    var offersPrivacyOptions: Bool {
        enabled && ConsentInformation.shared.privacyOptionsRequirementStatus == .required
    }

    /// Shows the consent choices again. Returns false when the form could not be shown.
    func showPrivacyOptions() async -> Bool {
        do { try await ConsentForm.presentPrivacyOptionsForm(from: nil) } catch { return false }
        // An ad loaded under the previous choice must not be shown.
        ad = nil
        load()
        return true
    }

    private func load() {
        guard mayLoad, ConsentInformation.shared.canRequestAds else { return }
        Task {
            ad = try? await InterstitialAd.load(with: unitID, request: Request())
            ad?.fullScreenContentDelegate = self
        }
    }

    /// Runs `then` right away when no ad is ready, so the sheet never waits on the network.
    func show(then: @escaping () -> Void) {
        guard let ad else { then(); load(); return }
        self.ad = nil
        onDismiss = then
        ad.present(from: nil)
    }

    nonisolated func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor in finish() }
    }

    nonisolated func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        Task { @MainActor in finish() }
    }

    private func finish() {
        onDismiss?(); onDismiss = nil
        load()
    }
}
