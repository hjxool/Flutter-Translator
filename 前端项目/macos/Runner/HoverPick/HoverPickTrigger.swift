import AppKit
import CoreGraphics
import Foundation

/// HoverPickTrigger：管理 ⌥ Option 轻按 + 0.5 秒静止触发状态机与屏幕截图 OCR 调度
final class HoverPickTrigger {
  static let shared = HoverPickTrigger()
  // 内部状态机枚举，界定取词过程中的不同阶段
  private enum State {
    case idle
    // 声明一个叫optionDown的状态，谁要用这个状态，就必须交给我一个Date类型的时间
    case optionDown(downTime: Date)
    case waiting(point: CGPoint, workItem: DispatchWorkItem)
    case processing
  }

  private var state: State = .idle  // 记录当前状态机的运行状态
  private var isMonitoring = false  // 标记当前是否已开启全局/本地监听

  // 事件监听引用
  private var globalFlagsMonitor: Any?  // 全局修饰键（Flags）变动监听句柄（其他 App 处于前台时生效）
  private var localFlagsMonitor: Any?  // 本地修饰键（Flags）变动监听句柄（自身处于前台时生效）
  private var globalMoveMonitor: Any?
  private var localMoveMonitor: Any?
  private var globalKeyDownMonitor: Any?
  private var localKeyDownMonitor: Any?
  private var globalMouseDownMonitor: Any?
  private var localMouseDownMonitor: Any?

  private var spaceObserver: NSObjectProtocol?
  private var inputSourceObserver: NSObjectProtocol?

  private init() {}

  // 启动悬停取词监听
  // Returns: 是否成功启动（未授权屏幕录制时返回 false 并引导授权）
  @discardableResult
  func start() -> Bool {
    guard !isMonitoring else { return true }

    // 1. 检查并引导屏幕录制权限
    guard ScreenCaptureService.hasScreenCapturePermission() else {
      ScreenCaptureService.requestScreenCapturePermission(promptIfDenied: true)
      return false
    }

    // 2. 检查并引导辅助功能权限（用于全局键盘/鼠标事件感知）
    _ = TextSelectionHelper.isAccessibilityTrusted(prompt: true)

    isMonitoring = true
    state = .idle

    registerMonitors()
    registerNotifications()
    return true
  }

  /// 停止悬停取词监听
  func stop() {
    guard isMonitoring else { return }
    isMonitoring = false

    cancelWaiting()
    state = .idle

    unregisterMonitors()
    unregisterNotifications()
  }

