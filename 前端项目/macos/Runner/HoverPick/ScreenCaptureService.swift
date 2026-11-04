import AppKit
import CoreGraphics
import ScreenCaptureKit

/// ScreenCaptureService：负责截屏权限校验与基于 ScreenCaptureKit 的局部单帧截屏
final class ScreenCaptureService {
  static let shared = ScreenCaptureService()
  // 封装截屏各环节的业务异常
  // LocalizedError：协议 给了errorDescription等默认实现
  enum CaptureError: LocalizedError {
    case permissionDenied  // 权限缺失
    case noDisplayFound  // 未匹配到显示设备
    case captureFailed(String)  // 捕获失败
    // ⚠️ 枚举内的计算属性不能存数据 只能如下用关联值代替
    var errorDescription: String? {
      switch self {
      case .permissionDenied:
        return "未获得屏幕录制权限，无法截屏识别"
      case .noDisplayFound:
        return "未能定位到匹配的显示器"
      case .captureFailed(let message):
        return "屏幕截图失败: \(message)"
      }
    }
  }

  private init() {}

  /// 检查是否拥有屏幕录制权限（macOS 10.15+）
  static func hasScreenCapturePermission() -> Bool {
    // CGPreflightScreenCaptureAccess：查询是否有权限 不触发系统弹窗
    return CGPreflightScreenCaptureAccess()
  }

  /// 请求屏幕录制权限并在必要时弹窗引导前往系统设置
  @discardableResult
  static func requestScreenCapturePermission(promptIfDenied: Bool = false) -> Bool {
    if CGPreflightScreenCaptureAccess() {
      // 若已拥有权限，直接返回 true，避免重复调用申请接口
      return true
    }
    // CGRequestScreenCaptureAccess：向系统申请权限
    let requested = CGRequestScreenCaptureAccess()
    if !requested && promptIfDenied {
      // 若未获得授权且入参指定了在被拒时弹窗引导
      DispatchQueue.main.async {
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText =
          "鼠标悬停取词需要屏幕录制权限以识别文字。请在“系统设置 -> 隐私与安全性 -> 屏幕录制”中勾选本应用，修改后可能需要重新启动应用生效。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "稍后设置")
        // runModal模态方式弹窗并阻塞在这行 等用户点击 判断是否点击了第一个按钮
        if alert.runModal() == .alertFirstButtonReturn {
          if let url = URL(
            // 直接跳转系统设置页的 URL Scheme
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
          {
            // NSWorkspace：和系统环境打交道 根据不同地址前缀区分打开内容
            NSWorkspace.shared.open(url)
          }
        }
      }
    }
    return requested
  }

  /// 截取鼠标附近的局部屏幕图像，返回截取到的 CGImage 以及在 AppKit 全局坐标下的矩形区域
  /// - Parameters:
  ///   - point: 鼠标当前位置（AppKit 全局坐标）
  ///   - width: 期望截取宽度
  ///   - height: 期望截取高度
  func captureRegion(
    around point: CGPoint,
    width: CGFloat = 480,
    height: CGFloat = 120
  ) async throws -> (image: CGImage, appKitRect: NSRect) {
    guard Self.hasScreenCapturePermission() else {
      // throws：加了这个才能使用throw
      throw CaptureError.permissionDenied
    }
    // 根据鼠标所在坐标定位其所在的 NSScreen 显示器
    let screen = ScreenGeometry.findScreen(for: point)
    // 根据中心点与期望宽高，换算出 AppKit 坐标系与 ScreenCaptureKit 坐标系下的裁剪区域
    let (appKitRect, scDisplayRect) = ScreenGeometry.calculateCropRect(
      center: point,
      width: width,
      height: height,
      in: screen
    )

    // SCShareableContent：取系统当前可共享内容（屏幕、窗口等）
    // excludingDesktopWindows：是否排除桌面层的窗口（比如壁纸、桌面图标这类系统窗口）
    // onScreenWindowsOnly：是否只返回当前屏幕上可见的窗口
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    // 获取本应用进程的 Process ID
    let myPid = ProcessInfo.processInfo.processIdentifier
    // 筛选出本应用自身的所有窗口，供后续滤除
    let excludedApps = content.applications.filter { $0.processID == myPid }
    // 获取当前 NSScreen 对应的 CGDirectDisplayID
    guard let targetDisplayID = ScreenGeometry.displayID(for: screen),
      // 匹配 ScreenCaptureKit 中对应的物理显示器，若未匹配则默认降级取首个显示器
      let scDisplay = content.displays.first(where: { $0.displayID == targetDisplayID })
        ?? content.displays.first
    else {
      // 若无法找到有效显示器则抛出定位失败错误
      throw CaptureError.noDisplayFound
    }
    // SCContentFilter：告诉系统“我想捕获哪个屏幕/哪些窗口，需要包含哪些应用，或者排除哪些应用”
    let filter = SCContentFilter(
      display: scDisplay,
      excludingApplications: excludedApps,
      exceptingWindows: []
    )
    // SCStreamConfiguration：捕获参数配置对象 决定输出的帧"长什么样"
    let config = SCStreamConfiguration()
    config.sourceRect = scDisplayRect  // 指定在目标显示器中的局部裁剪范围
    let scale = screen.backingScaleFactor  // 获取屏幕的缩放比例
    // 计算最终物理像素宽高
    config.width = max(1, Int(scDisplayRect.width * scale))
    config.height = max(1, Int(scDisplayRect.height * scale))
    config.showsCursor = false  // 隐藏光标，避免遮挡要识别的文字
    // SCScreenshotManager：单张截图
    let cgImage = try await SCScreenshotManager.captureImage(
      contentFilter: filter,
      configuration: config
    )

    return (cgImage, appKitRect)
  }
}
