import AppKit // 读取当前显示器并监听屏幕连接状态。
import SwiftUI // 构建应用布局规则列表、编辑表单和窗口预览。

/// 在通用留白下展示每个应用的分屏规则，并用独立草稿编辑，取消后保留原偏好。
struct AppLayoutRulesSetting: View { // 承载规则的添加、修改及删除入口。
    @ObservedObject var prefs: HotKeyPreferences // 列表与窗口布局共享同一偏好对象。
    @State private var connected = NSScreen.screens.map(ScreenDetector.ruleDisplay(for:)) // 保存按系统顺序列出的当前屏幕。
    @State private var editing: AppLayoutRule? // 有草稿时弹出编辑面板，关闭时由系统清空。

    /// 按保存顺序列出应用、屏幕和四边比例，屏幕热插拔时即时刷新可选项。
    var body: some View { // 提供规则列表及独立编辑面板。
        VStack(alignment: .leading, spacing: 8) { // 将规则操作与实际配置集中展示。
            HStack { // 标题和添加操作同排显示。
                Text("应用布局规则").font(.headline) // 标记此处配置应用专属留白。
                Spacer() // 将添加入口推到设置行右侧。
                Button("添加规则…") { // 先选择应用，再打开它的分屏设置。
                    guard let app = AppPicker.pickApplications(allowsMultipleSelection: false).first, // 新规则对应一个应用。
                          let display = connected.first(where: { prefs.appLayoutRule(for: app.bundleID, on: $0) == nil }) ?? connected.first else { return } // 优先选中尚未配置的屏幕。
                    editing = AppLayoutRule(app: app, display: display) // 新草稿从四边零留白开始。
                }.disabled(connected.isEmpty) // 仅在有可用屏幕时新建规则。
            } // 结束列表标题行。
            Text("智能布局按鼠标所在屏匹配规则。排除的应用优先，其余应用先用专属规则，再用始终全屏或通用留白。") // 说明选择目标屏和匹配规则的顺序。
                .font(.caption).foregroundColor(.secondary) // 辅助说明采用次要样式。
            ForEach(prefs.appLayoutRules) { rule in // 一个应用在不同显示器上可以各有一行。
                HStack(spacing: 8) { // 摘要、编辑和删除对应同一条记录。
                    VStack(alignment: .leading, spacing: 2) { // 第一行显示匹配条件，第二行显示边距。
                        Text("\(rule.app.name) · \(rule.display.label(in: connected))") // 屏幕断开后保留名称并标记未连接。
                        Text("上 \(WindowMargins.text(rule.margins.top))%　下 \(WindowMargins.text(rule.margins.bottom))%　左 \(WindowMargins.text(rule.margins.left))%　右 \(WindowMargins.text(rule.margins.right))%") // 直接展示四边已保存的百分数。
                            .font(.caption).foregroundColor(.secondary) // 将数值摘要与应用名称分层。
                    } // 结束规则摘要。
                    Spacer() // 让操作按钮右对齐。
                    Button("编辑…") { editing = rule } // 建立现有规则的编辑草稿。
                    Button("删除") { prefs.removeAppLayoutRule(rule) } // 只移除该应用在这一块屏上的规则。
                } // 结束一条规则。
            } // 结束规则列表。
        } // 结束应用规则设置区。
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in // 跟踪插拔及屏幕排列变化。
            connected = NSScreen.screens.map(ScreenDetector.ruleDisplay(for:)) // 刷新已连接显示器和离线标记。
        } // 结束屏幕监听。
        .sheet(item: $editing) { rule in // 每次打开以选中的规则初始化表单。
            AppLayoutRuleEditor(rule: rule, prefs: prefs, connected: $connected) // 将屏幕变更同步到打开的表单。
        } // 结束编辑面板。
    } // 结束规则列表视图。
} // 结束应用规则设置区定义。

/// 编辑一个应用与一块屏的边距；保留正在输入的小数字符串，所有字段有效后才允许保存。
private struct AppLayoutRuleEditor: View { // 草稿不直接写偏好或移动真实窗口。
    @Environment(\.dismiss) private var dismiss // 保存成功或取消时关闭当前编辑面板。
    @ObservedObject var prefs: HotKeyPreferences // 用于检查重复组合和保存最终规则。
    @Binding var connected: [AppLayoutDisplay] // 列表收到插拔通知后同步更新可选屏幕。
    @State private var draft: AppLayoutRule // 保留草稿的应用、显示器及原始规则标识。
    @State private var fields: [MarginDirection: String] // 原样保存四个输入框中的文本，支持连续输入小数。
    @State private var saveFailed = false // 只有持久化失败时才展示提示。

