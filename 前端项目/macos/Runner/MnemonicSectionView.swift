import AppKit
import SwiftUI

// AI 助记状态控制器（对应 Dart 侧 MnemonicNotifier）
// final class：不能被继承
// ObservableObject：可被SwiftUI观察 内部用@Published设立响应式属性 订阅端用@StateObject store = MnemonicStore() 并store.key用在模板中响应式更新
@MainActor
final class MnemonicStore: ObservableObject {
  @Published var word: String = ""  // 当前在查的单词
  @Published var content: String = ""  // 流式助记内容 会逐渐变长
  @Published var isLoading: Bool = false  // 是否等待结果返回
  @Published var isStreaming: Bool = false  // 是否流式生成中
  @Published var error: String? = nil
  // Task：异步任务 第一个泛型参数表示返回值类型 第二个泛型参数表示任务失败时的错误类型
  private var streamTask: Task<Void, Never>? = nil
  // 当前单词的助记是否已经完整生成过
  private var hasCompleted: Bool = false

  // 加载指定单词的 AI 助记
  func load(word: String, force: Bool = false) {
    let cleanWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanWord.isEmpty else {
      // 单词为空时
      cancel()
      self.word = ""
      self.content = ""
      self.isLoading = false
      self.isStreaming = false
      self.error = nil
      self.hasCompleted = false
      return
    }
    // caseInsensitiveCompare：返回ComparisonResult枚举 .orderedSame表示相同
    if !force && self.word.caseInsensitiveCompare(cleanWord) == .orderedSame
      && (hasCompleted || isStreaming || isLoading)
      && (!content.isEmpty || isStreaming || isLoading)
    {
      return
    }

    streamTask?.cancel()
    streamTask = nil

    self.word = cleanWord
    self.content = ""
    self.isLoading = true
    self.isStreaming = false
    self.error = nil
    self.hasCompleted = false

    streamTask = Task { [weak self] in
      guard let self else { return }

      do {
        // for try await ... in：swift异步序列遍历写法 逐条接收异步数据 并允许抛出错误
        for try await delta in MnemonicService.stream(word: cleanWord, force: force) {
          if Task.isCancelled { return }
          if !delta.isEmpty {
            self.content += delta
            self.isLoading = false
            self.isStreaming = true
            self.error = nil
          }
        }

        if Task.isCancelled { return }
        self.isLoading = false
        self.isStreaming = false
        self.hasCompleted = !self.content.isEmpty
      } catch {
        if Task.isCancelled || error is CancellationError
          || (error as? URLError)?.code == .cancelled
        {
          return
        }
        self.isLoading = false
        self.isStreaming = false
        self.error = error.localizedDescription
      }
    }
  }

  /// 强制重新生成当前单词助记
  func refresh() {
    guard !word.isEmpty else { return }
    load(word: word, force: true)
  }

  /// 中断正在进行的流式请求
  func cancel() {
    streamTask?.cancel()
    streamTask = nil
    if isLoading || isStreaming {
      isLoading = false
      isStreaming = false
    }
  }
}

