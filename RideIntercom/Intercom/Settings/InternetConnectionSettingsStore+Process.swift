import Foundation
import RTC

enum InternetTrialEnvironment: Hashable {
    case production
    case preview
}

extension InternetConnectionSettingsStore {
    static func makeForCurrentProcess(
        keychain: KeychainSecretStoring = SystemKeychainSecretStore(), namespace: String,
        info: [String: Any] = Bundle.main.infoDictionary ?? [:],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        usesPreviewTrial: Bool = false
    ) -> InternetConnectionSettingsStore {
        let permitsServiceAccess = environment["RIDEINTERCOM_LOCAL_TESTING"] != "1"
            && environment["XCTestConfigurationFilePath"] == nil && environment["XCTestBundlePath"] == nil
        if usesPreviewTrial {
            return .init(keychain: keychain, namespace: namespace, permitsServiceAccess: permitsServiceAccess,
                         fixedWorkerOrigin: previewOrigin)
        }
        let productionOrigin = Self.productionOrigin.absoluteString
        #if DEBUG
        #if os(macOS) && !RIDEINTERCOM_VALIDATION
        let checksProduction = permitsServiceAccess
            && (MacInternetServiceVerification.isRequested || MacProductionTrialCall.id != nil)
        #else
        let checksProduction = false
        #endif
        let developmentDefaults = checksProduction
            ? nil : info["DevelopmentInternetConnection"] as? [String: String]
        let defaultOrigin = checksProduction ? productionOrigin : previewOrigin.absoluteString
        #else
        let developmentDefaults: [String: String]? = nil
        let defaultOrigin = productionOrigin
        #endif
        let buildOrigin = developmentDefaults?["workerURL"].flatMap { try? InternetAccountClient.origin($0) }
            .flatMap(IdentityEncoding.origin)
        guard let fixedWorkerOrigin = URL(string: buildOrigin ?? defaultOrigin) else {
            preconditionFailure("Invalid Worker origin")
        }
        return .init(keychain: keychain, namespace: namespace, developmentDefaults: developmentDefaults,
                     permitsServiceAccess: permitsServiceAccess, fixedWorkerOrigin: fixedWorkerOrigin)
    }
}
