import Cocoa
import SwiftUI

/// 自定义 NSPanel：提供沉浸式毛玻璃无边框窗口，并支持 Esc 快捷键关闭
// NSPane：专门用于创建控制从属界面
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

  private override init() {
    super.init()
  }

  /// 在指定屏幕坐标附近展示划词翻译浮窗
  /// - Parameters:
  ///   - keyword: 提取到的划词内容
  ///   - screenPoint: 触发时的鼠标光标屏幕坐标
  func show(keyword: String, at screenPoint: CGPoint) {
    let panelWidth: CGFloat = 320
    let panelHeight: CGFloat = 260

    if panel == nil {
      let newPanel = FloatingTranslatePanel(
        contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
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
      newPanel.isOpaque = false  // 关闭窗口的完全不透明属性
      newPanel.backgroundColor = .clear  // 窗口默认底色设为完全透明 否则默认色会遮挡内部SwiftUI毛玻璃与圆角裁切效果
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
      }
    )

    let hostingController = NSHostingController(rootView: view)
    targetPanel.contentViewController = hostingController

    // 计算最佳展示坐标（防屏幕边缘溢出）
    let calculatedRect = calculateFrame(for: screenPoint, width: panelWidth, height: panelHeight)
    targetPanel.setFrame(calculatedRect, display: true)

    // 展示浮窗并置于顶层（nonactivatingPanel 保证不夺取当前前台应用的文本输入焦点）
    targetPanel.orderFrontRegardless()
  }

  /// 隐藏浮窗
  func hide() {
    // orderOut：移除窗口 使其不可见 但不会销毁该窗口的内存对象 配合 orderFrontRegardless 使用即可重新显示
    // close() 会尝试触发释放甚至销毁窗口
    panel?.orderOut(nil)
    // 每次隐藏后重置固定状态，下次新划词按常规行为展示
    isPinned = false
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

  /// 计算跟随鼠标且不被菜单栏/程序坞（Dock）裁剪的合适屏幕位置
  private func calculateFrame(for point: CGPoint, width: CGFloat, height: CGFloat) -> NSRect {
    // 多显示器环境下，需要定位鼠标到底在哪一块屏幕上触发
    // NSScreen.screens：包含所有已连接屏幕数组
    // $0.frame：当前遍历到的该显示器屏幕在全局坐标中的矩形总区域
    // first(where: ...)：遍历所有屏幕，寻找并返回第一个“包含了当前鼠标坐标”的屏幕对象
    // NSScreen.main：若因边界浮点数误差等特殊情况没匹配上，回退到当前具有输入焦点的屏幕（main）
    // NSScreen.screens[0]：若连 main 都不存在，则取屏幕列表中的第一个屏幕作为终极保障
    let screen =
      NSScreen.screens.first(where: { NSPointInRect(point, $0.frame) }) ?? NSScreen.main
      ?? NSScreen.screens[0]
    // screen.visibleFrame：扣除屏幕顶部菜单栏高度、底部或左右两侧栏占用区域后得到的用户实际可用区域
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