  // 事件监听注册与注销
  private func registerMonitors() {
    // 1. 修饰键状态变化（.flagsChanged）
    globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged]) {
      [weak self] event in
      self?.handleFlagsChanged(event)
    }
    localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged]) {
      [weak self] event in
      self?.handleFlagsChanged(event)
      return event
    }

    // 2. 鼠标移动监听（.mouseMoved）
    globalMoveMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) {
      [weak self] event in
      self?.handleMouseMoved(at: NSEvent.mouseLocation)

    }
    localMoveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) {
      [weak self] event in
      self?.handleMouseMoved(at: NSEvent.mouseLocation)
      // Global monitor：拿到的只是副本 无法做拦截 因此没有return event
      return event
    }

    // 3. 键盘按键按下（.keyDown）：打断待命状态
    globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown]) {
      [weak self] _ in
      self?.cancelWaiting()
    }
    localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) {
      [weak self] event in
      self?.cancelWaiting()
      return event
    }

    // 4. 鼠标按键按下（.leftMouseDown, .rightMouseDown, .otherMouseDown）：打断待命状态
    let mouseButtons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    globalMouseDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseButtons) {
      [weak self] _ in
      self?.cancelWaiting()
    }
    localMouseDownMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseButtons) {
      [weak self] event in
      self?.cancelWaiting()
      return event
    }
  }
  // 释放并移除 NSEvent 事件监听器
  private func unregisterMonitors() {
    if let m = globalFlagsMonitor {
      NSEvent.removeMonitor(m)
      globalFlagsMonitor = nil
    }
    if let m = localFlagsMonitor {
      NSEvent.removeMonitor(m)
      localFlagsMonitor = nil
    }
    if let m = globalMoveMonitor {
      NSEvent.removeMonitor(m)
      globalMoveMonitor = nil
    }
    if let m = localMoveMonitor {
      NSEvent.removeMonitor(m)
      localMoveMonitor = nil
    }
    if let m = globalKeyDownMonitor {
      NSEvent.removeMonitor(m)
      globalKeyDownMonitor = nil
    }
    if let m = localKeyDownMonitor {
      NSEvent.removeMonitor(m)
      localKeyDownMonitor = nil
    }
    if let m = globalMouseDownMonitor {
      NSEvent.removeMonitor(m)
      globalMouseDownMonitor = nil
    }
    if let m = localMouseDownMonitor {
      NSEvent.removeMonitor(m)
      localMouseDownMonitor = nil
    }
  }

  // 注册系统级上下文打断通知（桌面 Space 切换或输入法变更）
  private func registerNotifications() {
    // Notification：监听的是系统广播 如桌面切换、输入法切换、App 启动、休眠/唤醒等
    // 监听桌面 Space 切换（如 ⌃ + 左右方向键切换桌面），立即取消
    // NSWorkspace.shared.notificationCenter：工作区级事件 如桌面切换、App 启动/激活、休眠/唤醒、磁盘挂载
    spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.activeSpaceDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.cancelWaiting()
    }

    // 监听输入法切换（如 ⌃ + Space 快捷切换输入法），立即取消
    let inputSourceNotification = NSNotification.Name(
      "com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged")
    // NotificationCenter.default：本进程内部的通知
    // DistributedNotificationCenter：跨进程广播 如其他进程发出的通知
    inputSourceObserver = DistributedNotificationCenter.default().addObserver(
      forName: inputSourceNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.cancelWaiting()
    }
  }
  // 移除 NotificationCenter 与分布式通知监听器
  private func unregisterNotifications() {
    if let obs = spaceObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(obs)
      spaceObserver = nil
    }
    if let obs = inputSourceObserver {
      DistributedNotificationCenter.default().removeObserver(obs)
      inputSourceObserver = nil
    }
  }

  // 状态机流转
  private func handleFlagsChanged(_ event: NSEvent) {
    // 过滤设备特有硬件标志位，仅保留设备无关的标准修饰键掩码
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    // 匹配当前所处状态进行状态流转
    switch state {
    case .idle:
      // 空闲状态下，如果检测到单独按下了 Option 键
      if flags == .option {
        // 进入 optionDown 状态，记录按下瞬间的时间戳
        state = .optionDown(downTime: Date())
      }
    // 当前已经是 Option 键按下状态，解构取出先前保存的按下时间 downTime
    case .optionDown(let downTime):
      // 如果 flags 变为空，说明用户释放了所有修饰键
      if flags.isEmpty {
        // 计算从按下到松开所经历的秒数间隔
        let elapsed = Date().timeIntervalSince(downTime)
        if elapsed <= 0.40 {
          // 若在 400 毫秒（0.4 秒）内松开，认定为一次有效且清脆的“轻按 Option”动作
          let currentPoint = NSEvent.mouseLocation  // 获取当前鼠标指针所在的屏幕坐标
          startWaitingTimer(at: currentPoint)  // 启动倒计时
        } else {
          // 超过 400ms 属于长按操作，不触发取词，恢复空闲状态
          state = .idle
        }
      } else if flags != .option {
        // .option 本质上是一个只装了 Option 键的单元素集合（相当于 [.option]）
        // 如果松开过程中加入了其他修饰键（如变成了 ⌥+⌘），打断并恢复空闲状态
        state = .idle
      }

    case .waiting:
      // 若在定时等待期间用户再次按下了任何修饰键，取消等待任务
      if !flags.isEmpty {
        cancelWaiting()
      }

    case .processing:
      // 取词后台处理中，忽略任何多余的修饰键跳变
      break
    }
  }
  // 处理鼠标移动事件，进行微动容差判断
  private func handleMouseMoved(at currentPoint: CGPoint) {
    // 仅在 waiting 状态下检查鼠标移动，并提取起点 startPoint
    guard case .waiting(let startPoint, _) = state else { return }
    // 0.5 秒静止窗口期内位移超过 3pt 容差，即判定鼠标在移动，取消本次取词
    let distance = hypot(currentPoint.x - startPoint.x, currentPoint.y - startPoint.y)
    if distance > 3.0 {
      cancelWaiting()
    }
  }
  // 启动 0.5 秒静止判定定时器
  private func startWaitingTimer(at point: CGPoint) {
    cancelWaiting()
    // 创建一个派发工作项 DispatchWorkItem，触发后执行取词处理
    let item = DispatchWorkItem { [weak self] in
      self?.handleTimerFired(at: point)
    }
    // 切换状态为 waiting，记录初始判定坐标与待执行的工作项句柄
    state = .waiting(point: point, workItem: item)
    // 通过item.cancel()取消预约执行的任务
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: item)
  }
  // 取消正在进行的等待倒计时并重置为空闲
  private func cancelWaiting() {
    // if case（以及对应的 guard case 和 for case）
    // =这里不是==判断相等 而是尝试把右边的值套进左边的模具，如果套得进去，就顺便把关联值解构绑定出来，条件判定为真
    if case .waiting(_, let workItem) = state {
      workItem.cancel()
    }
    state = .idle
  }
  // 0.5 秒悬停定时器触发处理：截屏与 OCR
  private func handleTimerFired(at targetPoint: CGPoint) {
    // 校验当前是否依然处于 waiting 状态，提取最终确定的取词坐标 point
    guard case .waiting(let point, _) = state else { return }
    // 检查鼠标是否正悬浮在自身的浮窗或主窗口之上，防止对自身进行截屏识别
    if FloatingTranslateWindowManager.shared.isPointInWindow(point) {
      state = .idle
      return
    }
    // 将状态切换为 processing，锁住状态机防止重复处理
    state = .processing
    // 开启异步任务执行图像截取与 OCR 分析
    Task {
      do {
        // 异步截取目标鼠标点周围特定大小的屏幕图像与局部矩形区域
        let (image, cropRect) = try await ScreenCaptureService.shared.captureRegion(around: point)
        // 调用文字识别服务，分析光标落点正下方的具体词汇
        let hitResult = try TextRecognitionService.shared.recognizeWord(
          in: image,
          cropRect: cropRect,
          at: point
        )
        // 回到主线程执行 UI 展示
        await MainActor.run {
          self.state = .idle
          // 若 OCR 未命中词汇则直接返回
          guard let hit = hitResult else { return }
          // 展示取词浮窗，传入识别出的关键字与显示锚点
          FloatingTranslateWindowManager.shared.show(keyword: hit.word, at: point)
        }
      } catch {
        await MainActor.run {
          self.state = .idle
        }
        print("[HoverPickTrigger] 取词处理失败: \(error.localizedDescription)")
      }
    }
  }
}
