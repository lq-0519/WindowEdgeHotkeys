import Foundation // 使用偏好序列化、唯一标识及屏幕矩形类型。

/// 保存屏幕身份和可读名称，规则匹配使用身份，拔线后仍可用名称展示原配置。
struct AppLayoutDisplay: Codable, Equatable, Identifiable { // 手动布局、屏幕快照和设置列表使用同一屏幕标识。
    let id: String // 优先保存系统显示器 UUID，系统缺少标识时才回退到名称。
    let name: String // 记录选择时的系统显示名称，供离线编辑使用。

    /// 优先显示当前系统名称，同名屏按系统排列顺序编号，离线屏保留保存时的名称。
    func label(in connected: [Self]) -> String { // 列表和编辑器共用同一种屏幕标注方式。
        guard let index = connected.firstIndex(where: { $0.id == id }) else { return "\(name)（未连接）" } // 保留已拔下的显示器。
        let currentName = connected[index].name // 采用最新的本地化名称。
        if connected.contains(where: { $0.id != id && $0.name == currentName }) { // 只在名称重复时附加序号。
            return "\(currentName)（显示器 \(index + 1)）" // 用屏幕排列序号区分同型号设备。
        } // 完成同名判断。
        return currentName // 唯一名称直接展示。
    } // 结束屏幕名称格式化。
} // 结束规则屏幕定义。

/// 每条规则独立保存四边占可用宽高的百分比，设置预览和实际窗口共用同一矩形计算。
struct WindowMargins: Codable, Equatable { // 将四边作为整体校验和保存。
    var top: Double = 0 // 顶部留出可用高度的百分比。
    var bottom: Double = 0 // 底部留出可用高度的百分比。
    var left: Double = 0 // 左侧留出可用宽度的百分比。
    var right: Double = 0 // 右侧留出可用宽度的百分比。

    /// 拒绝负数、非有限值及会让窗口没有剩余宽高的相对边组合。
    var isValid: Bool { // 确保保存和读取时使用相同的四边约束。
        [top, bottom, left, right].allSatisfy { $0.isFinite && $0 >= 0 } // 各方向必须是有限的非负数字。
            && top + bottom < 100 && left + right < 100 // 每个轴都要给实际窗口留出空间。
    } // 结束边距有效性检查。

    /// 在以左下角为原点的 Cocoa 可用区域内扣除四边；极小目标至少保留一个逻辑点供窗口系统取整。
    func windowFrame(in area: CGRect) -> CGRect { // 同一算法适用于跨屏坐标和预览中的局部坐标。
        let width = min(area.width, max(1, area.width * (100 - left - right) / 100)) // 左右按可用宽度计算。
        let height = min(area.height, max(1, area.height * (100 - top - bottom) / 100)) // 上下按可用高度计算。
        let x = min(area.maxX - width, area.minX + area.width * left / 100) // 保留下限时也保证右边界在屏内。
        let y = min(area.maxY - height, area.minY + area.height * bottom / 100) // 从可用区底部向上计算窗口原点。
        return CGRect(x: x, y: y, width: width, height: height) // 返回可直接交给窗口布局的矩形。
    } // 结束四边目标计算。

    /// 用本地小数符号显示百分数，列表和编辑初值都保留最多两位小数。
    static func text(_ value: Double) -> String { // 避免将整数边距显示为带尾零的小数。
        value.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) // 保留用户输入的有效精度。
    } // 结束百分数格式化。
} // 结束四边边距定义。

/// 多个应用在一块目标显示器上共享一套边距，修改成员或布局时保留规则自身的标识。
struct AppLayoutRule: Codable, Identifiable { // 一组应用只保存一条布局记录。
    let id: UUID // 新增时生成一次，读取旧规则时沿用原标识。
    var apps: [ExcludedApp] = [] // 按添加顺序保存成员，使用应用标识去重和匹配。
    var display: AppLayoutDisplay // 只有目标屏幕匹配该标识时才使用此规则。
    var margins: WindowMargins // 所有成员引用这组边距，编辑后一起生效。

    /// 新建与恢复偏好都经过同一入口，保留显示器、边距及每个应用第一次出现的顺序。
    init(id: UUID = UUID(), apps: [ExcludedApp], display: AppLayoutDisplay, margins: WindowMargins = WindowMargins()) { // 新规则默认四边贴齐。
        self.id = id // 恢复偏好时沿用已有规则标识。
        self.display = display // 保留整组应用共同使用的目标屏。
        self.margins = margins // 设置该组唯一的一份边距。
        addApplications(apps) // 统一去除重复选择的应用。
    } // 完成规则初始化。

    /// 将新选择的应用追加到现有成员之后，重复选择同一个应用或它的副本都只保留一次。
    mutating func addApplications(_ selected: [ExcludedApp]) { // 新建、编辑和解码共用同一种去重方式。
        var knownIDs = Set(apps.map(\.bundleID)) // 应用名称可能变化，按系统标识判重。
        apps.append(contentsOf: selected.filter { knownIDs.insert($0.bundleID).inserted }) // 保持选择顺序并跳过已有标识。
    } // 完成成员追加。

    /// 旧版只保存单个应用字段，新版编码由 Codable 合成，仅写入当前模型的应用数组。
    private enum LegacyKeys: String, CodingKey { // 仅用于读取 0.1.4 保存的规则。
        case app // 对应旧记录的单个应用对象。
    } // 结束旧版字段定义。

    /// 优先读取成员数组，旧记录按单成员规则打开，保留原标识、屏幕和全部边距。
    init(from decoder: Decoder) throws { // 允许新旧两种记录共存于同一份偏好数组。
        let values = try decoder.container(keyedBy: CodingKeys.self) // 使用当前字段读取共享布局。
        let apps: [ExcludedApp] // 两种存储结构最终统一为有序成员列表。
        if values.contains(.apps) { // 新版规则直接读取成员数组。
            apps = try values.decode([ExcludedApp].self, forKey: .apps) // 保留全部共享该规则的应用。
        } else { // 旧版只有一个应用对象。
            let legacy = try decoder.container(keyedBy: LegacyKeys.self) // 单独读取旧字段，避免保存时重复写入。
            apps = [try legacy.decode(ExcludedApp.self, forKey: .app)] // 原应用成为这条规则的首位成员。
        } // 完成应用成员格式转换。
        try self.init(id: values.decode(UUID.self, forKey: .id), apps: apps, // 允许直接编辑升级前已有的规则。
                      display: values.decode(AppLayoutDisplay.self, forKey: .display), // 保留原目标显示器。
                      margins: values.decode(WindowMargins.self, forKey: .margins)) // 保留所有已保存的百分比。
    } // 完成兼容解码。
} // 结束应用布局规则定义。
