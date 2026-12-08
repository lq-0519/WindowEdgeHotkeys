import Foundation
import Carbon

struct HotKeySetting: Hashable {
    var keyCode: UInt32
    var modifiers: UInt32
}

/// 应用选择器、应用名单及布局规则共用的应用引用。
/// 用 bundleID 作唯一键（稳定、不受语言/改名影响），name 仅用于展示。
struct ExcludedApp: Codable, Identifiable, Equatable {
    var bundleID: String
    var name: String

    var id: String { bundleID }
}

/// 指定显示器上需要留白的一侧；原始值用于持久化，显示名称变化不会影响已保存的方向。
enum MarginDirection: String, CaseIterable {
    /// 左侧留白，窗口右边缘贴住可用区域右侧。
    case left
    /// 上方留白，窗口下边缘贴住可用区域底部。
    case top
    /// 右侧留白，窗口左边缘贴住可用区域左侧。
    case right
    /// 下方留白，窗口上边缘贴住可用区域顶部。
    case bottom

    /// 设置页展示的方向名称，表示空白所在的一侧。
    var title: String {
        switch self {
        case .left: return "左边距"
        case .top: return "上边距"
        case .right: return "右边距"
        case .bottom: return "下边距"
        }
    }

    /// 百分比对应的可用区域尺寸：左右按宽度，上下按高度。
    var dimensionTitle: String {
        switch self {
        case .left, .right: return "宽度"
        case .top, .bottom: return "高度"
        }
    }
}

extension HotKeyAction {
    var title: String {
        switch self {
        case .smartLayout:
            return "智能布局（按鼠标所在屏）"
        case .maximizeHeight:
            return "最大化高度"
        }
    }

    var defaultSetting: HotKeySetting {
        switch self {
        case .smartLayout:
            return HotKeySetting(keyCode: UInt32(kVK_Return), modifiers: UInt32(cmdKey | optionKey | controlKey))
        case .maximizeHeight:
            return HotKeySetting(keyCode: UInt32(kVK_UpArrow), modifiers: UInt32(cmdKey | optionKey | controlKey))
        }
    }

    var keyCodeKey: String {
        "hotkey.\(storageKey).keyCode"
    }

    var modifiersKey: String {
        "hotkey.\(storageKey).modifiers"
    }

    private var storageKey: String {
        switch self {
        case .smartLayout:
            return "smartLayout"
        case .maximizeHeight:
            return "maximizeHeight"
        }
    }
}

extension Notification.Name {
    static let hotKeyPreferencesDidChange = Notification.Name("hotKeyPreferencesDidChange")
    /// 任一程序坞自动调整开关已保存；独立通知避免重新注册窗口快捷键。
    static let dockAutomationPreferenceDidChange = Notification.Name("dockAutomationPreferenceDidChange")
}

final class HotKeyPreferences: ObservableObject {
    static let shared = HotKeyPreferences()

    /// 滑块、数字输入、配置读取和窗口布局共用的百分比范围，至少保留 10% 的可用尺寸。
    static let marginPercentRange: ClosedRange<Double> = 0...90
    /// 新安装或配置数值无效时采用的留白百分比；旧版有效配置优先保留。
    static let defaultMarginPercent: Double = 10

