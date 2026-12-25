import Cocoa
import SwiftUI

/// StatusBarMenuManager：以 AppKit 为底管理系统状态栏图标与浮窗
/// 实现功能：
/// 1. 左键点击状态栏图标：展开/收起以 SwiftUI 填充的 PopoverView 查词浮窗
/// 2. 右键点击状态栏图标：弹出原生系统菜单（不影响左键点击弹出查词浮窗）
/// 3. 功能开关项（划词取词、鼠标悬停取词）以“勾选/取消勾选”状态呈现，并持久化到 UserDefaults
/// 4. 分隔线隔开各业务开关
/// 5. 底部放置“退出应用”选项（带 Cmd+Q 提示），彻底退出整个应用进程
// 继承 NSObject 说明使用的是 macOS 传统的 AppKit 框架（命令式 UI）
class StatusBarMenuManager: NSObject {
  // 单例模式，确保全局唯一的状态栏菜单句柄
  static let shared = StatusBarMenuManager()

  // AppKit 原生状态栏图标对象
  // 保留强引用是必须的：NSStatusItem 一旦被 ARC 释放，状态栏图标会随之消失
  // （改用 popUp(positioning:at:in:) 后不再读写它的 menu 属性，但图标本身仍靠这个属性常驻）
  private var statusItem: NSStatusItem?
  // AppKit 原生气泡浮窗容器（内部填充 SwiftUI）
  private var popover = NSPopover()
  // NSHostingController 必须作为类属性强引用保留，否则 setup() 执行完后 ARC 会立即释放它
  // 导致 popover.contentViewController 变成悬空引用，进而使状态栏图标不响应甚至消失
  // 悬空引用：引用的内存被回收了 但指针本身没有被清指向一片虚无空间
  private var popoverHostingController: NSHostingController<PopoverView>?
  // NSMenu 是 macOS 原生 AppKit 框架中的菜单容器对象 屏幕顶部的主菜单栏、Dock 图标弹出的右键菜单，还是状态栏托盘图标的下拉菜单，底层都是 NSMenu
  private var contextMenu = NSMenu()

  // 持久化配置键名定义
  private enum PrefKeys {
    // 这种写法主要用于统一管理常量
    static let enableSelectionPick = "enable_selection_pick"
    static let enableHoverPick = "enable_hover_pick"
  }

  // 菜单项标签定义
  // 用标签定位菜单项，替代 items[0]/items[1]/items[2] 这类硬编码下标：
  // 以后在菜单中间插入新项、调整顺序或增删分隔线，都不会让勾选态串到别的项上
  // 从 1 开始编号：NSMenuItem 未显式设置 tag 时默认是 0，避开 0 以免与“无标签”混淆
  private enum MenuTag: Int {
    // 标准枚举 可以当类型传递
    case selectionPick = 1
    case hoverPick = 2
  }

  // 菜单项右侧显示的操作方式提示（纯展示，不绑定任何按键）
  // ⌘ Command  ⌥ Option  ⌃ Control  ⇧ Shift
  private enum MenuHint {
    static let selectionPick = "鼠标拖选"
    static let hoverPick = "轻按 ⌥"
    static let quit = "⌘Q"
  }

  // 功能开关状态（绑定系统 UserDefaults，支持与 Flutter 共享）
  var isSelectionPickEnabled: Bool {
    // object 同localStorage的getItem
    get { UserDefaults.standard.object(forKey: PrefKeys.enableSelectionPick) as? Bool ?? true }
    // set 完整写法
    set(val) {
      UserDefaults.standard.set(val, forKey: PrefKeys.enableSelectionPick)
    }
  }

  var isHoverPickEnabled: Bool {
    get { UserDefaults.standard.object(forKey: PrefKeys.enableHoverPick) as? Bool ?? false }
    // set 简写
    set { UserDefaults.standard.set(newValue, forKey: PrefKeys.enableHoverPick) }
  }

  // 单例模式 隐藏起构造函数 由前面StatusBarMenuManager()调用
  private override init() {
    super.init()
  }

