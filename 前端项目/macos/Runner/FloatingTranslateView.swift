import SwiftUI

/// FloatingTranslateView：跟随鼠标光标弹出的划词快速翻译悬浮面板视图
struct FloatingTranslateView: View {
  let keyword: String
  @Binding var isPinned: Bool
  var onClose: () -> Void

  @State private var isSearching: Bool = true
  @State private var matchedWord: WordItem? = nil
  @State private var searchResults: [WordItem] = []
  @State private var copyTooltip: String = "复制"

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      // 1. 顶部操作工具栏：包含标题、钉住按钮、复制按钮、关闭按钮
      HStack(spacing: 8) {
        HStack(spacing: 5) {
          Image(systemName: "character.book.closed.fill")
            .font(.system(size: 13))
            .foregroundStyle(Color.accentColor)
          Text("划词翻译")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.primary)
        }

        Spacer()

        // 钉住按钮：钉住后点击浮窗外部区域不会自动关闭
        Button(action: {
          isPinned.toggle()
        }) {
          Image(systemName: isPinned ? "pin.fill" : "pin")
            .font(.system(size: 12))
            .foregroundStyle(isPinned ? Color.accentColor : Color.secondary)
            .padding(4)
        }
        .buttonStyle(.plain)
        .help(isPinned ? "取消固定浮窗" : "固定浮窗（点击外部不消失）")

        // 快捷复制按钮
        Button(action: {
          copyTranslationToClipboard()
        }) {
          Image(systemName: "doc.on.doc")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .padding(4)
        }
        .buttonStyle(.plain)
        .help("复制释义")

        // 关闭浮窗按钮
        Button(action: {
          onClose()
        }) {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: 13))
            .foregroundStyle(.secondary)
            .padding(4)
        }
        .buttonStyle(.plain)
        .help("关闭 (Esc)")
      }

      Divider().padding(.vertical, 2)

      // 2. 中部内容展示区（支持限制高度下的自适应滚动）
      ScrollView(.vertical, showsIndicators: true) {
        VStack(alignment: .leading, spacing: 8) {
          if isSearching {
            HStack(spacing: 8) {
              ProgressView()
                .controlSize(.small)
              Text("正在翻译 “\(keyword)”...")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
          } else if let word = matchedWord {
            // 复用现有的原生单词详情组件
            WordDetailContentView(item: word)
          } else {
            // 未匹配到字典词条（例如划选了长句、短语或未收录内容）
            VStack(alignment: .leading, spacing: 10) {
              HStack(alignment: .top) {
                Text(keyword)
                  .font(.system(size: 16, weight: .semibold))
                  .lineLimit(4)

                Spacer()

                // 提供基础朗读功能
                Button(action: {
                  SpeechManager.shared.speak(keyword)
                }) {
                  Image(systemName: "speaker.wave.2")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("朗读文本")
              }

              Text("本地词库暂未收录该词条详细释义")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
            .padding(.vertical, 8)
          }
        }
        .padding(.horizontal, 2)
      }
      .frame(maxHeight: 280)

      Divider().padding(.vertical, 2)

      // 3. 底部栏：提供“在主窗口中打开”联动
      HStack {
        Text("快捷查词")
          .font(.caption2)
          .foregroundStyle(.tertiary)

        Spacer()

        Button(action: {
          // 同步搜索词到 Flutter 主窗口并唤起
          let wordToSelect = matchedWord?.word ?? ""
          FlutterBridge.shared.syncSearch(
            keyword: keyword,
            selectedWord: wordToSelect
          )
          (NSApp.delegate as? AppDelegate)?.showMainWindow()
          onClose()
        }) {
          HStack(spacing: 4) {
            Text("在主窗口中打开")
            Image(systemName: "arrow.up.forward.app")
          }
          .font(.caption)
        }
        .buttonStyle(.link)
      }
    }
    .padding(12)
    .frame(width: 320)
    .background(.ultraThinMaterial)  // macOS 原生毛玻璃背景
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.primary.opacity(0.12), lineWidth: 0.8)
    )
    .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 5)
    .task {
      // .task 触发时机：当前视图即将挂载到界面上时 且与视图生命周期绑定
      await performSearch(keyword)
    }
  }

  /// 复制当前查词内容到剪贴板
  private func copyTranslationToClipboard() {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    if let word = matchedWord {
      let fullText = "\(word.word)\n\(word.displayTranslation)"
      pasteboard.setString(fullText, forType: .string)
    } else {
      pasteboard.setString(keyword, forType: .string)
    }
  }

  /// 请求 Go 后端词典接口检索
  private func performSearch(_ query: String) async {
    let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanQuery.isEmpty else {
      // 在主线程更新UI状态 否则可能因多线程竞争或后台线程更新UI导致不生效
      await MainActor.run { isSearching = false }
      return
    }
    // URLComponents 不发请求 只用来解析和拼接 URL
    var components = URLComponents()
    components.scheme = "http"
    components.host = "127.0.0.1"
    components.port = 8080
    components.path = "/api/search"
    components.queryItems = [URLQueryItem(name: "keyword", value: cleanQuery)]

    guard let url = components.url else {
      await MainActor.run { isSearching = false }
      return
    }

    do {
      let (data, _) = try await URLSession.shared.data(from: url)
      let response = try JSONDecoder().decode(ApiResponse<[WordItem]>.self, from: data)
      let items = response.body

      // 优先寻找完全匹配的词项（不区分大小写），否则取第一个结果
      let exact =
        // caseInsensitiveCompare：用来做排序的 比较调用者和传入顺序 返回并不是布尔值 而是状态
        // 因此要加 == .orderedSame 判断才能比较是否相等
        items.first(where: { $0.word.caseInsensitiveCompare(cleanQuery) == .orderedSame })
        ?? items.first

      await MainActor.run {
        self.searchResults = items
        self.matchedWord = exact
        self.isSearching = false
      }
    } catch {
      await MainActor.run {
        self.isSearching = false
      }
    }
  }
}
