import AppKit
import CoreGraphics

/// ScreenGeometry：处理多显示器环境下 AppKit、ScreenCaptureKit 和 Vision 之间的坐标转换
enum ScreenGeometry {

  // 定位目标屏幕（获取交互点所在的 NSScreen）
  static func findScreen(for point: CGPoint) -> NSScreen {
    // 遍历所有屏幕，找到包含该全局坐标点（point）的屏幕
    // frame：屏幕在全局坐标里的矩形
    return NSScreen.screens.first(where: { NSPointInRect(point, $0.frame) })
      ?? NSScreen.main  // 主屏幕
      ?? NSScreen.screens.first  // 屏幕列表中的第一个屏幕
      ?? NSScreen()  // 空 NSScreen 对象以避免运行时崩溃
  }

  /// 获取 NSScreen 对应的 CGDirectDisplayID（用于与 SCDisplay 匹配）
  static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
    // 声明获取硬件显示器编号的描述键（"NSScreenNumber" 对应底层的 CGDirectDisplayID）
    let key = NSDeviceDescriptionKey("NSScreenNumber")
    // 从屏幕设备属性字典中提取该键对应的值，并尝试转换为 CGDirectDisplayID
    return screen.deviceDescription[key] as? CGDirectDisplayID
  }

  /// 计算以鼠标为中心的截图区域，并分别转换为 AppKit 屏幕坐标与 ScreenCaptureKit 局部坐标
  /// - Parameters:
  ///   - center: 鼠标位置（AppKit 全局坐标）
  ///   - width: 期望截取宽度（默认 480pt）
  ///   - height: 期望截取高度（默认 120pt）
  ///   - screen: 目标显示器
  /// - Returns:
  ///   - appKitRect: 在全局 AppKit 坐标系下的截图矩形（原点在左下角）
  ///   - scDisplayRect: 在该显示器局部坐标系下的 sourceRect（原点在左上角）
  static func calculateCropRect(
    center: CGPoint,
    width: CGFloat = 480,
    height: CGFloat = 120,
    in screen: NSScreen
  ) -> (appKitRect: NSRect, scDisplayRect: CGRect) {
    // 获取目标屏幕在 AppKit 全局坐标下的整体矩形范围
    let screenFrame = screen.frame
    // 确保期望宽高不超过屏幕本身的物理尺寸
    let actualW = min(width, screenFrame.width)
    let actualH = min(height, screenFrame.height)
    // 以中心点为基准，计算截图矩形左下角的坐标
    var minX = center.x - actualW / 2
    var minY = center.y - actualH / 2
    // 检查越界
    if minX < screenFrame.minX {
      minX = screenFrame.minX
    } else if minX + actualW > screenFrame.maxX {
      minX = screenFrame.maxX - actualW
    }
    if minY < screenFrame.minY {
      minY = screenFrame.minY
    } else if minY + actualH > screenFrame.maxY {
      minY = screenFrame.maxY - actualH
    }
    // 构建在 AppKit 全局坐标系下的矩形对象
    let appKitRect = NSRect(x: minX, y: minY, width: actualW, height: actualH)
    // 计算相对于屏幕边缘的偏移量
    let localX = appKitRect.minX - screenFrame.minX
    // ScreenCaptureKit坐标：原点位于该显示器左上角，Y 轴向下增长 因此要用上边相减 转换成ScreenCaptureKit坐标
    let localY = screenFrame.maxY - appKitRect.maxY
    let scDisplayRect = CGRect(x: localX, y: localY, width: actualW, height: actualH)

    return (appKitRect, scDisplayRect)
  }

  // 将 AppKit 全局坐标转换为 Vision 截图内的归一化比例坐标 [0, 1]
  // Vision 坐标原点在截图左下角 (0, 0)，与 AppKit 方向一致
  // OCR 会把截图变成"文字 + 位置" 因此需要转换成[0, 1]比例坐标 计算找出鼠标最近的词
  static func appKitToVisionNormalized(point: CGPoint, in cropRectAppKit: NSRect) -> CGPoint {
    let nx = (point.x - cropRectAppKit.minX) / cropRectAppKit.width
    let ny = (point.y - cropRectAppKit.minY) / cropRectAppKit.height
    return CGPoint(x: nx, y: ny)
  }

  /// 将 Vision 归一化比例矩形转换回 AppKit 全局坐标矩形
  static func visionNormalizedToAppKit(rect: CGRect, in cropRectAppKit: NSRect) -> NSRect {
    // Vision返回的相对截图区域的百分比坐标 因此要乘截图宽高得到相对坐标 加上截图框相对屏幕坐标得到相对屏幕坐标
    let x = cropRectAppKit.minX + rect.minX * cropRectAppKit.width
    let y = cropRectAppKit.minY + rect.minY * cropRectAppKit.height
    let w = rect.width * cropRectAppKit.width
    let h = rect.height * cropRectAppKit.height
    return NSRect(x: x, y: y, width: w, height: h)
  }
}
