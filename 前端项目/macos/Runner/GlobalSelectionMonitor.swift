import Cocoa

/// GlobalSelectionMonitor：负责监听系统全局鼠标划词事件并在光标旁唤起浮窗
class GlobalSelectionMonitor {
  static let shared = GlobalSelectionMonitor()

  private var isMonitoring = false
  private var mouseDownPoint: CGPoint = .zero
  private var isDragging = false
  private var lastTriggerTime: Date = Date.distantPast
  private var lastTriggeredText: String = ""

  // 事件监听句柄保存，用于安全释放与注销
  private var globalMouseDownMonitor: Any?
  private var globalMouseDraggedMonitor: Any?
  private var globalMouseUpMonitor: Any?
  private var localMouseDownMonitor: Any?

  private init() {}

  /// 开启全局划词监听
  func start() {
    guard !isMonitoring else { return }  // 防止重复开启
    isMonitoring = true

    // 检查并请求辅助功能权限（若未授权，系统会引导用户前往设置授权）
    _ = TextSelectionHelper.isAccessibilityTrusted(prompt: true)  // prompt: true 未授权时主动弹窗提示

    // 1. 监听全局鼠标按下：
    // - 记录起点坐标
    // - 重置拖拽标记
    // - 若当前已有浮窗，点击外部自动收起
    globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown]  // Swift 允许使用 [...] 将多个选项组合 底层自动按或运算
    ) { [weak self] _ in
      guard let self = self else { return }
      self.mouseDownPoint = NSEvent.mouseLocation
      self.isDragging = false

      FloatingTranslateWindowManager.shared.handleOutsideClick(at: self.mouseDownPoint)
    }

    // 2. 监听本应用内部的鼠标按下（例如点击主窗口时也能自动收起划词浮窗）
    localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .rightMouseDown]
    ) { event in
      FloatingTranslateWindowManager.shared.handleOutsideClick(at: NSEvent.mouseLocation)
      return event
    }

    // 3. 监听全局鼠标拖拽：仅用于标记划选状态
    globalMouseDraggedMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseDragged]
    ) { [weak self] _ in
      self?.isDragging = true
    }

    // 4. 监听全局鼠标释放：判定划选并触发翻译
    globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(
      matching: [.leftMouseUp]
    ) { [weak self] event in
      guard let self = self else { return }
      // 计算移动距离 及是否多选词
      let currentPoint = NSEvent.mouseLocation
      // hypot(dx, dy)：勾股定理 计算鼠标从按下到松开滑动的直线物理距离
      let distance = hypot(
        currentPoint.x - self.mouseDownPoint.x, currentPoint.y - self.mouseDownPoint.y)
      // 除了划词外，还有双击选词。双击时鼠标distance接近0，但依然属于合法选词，因此要单独立一个标记放行
      // event.clickCount：系统原生点击计数器
      let isDoubleClick = event.clickCount >= 2

      // 每次抬起交互周期就结束了 必须将标志位还原 而下方判断需要用到刚才这一轮有没有发生拖拽 因此要暂存再重置
      let wasDragging = self.isDragging
      self.isDragging = false

      // 判定触发条件：
      // 条件 A：发生了明显的鼠标拖动划选（位移大于 15pt，防原地单击误触）
      // 条件 B：双击/三击选词（常见快速选词习惯）
      if (wasDragging && distance > 15) || isDoubleClick {
        // 这里指判断鼠标动作是否属于选词行为
        // 微延迟 80ms，确保目标第三方应用已完成文本选中渲染
        // DispatchQueue.main：主线程 global()：线程池 表示从线程池捞一个空闲的去执行不阻塞屏幕操作
        // async：立即排队执行 系统一有可用线程，马上跑 asyncAfter：延时排队执行 到达指定时间才排队执行
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) {
          self.handleSelectionTrigger(mouseLocation: currentPoint)
        }
      }
    }
  }

  /// 停止全局划词监听
  func stop() {
    guard isMonitoring else { return }
    isMonitoring = false

    if let m = globalMouseDownMonitor {
      NSEvent.removeMonitor(m)
      globalMouseDownMonitor = nil
    }
    if let m = globalMouseDraggedMonitor {
      NSEvent.removeMonitor(m)
      globalMouseDraggedMonitor = nil
    }
    if let m = globalMouseUpMonitor {
      NSEvent.removeMonitor(m)
      globalMouseUpMonitor = nil
    }
    if let m = localMouseDownMonitor {
      NSEvent.removeMonitor(m)
      localMouseDownMonitor = nil
    }
  }

  /// 执行文本提取与浮窗展示分发
  private func handleSelectionTrigger(mouseLocation: CGPoint) {
    guard let selected = TextSelectionHelper.getSelectedText() else { return }
    let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)

    // 过滤空白与超长文本（大于 1000 字符通常为误选整篇文档）
    guard !trimmed.isEmpty, trimmed.count <= 1000 else { return }

    // 防抖去重：若在 0.8 秒内选中的文本未变化，则不重复唤起浮窗
    let now = Date()
    // timeIntervalSince：计算调用方时间减去参数时间的差值 返回 TimeInterval（本质是 Double 类型），单位为秒
    // 若 now 比传入的时间更晚，则返回正数
    if trimmed == lastTriggeredText && now.timeIntervalSince(lastTriggerTime) < 0.8 {
      return
    }
    lastTriggerTime = now
    lastTriggeredText = trimmed

    // 切换至主线程展示划词浮窗
    DispatchQueue.main.async {
      FloatingTranslateWindowManager.shared.show(keyword: trimmed, at: mouseLocation)
    }
  }
}
