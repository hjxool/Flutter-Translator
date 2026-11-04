import AppKit
import CoreGraphics
// 苹果自然语言处理框架，提供精准的跨语言分词器（NLTokenizer）
import NaturalLanguage
// 苹果计算机视觉框架，提供底层离线高精度 OCR 文本识别（Vision）
import Vision

/// TextRecognitionService：负责针对局部截屏执行 Vision 文本识别，并精确匹配光标下的单词
final class TextRecognitionService {
  static let shared = TextRecognitionService()

  struct WordHitResult {
    let word: String  // 目标单词
    let wordRectOnScreen: NSRect  // 目标单词在屏幕上的坐标和尺寸
    let lineText: String  // 目标单词所在整行文本（提供上下文语境）
  }

  private init() {}

  /// 在指定图像与截图区域中，提取处于鼠标坐标下的目标单词
  /// - Parameters:
  ///   - image: 截取的局部屏幕图像
  ///   - cropRect: 该图像对应的 AppKit 全局坐标矩形
  ///   - mouseLocation: 鼠标触发位置（AppKit 全局坐标）
  func recognizeWord(
    in image: CGImage,
    cropRect: NSRect,
    at mouseLocation: CGPoint
  ) throws -> WordHitResult? {
    // Vision 框架的坐标系范围是 [0, 1]，原点在左下角
    // 全局鼠标坐标转换为相对截图区域的比例坐标
    let normalizedMouse = ScreenGeometry.appKitToVisionNormalized(
      point: mouseLocation,
      in: cropRect
    )
    let mx = normalizedMouse.x
    let my = normalizedMouse.y
    // 创建文字识别请求对象
    let request = VNRecognizeTextRequest()
    // 设置识别精度为准确优先（.accurate 比 .fast 更准，适合划词取词）
    request.recognitionLevel = .accurate
    // 指定优先识别的语言列表：美式英语与简体中文
    request.recognitionLanguages = ["en-US", "zh-Hans"]
    // 启用语言上下文纠错（根据词典自动矫正形近字母识别错误）
    request.usesLanguageCorrection = true
    // 创建图像请求处理器，传入局部截图
    // [:] 表示空字典
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    // 同步执行 OCR 识别请求，识别失败会抛出异常
    // try：放在会抛错的调用前面 起到标记作用 并将错误传递给外层do catch
    try handler.perform([request])
    // 获取 OCR 识别出的所有文本行观测结果数组；若为空则说明图像中无文字，直接退出
    guard let observations = request.results,
      !observations.isEmpty
    else {
      return nil
    }
    // 在所有识别出的行中，定位鼠标所停留的那一行
    // 计算 Y 轴上下浮动的容差比例：至少 0.02（2%），或对应实际 10 像素的高度比例
    let verticalTolerance: CGFloat = max(0.02, 10.0 / cropRect.height)
    // 过滤出所有在垂直高度区间覆盖了鼠标 Y 坐标的文字行
    let candidateLines = observations.filter { obs in
      let box = obs.boundingBox
      // 只要鼠标 Y 坐标在 [行下边界 - 容差, 行上边界 + 容差] 之间就算候选行
      return my >= (box.minY - verticalTolerance) && my <= (box.maxY + verticalTolerance)
    }

    let targetObservation: VNRecognizedTextObservation  // 保存最终选中的目标文本行
    // 如果有多个候选行（如行距很密），选中心 Y 轴离鼠标最近的那一行
    if let best = candidateLines.min(by: {
      abs($0.boundingBox.midY - my) < abs($1.boundingBox.midY - my)
    }) {
      targetObservation = best
    } else {
      // 若无直接垂直命中的行，取整体距离鼠标最近的一行
      guard
        let closest = observations.min(by: {
          let dy = abs($0.boundingBox.midY - my)  // 计算行与鼠标在 Y 轴的距离
          // 计算行在 X 轴上与鼠标的最短横向间距（若鼠标在行 X 区间内则 dx 为 0）
          let dx = max(0, max($0.boundingBox.minX - mx, mx - $0.boundingBox.maxX))
          // 使用勾股定理计算综合距离，选取离鼠标最近的观测行
          return hypot(dx, dy)
            < hypot(
              max(0, max($1.boundingBox.minX - mx, mx - $1.boundingBox.maxX)),
              abs($1.boundingBox.midY - my))
        })
      else {
        return nil
      }
      targetObservation = closest
    }
    // 从选中的行中取出置信度最高（Top 1）的识别文本候选项
    // Vision 在图中找到的一块文字区域 但区域里写的是什么并不确定 topCandidates 取的就是这些不同的读法
    // 这一行写的是什么字，可能有多种猜测，每种猜测都有一个置信度
    guard let candidate = targetObservation.topCandidates(1).first else {
      return nil
    }
    let fullText = candidate.string  // 获取该行对应的完整字符串
    guard !fullText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }

