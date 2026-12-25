import Foundation
#if os(iOS) && !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif

/// Lets this device go on feeding the TV while the app is not on screen. The
/// system can refuse or end this at any time, so a cast must never depend on it.
protocol BackgroundRun: AnyObject {
    /// The system has granted it and has not ended it yet.
    var isActive: Bool { get }
    /// Called when the system or the viewer has ended it, but not after `finish`.
    var onEnd: (() -> Void)? { get set }
    /// Only possible while the app is on screen.
    func start(title: String, detail: String)
    func update(progress: Double, detail: String)
    func finish(success: Bool)
}

/// How much of a cast is done, from 0 to 1. It follows the position, but never
/// goes back, since iOS ends work that seems to stand still. After a jump back,
/// what is missing is spread over the part that remains to be played.
struct CastProgress {
    private(set) var value = 0.0
    private var previous: Int?

    mutating func play(to position: Int, of duration: Int) {
        guard duration > 0 else { return }
        let share = min(1, Double(position) / Double(duration))
        if share >= value {
            value = share
        } else if let previous, position > previous {
            value += (1 - value) * Double(position - previous) / Double(duration - previous)
        }
        previous = position
    }
}

func systemBackgroundRun() -> BackgroundRun? {
    #if os(iOS) && !targetEnvironment(macCatalyst)
    ContinuedRun()
    #else
    nil
    #endif
}

#if os(iOS) && !targetEnvironment(macCatalyst)
/// Shown by iOS as a Live Activity, where the viewer can also cancel it.
final class ContinuedRun: BackgroundRun {
    var onEnd: (() -> Void)?
    var isActive: Bool { task != nil }
    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var progress = 0.0
    private var detail = ""
    private static let units = 1_000_000.0

    func start(title: String, detail: String) {
        guard identifier == nil, let app = Bundle.main.bundleIdentifier else { return }
        // A handler can be registered only once, so every run has its own name.
        // It must match BGTaskSchedulerPermittedIdentifiers in Info.plist.
        let id = "\(app).cast.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
            guard let self, identifier == id, let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            began(task, as: id)
        }
        guard registered else { return }
        identifier = id
        progress = 0
        self.detail = detail
        // Submitting can take a while, so it must not hold up the interface.
        Task.detached { [weak self] in
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: detail)
            // Starting later, after the app was suspended, would not help the TV.
            request.strategy = .fail
            do { try BGTaskScheduler.shared.submit(request) } catch { await self?.refused(id) }
        }
    }

    private func refused(_ id: String) {
        if identifier == id, task == nil { identifier = nil }
    }

    private func began(_ task: BGContinuedProcessingTask, as id: String) {
        self.task = task
        task.progress.totalUnitCount = Int64(Self.units)
        task.expirationHandler = { @Sendable [weak self] in
            Task { @MainActor [weak self] in self?.expired(id) }
        }
        show()
    }

    private func expired(_ id: String) {
        guard identifier == id, let task else { return }
        identifier = nil
        self.task = nil
        onEnd?()
        task.setTaskCompleted(success: false)
    }

    func update(progress: Double, detail: String) {
        self.progress = progress
        self.detail = detail
        show()
    }

    private func show() {
        guard let task else { return }
        task.progress.completedUnitCount = Int64(progress * Self.units)
        if task.subtitle != detail { task.updateTitle(task.title, subtitle: detail) }
    }

    func finish(success: Bool) {
        guard let id = identifier else { return }
        identifier = nil
        if let task {
            self.task = nil
            task.setTaskCompleted(success: success)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: id)
        }
    }
}
#endif
