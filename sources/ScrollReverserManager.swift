import Cocoa
import Combine
import CoreGraphics
import OSLog
import os.lock

/// 全局鼠标滚轮反转（偏好设置「反转鼠标滚轮方向」，默认关闭）。
///
/// 使用专用线程 + `.cgSessionEventTap` / `.headInsertEventTap` / `.defaultTap`：
/// 只改写离散滚轮事件的六个 delta 字段，不读内容、不分配、不进主线程。
/// 开关关闭时后台 tap 线程完全不存在，零系统开销。
final class ScrollReverserManager: ObservableObject {
    static let shared = ScrollReverserManager()

    private static let enabledDefaultsKey = "QKJScrollReverserEnabled"

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledDefaultsKey)
            syncWithPreference()
        }
    }

    @Published private(set) var tapFailed = false
    @Published private(set) var tapFused = false

    private var tapThread: ScrollReverserEventTapThread?
    private var isStarted = false

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey)
    }

    func start() {
        isStarted = true
        syncWithPreference()
    }

    func stop() {
        isStarted = false
        stopTap()
    }

    private func syncWithPreference() {
        guard isStarted, isEnabled else {
            stopTap()
            return
        }
        startTap()
    }

    private func startTap() {
        guard tapThread == nil else { return }
        tapFailed = false
        tapFused = false
        let logger = Logger(subsystem: "com.quickkeyjump.app", category: "scroll-reverser")
        let thread = ScrollReverserEventTapThread(
            logger: logger,
            onTapCreateFailed: { [weak self] in
                DispatchQueue.main.async {
                    self?.tapFailed = true
                    DiagnosticLogger.shared.log("SCROLL_REVERSER_TAP_CREATE_FAILED")
                }
            },
            onTapFused: { [weak self] in
                DispatchQueue.main.async {
                    self?.tapFused = true
                    DiagnosticLogger.shared.log("SCROLL_REVERSER_TAP_FUSED")
                }
            }
        )
        tapThread = thread
        thread.start()
        DiagnosticLogger.shared.log("SCROLL_REVERSER_STARTED")
    }

    private func stopTap() {
        guard let thread = tapThread else {
            tapFailed = false
            tapFused = false
            return
        }
        thread.stop()
        tapThread = nil
        tapFailed = false
        tapFused = false
        DiagnosticLogger.shared.log("SCROLL_REVERSER_STOPPED")
    }
}

private final class ScrollReverserEventTapThread {
    private let logger: Logger
    private let onTapCreateFailed: () -> Void
    private let onTapFused: () -> Void

    private var lifecycleLock = os_unfair_lock_s()
    private var recoveryLock = os_unfair_lock_s()
    private var recoveryPolicy = ScrollEventTapRecoveryPolicy()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    private var stopping = false
    private let finished = DispatchSemaphore(value: 0)

    init(
        logger: Logger,
        onTapCreateFailed: @escaping () -> Void,
        onTapFused: @escaping () -> Void
    ) {
        self.logger = logger
        self.onTapCreateFailed = onTapCreateFailed
        self.onTapFused = onTapFused
    }

    func start() {
        withLifecycleLock {
            guard thread == nil else { return }
            stopping = false
            let thread = Thread { [weak self] in self?.run() }
            thread.name = "com.quickkeyjump.app.scroll-reverser-tap"
            thread.qualityOfService = .userInteractive
            self.thread = thread
            thread.start()
        }
    }

    func stop() {
        let loop: CFRunLoop? = withLifecycleLock {
            stopping = true
            return runLoop
        }
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                guard let self else { return }
                if let tap = self.withLifecycleLock({ self.tap }) {
                    CGEvent.tapEnable(tap: tap, enable: false)
                    CFMachPortInvalidate(tap)
                }
                CFRunLoopStop(loop)
            }
            CFRunLoopWakeUp(loop)
            _ = finished.wait(timeout: .now() + 1)
        }
        withLifecycleLock {
            thread = nil
            runLoop = nil
            tap = nil
        }
    }

    private func run() {
        autoreleasepool {
            let mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ) else {
                logger.error("scroll-tap-create-failed")
                onTapCreateFailed()
                finished.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            let currentLoop = CFRunLoopGetCurrent()
            let shouldStop = withLifecycleLock {
                self.tap = tap
                runLoop = currentLoop
                return stopping
            }
            guard !shouldStop else {
                CFMachPortInvalidate(tap)
                finished.signal()
                return
            }
            CFRunLoopAddSource(currentLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            finished.signal()
        }
    }

    private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let owner = Unmanaged<ScrollReverserEventTapThread>.fromOpaque(userInfo).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            owner.handleDisabled(type: type)
        } else if type == .scrollWheel {
            owner.reverseIfNeeded(event)
        }
        return Unmanaged.passUnretained(event)
    }

    /// 热路径：读一个标志、翻六个字段。无分配、无锁、无日志。
    private func reverseIfNeeded(_ event: CGEvent) {
        let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        guard ScrollReverserDecision.shouldReverse(isContinuous: isContinuous) else { return }
        let deltas = ScrollWheelDeltas(
            axis1: event.getIntegerValueField(.scrollWheelEventDeltaAxis1),
            axis2: event.getIntegerValueField(.scrollWheelEventDeltaAxis2),
            pointAxis1: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1),
            pointAxis2: event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2),
            fixedAxis1: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1),
            fixedAxis2: event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
        )
        let reversed = ScrollReverserDecision.reversed(deltas)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: reversed.axis1)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: reversed.axis2)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: reversed.pointAxis1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: reversed.pointAxis2)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: reversed.fixedAxis1)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: reversed.fixedAxis2)
    }

    /// 系统在 tap 超时或用户输入风暴时会自动禁用 tap；60 秒内最多自动重启 3 次，超限熔断。
    private func handleDisabled(type: CGEventType) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldReenable: Bool = withRecoveryLock {
            recoveryPolicy.recordDisable(at: now)
        }
        guard shouldReenable, let tap = withLifecycleLock({ self.tap }) else {
            logger.fault("scroll-tap-fused type=\(type.rawValue, privacy: .public)")
            onTapFused()
            return
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        logger.error("scroll-tap-reenabled type=\(type.rawValue, privacy: .public)")
    }

    private func withLifecycleLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&lifecycleLock)
        defer { os_unfair_lock_unlock(&lifecycleLock) }
        return body()
    }

    private func withRecoveryLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&recoveryLock)
        defer { os_unfair_lock_unlock(&recoveryLock) }
        return body()
    }
}