    // 初始化分词器，按"词（word）"粒度进行切分（支持中英文分词）
    let tokenizer = NLTokenizer(unit: .word)
    tokenizer.string = fullText  // 传入待切分的整行文本
    // 声明存储切出的所有词及其归一化矩形框的列表
    var tokenBoxes: [(word: String, box: CGRect)] = []
    // 缓存整行的归一化矩形框，供后续兜底插值估算使用
    let lineBox = targetObservation.boundingBox
    // enumerateTokens：逐个列举分词结果 ..<：范围连接符[起点, 终点)
    tokenizer.enumerateTokens(in: fullText.startIndex..<fullText.endIndex) { range, _ in
      // range：同时包含了“起始位置”和“结束位置”的区间对象
      let rawWord = String(fullText[range])  // 拿到拆开后的单词
      var wordBox: CGRect?  // 单词框定位及尺寸
      // 使用 Vision 提供的 API 获取该子串在图像中的精确归一化矩形
      if let rectObs = try? candidate.boundingBox(for: range) {
        let box = rectObs.boundingBox
        // 兜底策略：有时 Vision 无法细分词，会把整行区域当成词区域返回（宽度超过整行85% 且 字符串不止一个词）
        if box.width >= lineBox.width * 0.85 && fullText.count > 1 {
          // 拿单词下标除以总字数算出百分比，在整行区域的横轴上切出对应比例的位置
          wordBox = Self.interpolateBox(
            for: range,
            in: fullText,
            lineBox: lineBox
          )
        } else {
          wordBox = box
        }
      } else {
        // Vision 无法获取该区间位置时
        wordBox = Self.interpolateBox(
          for: range,
          in: fullText,
          lineBox: lineBox
        )
      }

      if let validBox = wordBox {
        // 如果成功计算出有效的矩形框，记录到列表中
        tokenBoxes.append((rawWord, validBox))
      }
      // 继续枚举下一个分词
      return true
    }

    // 在切出的所有单词中，寻找鼠标光标真正命中的词
    let hitPoint = CGPoint(x: mx, y: my)  // 鼠标点击位置
    var matchedToken: (word: String, box: CGRect)?  // 保存最终匹配到的单词

    // 优先查找：鼠标是否直接落在某个单词的矩形框内部
    for item in tokenBoxes {
      if item.box.contains(hitPoint) {
        matchedToken = item
        break
      }
    }

    // 次优容差查找：若鼠标悬停在字母之间或单词边缘几像素内
    if matchedToken == nil {
      // 计算水平容差：至少 0.03（3%），或相当于 15 像素宽度在截图中的比例
      let horizontalTolerance: CGFloat = max(0.03, 15.0 / cropRect.width)
      // 筛选在垂直高度范围内、且水平距离在容差内的邻近词
      let nearby = tokenBoxes.filter { item in
        let box = item.box
        let withinY = my >= (box.minY - verticalTolerance) && my <= (box.maxY + verticalTolerance)
        let dx = max(0, max(box.minX - mx, mx - box.maxX))
        return withinY && dx <= horizontalTolerance
      }
      // 从邻近词中选取水平中心点距离鼠标最近的一个词
      matchedToken = nearby.min(by: {
        abs($0.box.midX - mx) < abs($1.box.midX - mx)
      })
    }
    // 如果依然没有命中任何词，返回 nil
    guard let hit = matchedToken else {
      return nil
    }

