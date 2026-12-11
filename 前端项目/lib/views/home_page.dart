import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_translator/providers/search.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  // 与 macOS 原生 FlutterBridge 对应的 MethodChannel
  // MethodChannel：对标 HTTP / RPC。单次请求/调用
  // EventChannel：对标 SSE
  static const MethodChannel _bridgeChannel = MethodChannel(
    'com.flutter_translator/search_bridge',
  );

  late final TextEditingController _searchController;
  Timer? _debounceTimer;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController(
      // text 参数用来初始化输入框
      text: ref.read(searchProvider).keyword,
    );
    _initNativeBridge();
  }

  void _initNativeBridge() {
    // 1. 设置原生主动推送监听（应对主窗口已常驻在后台时的热同步场景）
    // Dart侧：注册监听回调 channel.setMethodCallHandler((call) async { ... })
    _bridgeChannel.setMethodCallHandler((call) async {
      // .method .arguments 都是固定写法
      if (call.method == 'syncSearch') {
        // Map.from 适合动态类型数据 进行校验
        // Map.of 适合编译期满足泛型约束
        final args = Map<String, dynamic>.from(call.arguments as Map);
        _applySync(
          keyword: args['keyword'] as String?,
          selectedWord: args['selectedWord'] as String?,
        );
      }
    });

    // 2. 首帧渲染完成后，主动向原生拉取一次可能遗留的未消费搜索词（应对冷启动场景）
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        // Dart侧：主动发起调用 channel.invokeMethod('method', args)
        // res 就是从swift中(call, result) in ... result(数据)传回的数据
        final res = await _bridgeChannel.invokeMethod<Map>('getPendingSearch');
        if (res != null) {
          final args = Map<String, dynamic>.from(res);
          _applySync(
            keyword: args['keyword'] as String?,
            selectedWord: args['selectedWord'] as String?,
          );
        }
      } catch (e) {
        debugPrint('获取初始同步单词失败: $e');
      }
    });
  }

  void _applySync({String? keyword, String? selectedWord}) {
    if (!mounted) return;

    // 取消可能正在进行的输入框防抖
    _debounceTimer?.cancel();

    final targetKeyword = keyword ?? '';
    final targetSelectedWord = selectedWord ?? '';

    // 更新输入框内容并把光标移至末尾
    _searchController.text = targetKeyword;
    _searchController.selection = TextSelection.collapsed(
      offset: targetKeyword.length,
    );

    // 如果两者均为空，代表彻底清空搜索与详情
    if (targetKeyword.isEmpty && targetSelectedWord.isEmpty) {
      ref.read(searchProvider.notifier).clear();
      return;
    }

    // 更新 Riverpod 状态：设置关键字（自动触发搜索结果列表加载）
    ref.read(searchProvider.notifier).setKeyword(targetKeyword);

    // 同步选中的单词：如果为空字符串，则取消选中并清空右侧详情
    ref.read(searchProvider.notifier).selectWord(targetSelectedWord);
  }

  @override
  void dispose() {
    _bridgeChannel.setMethodCallHandler(null);
    _searchController.dispose();
    _debounceTimer?.cancel();
    super.dispose();
  }

  // 输入防抖处理 延迟提交给 Notifier 触发接口搜索
  void _onSearchChanged(String value) {
    _debounceTimer?.cancel();
    _debounceTimer = Timer(const Duration(milliseconds: 300), () {
      final trimmed = value.trim();
      // 常见ref.read(xxxProvider.notifier)获取控制器 但这里是为了获取state本身
      final currentSelected = ref.read(searchProvider).selectedWord;
      // 当输入框被清空，或输入的新内容与当前选中的词不匹配时，联动重置右侧详情
      final shouldResetSelection =
          trimmed.isEmpty ||
          (currentSelected.isNotEmpty &&
              currentSelected.toLowerCase() != trimmed.toLowerCase());

      ref
          .read(searchProvider.notifier)
          .setKeyword(value, resetSelection: shouldResetSelection);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: colorScheme.surface,
      body: Row(
        children: [
          // 左侧栏
          SizedBox(width: 260, child: _buildLeftSidebar(colorScheme)),
          VerticalDivider(
            width: 1,
            thickness: 1,
            color: colorScheme.outlineVariant,
          ),
          // 右侧词典详情区
          Expanded(child: _buildRightDetail(colorScheme)),
        ],
      ),
    );
  }

  // 搜索输入框
  Widget _buildSearchBox(ColorScheme colorScheme) {
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      alignment: Alignment.center,
      child: Container(
        height: 30,
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: colorScheme.outlineVariant),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            Expanded(
              // child: Text(
              //   'register',
              //   style: TextStyle(color: colorScheme.onSurface, fontSize: 13),
              // ),
              child: TextField(
                controller: _searchController,
                onChanged: _onSearchChanged,
                style: TextStyle(color: colorScheme.onSurface, fontSize: 13),
                decoration: const InputDecoration(
                  border: InputBorder.none,
                  // 减少默认高度与内边距 配合自定义高度
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(vertical: 6),
                ),
              ),
            ),
            InkWell(
              onTap: () {
                _searchController.clear();
                ref.read(searchProvider.notifier).clear();
              },
              child: Icon(Icons.clear, size: 14, color: colorScheme.outline),
            ),
          ],
        ),
      ),
    );
  }

  // 左侧边栏（搜索框 + 词条列表）
  Widget _buildLeftSidebar(ColorScheme colorScheme) {
    final searchResultsAsync = ref.watch(searchListProvider);
    final selectedWord = ref.watch(
      searchProvider.select((state) => state.selectedWord),
    );

    return Container(
      color: colorScheme.surfaceContainerLow,
      child: Column(
        children: [
          // 搜索输入框
          _buildSearchBox(colorScheme),
          Divider(height: 1, thickness: 1, color: colorScheme.outlineVariant),
          // 搜索匹配出的单词列表
          Expanded(
            child: searchResultsAsync.when(
              loading: () => const Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
              error: (error, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(
                    '加载失败: $error',
                    style: TextStyle(color: colorScheme.error, fontSize: 12),
                  ),
                ),
              ),
              data: (data) {
                if (data.isEmpty) {
                  return Center(
                    child: Text(
                      '暂无匹配单词',
                      style: TextStyle(
                        color: colorScheme.outline,
                        fontSize: 12,
                      ),
                    ),
                  );
                }
                return ListView.builder(
                  itemCount: data.length,
                  itemBuilder: (context, index) {
                    final item = data[index];
                    final isSelected =
                        item.word.toLowerCase() == selectedWord.toLowerCase();
                    return InkWell(
                      onTap: () {
                        ref.read(searchProvider.notifier).selectWord(item.word);
                      },
                      child: Container(
                        color: isSelected
                            ? colorScheme.secondaryContainer
                            : Colors.transparent,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2, right: 6),
                              child: Icon(
                                Icons.article_outlined,
                                size: 13,
                                color: isSelected
                                    ? colorScheme.onSecondaryContainer
                                    : colorScheme.onSurfaceVariant,
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.word,
                                    style: TextStyle(
                                      color: isSelected
                                          ? colorScheme.onSecondaryContainer
                                          : colorScheme.onSurface,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    item.displayTranslation,
                                    // 最大显示行数 配合overflow
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: isSelected
                                          ? colorScheme.onSecondaryContainer
                                                .withValues(alpha: 0.8)
                                          : colorScheme.onSurfaceVariant,
                                      fontSize: 11,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // 右侧词条详情展示区
  Widget _buildRightDetail(ColorScheme colorScheme) {
    final detailAsync = ref.watch(wordDetailProvider);

    return Container(
      color: colorScheme.surface,
      child: detailAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Text(
            '详情加载失败: $error',
            style: TextStyle(color: colorScheme.error),
          ),
        ),
        data: (data) {
          if (data == null) {
            final currentWord = ref.watch(
              searchProvider.select((state) => state.selectedWord),
            ); // 选中词
            final currentKeyword = ref.watch(
              searchProvider.select((state) => state.keyword),
            ); // 输入框文本

            final String tip;
            if (currentWord.isNotEmpty) {
              // 查询结果为空 且 选中词不为空
              tip = '未找到 "$currentWord" 的详细释义';
            } else if (currentKeyword.trim().isNotEmpty) {
              // 输入框文本不为空
              tip = '请在左侧列表选择单词查看释义';
            } else {
              // 均为空
              tip = '输入单词开始查询';
            }

            return Center(
              child: Text(
                tip,
                style: TextStyle(color: colorScheme.outline, fontSize: 13),
              ),
            );
          }
          final tagList = data.tagLabels;
          final translations = data.translationLines;
          final exchanges = data.parsedExchanges;
          return ListView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            children: [
              // 单词大标题
              Text(
                data.word,
                style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.bold,
                  color: colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 12),
              // 音标与按钮
              if (data.phonetic.isNotEmpty) ...[
                Row(
                  children: [
                    _buildPhonetic(
                      icon: Icons.volume_up_outlined,
                      label: data.phonetic.startsWith('/')
                          ? data.phonetic
                          : '/${data.phonetic}/',
                      colorScheme: colorScheme,
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              // 标签
              if (tagList.isNotEmpty) ...[
                // Wrap 相当于自动换行的Row
                Wrap(
                  spacing: 6, // 主轴 相邻元素间距
                  runSpacing: 4, // 交叉轴
                  children: tagList
                      .map(
                        (tag) => Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            tag,
                            style: TextStyle(
                              fontSize: 10,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
                const SizedBox(height: 20),
              ],
              // 英汉-汉英词典
              _buildSectionHeader('英汉-汉英词典', colorScheme: colorScheme),
              const SizedBox(height: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: translations
                    .map(
                      (line) => Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          line,
                          style: TextStyle(
                            color: colorScheme.onSurface,
                            fontSize: 13,
                            height: 1.5,
                          ),
                        ),
                      ),
                    )
                    .toList(),
              ),
              // 时态及变形展示
              if (exchanges.isNotEmpty) ...[
                const SizedBox(height: 16),
                _buildSectionHeader('时态与形态变换', colorScheme: colorScheme),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: exchanges.entries
                      .map(
                        (e) => Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${e.key}: ',
                                style: TextStyle(
                                  color: colorScheme.outline,
                                  fontSize: 12,
                                ),
                              ),
                              TextSpan(
                                text: e.value,
                                style: TextStyle(
                                  color: colorScheme.primary,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                ),
              ],
              // AI 助记展示栏
              const SizedBox(height: 20),
              _buildAiMnemonicSection(colorScheme),
            ],
          );
        },
      ),
    );
  }

  // AI 助记卡片与流式展示
  Widget _buildAiMnemonicSection(ColorScheme colorScheme) {
    final mnemonicState = ref.watch(mnemonicProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 标题栏：包含 AI 图标、名称、流式状态指示器与刷新重试按钮
        Container(
          padding: const EdgeInsets.symmetric(vertical: 4),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: colorScheme.outlineVariant, width: 1),
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.auto_awesome,
                    size: 15,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'AI 助记',
                    style: TextStyle(
                      color: colorScheme.onSurface,
                      fontSize: 13,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (mnemonicState.isStreaming)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: colorScheme.primary.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 8,
                            height: 8,
                            child: CircularProgressIndicator(
                              strokeWidth: 1.5,
                              color: colorScheme.primary,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '生成中...',
                            style: TextStyle(
                              color: colorScheme.primary,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
              Row(
                children: [
                  if (mnemonicState.content.isNotEmpty)
                    IconButton(
                      icon: const Icon(Icons.copy_rounded, size: 14),
                      tooltip: '复制助记',
                      visualDensity: VisualDensity.compact,
                      onPressed: () {
                        Clipboard.setData(
                          ClipboardData(text: mnemonicState.content),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('已复制助记内容到剪贴板'),
                            duration: Duration(seconds: 1),
                          ),
                        );
                      },
                    ),
                  IconButton(
                    icon: Icon(
                      Icons.refresh_rounded,
                      size: 15,
                      color: mnemonicState.isStreaming
                          ? colorScheme.outline
                          : colorScheme.onSurfaceVariant,
                    ),
                    tooltip: '不满意？重新生成',
                    visualDensity: VisualDensity.compact,
                    // 正在生成时按钮禁用
                    onPressed: mnemonicState.isStreaming
                        ? null
                        : () => ref.read(mnemonicProvider.notifier).refresh(),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),

        // 内容展示区
        if (mnemonicState.isLoading && mnemonicState.content.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              // surfaceContainerHighest：最高层级表面色
              color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                // outlineVariant：轮廓变体色
                color: colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  'DeepSeek 正在思考并生成助记方案...',
                  style: TextStyle(color: colorScheme.outline, fontSize: 12),
                ),
              ],
            ),
          )
        else if (mnemonicState.error != null && mnemonicState.content.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colorScheme.errorContainer.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: colorScheme.error.withValues(alpha: 0.3),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.info_outline, size: 16, color: colorScheme.error),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    mnemonicState.error!,
                    style: TextStyle(color: colorScheme.error, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () =>
                      ref.read(mnemonicProvider.notifier).refresh(),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: const Text('重试', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          )
        else if (mnemonicState.content.isNotEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.25,
              ),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: colorScheme.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: SelectableText.rich(
              TextSpan(
                children: [
                  ..._buildMnemonicSpans(
                    mnemonicState.content.replaceAll('**', ''),
                    colorScheme,
                  ),
                  if (mnemonicState.isStreaming)
                    TextSpan(
                      text: ' ▌',
                      style: TextStyle(
                        color: colorScheme.primary,
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                ],
              ),
            ),
          )
        else
          InkWell(
            onTap: () => ref.read(mnemonicProvider.notifier).refresh(),
            borderRadius: BorderRadius.circular(8),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.2,
                ),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.auto_awesome_outlined,
                    size: 14,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '点击生成当前单词的 AI 助记',
                    style: TextStyle(color: colorScheme.primary, fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  // 音标
  Widget _buildPhonetic({
    required IconData icon,
    required String label,
    required ColorScheme colorScheme,
  }) {
    return Row(
      children: [
        Icon(icon, size: 14, color: colorScheme.primary),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(color: colorScheme.onSurfaceVariant, fontSize: 12),
        ),
      ],
    );
  }

  // 解析 [标题]：内容，将标题部分以加粗及主色调突出显示
  List<TextSpan> _buildMnemonicSpans(String text, ColorScheme colorScheme) {
    final spans = <TextSpan>[];
    final regex = RegExp(r'(\[[^\]]+\][：:])');
    // 记录上一次处理位置
    int lastIndex = 0;

    for (final match in regex.allMatches(text)) {
      // match.start：在原文中的起始位置
      // match.end：结束位置
      if (match.start > lastIndex) {
        // 如果标题的起点lastIndex后面，说明两者之间有一段"普通文字"
        spans.add(
          TextSpan(
            text: text.substring(lastIndex, match.start),
            style: TextStyle(
              color: colorScheme.onSurface,
              fontSize: 13,
              // ⚠️ TextStyle中height并不是“行高有多少像素” 而是行高相对于fontSize的倍数
              height: 1.6,
            ),
          ),
        );
      }
      // 把标题本身加入列表（使用醒目样式）
      spans.add(
        TextSpan(
          // group(0)：整个匹配到的文字，例如 "[联想记忆]："
          text: match.group(0),
          style: TextStyle(
            color: colorScheme.primary,
            fontSize: 13,
            fontWeight: FontWeight.bold,
            height: 1.6,
          ),
        ),
      );
      // 把lastIndex移到这个标题的末尾，下一轮从这里继续
      lastIndex = match.end;
    }

    if (lastIndex < text.length) {
      spans.add(
        TextSpan(
          text: text.substring(lastIndex),
          style: TextStyle(
            color: colorScheme.onSurface,
            fontSize: 13,
            height: 1.6,
          ),
        ),
      );
    }

    return spans;
  }

  // 词典分类标题
  Widget _buildSectionHeader(String title, {required ColorScheme colorScheme}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: colorScheme.outlineVariant, width: 1),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            title,
            style: TextStyle(
              color: colorScheme.onSurface,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          Icon(
            Icons.keyboard_arrow_up,
            size: 16,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}
