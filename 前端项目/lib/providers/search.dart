// Notifier 处理接口数据/业务逻辑交互 UI界面处理界面交互
// models 定义数据模型 以及提供dynamic接口数据转换为数据模型的方法

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_translator/models/words.dart';

// 定义状态结构
class SearchState {
  final String keyword; // 输入框搜索词
  final String selectedWord; // 当前选中的单词

  const SearchState({this.keyword = '', this.selectedWord = ''});

  SearchState copyWith({String? keyword, String? selectedWord}) {
    return SearchState(
      keyword: keyword ?? this.keyword,
      selectedWord: selectedWord ?? this.selectedWord,
    );
  }
}

// 封装可变动作
class SearchNotifier extends Notifier<SearchState> {
  @override
  SearchState build() => const SearchState();

  // 更新搜索关键字，支持可选重置选中的单词
  void setKeyword(String newKeyword, {bool resetSelection = false}) {
    // copyWith无法置空 改为手动创建新的
    state = SearchState(
      keyword: newKeyword,
      selectedWord: resetSelection ? '' : state.selectedWord,
    );
  }

  // 选中列表中的某个单词（传空字符串即可取消选中并清除右侧详情）
  void selectWord(String word) {
    state = state.copyWith(selectedWord: word);
  }

  // 彻底清空搜索状态（同时清空搜索词和选中的详情）
  void clear() {
    // copyWith无法置空
    state = const SearchState();
  }
}

// 泛型参数分别代表“管状态的人”和“被管理的数据”
// SearchNotifier.new的写法是默认未命名构造函数的显式引用 即没有构造函数的类默认会有个无参数的构造函数 为了显式说调用了它就要用.new的形式
final searchProvider = NotifierProvider<SearchNotifier, SearchState>(
  SearchNotifier.new,
);

// 外层提供防抖这里是公用的
class SearchListNotifier extends AsyncNotifier<List<Word>> {
  @override
  FutureOr<List<Word>> build() async {
    // FutureOr 表示返回值既可以是同步的 T，也可以是异步的 Future<T>
    // 监听 keyword 自动执行搜索
    final keyword = ref.watch(searchProvider.select((state) => state.keyword));
    if (keyword.trim().isEmpty) return [];
    return WordApi.searchWords(keyword);
  }
}

final searchListProvider =
    AsyncNotifierProvider<SearchListNotifier, List<Word>>(
      SearchListNotifier.new,
    );

class WordDetailNotifier extends AsyncNotifier<Word?> {
  @override
  FutureOr<Word?> build() async {
    // 监听 selectedWord，一旦用户点击了新单词，自动重新拉取详情
    final selectedWord = ref.watch(
      searchProvider.select((state) => state.selectedWord),
    );
    if (selectedWord.trim().isEmpty) return null;
    return WordApi.getWordDetail(selectedWord);
  }
}

final wordDetailProvider = AsyncNotifierProvider<WordDetailNotifier, Word?>(
  WordDetailNotifier.new,
);

// AI 助记状态
class MnemonicState {
  final String word;
  final String content; // 已返回的助记文本
  final bool isLoading; // 是否处于"已发请求、还没收到第一个字"的等待阶段
  final bool isStreaming;
  final String? error;

  const MnemonicState({
    this.word = '',
    this.content = '',
    this.isLoading = false,
    this.isStreaming = false,
    this.error,
  });
  // Riverpod倚靠的就是靠state换新对象来通知UI刷新
  MnemonicState copyWith({
    String? word,
    String? content,
    bool? isLoading,
    bool? isStreaming,
    String? error,
  }) {
    return MnemonicState(
      word: word ?? this.word,
      content: content ?? this.content,
      isLoading: isLoading ?? this.isLoading,
      isStreaming: isStreaming ?? this.isStreaming,
      error: error, // 故意留空 方便重置
    );
  }
}

