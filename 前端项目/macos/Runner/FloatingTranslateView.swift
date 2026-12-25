import SwiftUI

// 测"中间滚动区内容"的高度
// PreferenceKey协议：SwiftUI中子视图把数据传递给父视图的机制 和@binding父传子正好相反
private struct FloatingScrollHeightPreferenceKey: PreferenceKey {
  // defaultValue：协议要求的默认值 子视图未上报时父视图拿到的就是0
  static var defaultValue: CGFloat = 0
  // reduce：协议要求的合并规则 多个子视图上报SwiftUI会逐个调用reduce将其合并
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}
// 测"整个浮窗"的总高度
// 分两个PreferenceKey是为了结果互不干扰 同一个PreferenceKey会被reduce合并
private struct FloatingTotalHeightPreferenceKey: PreferenceKey {
  static var defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
    value = max(value, nextValue())
  }
}

// 封装 AppKit 原生 NSTextField，支持自动全选、按键删除、聚焦编辑与回车即时提交
// NSViewRepresentable：继承View协议
struct FloatingQueryTextField: NSViewRepresentable {
  @Binding var text: String
  var placeholder: String = "输入单词..."
  var onSubmit: () -> Void
  var onCancel: () -> Void
  // 挂载视图时调用
  func makeCoordinator() -> Coordinator {
    Coordinator(self)
  }
  // 创建渲染视图时调用
  func makeNSView(context: Context) -> NSTextField {
    let textField = NSTextField()
    textField.isBordered = false  // 去除默认边框
    textField.drawsBackground = false  // 背景透明
    textField.focusRingType = .none  // 禁用获得焦点时的默认光晕
    textField.font = .systemFont(ofSize: 13, weight: .semibold)
    textField.textColor = .labelColor  // 使用系统颜色
    textField.placeholderString = placeholder
    textField.cell?.isScrollable = true  // 超出宽度时滚动
    textField.cell?.wraps = false  // 禁止自动换行
    textField.maximumNumberOfLines = 1  // 最大行数
    // 抗压缩优先级：允许被压缩 防止按钮挤出屏幕
    textField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    // 抗拉伸优先级
    textField.setContentHuggingPriority(.defaultLow, for: .horizontal)
    // 将自定义类设为代理，捕获文本变动、回车及 Esc 按键事件
    textField.delegate = context.coordinator
    // 把 SwiftUI 传入的初始绑定字符串赋值给 AppKit 输入框
    textField.stringValue = text

    // 延迟到主线程下一个 RunLoop，待宿主窗口建立连接后立即获得焦点并全选文本
    DispatchQueue.main.async {
      // textField.window：获取窗口对象
      if let window = textField.window {
        // 把焦点给textField
        window.makeFirstResponder(textField)
        // textField全选
        textField.selectText(nil)
      }
    }
    return textField
  }
  // 状态数据如@Binding变化视图重新渲染时调用
  func updateNSView(_ nsView: NSTextField, context: Context) {
    // SwiftUI -> AppKit：外部状态变了(清空输入框、外部重新划词)
    // 防止死循环 仅外层传入text与当前内容不一致时才同步
    if nsView.stringValue != text {
      nsView.stringValue = text
    }
  }
  // class声明在内部实现命名空间隔离
  class Coordinator: NSObject, NSTextFieldDelegate {
    // 保存外部FloatingQueryTextField结构体的引用 当监听到appkit事件时 通过parent.text修改SwiftUI绑定的状态 以及调用外部闭包
    var parent: FloatingQueryTextField
    init(_ parent: FloatingQueryTextField) {
      self.parent = parent
    }
    // 输入框编辑时触发
    func controlTextDidChange(_ obj: Notification) {
      // AppKit -> SwiftUI：输入框修改
      // obj.object：发送该通知的源对象 当前是输入框
      if let tf = obj.object as? NSTextField {
        // @Binding是SwiftUI的响应式机制 而NSTextField是AppKit原生控件 因此需要NSTextFieldDelegate的回调函数捕获事件手动赋值 才能将实时输入传递给SwiftUI响应式
        parent.text = tf.stringValue
      }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
      -> Bool
    {
      // #selector(...) ：方法签名 而非运行时的值或变量
      // #selector(NSResponder.insertNewline(_:))：enter键
      // NSResponder：该方法定义在哪个类中
      // insertNewline：方法名 :号表示有一个入参 _表示忽略该入参
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        parent.onSubmit()
        return true
      } else if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
        // #selector(NSResponder.insertNewline(_:))：esc键
        parent.onCancel()
        return true
      }
      return false
    }
  }
}

