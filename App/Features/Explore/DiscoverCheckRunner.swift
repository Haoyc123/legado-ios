import BackgroundTasks
import Network
import SwiftUI

/// 让一键检测在离开页面、切后台、锁屏、断网、App 重开后都能接着查。
@MainActor
final class DiscoverCheckRunner: ObservableObject {
    let model: DiscoverCheckModel
    @Published private(set) var isOffline = false

    private var candidates: (() -> [BookSource])?
    private var isForeground = true
    private var assertion = UIBackgroundTaskIdentifier.invalid
    private let monitor = NWPathMonitor()
    /// 系统的「继续处理」任务（iOS 26 起），切后台后靠它继续，进度由系统显示。
    private var continued: BGTask?
    private var continuedID: String?
    /// 这一段检测从什么时候开始、可用内存最低多少，结束时记进诊断日志。
    private var measuring: (start: Date, completed: Int, lowestMemory: Int)?

    init(model: DiscoverCheckModel) {
        self.model = model
        model.allowsWebView = { [weak self] in self?.isForeground != false }
        model.onChange = { [weak self] in self?.checkChanged() }
    }

    /// 书源读完后调用一次；上次没查完的从这里接着查。
    func activate(_ candidates: @escaping () -> [BookSource]) {
        guard self.candidates == nil else { return }
        self.candidates = candidates
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status == .unsatisfied
            Task { @MainActor in self?.networkChanged(offline: offline) }
        }
        monitor.start(queue: DispatchQueue(label: "Legado.DiscoverNetwork"))
        resume()
        // 从电脑上实测用：`-discover.skip 甲,乙` 跳过地址里带这些字的书源，`-discover.keepAwake 1` 不让屏幕自动锁。
        if ProcessInfo.processInfo.arguments.contains("-uiAutomationDiscoverCheck") {
            let skipped = (UserDefaults.standard.string(forKey: "discover.skip") ?? "").split(separator: ",").map(String.init)
            UIApplication.shared.isIdleTimerDisabled = UserDefaults.standard.bool(forKey: "discover.keepAwake")
            start(candidates().filter { source in !skipped.contains { source.id.contains($0) } })
        }
    }

    // MARK: 用户操作

    func start(_ sources: [BookSource]) {
        model.start(sources)
        // 断网时先排好队，联网后自动开始。
        if isOffline { model.suspend() } else { requestContinuedTask() }
    }

    func continueStopped() {
        guard let candidates else { return }
        model.continueStopped(candidates())
        if isOffline { model.suspend() } else { requestContinuedTask() }
    }

    func stop() { model.stop() }

    // MARK: 中断和自动续上

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active:
            isForeground = true
            endAssertion()
            resume()
        case .background:
            isForeground = false
            if model.isRunning { log("切到后台或锁屏，已查 \(model.state.run?.completed ?? 0) 个") }
            // 没有「继续处理」任务时，系统只多给一小会。
            if model.isRunning, continued == nil { beginAssertion() }
        default: break
        }
    }

    private func resume() {
        guard let candidates, !isOffline, isForeground, !model.isRunning else { return }
        model.resumeIfNeeded(candidates())
        if model.isRunning { requestContinuedTask() }
    }

    private func networkChanged(offline: Bool) {
        guard offline != isOffline else { return }
        isOffline = offline
        if offline {
            // 断网时查什么都是「打不开」，先停住。
            if model.isRunning { model.suspend() }
        } else {
            resume()
        }
    }

    private func beginAssertion() {
        guard assertion == .invalid else { return }
        assertion = UIApplication.shared.beginBackgroundTask(withName: "Discover check") { [weak self] in
            MainActor.assumeIsolated {
                self?.model.suspend()
                self?.model.flush()
                self?.endAssertion()
            }
        }
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }

    private func measure() {
        let memory = DiscoverCheckModel.availableMemory() ?? 0
        if model.isRunning {
            var measured = measuring ?? (Date(), model.state.run?.completed ?? 0, memory)
            if memory > 0 { measured.lowestMemory = min(measured.lowestMemory, memory) }
            measuring = measured
        } else if let measured = measuring {
            measuring = nil
            let run = model.state.run
            let progress = run.map { "停在 \($0.completed) / \($0.total)，这一段查了 \($0.completed - measured.completed) 个" } ?? "全部查完"
            log("\(progress)，用时 \(Int(Date().timeIntervalSince(measured.start))) 秒，可用内存最低 \(measured.lowestMemory / 1_048_576) MB")
        }
    }

    private func checkChanged() {
        measure()
        if !model.isRunning {
            endAssertion()
            finishContinuedTask(success: model.state.run == nil)
            return
        }
        guard #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask, let run = model.state.run else { return }
        report(run, to: task)
    }

    @available(iOS 26.0, *)
    private func report(_ run: DiscoverCheckRun, to task: BGContinuedProcessingTask) {
        task.progress.totalUnitCount = Int64(max(run.total * 4, 1))
        task.progress.completedUnitCount = Int64(min(model.stepCount, run.total * 4))
        let subtitle = "已查 \(run.completed) / \(run.total)"
        if task.subtitle != subtitle { task.updateTitle("正在检测书源", subtitle: subtitle) }
    }

    private func requestContinuedTask() {
        guard #available(iOS 26.0, *), model.isRunning, continued == nil, let bundleID = Bundle.main.bundleIdentifier else { return }
        if let continuedID { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: continuedID) }
        // 同一个标识注册两次会闪退，每次都用新的。
        let id = "\(bundleID).discover-check.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            nonisolated(unsafe) let task = task
            MainActor.assumeIsolated { self?.launched(task) }
        }
        guard registered else { return log("没能登记后台检测") }
        continuedID = id
        let run = model.state.run
        let request = BGContinuedProcessingTaskRequest(identifier: id, title: "正在检测书源",
                                                       subtitle: "已查 \(run?.completed ?? 0) / \(run?.total ?? 0)")
        request.strategy = .queue
        if #available(iOS 27.0, *) {
            BGTaskScheduler.shared.submitTaskRequest(request) { error in
                guard let error else { return }
                Task { @MainActor in self.log("系统没接受后台检测：\(error)") }
            }
        } else {
            do { try BGTaskScheduler.shared.submit(request) } catch { log("系统没接受后台检测：\(error)") }
        }
    }

    private func launched(_ task: BGTask) {
        guard model.isRunning, task.identifier == continuedID else { return task.setTaskCompleted(success: true) }
        continued = task
        endAssertion()
        log("后台检测已接手")
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expired() }
        }
        checkChanged()
    }

    /// 系统中止和用户在系统进度条上取消，这里分不出来：App 开着就继续查，在后台就停住，回来自动续。
    private func expired() {
        log("后台检测被系统中止")
        finishContinuedTask(success: false)
        if !isForeground {
            model.suspend()
            model.flush()
        }
    }

    private func finishContinuedTask(success: Bool) {
        if let task = continued {
            continued = nil
            continuedID = nil
            task.expirationHandler = nil
            task.setTaskCompleted(success: success)
        } else if let id = continuedID {
            continuedID = nil
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
    }

    private func log(_ message: String) {
        DiagnosticLog.shared.record(category: "发现检测", message: message)
        // 诊断日志默认不开；从电脑上实测时另记一份，方便取回。
        guard ProcessInfo.processInfo.arguments.contains("-uiAutomationDiscoverCheck") else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("discover-check.log")
        let line = Data("\(Date().formatted(.iso8601)) \(message)\n".utf8)
        guard let file = try? FileHandle(forWritingTo: url) else { return (try? line.write(to: url)) ?? () }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: line)
    }
}