    @Published private(set) var settings: [HotKeyAction: HotKeySetting] = [:]
    /// 两个录制控件共用的活动动作。开始时暂停全局快捷键，保存、取消或窗口失焦后恢复。
    @Published var recordingAction: HotKeyAction? {
        didSet {
            if oldValue != recordingAction {
                NotificationCenter.default.post(name: .hotKeyPreferencesDidChange, object: nil)
            }
        }
    }
    /// 本次全局注册未成功的动作，仅用于设置页提示，保留用户原有的按键配置。
    @Published var unavailableActions: Set<HotKeyAction> = []
    /// 留白方向；旧版没有此配置时默认为左侧，以保持升级前的布局。
    @Published private(set) var marginDirection: MarginDirection = .left
    /// 沿所选方向留出的百分比；左右以可用宽度为基准，上下以可用高度为基准。
    @Published private(set) var marginPercent: Double = HotKeyPreferences.defaultMarginPercent
    /// 「指定显示器」的名称（NSScreen.localizedName）。在它上面按配置留白，其它屏铺满可用区域。
    @Published private(set) var designatedDisplayName: String = ""
    /// 智能布局对这些应用只做跨屏移动，自动布局跳过它们；最大化高度独立执行。
    @Published private(set) var excludedApps: [ExcludedApp] = []
    /// 未命中应用布局规则时，这些应用会铺满目标屏幕的可用区域。
    @Published private(set) var alwaysFullscreenApps: [ExcludedApp] = []
    /// 每条记录可含多个共享边距的应用，同一应用在同一显示器上只归属一条规则。
    @Published private(set) var appLayoutRules: [AppLayoutRule] = [] // 变更后设置页即时刷新，下次布局读取最新结果。
    /// 是否根据笔记本开合盖和外接屏幕自动调整程序坞；沿用原配置键，保留已有开关选择。
    @Published private(set) var automaticallyPositionsDock: Bool = true
    /// 是否根据在线外接显示器自动控制程序坞隐藏；新功能默认关闭，避免升级后改变用户原有设置。
    @Published private(set) var automaticallyControlsDockAutohide: Bool = false

    private init() {
        loadAll()
    }

    func setting(for action: HotKeyAction) -> HotKeySetting {
        settings[action] ?? action.defaultSetting
    }

    /// 录制与恢复默认共用冲突检查。组合已分配给其他动作时保留原设置，并向调用方返回失败。
    func update(action: HotKeyAction, setting: HotKeySetting) -> Bool {
        guard !HotKeyAction.allCases.contains(where: { $0 != action && self.setting(for: $0) == setting }) else {
            return false
        }
        settings[action] = setting
        save(action: action, setting: setting)
        if recordingAction == nil {
            NotificationCenter.default.post(name: .hotKeyPreferencesDidChange, object: nil)
        }
        return true
    }

    private func loadAll() {
        var result: [HotKeyAction: HotKeySetting] = [:]
        for action in HotKeyAction.allCases {
            result[action] = loadSetting(for: action)
        }
        settings = result
        marginDirection = MarginDirection(rawValue: UserDefaults.standard.string(forKey: "marginDirection") ?? "") ?? .left
        marginPercent = loadMarginPercent()
        designatedDisplayName = UserDefaults.standard.string(forKey: "designatedDisplayName") ?? ""
        excludedApps = loadExcludedApps()
        alwaysFullscreenApps = loadAppList(forKey: "alwaysFullscreenApps")
        if let data = UserDefaults.standard.data(forKey: "appLayoutRules"), // 新偏好独立保存，兼容已有的单边留白配置。
           let rules = try? JSONDecoder().decode([AppLayoutRule].self, from: data) { // 恢复规则顺序和编辑标识。
            appLayoutRules = rules.filter { !$0.apps.isEmpty && $0.margins.isValid } // 仅恢复包含成员且边距有效的规则。
        } // 完成规则恢复。
        automaticallyPositionsDock = UserDefaults.standard.object(forKey: "automaticallyPositionsDock") as? Bool ?? true
        automaticallyControlsDockAutohide =
            UserDefaults.standard.object(forKey: "automaticallyControlsDockAutohide") as? Bool ?? false
    }

    /// 保存程序坞开关并立即通知控制器；明确保存 false，确保重启后不会重新开启。
    func updateAutomaticallyPositionsDock(_ enabled: Bool) {
        guard automaticallyPositionsDock != enabled else { return }
        automaticallyPositionsDock = enabled
        UserDefaults.standard.set(enabled, forKey: "automaticallyPositionsDock")
        NotificationCenter.default.post(name: .dockAutomationPreferenceDidChange, object: nil)
    }

