import Foundation
import RTC
import Testing
@testable import RideIntercom

@MainActor
struct InternetTrialEnvironmentTests {
    @Test func previewTrialUsesItsOwnRegistrationAndRejectsOtherOrigins() throws {
        let keychain = DictionaryKeychain()
        let scope = "preview-trial-\(UUID())"
        let production = InternetConnectionSettingsStore(
            keychain: keychain, namespace: scope, fixedWorkerOrigin: InternetConnectionSettingsStore.productionOrigin)
        let preview = InternetConnectionSettingsStore.makeForCurrentProcess(
            keychain: keychain, namespace: scope + ".PreviewTrial", info: [:], environment: [:],
            usesPreviewTrial: true)
        let productionURL = InternetConnectionSettingsStore.productionOrigin.absoluteString
        let previewURL = InternetConnectionSettingsStore.previewOrigin.absoluteString
        try production.save(url: productionURL, token: "prod-test")
        #expect(try preview.load() == nil)
        #expect(throws: InternetConnectionSettingsStore.ValidationError.self) {
            try preview.save(url: productionURL, token: "prod-test")
        }
        try preview.save(url: previewURL, token: "prev-test")
        #expect(try preview.load()?.workerURL.absoluteString == previewURL)
        #expect(try preview.load()?.accessToken == "prev-test")
        #expect(try production.load()?.accessToken == "prod-test")
    }

    @Test func returningFromPreviewKeepsTheNativeLoginAndRejectsAnActiveCall() async throws {
        let initial = AppTestSupport.makeHarness().viewModel
        let account = initial.accountSession
        let trialGroup = try IntercomGroup(name: "Preview group",
            members: [.init(id: "preview-member", displayName: "Tester")], accessSecret: "preview-group-fixture")
        let preview = AppTestSupport.makeHarness(accountSession: account, groups: [trialGroup]).viewModel
        preview.usesPreviewTrial = true
        let production = AppTestSupport.makeHarness(accountSession: account).viewModel
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let widget = WidgetDestinationStore(fileURL: directory.appendingPathComponent("destinations.json"))
        var distribution: StoreDistributionAccess = .testDistribution
        let owner = AppCallOwner(account: account, viewModel: initial, widgetDestinationStore: widget,
            makePreviewViewModel: { _ in preview },
            trialDistribution: { _ in distribution }, makeViewModel: { _ in production })
        #expect(widget.readSnapshot()?.destinations.isEmpty == false)
        #expect(owner.showsInternetTrialEnvironment)
        owner.setInternetTrialEnvironment(.preview)
        #expect(owner.viewModel === initial)
        initial.setInterfaceMode(.advanced)
        owner.setInternetTrialEnvironment(.preview)
        #expect(owner.viewModel === preview)
        #expect(owner.internetTrialEnvironment == .preview)
        #expect(!initial.hasCurrentAccountAccess && preview.hasCurrentAccountAccess)
        #expect(!preview.permitsNotificationInternet)
        #expect(owner.callTargets.isEmpty)
        await AppTestSupport.waitUntil { widget.readSnapshot()?.destinations.isEmpty == true }
        #expect(widget.readSnapshot()?.destinations.isEmpty == true)
        let group = try #require(preview.regularGroups.first)
        try #require(preview.startCall(to: .group(group.id), accountAccessID: preview.accountAccessID))
        owner.setInternetTrialEnvironment(.production)
        #expect(owner.viewModel === preview)
        #expect(preview.activeGroupID == group.id)
        preview.disconnect()
        distribution = .standard
        owner.setInternetTrialEnvironment(.production)
        #expect(owner.viewModel === production)
        #expect(owner.internetTrialEnvironment == .production)
        #expect(production.accountSession === account && production.hasCurrentAccountAccess)
        #expect(!preview.hasCurrentAccountAccess)
        await AppTestSupport.waitUntil { widget.readSnapshot()?.destinations.isEmpty == false }
        #expect(widget.readSnapshot()?.destinations.contains(where: { $0.name == trialGroup.name }) == false)
        #expect(widget.readSnapshot()?.destinations.isEmpty == false)
        #expect(!owner.showsInternetTrialEnvironment)
        owner.setInternetTrialEnvironment(.preview)
        #expect(owner.viewModel === production)
    }
}
