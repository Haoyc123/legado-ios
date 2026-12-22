import SwiftUI

@main
struct LegadoApp: App {
    @UIApplicationDelegateAdaptor(LegadoAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var sourceLibrary: SourceLibraryModel
    @StateObject private var bookLibrary: BookLibraryModel
    @StateObject private var replaceRuleLibrary: ReplaceRuleLibraryModel
    @StateObject private var readingActivity: ReadingActivityModel
    @StateObject private var rssLibrary: RSSLibraryModel
    @StateObject private var ruleSubscriptions: RuleSubscriptionModel
    @StateObject private var discover: DiscoverModel
    @StateObject private var discoverRatings: DiscoverRatings
    @StateObject private var discoverCheck: DiscoverCheckModel
    @StateObject private var discoverRunner: DiscoverCheckRunner
    @State private var incomingBackupURL: URL?

    init() {
        AppDiagnostics.shared.start()
        SourceWebViewExecutorRegistry.shared.register(WKSourceWebViewExecutor())
        let demo = ProcessInfo.processInfo.arguments.contains("-uiDemo")
        _sourceLibrary = StateObject(wrappedValue: demo
            ? SourceLibraryModel.demo(sources: DemoContent.sources)
            : SourceLibraryModel.live())
        _bookLibrary = StateObject(wrappedValue: demo
            ? BookLibraryModel.demo(books: DemoContent.books)
            : BookLibraryModel.live())
        _replaceRuleLibrary = StateObject(wrappedValue: demo
            ? ReplaceRuleLibraryModel.demo()
            : ReplaceRuleLibraryModel.live())
        _readingActivity = StateObject(wrappedValue: demo
            ? ReadingActivityModel.demo(bookmarks: DemoContent.bookmarks, records: DemoContent.readRecords)
            : ReadingActivityModel.live())
        _rssLibrary = StateObject(wrappedValue: RSSLibraryModel.live())
        _ruleSubscriptions = StateObject(wrappedValue: RuleSubscriptionModel())
        let files = FileManager.default
        let caches = files.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Discover", isDirectory: true)
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Legado", isDirectory: true)
        _discover = StateObject(wrappedValue: demo ? DemoContent.discover() : DiscoverModel(directory: caches))
        _discoverRatings = StateObject(wrappedValue: demo
            ? DiscoverRatings(fileURL: nil) { _ in nil }
            : DiscoverRatings(fileURL: caches.appendingPathComponent("ratings.json")))
        let check = demo ? DiscoverCheckModel(fileURL: nil, checker: DemoContent.Checker())
            : DiscoverCheckModel(fileURL: support.appendingPathComponent("discover-check.json"), limits: .saved())
        _discoverCheck = StateObject(wrappedValue: check)
        _discoverRunner = StateObject(wrappedValue: DiscoverCheckRunner(model: check))
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(incomingBackupURL: $incomingBackupURL)
                .environmentObject(sourceLibrary)
                .environmentObject(bookLibrary)
                .environmentObject(replaceRuleLibrary)
                .environmentObject(readingActivity)
                .environmentObject(rssLibrary)
                .environmentObject(ruleSubscriptions)
                .environmentObject(discover)
                .environmentObject(discoverRatings)
                .environmentObject(discoverCheck)
                .environmentObject(discoverRunner)
                .task {
                    // Load books and sources in parallel so the bookshelf renders immediately.
                    async let initialBooks: Void = bookLibrary.load()
                    async let initialSources: Void = sourceLibrary.load()
                    _ = await (initialBooks, initialSources)
                    // 书源没读出来时不续，否则会把没查的都当成已删除。
                    if sourceLibrary.hasLoadedSources {
                        discoverRunner.activate { [sourceLibrary] in DiscoverModel.candidates(sourceLibrary.sources) }
                    }

                    if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "-uiAutomationImportURL"),
                       ProcessInfo.processInfo.arguments.indices.contains(index + 1),
                       let url = URL(string: ProcessInfo.processInfo.arguments[index + 1]) {
                        await sourceLibrary.handleDeepLink(url)
                        // 从电脑上装书源用：只加没有的，不覆盖已有的。
                        if ProcessInfo.processInfo.arguments.contains("-uiAutomationCommitImport"), let pending = sourceLibrary.pendingImport {
                            let new = pending.items.map(\.id).filter { sourceLibrary.source(id: $0) == nil }
                            if new.isEmpty { sourceLibrary.cancelPendingImport() } else {
                                await sourceLibrary.commitPendingImport(selectedIDs: Set(new), keepOriginalName: true, keepOriginalGroup: true,
                                                                        keepOriginalEnabled: true, customGroup: nil, addCustomGroup: false)
                            }
                        }
                        if ProcessInfo.processInfo.arguments.contains("-uiAutomation") {
                            sourceLibrary.notice = nil
                        }
                    }
                    if !ProcessInfo.processInfo.arguments.contains("-uiDemo") {
                        do {
                            let db = try LegadoDatabase.shared()
                            try await db.applyImportedPreferences()
                            try await OfflineEditions.shared.activate(sources: sourceLibrary.sources)
                        } catch {
                            sourceLibrary.notice = .init(kind: .error, title: "书库恢复失败", detail: error.localizedDescription)
                        }
                    }
                    async let loadRules: Void = replaceRuleLibrary.load()
                    async let loadActivity: Void = readingActivity.load()
                    async let loadRSS: Void = rssLibrary.load()
                    async let loadSubs: Void = ruleSubscriptions.load()
                    _ = await (loadRules, loadActivity, loadRSS, loadSubs)
                    if UserDefaults.standard.bool(forKey: "auto_refresh") {
                        await bookLibrary.checkForUpdates(sourceLibrary: sourceLibrary, onlyRead: UserDefaults.standard.bool(forKey: "onlyUpdateRead"))
                    }
                    await ruleSubscriptions.checkAutomaticUpdates(bookSources: sourceLibrary, rssSources: rssLibrary, replaceRules: replaceRuleLibrary)
                    if !ProcessInfo.processInfo.arguments.contains("-uiDemo") {
                        WebDAVBackupCoordinator.shared.runAutomaticBackupIfDue {
                            await bookLibrary.waitForLibraryWrites()
                            await sourceLibrary.waitForLibraryWrites()
                            await replaceRuleLibrary.waitForLibraryWrites()
                            await readingActivity.waitForLibraryWrites()
                            await rssLibrary.waitForLibraryWrites()
                            await ruleSubscriptions.waitForLibraryWrites()
                        }
                    }
                }
                .onReceive(bookLibrary.bookURLChanges) { change in
                    ReaderCast.transfer(from: change.from, to: change.to)
                }
                .onChange(of: scenePhase) { phase in
                    if phase == .background { AppDiagnostics.shared.flushBeforeSuspension() }
                    discoverRunner.scenePhaseChanged(phase)
                }
                .onOpenURL { url in
                    Task {
                        await IncomingURLHandler.handle(
                            url,
                            bookLibrary: bookLibrary,
                            sourceLibrary: sourceLibrary,
                            replaceRuleLibrary: replaceRuleLibrary
                        ) { incomingBackupURL = $0 }
                    }
                }
        }
    }
}

final class LegadoAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        ReaderScreenOrientation.supportedOrientations
    }
}