// AI 助记卡片组件（样式与功能与 Flutter 主界面 _buildAiMnemonicSection 保持一致）
struct MnemonicSectionView: View {
  let word: String
  // 监听继承自ObservableObject的控制器 对应@Published 当其发生变化时进行响应式更新
  @StateObject private var store = MnemonicStore()
  @State private var justCopied: Bool = false
  @State private var copyFeedbackTask: Task<Void, Never>? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // 标题栏：AI 图标、标题、流式生成状态胶囊、复制与重新生成按钮
      VStack(spacing: 0) {
        HStack(spacing: 6) {
          HStack(spacing: 6) {
            Image(systemName: "sparkles")
              .font(.system(size: 13, weight: .semibold))
              .foregroundStyle(Color.accentColor)

            Text("AI 助记")
              .font(.system(size: 13, weight: .bold))
              .foregroundStyle(.primary)

            if store.isStreaming {
              HStack(spacing: 4) {
                ProgressView()
                  .controlSize(.mini)
                  .scaleEffect(0.75)
                Text("生成中...")
                  .font(.system(size: 10, weight: .medium))
                  .foregroundStyle(Color.accentColor)
              }
              .padding(.horizontal, 6)
              .padding(.vertical, 2)
              .background(Color.accentColor.opacity(0.15))
              .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
          }

          Spacer()

          HStack(spacing: 8) {
            if !store.content.isEmpty {
              Button(action: {
                copyMnemonic()
              }) {
                Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                  .font(.system(size: 12))
                  .foregroundStyle(justCopied ? Color.accentColor : Color.secondary)
                  .frame(width: 20, height: 20)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .help(justCopied ? "已复制" : "复制助记")
            }

            Button(action: {
              store.refresh()
            }) {
              Image(systemName: "arrow.clockwise")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(
                  store.isStreaming ? Color.secondary.opacity(0.35) : Color.secondary
                )
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.isStreaming)
            .help("不满意？重新生成")
          }
        }
        .padding(.vertical, 4)

        Rectangle()
          .fill(Color.primary.opacity(0.12))
          .frame(height: 1)
      }

      // 内容展示区（等待中 / 异常重试 / 富文本流式展示 / 空状态引导）
      if store.isLoading && store.content.isEmpty {
        HStack(spacing: 8) {
          ProgressView()
            .controlSize(.small)
          Text("DeepSeek 正在思考并生成助记方案...")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.primary.opacity(0.04))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(Color.primary.opacity(0.1), lineWidth: 0.8)
        )
      } else if let error = store.error, store.content.isEmpty {
        HStack(spacing: 8) {
          Image(systemName: "info.circle")
            .font(.system(size: 13))
            .foregroundStyle(.red)
          Text(error)
            .font(.system(size: 12))
            .foregroundStyle(.red)
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button("重试") {
            store.refresh()
          }
          .font(.system(size: 12, weight: .medium))
          .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.red.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
          RoundedRectangle(cornerRadius: 8, style: .continuous)
            .stroke(Color.red.opacity(0.3), lineWidth: 0.8)
        )
      } else if !store.content.isEmpty {
        Text(buildMnemonicAttributedString(store.content, isStreaming: store.isStreaming))
          .font(.system(size: 13))
          .lineSpacing(5)
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(12)
          .background(Color.primary.opacity(0.04))
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .stroke(Color.primary.opacity(0.1), lineWidth: 0.8)
          )
      } else {
        Button(action: {
          store.refresh()
        }) {
          HStack(spacing: 6) {
            Image(systemName: "sparkles")
              .font(.system(size: 12))
            Text("点击生成当前单词的 AI 助记")
              .font(.system(size: 12))
          }
          .foregroundStyle(Color.accentColor)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 10)
          .padding(.horizontal, 12)
          .background(Color.primary.opacity(0.03))
          .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .stroke(Color.primary.opacity(0.1), lineWidth: 0.8)
          )
        }
        .buttonStyle(.plain)
      }
    }
    .task(id: word) {
      store.load(word: word, force: false)
    }
    .onDisappear {
      store.cancel()
      copyFeedbackTask?.cancel()
    }
  }
  // 复制助记内容
  private func copyMnemonic() {
    let pasteboard = NSPasteboard.general
    // 清空剪贴板
    pasteboard.clearContents()
    // 写入剪贴板 第一个参数：内容 forType：按什么格式存取
    pasteboard.setString(store.content, forType: .string)

    justCopied = true
    // 防抖恢复复制图标
    copyFeedbackTask?.cancel()
    copyFeedbackTask = Task {
      try? await Task.sleep(for: .milliseconds(1200))
      guard !Task.isCancelled else { return }
      justCopied = false
    }
  }

  // 解析 [标题]：内容，将标题以加粗及主题色高亮，并在流式输出时附带光标
  // AttributedString：富文本
  private func buildMnemonicAttributedString(_ rawText: String, isStreaming: Bool)
    -> AttributedString
  {
    let cleanText = rawText.replacingOccurrences(of: "**", with: "")
    // 准备一个空富文本，用来拼接结果
    var result = AttributedString()
    let pattern = #"\[[^\]]+\][：:]"#
    let regex = try? NSRegularExpression(pattern: pattern)
    // ..<运算符：返回Range<String.Index>类型范围
    let nsRange = NSRange(cleanText.startIndex..<cleanText.endIndex, in: cleanText)
    let matches = regex?.matches(in: cleanText, range: nsRange) ?? []
    // 记录上一次处理到的位置
    var lastIndex = cleanText.startIndex

    for match in matches {
      guard let matchRange = Range(match.range, in: cleanText) else { continue }
      if matchRange.lowerBound > lastIndex {
        var normalPart = AttributedString(String(cleanText[lastIndex..<matchRange.lowerBound]))
        // 普通文字 设为普通颜色
        normalPart.foregroundColor = .primary
        result.append(normalPart)
      }
      // 截取标题部分
      var headerPart = AttributedString(String(cleanText[matchRange]))
      // 标题用主题色 并加粗
      headerPart.foregroundColor = .accentColor
      headerPart.font = .system(size: 13, weight: .bold)
      result.append(headerPart)
      // 位置移动到标题结尾
      lastIndex = matchRange.upperBound
    }
    if lastIndex < cleanText.endIndex {
      // 最后一个标题后面如果还有剩余文字
      var tailPart = AttributedString(String(cleanText[lastIndex..<cleanText.endIndex]))
      tailPart.foregroundColor = .primary
      result.append(tailPart)
    }
    if isStreaming {
      // 如果还在生成中 末尾加一个块状“光标”，模拟打字机效果
      var cursorPart = AttributedString(" ▌")
      cursorPart.foregroundColor = .accentColor
      cursorPart.font = .system(size: 13, weight: .bold)
      result.append(cursorPart)
    }

    return result
  }
}