    /// 从选中的规则生成独立草稿，将已保存的零和小数转换为可继续修改的文本。
    init(rule: AppLayoutRule, prefs: HotKeyPreferences, connected: Binding<[AppLayoutDisplay]>) { // 新增和编辑使用相同表单。
        self.prefs = prefs // 使用设置页的偏好对象。
        _connected = connected // 保持显示器列表与父视图同步。
        _draft = State(initialValue: rule) // 取消编辑时原记录不受影响。
        _fields = State(initialValue: [.top: WindowMargins.text(rule.margins.top), .bottom: WindowMargins.text(rule.margins.bottom), // 恢复垂直方向输入。
                                       .left: WindowMargins.text(rule.margins.left), .right: WindowMargins.text(rule.margins.right)]) // 恢复水平方向输入。
    } // 完成草稿初始化。

    /// 允许用户继续编辑当前已断开的显示器，同时也可切换到在线的其他显示器。
    private var displays: [AppLayoutDisplay] { // 保证选择框始终包含草稿中选中的项目。
        connected.contains(where: { $0.id == draft.display.id }) ? connected : connected + [draft.display] // 已保存的离线屏仅显示一次。
    } // 结束可选屏幕集合。

    /// 根据所选屏当前可用区域的宽高比绘图，已断开时用横屏示意四边占比。
    private var previewAspectRatio: CGFloat { // 只读取系统可用区域，编辑输入时无需访问程序坞辅助功能接口。
        guard let area = NSScreen.screens.first(where: { ScreenDetector.ruleDisplay(for: $0).id == draft.display.id })?.visibleFrame, // 查找草稿选中的在线屏幕。
              area.width > 0, area.height > 0 else { return 16.0 / 9.0 } // 离线或切屏期间保留有效的示意外框。
        return area.width / area.height // 竖屏和超宽屏均按自己的宽高比展示。
    } // 结束示意屏幕比例计算。

    /// 接受当地小数符号和小数点，最多两位小数；空白、负数和混入的其他字符均保持为无效草稿。
    private func percent(_ direction: MarginDirection) -> Double? { // 对所有方向使用同一输入规范。
        let value = (fields[direction] ?? "").trimmingCharacters(in: .whitespacesAndNewlines) // 忽略粘贴数字时带入的首尾空白。
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".") // 归一化系统的小数符号。
        guard value.range(of: #"^(?:[0-9]+(?:\.[0-9]{0,2})?|\.[0-9]{1,2})$"#, options: .regularExpression) != nil else { return nil } // 拒绝千分位、科学记数及多余字符。
        return Double(value) // 保留原有百分数，范围由四边统一检查。
    } // 结束单项解析。

    /// 四个文本都能解析时才生成数值草稿，供输入提示、预览和保存共同使用。
    private var margins: WindowMargins? { // 任一文本非法时避免误用旧值。
        guard let top = percent(.top), let bottom = percent(.bottom), let left = percent(.left), let right = percent(.right) else { return nil } // 一起读取四个数值。
        return WindowMargins(top: top, bottom: bottom, left: left, right: right) // 相对边之和随后由模型统一判断。
    } // 结束边距草稿读取。

    /// 返回阻止保存的原因，重复检查排除当前草稿自身，可以覆盖同一记录的旧值。
    private var validationMessage: String? { // 只显示当前最先需要处理的问题。
        guard let margins else { return "请输入非负百分数，最多保留两位小数。" } // 标明每个输入框的精度要求。
        guard margins.isValid else { return "左右边距之和、上下边距之和都须小于 100%。" } // 保证同轴上仍有窗口可用空间。
        if let other = prefs.appLayoutRule(for: draft.app.bundleID, on: draft.display), other.id != draft.id { // 防止覆盖其他记录。
            return "这个应用在此显示器已有规则，请在列表中编辑原规则。" // 给出修正重复组合的入口。
        } // 完成冲突检查。
        return nil // 允许提交当前草稿。
    } // 结束输入校验。

