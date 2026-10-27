import ApplicationServices
import Cocoa

/// TextSelectionHelper：负责跨应用程序提取当前系统选中文本
/// 策略设计：双重机制（Accessibility 辅助功能优先 + 合成 Command+C 模拟兜底）
class TextSelectionHelper {

  /// 检查当前应用是否已被授予 macOS“辅助功能”权限
  @discardableResult  // 声明该函数的返回值允许被忽略
  static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
    let options =
      // as 转换为 String 作为字典的key swift中数组[value]和字典(对象)['key':value]都用[]号
      // kAXTrustedCheckOptionPrompt：是否弹出权限提示false则静默检查
      [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
    // AXIsProcessTrustedWithOptions：专为辅助功能设计的API 所以固定跳辅助功能
    return AXIsProcessTrustedWithOptions(options)
  }

  /// 获取当前系统选中的文字（综合双策略）
  static func getSelectedText() -> String? {
    // 1. 首选方案：使用 Accessibility API 零污染读取（不打扰用户剪贴板）
    if let axText = getSelectedTextViaAccessibility() {
      let trimmed = axText.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return trimmed
      }
    }

    // 2. 兜底方案：模拟 Command + C 快捷键读取剪贴板（兼容未规范实现 Accessibility 的应用）
    if let clipText = getSelectedTextViaClipboard() {
      let trimmed = clipText.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty {
        return trimmed
      }
    }

    return nil
  }

  /// 方案一：通过 Accessibility API 读取当前活动应用聚焦 UI 控件中的选中文本
  private static func getSelectedTextViaAccessibility() -> String? {
    // 拿到系统根元素
    let systemWide = AXUIElementCreateSystemWide()

    // 1. 获取当前最前端获得焦点的应用程序 (Frontmost Application)
    var focusedApp: AnyObject?  // AnyObject 仅限制为引用类型（Class）
    // 因为要跨进程同步远程调用 因此需要用AXUIElementCopyAttributeValue作为属性读取器
    // AXUIElementCopyAttributeValue(目标UI元素, 想要获取的属性名称常量, 接收查询结果的指针变量) 返回 AXError 状态码
    // kAXFocusedApplicationAttribute：最前台应用对象
    let appResult = AXUIElementCopyAttributeValue(
      systemWide, kAXFocusedApplicationAttribute as CFString, &focusedApp)
    guard appResult == .success,
      let app = focusedApp,  // 这里因为要传入非空对象 所以用guard拦截一下为nil时 return nil
      // CFGetTypeID：获取指定对象在运行时的实际类型标识符
      // AXUIElementGetTypeID：获取 AXUIElement 这一特定类型的标准类型标识符
      // 确保获取到的实例是 AXUIElement 类型 避免后面 as! 强转时报错
      CFGetTypeID(app) == AXUIElementGetTypeID()
    else {
      return nil
    }
    let appElement = app as! AXUIElement

    // 2. 获取该应用当前聚焦的 UI 控件 (Focused UI Element)
    var focusedUIElement: AnyObject?
    let elemResult = AXUIElementCopyAttributeValue(
      // kAXFocusedUIElementAttribute：拿到该应用内获得光标焦点的 UI 控件
      appElement, kAXFocusedUIElementAttribute as CFString, &focusedUIElement)
    guard elemResult == .success,
      let element = focusedUIElement,
      CFGetTypeID(element) == AXUIElementGetTypeID()
    else {
      return nil
    }
    let uiElement = element as! AXUIElement

    // 3. 读取该控件绑定的选中文本属性 (kAXSelectedTextAttribute)
    var selectedTextValue: AnyObject?
    let textResult = AXUIElementCopyAttributeValue(
      // kAXSelectedTextAttribute：直接读取用户所选文字
      uiElement, kAXSelectedTextAttribute as CFString, &selectedTextValue)
    if textResult == .success, let text = selectedTextValue as? String {
      return text
    }

    return nil
  }

  /// 方案二：通过模拟 Command + C 快捷键读取剪贴板
  private static func getSelectedTextViaClipboard() -> String? {
    let pasteboard = NSPasteboard.general  // 获取系统全局剪贴板实例
    let previousCount = pasteboard.changeCount  // 剪贴板条目计数器
    // 从最新一次复制中，提取forType格式数据 没有则返回nil
    let previousString = pasteboard.string(forType: .string)

    // 发送 Command + C 物理按键事件
    postCommandC()

    // 轮询等待剪贴板变化，最多等待 120ms（每隔 20ms 检测一次）
    let maxWaitMs = 120
    let stepMs = 20
    var waitedMs = 0
    while pasteboard.changeCount == previousCount && waitedMs < maxWaitMs {
      Thread.sleep(forTimeInterval: Double(stepMs) / 1000.0)
      waitedMs += stepMs
    }

    // 若剪贴板 changeCount 发生递增，说明成功捕获到新复制的文本
    guard pasteboard.changeCount != previousCount,
      let newText = pasteboard.string(forType: .string),
      !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return nil
    }

    // 延迟 0.4 秒还原用户原本的剪贴板字符串，防止污染剪贴板历史
    if let old = previousString {
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) {
        // 防御性判断：若剪贴板依然是刚才复制的划词内容，才执行还原
        if pasteboard.string(forType: .string) == newText {
          pasteboard.clearContents()  // 清空剪贴板
          // 往剪贴板写入forType类型数据
          pasteboard.setString(old, forType: .string)
        }
      }
    }

    return newText
  }

  /// 合成并向系统 HID 事件流注入 Command + C 快捷键
  private static func postCommandC() {
    // CGEventSource：记录按键开关状态 .combinedSessionState：使用合并真实与虚拟输入规则
    let src = CGEventSource(stateID: .combinedSessionState)
    let keyC: CGKeyCode = 8  // 标准键盘上的 'C' 键虚拟键码
    // 通过 CGEvent 打包成一个具体的按键动作
    // keyboardEventSource：事件源及规则 virtualKey：虚拟键码 keyDown：按键动作类型
    guard let keyDown = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: true),
      let keyUp = CGEvent(keyboardEventSource: src, virtualKey: keyC, keyDown: false)
    else {
      return
    }

    // 添加 Command 修饰键掩码
    // flags：记录当前按键发生时，键盘上有哪些修饰键正处于生效状态 如在敲下 C 键的这一瞬间，cmd正处于激活状态
    // .maskCommand：command键正在被按住
    keyDown.flags = .maskCommand
    keyUp.flags = .maskCommand

    // 将配置的事件输入事件流
    // .cghidEventTap：最接近物理键盘直接向主板发送硬件电信号
    keyDown.post(tap: .cghidEventTap)
    keyUp.post(tap: .cghidEventTap)
  }
}
