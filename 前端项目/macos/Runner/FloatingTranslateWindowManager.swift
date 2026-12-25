import Cocoa
import SwiftUI

/// 自定义 NSPanel：提供沉浸式毛玻璃无边框窗口，并支持 Esc 快捷键关闭
// NSPanel：专门用于创建控制从属界面
class FloatingTranslatePanel: NSPanel {
  // 重写为 true，浮窗才能接收键盘交互
  override var canBecomeKey: Bool {
    return true
  }

  // 监听 Esc 键按下：快速收起浮窗
  override func cancelOperation(_ sender: Any?) {
    FloatingTranslateWindowManager.shared.hide()
  }
}

/// FloatingTranslateWindowManager：管理跟随鼠标位置弹出的快速查词浮窗
class FloatingTranslateWindowManager: NSObject {
  static let shared = FloatingTranslateWindowManager()

  private var panel: FloatingTranslatePanel?

  // 是否固定浮窗：固定后点击外部区域不会自动隐藏
  var isPinned: Bool = false

  // 浮窗显示期间的全局/本地监听句柄（Esc 关闭与外部点击收起）
  private var globalEscMonitor: Any?
  private var localEscMonitor: Any?
  private var globalOutsideClickMonitor: Any?
  private var localOutsideClickMonitor: Any?

  private override init() {
    super.init()
  }

  /// 检查指定点是否落在浮窗之内
  func isPointInWindow(_ point: CGPoint) -> Bool {
    guard let targetPanel = panel, targetPanel.isVisible else { return false }
    // .frame：窗口在屏幕中的位置和尺寸
    // NSPointInRect(point, rect)：判断点 point 是否在矩形 rect 内部
    return NSPointInRect(point, targetPanel.frame)
  }

  /// 在指定屏幕坐标附近展示划词/悬停翻译浮窗
  /// - Parameters:
  ///   - keyword: 提取到的词汇内容
  ///   - screenPoint: 触发时的鼠标光标屏幕坐标
  func show(keyword: String, at screenPoint: CGPoint) {
    let panelWidth: CGFloat = 320
    let initialPanelHeight: CGFloat = 220

    if panel == nil {
      let newPanel = FloatingTranslatePanel(
        contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: initialPanelHeight),
        // 声明窗口的结构特征与外观能力（如是否有标题栏、边框、能否缩放等）
        // ⚠️ 因为borderless所以必须覆写canBecomeKey 否则无法键盘交互
        // nonactivatingPanel：告诉系统不会抢占当前应用程序的前台激活状态
        styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
        backing: .buffered,
        defer: false
      )
      newPanel.level = .floating  // 设置置顶浮动层级（浮于普通窗口上方）
      // 声明为浮动面板，配合 .floating 浮动层级，在窗口层级管理和隐藏逻辑中遵循悬浮窗规则
      newPanel.isFloatingPanel = true
      newPanel.isOpaque = false  // 关闭窗口完全不透明属性
      newPanel.backgroundColor = .clear  // 窗口窗口默认底色设为完全透明 否则默认色会遮挡内部SwiftUI毛玻璃与圆角裁切效果
      newPanel.hasShadow = true
      // 允许点击毛玻璃空白处拖拽浮窗
      newPanel.isMovableByWindowBackground = true
      // 适配 macOS 全屏 Space 与多桌面切换
      // collectionBehavior：控制窗口、多桌面、全屏交互逻辑
      // canJoinAllSpaces：浮窗会常驻屏幕 可切换到任意屏幕区域
      // fullScreenAuxiliary：全屏默认禁止普通窗口覆盖其上 该标记声明浮窗属于“全屏辅助工具”
      newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
      self.panel = newPanel
    }

    guard let targetPanel = panel else { return }

    // 绑定 SwiftUI 视图
    let bindingIsPinned = Binding<Bool>(
      get: { self.isPinned },
      set: { self.isPinned = $0 }
    )