    /// 展示应用、显示器、四边输入及布局示意；按确定或回车时一次保存有效草稿。
    var body: some View { // 编辑器在独立面板内展示。
        VStack(alignment: .leading, spacing: 14) { // 为匹配条件、边距和操作保留间距。
            Text("应用布局规则").font(.headline) // 标明当前正在编辑的设置。
            HStack { // 展示并支持重新选择规则的应用。
                Text("应用") // 标明当前匹配的应用。
                Text(draft.app.name) // 使用应用选择器读取的可见名称。
                Spacer() // 将应用选择入口放到右侧。
                Button("选择应用…") { // 允许修改已建立规则的匹配对象。
                    if let app = AppPicker.pickApplications(allowsMultipleSelection: false).first { draft.app = app } // 取消选择时保留原应用。
                } // 结束应用选择按钮。
            } // 结束应用行。
            Picker("显示器", selection: Binding(get: { draft.display.id }, set: { id in // 只在用户切换选项时替换屏幕标识。
                if let display = displays.first(where: { $0.id == id }) { draft.display = display } // 保存显示名称供拔线后使用。
            })) { // 每个选项使用可持久化的屏幕标识。
                ForEach(displays) { display in Text(display.label(in: connected)).tag(display.id) } // 标明离线显示器并区分同名屏。
            } // 结束目标显示器选择。
            HStack(spacing: 12) { // 将四个方向并列，便于对照预览调整。
                ForEach([MarginDirection.top, .bottom, .left, .right], id: \.self) { direction in // 按上下左右展示字段。
                    VStack(alignment: .leading, spacing: 4) { // 让每个数值与对应方向成组。
                        Text("\(direction.title)（%）").font(.caption) // 标明该值的方向和百分比单位。
                        TextField(direction.title, text: Binding(get: { fields[direction] ?? "" }, set: { fields[direction] = $0 })) // 允许用户逐字输入小数。
                            .textFieldStyle(.roundedBorder) // 使用系统数字输入外观。
                    } // 结束一个方向的输入。
                } // 结束四边输入集合。
            } // 结束输入行。
            Text("可用区域内的窗口预览").font(.caption).foregroundColor(.secondary) // 预览的外框代表已避开菜单栏与程序坞的可用区域。
            GeometryReader { geometry in // 读取示意区域大小以复用实际窗口的坐标计算。
                ZStack(alignment: .topLeading) { // 从画面顶部绘制 Cocoa 计算出的窗口。
                    Rectangle().fill(Color.secondary.opacity(0.12)) // 以中性色标明四周留白。
                    if let margins, margins.isValid { // 仅显示能实际保存的矩形。
                        let rect = margins.windowFrame(in: CGRect(origin: .zero, size: geometry.size)) // 和智能布局使用同一计算。
                        Rectangle().fill(Color.accentColor.opacity(0.35)) // 着色区域表示应用窗口。
                            .frame(width: rect.width, height: rect.height) // 应用扣除四边后的比例。
                            .offset(x: rect.minX, y: geometry.size.height - rect.maxY) // 将 Cocoa 底部原点换算为预览顶部原点。
                    } // 结束有效预览。
                }.accessibilityLabel("窗口预览") // 辅助功能用户也可从四个已标记的输入框读取具体比例。
            }.aspectRatio(previewAspectRatio, contentMode: .fit) // 外框随所选显示器的形状变化。
                .frame(maxWidth: .infinity).frame(height: 128) // 在固定预览区内居中，保持输入表单稳定。
            if let validationMessage { Text(validationMessage).font(.caption).foregroundColor(.red) } // 就近告知无法保存的原因。
            HStack { // 将取消和保存操作放在面板右下角。
                Spacer() // 右对齐操作按钮。
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction) // 放弃草稿，保留已存设置。
                Button("保存") { // 写入当前组合的完整四边配置。
                    guard let margins, validationMessage == nil else { return } // 回车和点击都执行相同校验。
                    draft.margins = margins // 将刚输入的有效数值写入草稿。
                    if prefs.saveAppLayoutRule(draft) { dismiss() } else { saveFailed = true } // 成功后关闭，失败保留输入。
                }.keyboardShortcut(.defaultAction).disabled(validationMessage != nil) // 有错误时禁用回车及保存。
            } // 结束操作行。
        }.padding(20).frame(width: 470) // 编辑面板适配现有设置窗口的最小宽度。
        .alert("未能保存布局规则", isPresented: $saveFailed) { Button("好") {} } // 写入失败时继续保留可修改草稿。
    } // 结束布局编辑器视图。
} // 结束应用布局规则编辑面板。