    // 清洗首尾标点并过滤无效噪点词
    guard let cleanedWord = Self.cleanWord(hit.word) else {
      return nil
    }
    // 将 Vision 归一化比例矩形 [0, 1] 转换回 AppKit 全局屏幕实际物理像素矩形
    let wordRectOnScreen = ScreenGeometry.visionNormalizedToAppKit(
      rect: hit.box,
      in: cropRect
    )

    return WordHitResult(
      word: cleanedWord,
      wordRectOnScreen: wordRectOnScreen,
      lineText: fullText
    )
  }

  // 按字符位置比例估算单词水平区域
  // - Parameters:
  //   - range: 当前单词在整行文本中的字符范围索引
  //   - fullText: 整行完整字符串
  //   - lineBox: 整行在 Vision 中的归一化矩形
  // - Returns: 估算出的该单词归一化矩形
  private static func interpolateBox(
    for range: Range<String.Index>,
    in fullText: String,
    lineBox: CGRect
  ) -> CGRect {
    // 获取整行字符总数（使用 max(1, ...) 规避除以 0 导致崩溃）
    let totalChars = max(1, fullText.count)
    // distance：计算当前词起始字符在整行中的偏移下标（从 0 开始）
    // range.lowerBound：当前单词起始位置
    // 之所以还要用distance计算单词位置 是因为range.lowerBound不是数字
    let startIndex = fullText.distance(from: fullText.startIndex, to: range.lowerBound)
    // 计算当前词的字符长度
    let length = fullText.distance(from: range.lowerBound, to: range.upperBound)
    // 估算每个字符占的宽度
    let charWidth = lineBox.width / CGFloat(totalChars)
    // 当前词的左起点 = 整行左起点 + 起始下标 * 单字宽
    let boxX = lineBox.minX + CGFloat(startIndex) * charWidth
    // 当前词的总宽度 = 词长度 * 单字宽
    let boxW = CGFloat(length) * charWidth
    return CGRect(x: boxX, y: lineBox.minY, width: boxW, height: lineBox.height)
  }

  // 清洗去除标点符号并过滤无效噪点词
  // - Parameter word: 待清洗的原始分词（例如 "\"Hello,\""）
  // - Returns: 清洗后的有效单词（如 "Hello"），若判定为噪点则返回 nil
  private static func cleanWord(_ word: String) -> String? {
    // 定义需要从词头词尾剥离的字符集
    // CharacterSet.whitespacesAndNewlines：Foundation 提供的系统预定义字符集
    let ignoredSet = CharacterSet.whitespacesAndNewlines
      .union(.punctuationCharacters)  // union：并集操作 .punctuationCharacters：预定义的标点字符集
      .union(CharacterSet(charactersIn: "“”‘’\"'()[]{}<>,.?!:;~`@#$%^&*+=|\\/"))
    // trimmingCharacters：把开头结尾按照规则修剪
    let trimmed = word.trimmingCharacters(in: ignoredSet)
    guard !trimmed.isEmpty, trimmed.count <= 64 else {
      return nil
    }
    let hasValidChar = trimmed.contains { char in
      // char.isLetter：判断字符是不是一个字母
      char.isLetter
    }
    guard hasValidChar else {
      return nil
    }
    // 排除单个英文字符（多为噪点或标点被识别为字母），单字中文允许放行
    // ASCII：英文字母、数字、英文标点和控制符
    if trimmed.count == 1, let firstChar = trimmed.first, firstChar.isASCII {
      return nil
    }

    return trimmed
  }
}
