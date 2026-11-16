import AppKit
import ApplicationServices
import CoreGraphics
import OSLog

/// 实验性的程序坞屏幕保护：在系统分发事件前限制外接屏独立底边的鼠标位置，避免触发跨屏。
/// 复用 DockPositionController 的硬件通知；主线程维护生命周期和缓存，回调不查询系统、不写日志。
/// 提供有界的内建屏召回操作，只有实际读取到 Dock 位于内建屏才报告召回成功。
final class DockDisplayLockController: NSObject, ObservableObject {
    /// 设置页与硬件协调器共享一个实例，避免重复建立鼠标边缘过滤器。
    static let shared = DockDisplayLockController()
    /// 展示监听的实际生命周期；不将接口注册成功描述成已验证的跨屏保护效果。
    @Published private(set) var statusText = "程序坞屏幕保护已关闭"
    /// 仅由用户点击检查按钮时更新，避免每次鼠标事件都触发 SwiftUI 刷新。
    @Published private(set) var diagnosticText = ""
    /// 辅助功能权限缺失时展示已有的系统设置入口，不自动申请或重置权限。
    @Published private(set) var needsAccessibilityPermission = false
    /// 注册失败或监听被停用时允许用户手动重试，后台不建立重试轮询。
    @Published private(set) var canRetry = false
    /// 硬件、底边和事件监听均已就绪时才允许召回；暂停时立即禁用按钮。
    @Published private(set) var canMoveDock = false
    /// 召回期间禁用重复操作；鼠标恢复和实际位置验收结束后才解除忙碌状态。
    @Published private(set) var isMovingDock = false
    /// Dock 启停时请求协调器通过已有单次计时器重新读取硬件状态。
    var onNeedsRefresh: (() -> Void)?

    /// 只在状态转换时记录诊断；不包含鼠标轨迹、窗口标题或应用内容。
    private let logger = Logger(subsystem: "com.local.WindowEdgeHotkeys", category: "DockDisplayLock")
    /// 当前运行期开关，与用户持久化偏好分开；退出应用时不会修改用户选择。
    private var enabled = false
    /// 在系统分发前修正边缘移动；鼠标按键和滚轮仅用于让正在进行的召回及时让出鼠标。
    private var eventTap: CFMachPort?
    /// 主运行循环中的事件源；没有额外常驻线程，停止时成对移除并使端口失效。
    private var runLoopSource: CFRunLoopSource?
    /// 当前 Dock PID；进程退出时暂停保护，待系统重新启动 Dock 后刷新。
    private var dockProcessID: pid_t?
    /// Quartz 全局坐标中的外接屏底部区域，只在硬件状态稳定后重新计算。
    private var blockedZones: [CGRect] = []
    /// 当计时器已撤销但回调尚未拆除时让事件通过，避免使用过期屏幕缓存。
    private var filteringSuspended = true
    /// 本次注册后收到的鼠标移动计数；只在回调内加一，由用户按需读取。
    private var receivedEventCount: UInt64 = 0
    /// 本次注册后被修正的边缘事件计数；不能据此推断程序坞的实际所属屏幕。
    private var filteredEventCount: UInt64 = 0
    /// 每次注册最多自动恢复两次超时停用，超过上限交给用户重试。
    private var timeoutRecoveryCount = 0
    /// 每次拆除监听都使旧的异步停用操作过期，防止旧回调误停新注册的 Dock 监听。
    private var eventTapGeneration: UInt64 = 0
    /// 当前有效的内建屏 ID；召回验收按物理内建标志判断，不把主屏误当内建屏。
    private var builtInDisplayID: CGDirectDisplayID?
    /// 内建屏独立底边的中点；避开与其它屏相接的区段，不能跨屏触发的排列不执行召回。
    private var builtInTriggerPoint: CGPoint?
    /// 仅在一次召回中运行的短时计时器；完成、用户输入或硬件变化时立即取消。
    private var moveTimer: DispatchSourceTimer?
    /// 召回前的鼠标坐标；只有操作正常完成且用户未接管鼠标时才恢复。
    private var savedMouseLocation: CGPoint?
    /// 用户接管输入时先在回调中置位，随后在主队列取消召回，不吞掉用户事件。
    private var moveInterrupted = false
    /// 实际创建成功的事件层级，仅用于按需诊断，不把监听成功等同于固定成功。
    private var eventTapLocation = ""
    /// 三个逻辑点的防误触带；修正后距底边四点，保留鼠标横向移动和拖拽事件。
    private static let edgeDepth: CGFloat = 3
    /// 标记本工具的召回移动，避免被当成用户接管；不伪造点击或键盘事件。
    private static let moveEventMarker: Int64 = 0x5745484B444F434B