    /// 保存外接显示器自动隐藏策略并立即通知控制器；关闭时保留程序坞当前的自动隐藏状态。
    func updateAutomaticallyControlsDockAutohide(_ enabled: Bool) {
        guard automaticallyControlsDockAutohide != enabled else { return }
        automaticallyControlsDockAutohide = enabled
        UserDefaults.standard.set(enabled, forKey: "automaticallyControlsDockAutohide")
        NotificationCenter.default.post(name: .dockAutomationPreferenceDidChange, object: nil)
    }

    private func loadSetting(for action: HotKeyAction) -> HotKeySetting {
        let defaults = UserDefaults.standard
        let keyCodeObj = defaults.object(forKey: action.keyCodeKey) as? NSNumber
        let modifiersObj = defaults.object(forKey: action.modifiersKey) as? NSNumber
        if let keyCodeObj, let modifiersObj {
            return HotKeySetting(keyCode: keyCodeObj.uint32Value, modifiers: modifiersObj.uint32Value)
        }
        return action.defaultSetting
    }

    private func save(action: HotKeyAction, setting: HotKeySetting) {
        let defaults = UserDefaults.standard
        defaults.set(setting.keyCode, forKey: action.keyCodeKey)
        defaults.set(setting.modifiers, forKey: action.modifiersKey)
    }

    /// 保存留白方向；下一次触发智能布局时读取，无需重新注册快捷键或重启应用。
    func updateMarginDirection(_ direction: MarginDirection) {
        marginDirection = direction
        UserDefaults.standard.set(direction.rawValue, forKey: "marginDirection")
    }

    /// 将输入约束到统一范围并保存，滑块和数字输入始终共享同一个实际生效值。
    func updateMarginPercent(_ value: Double) {
        let clamped = Self.clampedMarginPercent(value)
        marginPercent = clamped
        UserDefaults.standard.set(clamped, forKey: "marginPercent")
    }

    /// 为设置和布局提供相同的数值保护，避免非有限值进入窗口坐标计算。
    static func clampedMarginPercent(_ value: Double) -> Double {
        guard value.isFinite else { return defaultMarginPercent }
        return min(max(value, marginPercentRange.lowerBound), marginPercentRange.upperBound)
    }

    func updateDesignatedDisplayName(_ name: String) {
        designatedDisplayName = name
        UserDefaults.standard.set(name, forKey: "designatedDisplayName")
    }

    // MARK: - Excluded apps

    func isExcluded(bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return excludedApps.contains { $0.bundleID == bundleID }
    }

    func addExcludedApp(_ app: ExcludedApp) {
        guard !excludedApps.contains(where: { $0.bundleID == app.bundleID }) else { return }
        excludedApps.append(app)
        saveAppList(excludedApps, forKey: "excludedApps")
    }

    func removeExcludedApp(bundleID: String) {
        excludedApps.removeAll { $0.bundleID == bundleID }
        saveAppList(excludedApps, forKey: "excludedApps")
    }

    // MARK: - Always-fullscreen apps

    func isAlwaysFullscreen(bundleID: String?) -> Bool {
        guard let bundleID, !bundleID.isEmpty else { return false }
        return alwaysFullscreenApps.contains { $0.bundleID == bundleID }
    }

    func addAlwaysFullscreenApp(_ app: ExcludedApp) {
        guard !alwaysFullscreenApps.contains(where: { $0.bundleID == app.bundleID }) else { return }
        alwaysFullscreenApps.append(app)
        saveAppList(alwaysFullscreenApps, forKey: "alwaysFullscreenApps")
    }

    func removeAlwaysFullscreenApp(bundleID: String) {
        alwaysFullscreenApps.removeAll { $0.bundleID == bundleID }
        saveAppList(alwaysFullscreenApps, forKey: "alwaysFullscreenApps")
    }

    // MARK: - App list persistence