  // 初始化绑定
  /// 启动配置：以 AppKit 为底创建状态栏图标，配置 NSPopover（由 SwiftUI 填充）和右键菜单
  func setup() {
    // 1. 创建 AppKit 原生状态栏条目
    // squareLength = 正方形宽度，适合只放图标；variableLength = 由内容自动决定宽度
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    self.statusItem = item

    print("[StatusBar] statusItem created: \(item)")
    print("[StatusBar] button: \(String(describing: item.button))")

    if let button = item.button {
      let icon = NSImage(
        systemSymbolName: "character.book.closed",
        accessibilityDescription: "Translator"
      )
      print("[StatusBar] icon from systemSymbolName: \(String(describing: icon))")

      if let icon = icon {
        // 正常情况：用 SF Symbol 图标，设为 template 模式以适配 macOS 深色/浅色外观
        icon.isTemplate = true
        button.image = icon
      } else {
        // 兜底：SF Symbol 加载失败时，用文字代替确保图标可见
        button.title = "译"
      }

      button.target = self
      button.action = #selector(handleStatusItemClick(_:))
      // 开启支持响应左键和右键抬起事件
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    } else {
      print("[StatusBar] ⚠️ button is nil！状态栏条目创建失败")
    }

    // 2. 配置 AppKit 浮窗容器 (NSPopover)
    popover.behavior = .transient  // 点击浮窗外部区域时系统自动平滑收起
    popover.animates = true

    // 【以 AppKit 为底，SwiftUI 填充】：使用 NSHostingController 将纯 SwiftUI 编写的 PopoverView 挂载入 AppKit 浮窗中
    let hostingController = NSHostingController(
      rootView: PopoverView(onClose: { [weak self] in
        self?.closePopover()
      })
    )
    // 没有这个会导致NSPopover显示时获取不到真实尺寸 然后因为AppKit坐标原点在左下角 导致swiftUI自适应缩小时顶部空出来
    // 加了这句就使先计算swiftUI实际尺寸 再作为窗口初始尺寸
    hostingController.sizingOptions = [.preferredContentSize]  // 让浮窗在 show 之前就拿到真实尺寸
    // 必须强引用到类属性，防止 setup() 返回后 ARC 立即释放这个局部变量
    // 若不保留，popover.contentViewController 会变成悬空引用
    popoverHostingController = hostingController
    // contentViewController 必须是 NSViewController，通过 NSHostingController 将其转换
    // contentViewController 其特殊性导致赋值无法增加强引用ARC计数
    popover.contentViewController = hostingController

    // 3. 构建右键原生菜单
    buildMenu()

    // 4. 若默认开启了划词取词，则初始化并启动全局监听
    if isSelectionPickEnabled {
      GlobalSelectionMonitor.shared.start()
    }

    // 5. 若默认开启了悬停取词，则启动全局悬停取词监听
    if isHoverPickEnabled {
      HoverPickTrigger.shared.start()
    }
  }

  // 左右键点击分发
  // 加 @objc 是为了适配#selector使其运行Objective-C时调用这个方法
  @objc private func handleStatusItemClick(_ sender: NSStatusBarButton) {
    guard let event = NSApp.currentEvent else { return }

    // 判断是否为右键或按住 Control 键的左键点击
    let isRightClick = event.type == .rightMouseUp
    let isControlLeftClick = event.type == .leftMouseUp && event.modifierFlags.contains(.control)

    if isRightClick || isControlLeftClick {
      // 如果左键浮窗正在展开，先平滑收起它
      closePopover()
      // 弹出右键菜单
      showContextMenu(for: sender)
    } else {
      // 普通左键点击：切换 SwiftUI 浮窗显示/收起
      togglePopover(sender)
    }
  }

  // Popover 显隐控制
  func togglePopover(_ sender: NSStatusBarButton) {
    if popover.isShown {
      closePopover()
    } else {
      popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
    }
  }

  func closePopover() {
    if popover.isShown {
      popover.performClose(nil)
    }
  }

  // 构建菜单结构
  private func buildMenu() {
    // contextMenu.addItem(...) 追加元素会导致菜单里出现重复的选项
    contextMenu.removeAllItems()  // 防止菜单项被重复追加

    // 1. 划词取词开关
    let selectionItem = NSMenuItem(
      title: "划词取词",
      action: #selector(toggleSelectionPick(_:)),
      keyEquivalent: ""
    )
    selectionItem.target = self
    // ⚠️ 枚举成员不是值本身 因此要加.rawValue取原始值
    selectionItem.tag = MenuTag.selectionPick.rawValue  // 打标签，供 refreshMenuCheckmarks 按标签回查
    selectionItem.state = isSelectionPickEnabled ? .on : .off
    contextMenu.addItem(selectionItem)

    // 2. 悬停取词开关
    let hoverItem = NSMenuItem(
      title: "鼠标悬停取词",
      action: #selector(toggleHoverPick(_:)),
      keyEquivalent: ""
    )
    hoverItem.target = self
    hoverItem.tag = MenuTag.hoverPick.rawValue
    hoverItem.state = isHoverPickEnabled ? .on : .off
    contextMenu.addItem(hoverItem)

    // 3. 分隔线：明确隔离功能开关与退出按钮
    contextMenu.addItem(NSMenuItem.separator())

    // 4. 退出当前应用
    // keyEquivalent 留空：⌘Q 改由 applyHints 统一绘制，避免系统原生快捷键列与自绘提示列左右对不齐
    // （状态栏应用没有前台窗口，原生 ⌘Q 只在菜单展开时才生效，去掉几乎无影响）
    let quitItem = NSMenuItem(
      title: "退出 Flutter Translator",
      action: #selector(quitApp),
      keyEquivalent: ""
    )
    quitItem.target = self
    contextMenu.addItem(quitItem)

    // 5. 给每一项在最右侧绘制操作方式提示
    applyHints([
      (selectionItem, MenuHint.selectionPick),
      (hoverItem, MenuHint.hoverPick),
      (quitItem, MenuHint.quit),
    ])
  }

