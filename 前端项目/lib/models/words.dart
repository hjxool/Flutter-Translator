import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_translator/models/request.dart';

class Word {
  final int id;
  final String word;
  final String phonetic;
  final String definition;
  final String translation;
  final String tag;
  final String exchange;

  Word({
    required this.id,
    required this.word,
    required this.phonetic,
    required String definition,
    required String translation,
    required this.tag,
    required this.exchange,
  }) : definition = _normalizeNewlines(definition),
       translation = _normalizeNewlines(translation);

  static String _normalizeNewlines(String text) {
    if (text.isEmpty) return text;
    return text
        .replaceAll(r'\r\n', '\n')
        .replaceAll(r'\n', '\n')
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
  }

  factory Word.fromJson(Map<String, dynamic> json) {
    return Word(
      id: json['id'] as int? ?? 0,
      word: json['word'] as String? ?? '',
      phonetic: json['phonetic'] as String? ?? '',
      definition: json['definition'] as String? ?? '',
      translation: json['translation'] as String? ?? '',
      tag: json['tag'] as String? ?? '',
      exchange: json['exchange'] as String? ?? '',
    );
  }

  // 将换行符拼接的释义拆分成列表
  List<String> get translationLines {
    if (translation.isEmpty) return [];
    // where 相当于 JS中filter
    return _normalizeNewlines(translation)
        .split('\n')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  // 单行释义，用于列表展示预览
  String get displayTranslation {
    return translationLines.join(' ');
  }

  // 将 'zk gk 4 6 ky' 映射为中文标签
  List<String> get tagLabels {
    if (tag.isEmpty) return [];
    const tagDict = {
      'zk': '中考',
      'gk': '高考',
      '4': '四级',
      '6': '六级',
      'ky': '考研',
      'toefl': '托福',
      'ielts': '雅思',
      'gre': 'GRE',
    };
    return tag
        .split(' ')
        .where((s) => s.isNotEmpty)
        .map((s) => tagDict[s] ?? s.toUpperCase())
        .toList();
  }

  // 将 'p:registered/d:registered/i:registering' 拆解为时态字典
  Map<String, String> get parsedExchanges {
    if (exchange.isEmpty) return {};
    const labelMap = {
      'p': '过去式',
      'd': '过去分词',
      'i': '现在分词',
      '3': '第三人称单数',
      'r': '比较级',
      't': '最高级',
      's': '复数',
    };
    final map = <String, String>{};
    final parts = exchange.split('/');
    for (final part in parts) {
      final kv = part.split(':');
      if (kv.length == 2 && labelMap.containsKey(kv[0])) {
        map[labelMap[kv[0]]!] = kv[1];
      }
    }
    return map;
  }
}

class WordApi {
  WordApi._(); // 构造函数私有化 防止创建实例

  static Future<List<Word>> searchWords(String keyword) async {
    final query = keyword.trim();
    if (query.isEmpty) return [];
    final data = await Request.get(
      '/search',
      queryParameters: {'keyword': query},
    );
    // 从接口获取的数据是json 也就是dynamic 做一下简单的校验
    if (data is! List) return [];
    // whereType 遍历数组每一项 判断是否符合传入的泛型 从而过滤杂质
    return data.whereType<Map<String, dynamic>>().map(Word.fromJson).toList();
  }

  static Future<Word?> getWordDetail(String word) async {
    word = word.trim();
    if (word.isEmpty) return null;
    final data = await Request.get('/word/$word');
    if (data == null) return null;
    return Word.fromJson(data);
  }

  // 流式获取 AI 助记内容（支持 SSE）
  static Stream<String> streamMnemonic(
    String word, {
    bool force = false, // 是否重新生成不用缓存
    CancelToken? cancelToken, // 中途取消请求
  }) async* {
    // async*：返回值必须是stream 既能用await又能用yield
    final query = word.trim();
    if (query.isEmpty) return;

    final responseBody = await Request.getStream(
      '/word/$query/mnemonic/stream',
      queryParameters: {'force': force.toString()},
      cancelToken: cancelToken,
    );
    if (responseBody == null) return;
    // chunk的切分随机但顺序固定 且因为是json 必须收到后端返回标识符确认收集完整才能进行解析返回纯文本
    String buffer = '';
    // await for：阻塞当前函数遍历流中的元素
    await for (final chunk in responseBody.stream) {
      // utf8.decode：把原始的字节转换成可读的字符串
      // allowMalformed：是否开启容错 将残缺字节替换字符``
      final text = utf8.decode(chunk, allowMalformed: true);
      buffer += text;
      // 只要缓冲区里有"\n\n"说明至少有一个完整的SSE事件，就取出处理
      while (buffer.contains('\n\n')) {
        final index = buffer.indexOf('\n\n');
        final eventBlock = buffer.substring(0, index);
        buffer = buffer.substring(index + 2);
        // 一个事件块可能有多行（如 event:xxx、id:xxx、data:xxx），按单个换行拆开逐行处理
        for (final line in eventBlock.split('\n')) {
          final trimmed = line.trim();
          if (trimmed.startsWith('data:')) {
            // data:开头的行携带数据
            // 去掉data:字符 剩下的就是JSON字符串
            final jsonStr = trimmed.substring(5).trim();
            if (jsonStr.isNotEmpty) {
              try {
                // jsonDecode：将json转换为dart对象
                final map = jsonDecode(jsonStr);
                if (map is Map) {
                  // 取事件类型：delta / error / done
                  final event = map['event'];
                  // 取数据内容
                  final data = map['data'] as String? ?? '';
                  if (event == 'delta') {
                    // delta：AI新生成的内容
                    // yield：将数据传递给调用者 但不同于return不会结束当前函数
                    yield data;
                  } else if (event == 'error') {
                    throw Exception(data.isNotEmpty ? data : 'AI 助记生成异常');
                  } else if (event == 'done') {
                    return;
                  }
                }
              } catch (e) {
                // Exception：可预期的运行时异常
                if (e is Exception) rethrow;
              }
            }
          }
        }
      }
    }
  }
}