    /// 返回指定应用与目标屏的唯一规则；缺少应用标识或没有对应规则时交回原智能布局。
    func appLayoutRule(for bundleID: String?, on display: AppLayoutDisplay) -> AppLayoutRule? { // 两个条件均匹配才使用专属边距。
        guard let bundleID else { return nil } // 没有应用标识时沿用通用布局。
        return appLayoutRules.first { rule in // 手动快捷键和自动重排均按所在组获取共享边距。
            rule.display.id == display.id && rule.apps.contains { $0.bundleID == bundleID } // 屏幕一致且该应用是成员才命中。
        } // 结束匹配。
    } // 结束应用布局查询。

    /// 找出第一个已归属同屏其他规则的成员；新建时检查全部已有规则，编辑时允许保留自己的成员。
    func firstConflictingApp(in apps: [ExcludedApp], on display: AppLayoutDisplay, excluding ruleID: UUID? = nil) -> ExcludedApp? { // 界面提示和最终保存共用校验。
        apps.first { app in // 按选择顺序报告需要处理的冲突。
            guard let owner = appLayoutRule(for: app.bundleID, on: display) else { return false } // 该应用在此屏还未被使用。
            return owner.id != ruleID // 编辑现有规则时只拦截其他规则中的成员。
        } // 完成同屏归属检查。
    } // 结束冲突成员查询。

    /// 保存新增或编辑的规则，拒绝无效边距及重复的应用与显示器组合，编辑时保留原有顺序。
    func saveAppLayoutRule(_ rule: AppLayoutRule) -> Bool { // 返回保存结果供编辑窗口决定是否关闭。
        guard !rule.apps.isEmpty, rule.margins.isValid, // 规则必须包含成员并提供有效边距。
              firstConflictingApp(in: rule.apps, on: rule.display, excluding: rule.id) == nil else { return false } // 任一成员冲突都保留原有规则。
        var rules = appLayoutRules // 在新列表上完成整条修改再发布。
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { // 编辑已保存的规则。
            rules[index] = rule // 替换应用、目标屏及四边。
        } else { // 新规则放到列表末尾。
            rules.append(rule) // 保留其他规则的位置。
        } // 完成新增或替换。
        return persistAppLayoutRules(rules) // 统一写入并发布设置变更。
    } // 结束应用规则保存。

    /// 删除整条共享规则，组内所有应用在当前屏恢复后续匹配，其他屏幕的配置独立保存。
    func removeAppLayoutRule(_ rule: AppLayoutRule) { // 删除后该组合回到默认智能布局。
        _ = persistAppLayoutRules(appLayoutRules.filter { $0.id != rule.id }) // 发布已移除目标项的列表。
    } // 结束规则删除。

    /// 先编码整组规则再同时更新偏好和界面，编码失败时保留上次保存的内容。
    private func persistAppLayoutRules(_ rules: [AppLayoutRule]) -> Bool { // 增删改共用一个持久化入口。
        guard let data = try? JSONEncoder().encode(rules) else { return false } // 确认所有规则可以序列化。
        UserDefaults.standard.set(data, forKey: "appLayoutRules") // 使用独立键存储规则列表。
        appLayoutRules = rules // 使设置页和布局控制器看到同一份结果。
        return true // 通知调用方写入已完成。
    } // 结束规则持久化。

    private func loadExcludedApps() -> [ExcludedApp] {
        loadAppList(forKey: "excludedApps")
    }

    private func loadAppList(forKey key: String) -> [ExcludedApp] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([ExcludedApp].self, from: data)) ?? []
    }

    private func saveAppList(_ list: [ExcludedApp], forKey key: String) {
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// 优先读取通用百分比；首次升级回退到旧版左边距并写入新键，保留已有精度和有效的 0%。
    private func loadMarginPercent() -> Double {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "marginPercent") as? NSNumber
            ?? defaults.object(forKey: "leftMarginPercent") as? NSNumber
        let percent = Self.clampedMarginPercent(saved?.doubleValue ?? Self.defaultMarginPercent)
        defaults.set(percent, forKey: "marginPercent")
        return percent
    }
}
