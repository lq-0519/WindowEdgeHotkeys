import Carbon
import Foundation

enum HotKeyAction: Hashable, CaseIterable {
    case smartLayout
    /// 把前台窗口移到鼠标所在屏，保留窗口宽度并铺满可用高度。
    case maximizeHeight
}

final class HotKeyManager {
    var onHotKey: ((HotKeyAction) -> Void)?

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var actionByHotKeyID: [UInt32: HotKeyAction] = [:]
    private var nextHotKeyID: UInt32 = 1
    private var eventHandlerRef: EventHandlerRef?

    init() {
        Self.shared = self
        installHandlerIfNeeded()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(preferencesChanged),
            name: .hotKeyPreferencesDidChange,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
    }

    func registerDefaultHotKeys() {
        reloadHotKeys()
    }

    /// 注册成功后才建立事件到动作的映射；失败返回给设置页，便于重新录制被占用的组合键。
    private func register(action: HotKeyAction, keyCode: UInt32, modifiers: UInt32) -> Bool {
        var hotKeyRef: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(Self.signature), id: nextHotKeyID)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr, let hotKeyRef else { return false }
        actionByHotKeyID[nextHotKeyID] = action
        nextHotKeyID += 1
        hotKeyRefs.append(hotKeyRef)
        return true
    }

    @objc private func preferencesChanged() {
        reloadHotKeys()
    }

    private func reloadHotKeys() {
        for ref in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        actionByHotKeyID.removeAll()
        nextHotKeyID = 1
        let prefs = HotKeyPreferences.shared
        // 录制期间释放已有全局绑定，使按下另一个动作的组合键也能进入录制控件。
        guard prefs.recordingAction == nil else { return }
        var registered = Set<HotKeySetting>()
        var unavailable = Set<HotKeyAction>()
        for action in HotKeyAction.allCases {
            let setting = prefs.setting(for: action)
            // 升级前保存的智能布局快捷键可能等于新增动作的默认值，优先注册原有动作。
            if !registered.contains(setting), register(action: action, keyCode: setting.keyCode, modifiers: setting.modifiers) {
                registered.insert(setting)
            } else {
                unavailable.insert(action)
            }
        }
        prefs.unavailableActions = unavailable
    }

    private func handleHotKeyPressed(id: UInt32) {
        guard let action = actionByHotKeyID[id] else { return }
        onHotKey?(action)
    }

    private func installHandlerIfNeeded() {
        if eventHandlerRef != nil { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.hotKeyHandler,
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        if status != noErr {
            eventHandlerRef = nil
        }
    }

    private static let signature: UInt32 = 0x5745484B
    private static weak var shared: HotKeyManager?

    private static let hotKeyHandler: EventHandlerUPP = { _, event, _ in
        guard let event else { return noErr }
        var hotKeyID = EventHotKeyID()
        var actualSize: Int = 0
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            &actualSize,
            &hotKeyID
        )
        guard status == noErr else { return noErr }
        guard hotKeyID.signature == OSType(signature) else { return noErr }
        shared?.handleHotKeyPressed(id: hotKeyID.id)
        return noErr
    }
}
