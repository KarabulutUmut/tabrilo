import AppKit
import Sparkle

// Keep Sparkle’s consent, download progress, signature verification and installation UI.
@MainActor
private final class ReleaseUserDriver: SPUStandardUserDriver {
    var delivery: UpdateDelivery?
    var download: (source: URL, storage: URL)?
    var report: ((String) -> Void)?

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        super.showUpdateFound(with: appcastItem, state: state) { [weak self] choice in
            guard choice == .install, state.stage == .notDownloaded, let self,
                  let delivery, !delivery.rehearsal else { reply(choice); return }
            guard let url = appcastItem.fileURL, let build = Int(appcastItem.versionString),
                  delivery.permits(url, version: appcastItem.displayVersionString, build: build,
                                   channel: appcastItem.channel ?? "") else { reply(.dismiss); return }
            Task {
                do {
                    let target = try await ReleaseAssetLocation().resolve(url)
                    self.download = (url, target)
                    reply(choice)
                } catch {
                    reply(.dismiss)
                    self.report?(error.localizedDescription)
                }
            }
        }
    }
}

@MainActor
final class UpdateController: NSObject, SPUUpdaterDelegate {
    private let isBusy: () -> Bool
    private let report: (String) -> Void
    private var driver: SPUUpdater?
    private var userDriver: ReleaseUserDriver?
    var isConfigured: Bool { driver != nil }
    private let identity = Bundle.main.infoDictionary ?? [:]
    private var delivery: UpdateDelivery? {
        guard let string = identity["SUFeedURL"] as? String, let url = URL(string: string),
              let key = identity["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32,
              let id = Bundle.main.bundleIdentifier, let channel = identity["TabriloChannel"] as? String,
              identity["TabriloArchitecture"] as? String == "arm64", identity["TabriloEdition"] as? String == "core"
        else { return nil }
        return UpdateDelivery(feed: url, identifier: id, channel: channel)
    }
    private var itemChannel: String {
        [identity["TabriloChannel"], identity["TabriloEdition"], identity["TabriloArchitecture"]]
            .compactMap { $0 as? String }.joined(separator: "-")
    }

    init(isBusy: @escaping () -> Bool, report: @escaping (String) -> Void) {
        self.isBusy = isBusy
        self.report = report
        super.init()
        if let delivery {
            let ui = ReleaseUserDriver(hostBundle: .main, delegate: nil)
            ui.delivery = delivery
            ui.report = report
            userDriver = ui
            let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: ui, delegate: self)
            driver = updater
            do {
                try updater.start()
            } catch {
                driver = nil
                report("The configured updater could not start. " + error.localizedDescription)
            }
        }
    }
    func check() {
        guard let driver else { report("Updates are unconfigured for this review build."); return }
        guard !isBusy() else { report("Finish or cancel active work before checking for an update."); return }
        driver.checkForUpdates()
    }
    func setAutomaticChecks(_ enabled: Bool) {
        if let driver, driver.automaticallyChecksForUpdates != enabled {
            driver.automaticallyChecksForUpdates = enabled
        }
    }
    func checkOnStartup(ifEnabled enabled: Bool) {
        guard enabled, !isBusy(), let driver else { return }
        driver.checkForUpdatesInBackground()
    }
    func feedURLString(for updater: SPUUpdater) -> String? { delivery?.feed.absoluteString }
    func allowedChannels(for updater: SPUUpdater) -> Set<String> { [itemChannel] }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        guard !isBusy() else { throw FileProblem("Complete or cancel the active job before updating.") }
        guard let delivery, let url = item.fileURL,
              item.channel == itemChannel, item.installationType == "application",
              item.minimumSystemVersion != nil, item.minimumOperatingSystemVersionIsOK,
              let version = identity["CFBundleShortVersionString"] as? String,
              item.displayVersionString.compare(version, options: .numeric) != .orderedAscending,
              let build = Int(item.versionString), let current = Int(identity["CFBundleVersion"] as? String ?? ""),
              build > current, item.contentLength > 0, item.contentLength <= 2 << 30,
              delivery.permits(url, version: item.displayVersionString, build: build, channel: itemChannel) else {
            throw FileProblem("This update does not match this edition, architecture, channel or build.")
        }
        let space = try Bundle.main.bundleURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let available = space.volumeAvailableCapacityForImportantUsage,
              UInt64(max(0, available)) > 4 * item.contentLength + (256 << 20) else {
            throw FileProblem("There is insufficient temporary space to install this update.")
        }
    }
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        request.timeoutInterval = 120
        request.httpShouldHandleCookies = false
        if delivery?.rehearsal != true {
            let approved = userDriver?.download
            userDriver?.download = nil
            // A missing consent-bound location makes the framework reject this request.
            request.url = approved?.source == item.fileURL ? approved?.storage : nil
        }
    }
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard isBusy() else { return false }
        report("Update verified. Installation will continue after active work finishes.")
        Task { @MainActor in
            while isBusy() { try? await Task.sleep(nanoseconds: 250_000_000) }
            installHandler()
        }
        return true
    }
}