    /// 无捕获 C 回调仅恢复实例并执行缓存判断；普通鼠标事件不派发任务或发布界面状态。
    private static let eventCallback: CGEventTapCallBack = { _, type, event, context in
        guard let context else { return Unmanaged.passUnretained(event) }
        let controller = Unmanaged<DockDisplayLockController>.fromOpaque(context).takeUnretainedValue()
        return controller.handleEvent(type: type, event: event)
    }

    /// 限制构造，确保事件回调上下文在应用生命周期内始终有效。
    private override init() {
        super.init()
    }

    /// 开关开启期间才观察 Dock 启停；事件过滤的建立还须等硬件协调器确认内建屏可用。
    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        let center = NSWorkspace.shared.notificationCenter
        if value {
            center.addObserver(self, selector: #selector(dockProcessChanged(_:)),
                               name: NSWorkspace.didLaunchApplicationNotification, object: nil)
            center.addObserver(self, selector: #selector(dockProcessChanged(_:)),
                               name: NSWorkspace.didTerminateApplicationNotification, object: nil)
            setState("正在检测程序坞屏幕保护条件…")
        } else {
            center.removeObserver(self)
            removeEventTap()
            diagnosticText = ""
            setState("程序坞屏幕保护已关闭")
        }
    }

    /// 硬件开始切换、合盖或睡眠时立即拆除过滤，等待协调器重新取得稳定状态。
    func suspend(reason: String) {
        guard enabled else { return }
        removeEventTap()
        setState(reason)
    }

    /// 只在合盖、显示器、唤醒、设置或 Dock 生命周期事件后调用；不建立周期性检查。
    /// 状态未知、内建屏不可用或 Dock 不在底部时停止过滤；已有监听可直接替换屏幕缓存。
    func refresh(lidClosed: Bool?) {
        guard enabled else { return }
        guard let lidClosed else {
            suspend(reason: "无法确认开合盖状态，屏幕保护已暂停")
            canRetry = true
            return
        }
        guard !lidClosed else {
            suspend(reason: "笔记本已合盖，屏幕保护已暂停")
            return
        }

        let screens = NSScreen.screens
        var displays: [(id: CGDirectDisplayID, frame: CGRect)] = []
        for screen in screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                suspend(reason: "显示器信息尚未就绪，屏幕保护已暂停")
                canRetry = true
                return
            }
            let id = number.uint32Value
            if CGDisplayMirrorsDisplay(id) != kCGNullDirectDisplay { continue }
            let frame = CGDisplayBounds(id)
            guard frame.minX.isFinite, frame.minY.isFinite,
                  frame.width.isFinite, frame.height.isFinite, frame.width > 0, frame.height > 0 else {
                suspend(reason: "显示器坐标尚未就绪，屏幕保护已暂停")
                canRetry = true
                return
            }
            displays.append((id, frame))
        }
        guard let builtIn = displays.first(where: { CGDisplayIsBuiltin($0.id) != 0 }) else {
            suspend(reason: "MacBook 内建屏当前不可用，屏幕保护已暂停")
            return
        }
        guard displays.count > 1 else {
            suspend(reason: "当前仅使用内建屏，无需屏幕保护")
            return
        }
        let domain = "com.apple.dock" as CFString
        guard CFPreferencesAppSynchronize(domain),
              let position = CFPreferencesCopyAppValue("orientation" as CFString, domain) as? String else {
            suspend(reason: "无法确认程序坞位置，屏幕保护已暂停")
            canRetry = true
            return
        }
        guard position == "bottom" else {
            suspend(reason: "程序坞当前不在底部，屏幕保护已暂停")
            return
        }
        let zones = Self.externalBottomZones(displays: displays)
        guard !zones.isEmpty else {
            suspend(reason: "外接屏没有可触发程序坞的独立底边，无需过滤")
            return
        }
        guard let targetZone = Self.independentBottomZones(for: builtIn, displays: displays)
            .max(by: { $0.width < $1.width }) else {
            suspend(reason: "内建屏底边被其它屏幕覆盖，请调整显示器排列后重试")
            return
        }
        guard AXIsProcessTrusted() else {
            removeEventTap()
            setState("请允许辅助功能权限后重试屏幕保护", needsPermission: true, retry: true)
            return
        }
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
            .first(where: { !$0.isTerminated }) else {
            removeEventTap()
            setState("正在等待程序坞启动…", retry: true)
            return
        }
        if eventTap != nil, dockProcessID == dock.processIdentifier, !filteringSuspended {
            blockedZones = zones
            builtInDisplayID = builtIn.id
            builtInTriggerPoint = CGPoint(x: targetZone.midX, y: targetZone.maxY - 1)
            return
        }
        installEventTap(dock: dock, zones: zones)
        guard !filteringSuspended else { return }
        builtInDisplayID = builtIn.id
        builtInTriggerPoint = CGPoint(x: targetZone.midX, y: targetZone.maxY - 1)
        canMoveDock = true
        // 只在重新建立保护时尝试召回；普通屏幕可用区通知不反复移动鼠标。
        if let current = dockDisplayID(), current != builtIn.id {
            moveDockToBuiltInDisplay()
        }
    }

    /// 按需读取本次监听计数，并通过 Dock 的实际 AX 矩形检查当前所在屏幕。
    /// 只有点击检查按钮才进行这一次系统查询；不移动鼠标、程序坞或窗口，也不启动后台采样。
    func inspectEvents() {
        guard let eventTap, !filteringSuspended else {
            diagnosticText = "当前没有运行中的程序坞监听"
            return
        }
        guard CGEvent.tapIsEnabled(tap: eventTap) else {
            suspend(reason: "程序坞监听已被系统停用，请重试")
            canRetry = true
            return
        }
        diagnosticText = "边缘监听正常（\(eventTapLocation)）：收到鼠标移动 \(receivedEventCount) 次，修正外接屏底边 \(filteredEventCount) 次。"
            + "\n" + inspectDockLocation()
    }

    /// 用一次有界的鼠标下推手势召回底部 Dock；不改变主屏、排列、程序坞偏好或应用焦点。
    /// 总时长约两秒，不点击任何内容；用户移动、拖拽、点击或滚动时立即取消且不夺回鼠标。
    func moveDockToBuiltInDisplay() {
        guard canMoveDock, !isMovingDock, !filteringSuspended,
              let eventTap, CGEvent.tapIsEnabled(tap: eventTap),
              let targetID = builtInDisplayID, let target = builtInTriggerPoint else { return }
        if dockDisplayID() == targetID {
            diagnosticText = "当前程序坞已位于 MacBook 内建屏，无需移动。"
            return
        }
        guard !(0..<32).contains(where: {
            guard let button = CGMouseButton(rawValue: UInt32($0)) else { return false }
            return CGEventSource.buttonState(.combinedSessionState, button: button)
        }), let savedEvent = CGEvent(source: nil),
              let source = CGEventSource(stateID: .privateState) else {
            diagnosticText = "请先松开鼠标按键，再点击移回内建屏。"
            return
        }
        savedMouseLocation = savedEvent.location
        moveInterrupted = false
        isMovingDock = true
        diagnosticText = "正在把程序坞移回内建屏，请暂时松开鼠标…"
        let generation = eventTapGeneration
        var step = 0
        let timer = DispatchSource.makeTimerSource(queue: .main)
        // 留出按钮鼠标松开的时间，后续每 30 毫秒向内建屏独立底边下推一次。
        timer.schedule(deadline: .now() + 0.2, repeating: .milliseconds(30))
        timer.setEventHandler { [weak self] in
            guard let self, self.eventTapGeneration == generation, self.isMovingDock,
                  !self.moveInterrupted else { return }
            guard AXIsProcessTrusted(), CGEvent.tapIsEnabled(tap: eventTap) else {
                self.finishDockMove(message: "权限或监听已失效，召回已停止，请重试", restoreMouse: true)
                return
            }
            if step < 48 {
                // 先接近底边，再持续向下推；正向位移让系统识别边缘召回，而不只是坐标跳转。
                let point = CGPoint(x: target.x, y: target.y - max(0, 7 - CGFloat(step)) * 6)
                guard let event = CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                                          mouseCursorPosition: point, mouseButton: .left),
                      CGWarpMouseCursorPosition(point) == .success else {
                    self.finishDockMove(message: "无法发送召回手势，请检查辅助功能权限后重试", restoreMouse: true)
                    return
                }
                event.setIntegerValueField(.eventSourceUserData, value: Self.moveEventMarker)
                event.setIntegerValueField(.mouseEventDeltaY, value: 6)
                event.post(tap: .cghidEventTap)
                step += 1
                return
            }
            if step == 48 {
                // 动画稳定后只验收一次；不通过无限重试反复移动用户鼠标。
                step += 1
                self.moveTimer?.schedule(deadline: .now() + 0.35)
                return
            }
            let current = self.dockDisplayID()
            let message: String
            if current == targetID {
                message = "程序坞已移回 MacBook 内建屏。"
            } else if current == nil {
                message = "已发送召回手势，但暂时无法确认程序坞位置，请点击检查位置。"
            } else {
                message = "程序坞仍位于外接屏，召回未成功；请重试或在内建屏底部向下推鼠标。"
            }
            self.finishDockMove(message: message, restoreMouse: true)
        }
        moveTimer = timer
        timer.resume()
    }

    /// 成对取消召回计时器；只有用户未接管且屏幕配置仍有效时才把鼠标恢复到原坐标。
    /// 硬件切换、退出、关闭开关和用户输入均传入 false，避免恢复到过期位置或抢回鼠标。
    private func finishDockMove(message: String?, restoreMouse: Bool) {
        moveTimer?.cancel()
        moveTimer = nil
        if restoreMouse, !moveInterrupted, let location = savedMouseLocation {
            CGWarpMouseCursorPosition(location)
        }
        savedMouseLocation = nil
        moveInterrupted = false
        isMovingDock = false
        if let message {
            diagnosticText = message
            logger.notice("dock_recall_result result=\(message, privacy: .public)")
        }
    }

    /// 根据实际 Dock 矩形的完整屏幕归属返回检查结果，不用过滤计数推断屏幕锁定效果。
    /// AX 查询失败、跨屏动画中或显示器信息缺失时明确返回未知，不能猜成主屏或内建屏。
    /// 仅供用户按需诊断；屏幕保护自身仍使用缓存矩形，不在鼠标回调中调用本方法。
    private func inspectDockLocation() -> String {
        guard let displayID = dockDisplayID() else {
            return "暂时无法确认程序坞所在屏幕；事件计数不能代替屏幕检查。"
        }
        if CGDisplayIsBuiltin(displayID) != 0 {
            return "当前程序坞位于 MacBook 内建屏。"
        }
        return "当前程序坞位于外接屏，可点击“移回内建屏”召回。"
    }

    /// 通过 Dock 实际矩形确定完整归属；动画、隐藏或 AX 查询失败时返回未知，不推断成功。
    private func dockDisplayID() -> CGDirectDisplayID? {
        guard let frame = ScreenDetector.visibleDockFrame(),
              let screen = NSScreen.screens.first(where: { $0.frame.contains(frame) }),
              let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return number.uint32Value
    }

    /// 使用早于进程分发的公开事件接口；HID 层不可用时尝试会话层，不再使用过晚的 PSN 过滤。
    /// 普通移动与三类拖拽共用边缘修正；点击、松键和滚轮仅用于取消召回，始终原样放行。
    private func installEventTap(dock: NSRunningApplication, zones: [CGRect]) {
        removeEventTap()
        let types: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                    .leftMouseUp, .rightMouseUp, .otherMouseUp, .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        var createdTap: CFMachPort?
        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            createdTap = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.eventCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            )
            if createdTap != nil {
                eventTapLocation = location == .cghidEventTap ? "HID" : "会话"
                break
            }
        }
        guard let tap = createdTap else {
            setState("系统未能创建屏幕边缘监听，请检查辅助功能权限后重试", retry: true)
            return
        }
        guard !dock.isTerminated,
              let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
            CFMachPortInvalidate(tap)
            setState("程序坞进程正在切换，请重试", retry: true)
            return
        }
        eventTap = tap
        runLoopSource = source
        dockProcessID = dock.processIdentifier
        blockedZones = zones
        receivedEventCount = 0
        filteredEventCount = 0
        timeoutRecoveryCount = 0
        diagnosticText = ""
        filteringSuspended = false
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        guard CGEvent.tapIsEnabled(tap: tap) else {
            removeEventTap()
            setState("屏幕边缘监听未能启用，请重试", retry: true)
            return
        }
        setState("屏幕边缘保护已启用")
    }

    /// 普通回调只累计计数、比较缓存矩形并修正底边坐标；不读屏幕、偏好、AX，不逐次写日志。
    /// 停用通知仅做有界恢复；用户主动停用或重复超时时先放行，再异步清理端口。
    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            guard !filteringSuspended, let eventTap else { return Unmanaged.passUnretained(event) }
            if type == .tapDisabledByTimeout, timeoutRecoveryCount < 2 {
                timeoutRecoveryCount += 1
                CGEvent.tapEnable(tap: eventTap, enable: true)
                if CGEvent.tapIsEnabled(tap: eventTap) { return Unmanaged.passUnretained(event) }
            }
            filteringSuspended = true
            let requestedGeneration = eventTapGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.enabled, self.eventTapGeneration == requestedGeneration else { return }
                self.suspend(reason: "程序坞监听已被系统停用，请重试")
                self.canRetry = true
            }
            return Unmanaged.passUnretained(event)
        }
        guard !filteringSuspended else { return Unmanaged.passUnretained(event) }
        if event.getIntegerValueField(.eventSourceUserData) == Self.moveEventMarker {
            return Unmanaged.passUnretained(event)
        }
        if isMovingDock, !moveInterrupted {
            moveInterrupted = true
            DispatchQueue.main.async { [weak self] in
                guard let self, self.moveInterrupted else { return }
                self.finishDockMove(message: "已停止召回，鼠标已交还给你；可再次点击移回内建屏", restoreMouse: false)
            }
        }
        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged: break
        default:
            return Unmanaged.passUnretained(event)
        }
        receivedEventCount &+= 1
        let point = event.location
        for zone in blockedZones where zone.contains(point) {
            filteredEventCount &+= 1
            event.location = CGPoint(x: point.x, y: zone.minY - 1)
            event.setIntegerValueField(.mouseEventDeltaY, value: 0)
            return Unmanaged.passUnretained(event)
        }
        return Unmanaged.passUnretained(event)
    }

    /// 移除事件源并使端口失效；先放行并清空缓存，保证关闭或硬件切换后不会继续过滤。
    private func removeEventTap() {
        finishDockMove(message: nil, restoreMouse: false)
        eventTapGeneration &+= 1
        filteringSuspended = true
        blockedZones = []
        builtInDisplayID = nil
        builtInTriggerPoint = nil
        canMoveDock = false
        if !diagnosticText.isEmpty { diagnosticText = "" }
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            CFMachPortInvalidate(eventTap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            CFRunLoopSourceInvalidate(runLoopSource)
        }
        runLoopSource = nil
        eventTap = nil
        dockProcessID = nil
    }

    /// 只响应 Dock 的启停；其他应用的通知立即返回，Dock 退出时停止召回并暂停边缘监听。
    @objc private func dockProcessChanged(_ notification: Notification) {
        guard enabled,
              let application = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              application.bundleIdentifier == "com.apple.dock" else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            guard dockProcessID == application.processIdentifier else { return }
            suspend(reason: "程序坞已退出，正在等待重新启动…")
        }
        onNeedsRefresh?()
    }

    /// 发布变化后的状态并记录一次元数据；相同状态重复出现时不唤醒设置视图或写重复日志。
    private func setState(_ text: String, needsPermission: Bool = false, retry: Bool = false) {
        if needsAccessibilityPermission != needsPermission { needsAccessibilityPermission = needsPermission }
        if canRetry != retry { canRetry = retry }
        guard statusText != text else { return }
        statusText = text
        logger.notice("dock_display_lock_state state=\(text, privacy: .public) pid=\(self.dockProcessID ?? 0)")
    }

    /// 计算外接屏独立底边，剔除与其他屏相接的区段；内建屏即使不是主屏也始终不被过滤。
    /// 区段裁剪只在配置事件后执行，鼠标回调直接使用结果数组。
    private static func externalBottomZones(
        displays: [(id: CGDirectDisplayID, frame: CGRect)]
    ) -> [CGRect] {
        displays.filter { CGDisplayIsBuiltin($0.id) == 0 }.flatMap {
            independentBottomZones(for: $0, displays: displays)
        }
    }

    /// 计算任一屏幕没有与邻屏相接的底边区段，同时供外接屏保护和内建屏召回使用。
    /// 使用统一 Quartz 坐标和半点邻接容差，保留上下排列屏幕之间正常的鼠标通道。
    private static func independentBottomZones(
        for display: (id: CGDirectDisplayID, frame: CGRect),
        displays: [(id: CGDirectDisplayID, frame: CGRect)]
    ) -> [CGRect] {
        var segments = [(display.frame.minX, display.frame.maxX)]
        for neighbor in displays where neighbor.id != display.id
            && abs(neighbor.frame.minY - display.frame.maxY) <= 0.5 {
            segments = segments.flatMap { start, end -> [(CGFloat, CGFloat)] in
                let overlapStart = max(start, neighbor.frame.minX)
                let overlapEnd = min(end, neighbor.frame.maxX)
                guard overlapEnd > overlapStart else { return [(start, end)] }
                var remainder: [(CGFloat, CGFloat)] = []
                if overlapStart > start { remainder.append((start, overlapStart)) }
                if overlapEnd < end { remainder.append((overlapEnd, end)) }
                return remainder
            }
        }
        return segments.map { start, end in
            CGRect(x: start, y: display.frame.maxY - edgeDepth, width: end - start, height: edgeDepth)
        }
    }
}