    let view = FloatingTranslateView(
      keyword: keyword,
      isPinned: bindingIsPinned,
      onClose: { [weak self] in
        self?.hide()
      },
      // 捕获列表：放在[]中 声明闭包内部对外部变量的捕获方式
      // 加上weak防止循环引用导致内存泄漏 并将参数变为可选类型 后续使用时要用a?.b的形式
      onHeightChange: { [weak self] newHeight in
        self?.updatePanelHeight(newHeight)
      }
    )

    let hostingController = NSHostingController(rootView: view)
    // sizingOptions：由理想尺寸自动修改窗口尺寸
    // 设为[]是为了关闭默认行为 统一由updatePanelHeight控制
    hostingController.sizingOptions = []
    // 这里将hostingController赋给contentViewController 就是把SwiftUI界面装进targetPanel
    targetPanel.contentViewController = hostingController

    // 计算最佳展示坐标（防屏幕边缘溢出）
    let calculatedRect = calculateFrame(
      for: screenPoint,
      width: panelWidth,
      height: initialPanelHeight
    )
    targetPanel.setFrame(calculatedRect, display: true)

    // 展示浮窗并置于顶层
    targetPanel.orderFrontRegardless()
    // 将窗口标记为 Key Window 以便按键交互
    targetPanel.makeKey()