/// FloatingTranslateView：跟随鼠标光标弹出的划词快速翻译悬浮面板视图
struct FloatingTranslateView: View {
  let keyword: String
  @Binding var isPinned: Bool
  var onClose: () -> Void
  // 浮窗总高度变化时调用
  var onHeightChange: ((CGFloat) -> Void)? = nil

  @State private var queryText: String
  @State private var isSearching: Bool = true
  @State private var matchedWord: WordItem? = nil
  @State private var searchResults: [WordItem] = []
  @State private var copyTooltip: String = "复制"
  @State private var debounceTask: Task<Void, Never>? = nil
  // 中间滚动区当前应显示的高度
  @State private var dynamicScrollHeight: CGFloat = 100
  // 滚动区的最小高度 防止浮窗缩成一条线
  private let minScrollHeight: CGFloat = 70
  // 滚动区的最大高度
  private let maxScrollHeight: CGFloat = 340

  init(
    keyword: String,  // 划词得到的关键词
    isPinned: Binding<Bool>,  // 是否固定浮窗
    // @escaping：允许闭包在当前函数返回后依然存活 直到ARC计数清零被回收
    onClose: @escaping () -> Void,  // 关闭回调
    // 可选类型默认是@escaping的
    onHeightChange: ((CGFloat) -> Void)? = nil
  ) {
    self.keyword = keyword
    self._isPinned = isPinned
    self.onClose = onClose
    // 后面拿到高度时调用
    self.onHeightChange = onHeightChange
    // 因为顶部输入框queryText支持即时编辑，且它的初始内容要等于传入的 keyword 因此需要手动实现init
    // ⚠️ 虽然没声明过_queryText 但只要是@开头的属性包装器 swift都会生成_xxx、$xxx同胞变量
    // 因为queryText是由@State修饰的，在init阶段变量尚未初始化，无法直接给self.queryText赋值；所以需要访问编译器生成的底层存储属性_queryText，直接构建State容器并注入初始值keyword
    self._queryText = State(initialValue: keyword)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      // 1. 顶部操作工具栏：包含实时回显/编辑查询词输入框、钉住按钮、复制按钮、关闭按钮
      HStack(spacing: 8) {
        // 实时回显与可编辑查词输入框（替代原先固定的“划词翻译”标题）
        HStack(spacing: 6) {
          Image(systemName: "character.book.closed.fill")
            .font(.system(size: 12))
            .foregroundStyle(Color.accentColor)

          FloatingQueryTextField(
            text: $queryText,
            placeholder: "输入单词...",
            onSubmit: {
              triggerSearchImmediately()
            },
            onCancel: {
              onClose()
            }
          )
          .frame(height: 18)

          if !queryText.isEmpty {
            Button(action: {
              queryText = ""
              handleQueryChange("")
            }) {
              Image(systemName: "xmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            // .help：同html标签上的title属性
            .help("清空")
          }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        // overlay：当前视图上方覆盖一层视图
        .overlay(
          RoundedRectangle(cornerRadius: 6, style: .continuous)
            .stroke(Color.primary.opacity(0.12), lineWidth: 0.8)
        )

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
              Text("正在翻译 “\(queryText)”...")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 24)
          } else if let word = matchedWord {
            // 复用现有的原生单词详情组件
            WordDetailContentView(item: word)
          } else if queryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            VStack(spacing: 8) {
              Image(systemName: "pencil.line")
                .font(.system(size: 24))
                .foregroundStyle(.tertiary)
              Text("输入单词进行查询")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 32)
          } else {
            // 未匹配到字典词条（例如划选了长句、短语或未收录内容）
            VStack(alignment: .leading, spacing: 10) {
              HStack(alignment: .top) {
                Text(queryText)
                  .font(.system(size: 16, weight: .semibold))
                  .lineLimit(4)

                Spacer()

                // 提供基础朗读功能
                Button(action: {
                  SpeechManager.shared.speak(queryText)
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
        // 给VStack加一个背景，用来测量VStack的尺寸
        // 因为背景和视图尺寸完全一致 且不影响布局 适合隐形测量
        .background(
          GeometryReader { geo in
            Color.clear.preference(
              key: FloatingScrollHeightPreferenceKey.self,
              value: geo.size.height
            )
          }
        )
      }
      // 监听ScrollView滚动区高度
      // onPreferenceChange：监听子视图通过.preference的上报 接收遵守PreferenceKey协议的元类型(.self)参数
      // 因为PreferenceKey协议成员都是静态类型 不需要实例
      .onPreferenceChange(FloatingScrollHeightPreferenceKey.self) { newHeight in
        let clamped = min(max(newHeight, minScrollHeight), maxScrollHeight)
        if abs(dynamicScrollHeight - clamped) > 1 {
          dynamicScrollHeight = clamped
        }
      }
      .frame(height: min(max(dynamicScrollHeight, minScrollHeight), maxScrollHeight))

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
            keyword: queryText,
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
    // fixedSize：是否应用理想尺寸
    .fixedSize(horizontal: false, vertical: true)
    .background(
      GeometryReader { geo in
        Color.clear.preference(
          key: FloatingTotalHeightPreferenceKey.self,
          value: geo.size.height
        )
      }
    )
    .onPreferenceChange(FloatingTotalHeightPreferenceKey.self) { totalHeight in
      onHeightChange?(totalHeight)
    }
    .background(.ultraThinMaterial)  // macOS 原生毛玻璃背景
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 12, style: .continuous)
        .stroke(Color.primary.opacity(0.12), lineWidth: 0.8)
    )
    .shadow(color: Color.black.opacity(0.18), radius: 10, x: 0, y: 5)
    .task {
      // .task 触发时机：当前视图即将挂载到界面上时 且与视图生命周期绑定
      await performSearch(queryText)
    }
    // 视图(浮窗)关闭时执行
    .onDisappear {
      debounceTask?.cancel()
    }
    // onChange：监听独立数据源
    // 挂在VStack上 是因为对整个页面的全局业务状态监听 因此挂载在根容器上
    .onChange(of: queryText) { _, newQuery in
      // 监听输入框变化 触发防抖延迟搜索
      handleQueryChange(newQuery)
    }
    .onChange(of: keyword) { _, newKeyword in
      // 监听外部重新划词 如果浮窗处于打开状态，用户在其他软件中划选了另一个新词，外部传入的keyword发生变化 同步更新queryText 并立即发起查词
      queryText = newKeyword
      triggerSearchImmediately(for: newKeyword)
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
      pasteboard.setString(queryText, forType: .string)
    }
  }

  // 输入变化时的防抖查询
  private func handleQueryChange(_ newQuery: String) {
    debounceTask?.cancel()
    let cleanQuery = newQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanQuery.isEmpty else {
      matchedWord = nil
      searchResults = []
      isSearching = false
      return
    }
    isSearching = true
    debounceTask = Task {
      try? await Task.sleep(for: .milliseconds(300))
      guard !Task.isCancelled else { return }
      await performSearch(cleanQuery)
    }
  }

  // 回车或重置时立即触发查询
  private func triggerSearchImmediately(for text: String? = nil) {
    debounceTask?.cancel()
    let textToSearch = text ?? queryText
    let cleanQuery = textToSearch.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanQuery.isEmpty else {
      matchedWord = nil
      searchResults = []
      isSearching = false
      return
    }
    isSearching = true
    debounceTask = Task {
      await performSearch(cleanQuery)
    }
  }

  /// 请求 Go 后端词典接口检索
  private func performSearch(_ query: String) async {
    let cleanQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleanQuery.isEmpty else {
      // 在主线程更新UI状态 否则可能因多线程竞争或后台线程更新UI导致不生效
      await MainActor.run {
        self.matchedWord = nil
        self.searchResults = []
        self.isSearching = false
      }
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
      await MainActor.run {
        self.isSearching = false
      }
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
        self.searchResults = []
        self.matchedWord = nil
        self.isSearching = false
      }
    }
  }
}