  /// 用 attributedTitle 在菜单项最右侧绘制灰色提示文字
  /// 为什么不用 keyEquivalent：
  ///   1. 划词（拖选）、悬停（单独轻按 ⌥）都不是“字符键 + 修饰键”组合，keyEquivalent 表达不了
  ///   2. keyEquivalent 在菜单打开时会真的触发 action，而这里的 action 是“开关”，语义会错位
  /// 原理：标题 + \t + 提示，配一个右对齐的制表位；所有项共用同一个制表位位置，提示文字就能右边缘对齐
  private func applyHints(_ pairs: [(item: NSMenuItem, hint: String)]) {
    let font = NSFont.menuFont(ofSize: 0)  // 0 = 系统默认菜单字号
    let measure: (String) -> CGFloat = { ($0 as NSString).size(withAttributes: [.font: font]).width }

    // 制表位位置 = 最长标题宽度 + 间距 + 最长提示宽度（提示右对齐到这个位置）
    let maxTitle = pairs.map { measure($0.item.title) }.max() ?? 0
    let maxHint = pairs.map { measure($0.hint) }.max() ?? 0
    let tabLocation = ceil(maxTitle + 32 + maxHint)

    let paragraph = NSMutableParagraphStyle()
    paragraph.tabStops = [NSTextTab(textAlignment: .right, location: tabLocation)]

    for (item, hint) in pairs {
      // 标题部分不设颜色：高亮（鼠标悬停）时系统会自动把它变成白色
      let text = NSMutableAttributedString(
        string: item.title + "\t",
        attributes: [.font: font, .paragraphStyle: paragraph]
      )
      text.append(
        NSAttributedString(
          string: hint,
          attributes: [
            .font: font,
            .paragraphStyle: paragraph,
            .foregroundColor: NSColor.secondaryLabelColor,
          ]
        ))
      item.attributedTitle = text  // 设置后菜单优先显示 attributedTitle，title 仍保留用于无障碍读屏
    }
  }

  private func showContextMenu(for button: NSStatusBarButton) {
    refreshMenuCheckmarks()

    // 现代 API：直接把菜单弹在状态栏图标正下方
    // statusItem.menu 全程保持 nil，因此不切换 statusItem 的工作模式，左键点击依旧走 button.action 弹出 SwiftUI 浮窗
    // popUp(positioning:at:in:) 三个入参的含义：
    //   positioning: nil → 以菜单内容框的左上角（RTL 界面下为右上角）对齐到 at 指定的点
    //   at: 坐标基于 in: 传入的视图（button 坐标系，原点在左下角）；x=0 与图标左边缘对齐，y=图标高度+5 让菜单挂在图标下方并留出间隙
    //   in: button → 若菜单位置超出屏幕，系统会自动平移使其完整可见
    // 该方法内部开启菜单事件跟踪循环，同步阻塞至用户选中某项或点击别处关闭菜单后才返回
    // 返回值表示“菜单是否因选中某项而结束”，此处不关心，可安全丢弃
    contextMenu.popUp(
      positioning: nil,
      at: NSPoint(x: 0, y: button.bounds.height + 5),
      in: button
    )
  }

  /// 弹出前重新同步最新的勾选状态
  private func refreshMenuCheckmarks() {
    syncCheckmark(of: .selectionPick, to: isSelectionPickEnabled)
    syncCheckmark(of: .hoverPick, to: isHoverPickEnabled)
  }

  /// 按标签找到菜单项并刷新其勾选状态
  /// item(withTag:) 返回可选值：菜单里没有该标签的项时静默跳过，不会像 items[下标] 那样越界崩溃
  private func syncCheckmark(of tag: MenuTag, to isEnabled: Bool) {
    contextMenu.item(withTag: tag.rawValue)?.state = isEnabled ? .on : .off
  }

  // 菜单项点击响应
  @objc private func toggleSelectionPick(_ sender: NSMenuItem) {
    isSelectionPickEnabled.toggle()  //将布尔值安全取反
    sender.state = isSelectionPickEnabled ? .on : .off  // state修改菜单勾选等状态效果

    if isSelectionPickEnabled {
      GlobalSelectionMonitor.shared.start()
    } else {
      GlobalSelectionMonitor.shared.stop()
      FloatingTranslateWindowManager.shared.hide()
    }
  }

  @objc private func toggleHoverPick(_ sender: NSMenuItem) {
    isHoverPickEnabled.toggle()

    if isHoverPickEnabled {
      let started = HoverPickTrigger.shared.start()
      if !started {
        // 若用户未授权屏幕录制权限，自动回滚开启状态
        isHoverPickEnabled = false
      }
    } else {
      HoverPickTrigger.shared.stop()
      FloatingTranslateWindowManager.shared.hide()
    }

    sender.state = isHoverPickEnabled ? .on : .off
  }

  @objc private func quitApp() {
    // 干净彻底地终止并退出应用程序进程
    NSApp.terminate(nil)
  }
}