    // 注册浮窗处于激活展示状态时的外部点击与 Esc 快速关闭监听
    registerActiveDismissMonitors()
  }

  /// 隐藏浮窗
  func hide() {
    unregisterActiveDismissMonitors()
    // orderOut：移除窗口 使其不可见 但不会销毁该窗口的内存对象 配合 orderFrontRegardless 使用即可重新显示
    // close() 会尝试触发释放甚至销毁窗口
    panel?.orderOut(nil)
    // 卸载当前视图控制器，确保 SwiftUI 视图销毁并取消进行中的 SSE 请求与防抖任务
    panel?.contentViewController = nil
    // 每次隐藏后重置固定状态，下次新划词按常规行为展示
    isPinned = false
  }

  // 根据内部 SwiftUI 视图实际高度动态调整浮窗高度（锚定顶部向下展开，并防止超出屏幕可见区域）
  private func updatePanelHeight(_ newHeight: CGFloat) {
    // panel不为nil 且 窗口可见
    guard let targetPanel = panel, targetPanel.isVisible else { return }
    let clampedHeight = min(max(newHeight, 140), 470)
    // 窗口当前的坐标及尺寸
    let currentFrame = targetPanel.frame
    // 避免误差抖动导致不停触发
    guard abs(currentFrame.height - clampedHeight) > 1 else { return }
    // macOS坐标原点在左下角 Y轴向上 maxY = origin.y + height 也就是窗口顶部
    let topY = currentFrame.maxY
    var newY = topY - clampedHeight

    if let screen = targetPanel.screen
      ?? NSScreen.screens.first(where: { $0.frame.intersects(currentFrame) })
      ?? NSScreen.main
    {
      // visibleFrame：屏幕可见区域 减去了顶部菜单栏和 Dock
      let visibleFrame = screen.visibleFrame
      if newY < visibleFrame.minY + 8 {
        // 窗口底边低于“可用区域底边 + 8pt 边距” 把窗口往上推，让底边正好距离可用区域底部 8pt
        newY = visibleFrame.minY + 8
      }
      if newY + clampedHeight > visibleFrame.maxY - 8 {
        // 顶边高于“可用区域顶边 - 8pt” 把窗口往下压
        newY = visibleFrame.maxY - clampedHeight - 8
      }
    }

    let updatedRect = NSRect(
      x: currentFrame.origin.x,
      y: newY,  // 修正后的底边 Y
      width: currentFrame.width,
      height: clampedHeight  // 限制范围后的新高度
    )
    // 应用新的位置和尺寸，display: true 表示立即重绘
    targetPanel.setFrame(updatedRect, display: true)
  }

  /// 响应鼠标点击外部区域事件：未被钉住时自动隐藏
  func handleOutsideClick(at screenPoint: CGPoint) {
    guard let targetPanel = panel, targetPanel.isVisible else { return }
    // 如果已被用户钉住，则不自动收起
    guard !isPinned else { return }

    // 点击位置落在浮窗外时自动收起
    // NSPointInRect：几何辅助函数，检测坐标是否落在指定区域内
    if !NSPointInRect(screenPoint, targetPanel.frame) {
      hide()
    }
  }

  // 快捷关闭监听（Esc 与点击浮窗外部）
  private func registerActiveDismissMonitors() {
    unregisterActiveDismissMonitors()

    // 1. 全局与本地 Esc 按键监听（因 nonactivatingPanel 无法自动获得输入焦点，通过全局监听捕获 Esc）
    globalEscMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) {
      [weak self] event in
      if event.keyCode == 53 {  // 53 为 macOS 标准 Esc 键虚拟键码
        self?.hide()
      }
    }
    // 应用内监听esc按键
    localEscMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
      if event.keyCode == 53 {
        self?.hide()
      }
      return event
    }

    // 2. 全局与本地鼠标点击监听（即使未启用划词取词，只要浮窗存在也能在点击外部时收起）
    let mouseButtons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    globalOutsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseButtons) {
      [weak self] _ in
      self?.handleOutsideClick(at: NSEvent.mouseLocation)
    }
    localOutsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseButtons) {
      [weak self] event in
      self?.handleOutsideClick(at: NSEvent.mouseLocation)
      return event
    }
  }

  private func unregisterActiveDismissMonitors() {
    if let m = globalEscMonitor {
      NSEvent.removeMonitor(m)
      globalEscMonitor = nil
    }
    if let m = localEscMonitor {
      NSEvent.removeMonitor(m)
      localEscMonitor = nil
    }
    if let m = globalOutsideClickMonitor {
      NSEvent.removeMonitor(m)
      globalOutsideClickMonitor = nil
    }
    if let m = localOutsideClickMonitor {
      NSEvent.removeMonitor(m)
      localOutsideClickMonitor = nil
    }
  }

  /// 计算跟随鼠标且不被菜单栏/程序坞（Dock）裁剪的合适屏幕位置
  private func calculateFrame(for point: CGPoint, width: CGFloat, height: CGFloat) -> NSRect {
    // 多显示器环境下，需要定位鼠标到底在哪一块屏幕上触发
    // NSScreen.screens：包含所有已连接屏幕数组
    // $0.frame：当前遍历到的该显示器屏幕在全局坐标中的矩形总区域
    // first(where: ...)：遍历所有屏幕，寻找并返回第一个“包含了当前鼠标坐标”的屏幕对象
    // NSScreen.main：若因边界浮点数误差等特殊情况没匹配上，回退到当前具有输入焦点的屏幕（main）
    // NSScreen.screens[0]：若连 main 都不存在，则取屏幕列表中的第一个屏幕作为终极保障
    guard
      let screen =
        NSScreen.screens.first(where: { NSPointInRect(point, $0.frame) }) ?? NSScreen.main
        ?? NSScreen.screens.first
    else {
      return NSRect(x: point.x, y: point.y, width: width, height: height)
    }
    let visibleFrame = screen.visibleFrame

    // 默认展示在鼠标光标右下方偏移 10pt
    // AppKit 体系是以左下角为基点向对角线构建矩形
    var x = point.x + 10
    var y = point.y - height - 10

    // 1. 垂直边缘检测：如果下方超出屏幕可见下边缘（如 Dock 遮挡）
    if y < visibleFrame.minY {
      // 翻转到光标上方显示
      y = point.y + 15
      // 若翻转后上方依然超出屏幕顶边缘
      if y + height > visibleFrame.maxY {
        y = visibleFrame.maxY - height - 8
      }
    }

    // 2. 水平边缘检测：若右侧超出屏幕右边界
    if x + width > visibleFrame.maxX {
      x = visibleFrame.maxX - width - 8
    }
    // 若左侧超出屏幕左边界
    if x < visibleFrame.minX {
      x = visibleFrame.minX + 8
    }
    // NSRect：数据结构 记录坐标原点和尺寸
    return NSRect(x: x, y: y, width: width, height: height)
  }
}