// AI 助记状态控制器
class MnemonicNotifier extends Notifier<MnemonicState> {
  // Dio 的"取消令牌"：把它交给网络请求，之后调用 cancel() 就能中断该请求
  CancelToken? _cancelToken;
  // StreamSubscription：调用stream.listen监听数据流时返回的订阅控制器
  // 通过调用cancel()停止接收后续数据
  StreamSubscription<String>? _subscription;

  @override
  MnemonicState build() {
    // ref：从Notifier<T>继承来的内置属性getter
    //之所以在build中声明ref.onDispose 而不是直接调用cancel注销 一是再次触发build时执行上次build中声明的onDispose钩子函数进行注销 二是突然关闭时也能触发onDispose释放
    ref.onDispose(() {
      _cancelToken?.cancel();
      _subscription?.cancel(); // 取消对旧数据流的监听
    });

    final selectedWord = ref.watch(
      searchProvider.select((state) => state.selectedWord),
    );

    if (selectedWord.trim().isNotEmpty) {
      // Future.microtask：将一段代码推迟到当前同步代码刚一结束时立刻异步执行
      // 因为build还没return前state未初始化 不能在build中读写state
      Future.microtask(() => loadForWord(selectedWord));
      return MnemonicState(word: selectedWord, isLoading: true);
    }

    return const MnemonicState();
  }

  // 加载 AI 助记
  // force：是否强制重新生成
  void loadForWord(String word, {bool force = false}) {
    final cleanWord = word.trim();
    if (cleanWord.isEmpty) {
      // 单词为空 重置状态
      _cancelToken?.cancel();
      _subscription?.cancel();
      state = const MnemonicState();
      return;
    }

    if (!force &&
        state.word.toLowerCase() == cleanWord.toLowerCase() &&
        (state.content.isNotEmpty || state.isStreaming)) {
      // 非强制更新 同一单词 已经有内容或正在接收 则不继续请求
      return;
    }
    // 重新开始请求 取消之前的请求和正在接收的流
    _cancelToken?.cancel();
    _subscription?.cancel();
    // 为本次请求创建一个新的取消令牌
    _cancelToken = CancelToken();

    state = MnemonicState(
      word: cleanWord,
      content: '',
      isLoading: true,
      isStreaming: false,
    );

    _subscription =
        WordApi.streamMnemonic(
          cleanWord,
          force: force,
          cancelToken: _cancelToken, // 把取消令牌传进去，之后可中断这次网络请求
        ).listen(
          // stream.listen：每接收到推流就触发
          (delta) {
            state = state.copyWith(
              content: state.content + delta, // 把新收到的内容拼接到已有内容后面实现打字机效果
              isLoading: false, // 已经收到字了，不再是"等待中"
              isStreaming: true, // 标记为"正在流式接收"
              error: null, // 清除错误
            );
          },
          // 流出错时执行
          onError: (err) {
            if (err is DioException && err.type == DioExceptionType.cancel) {
              // 请求被主动取消(切换单词) 不算真正的错误 忽略
              return;
            }
            state = state.copyWith(
              isLoading: false,
              isStreaming: false,
              // 把错误转成字符串，并去掉开头的 "Exception: " 前缀，让提示更干净
              error: err.toString().replaceFirst('Exception: ', ''),
            );
          },
          // 流正常结束（AI 全部输出完毕）时执行
          onDone: () {
            state = state.copyWith(isLoading: false, isStreaming: false);
          },
          cancelOnError: true, // 一旦出错就自动取消订阅，不再接收后续数据
        );
  }

  // 刷新重新生成
  void refresh() {
    // 优先用当前state里存的单词 如果为空则用选中单词
    final target = state.word.isNotEmpty
        ? state.word
        : ref.read(searchProvider).selectedWord;
    if (target.trim().isNotEmpty) {
      loadForWord(target, force: true);
    }
  }
}

final mnemonicProvider = NotifierProvider<MnemonicNotifier, MnemonicState>(
  MnemonicNotifier.new,
);
