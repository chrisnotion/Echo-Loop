/// Deepgram 逐词时间戳智能分句器。
///
/// Deepgram 原生的 `utterances` 仅按静音停顿（默认 0.8s）切分，容易把连续短句
/// 粘成一段或把句中犹豫停顿腰斩。本类基于带标点的 `words`（`punctuated_word`）
/// 结合句末标点、缩写保护、长静音停顿及超长句兜底规则切分出自然句子，并保留精确
/// 的词索引与起止毫秒时间戳。
library;

import '../../../models/word_timestamp.dart';
import '../../../utils/srt_generator.dart';

/// Deepgram 转写结果智能分句工具。
class DeepgramSentenceSegmenter {
  const DeepgramSentenceSegmenter._();

  /// 无标点但静音间隔达到该阈值（毫秒）且词数 ≥ 2 时强制断句。
  static const int _hardPauseGapMs = 1200;

  /// 带从句标点时触发断句的静音间隔阈值（毫秒）及最小词数。
  static const int _clausePauseGapMs = 650;
  static const int _clausePauseMinWords = 10;

  /// 缩写词后跟大写新句且静音间隔达到该阈值（毫秒）时允许视为句尾。
  static const int _abbreviationSentenceEndGapMs = 600;

  /// 超长无标点长句软上限与硬上限（按词数计）。
  static const int _softMaxWords = 22;
  static const int _softMaxGapMs = 300;
  static const int _hardMaxWords = 32;
  static const int _backtrackWindow = 10;
  static const int _backtrackMinGapMs = 150;

  /// 可选短句合并的约束参数。
  static const int _mergeMaxGapMs = 450;
  static const int _mergeShortSentenceWords = 4;
  static const int _mergeMaxWords = 18;
  static const int _mergeMaxDurationMs = 10000;

  /// 单词时长异常（endTime <= startTime）时的兜底最小时长。
  static const Duration _minSentenceDuration = Duration(milliseconds: 200);

  static const Set<String> _trailingClosingChars = {
    '"',
    "'",
    '”',
    '’',
    ')',
    ']',
    '）',
    '】',
    '》',
    '」',
    '』',
  };

  static const Set<String> _sentenceEndPunctuation = {
    '.',
    '?',
    '!',
    '。',
    '？',
    '！',
    '…',
  };

  static const Set<String> _clausePunctuation = {
    ',',
    ';',
    ':',
    '—',
    '–',
    '，',
    '；',
    '：',
  };

  static const Set<String> _abbreviations = {
    'mr.',
    'mrs.',
    'ms.',
    'dr.',
    'prof.',
    'sr.',
    'jr.',
    'st.',
    'vs.',
    'etc.',
    'e.g.',
    'i.e.',
    'fig.',
    'no.',
    'vol.',
    'inc.',
    'ltd.',
    'co.',
    'corp.',
    'dept.',
    'est.',
    'approx.',
    'jan.',
    'feb.',
    'mar.',
    'apr.',
    'jun.',
    'jul.',
    'aug.',
    'sep.',
    'sept.',
    'oct.',
    'nov.',
    'dec.',
    'mon.',
    'tue.',
    'wed.',
    'thu.',
    'fri.',
    'sat.',
    'sun.',
    'a.m.',
    'p.m.',
    'u.s.',
    'u.k.',
    'u.s.a.',
  };

  static const Set<String> _clauseConjunctions = {
    'and',
    'but',
    'because',
    'so',
    'which',
    'that',
    'when',
    'while',
    'however',
    'although',
  };

  static final RegExp _acronymPattern = RegExp(r'^([A-Za-z]\.)+$');
  static final RegExp _ordinalNumberPattern = RegExp(r'^\d+\.$');
  static final RegExp _leadingUpperPattern = RegExp(r'^[A-Z]');
  static final RegExp _cjkCharPattern = RegExp(
    r'[\u3040-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\uac00-\ud7af]',
  );
  static final RegExp _purePunctuationPattern = RegExp(
    r'^[\s,.!?;:，。！？；：、—–…()\[\]（）【】《》「」『』"' "'" r'”’]+$',
  );
  static final RegExp _leadingOpenCharsPattern = RegExp(r'^["' "'" r'“‘(\[（【《「『]+');

  /// 将 Deepgram 返回结果切分为带精确时间与词索引的句子列表。
  ///
  /// 优先基于 [words] 执行标点与停顿联合分句；当 [words] 为空时，按
  /// `paragraphs -> utterances -> fullText` 顺序兜底。
  static List<TranscriptSentence> segment({
    required List<WordTimestamp> words,
    Map<String, dynamic>? results,
    String fullText = '',
    bool autoMergeShortSentences = false,
  }) {
    if (words.isNotEmpty) {
      final segmented = _segmentFromWords(words);
      if (autoMergeShortSentences) {
        return _mergeShortSentences(segmented);
      }
      return segmented;
    }

    return _segmentFallback(results: results, fullText: fullText);
  }

  static List<TranscriptSentence> _segmentFromWords(List<WordTimestamp> words) {
    final sentences = <TranscriptSentence>[];
    var sentenceStart = 0;

    for (var i = 0; i < words.length; i++) {
      final isLast = i == words.length - 1;
      if (isLast) {
        _emitSentence(sentences, words, sentenceStart, i);
        break;
      }

      final current = words[i];
      final next = words[i + 1];
      final gapMs =
          next.startTime.inMilliseconds - current.endTime.inMilliseconds;
      final wordCount = i - sentenceStart + 1;

      if (_isHardSentenceEnd(current.word, next.word, gapMs)) {
        _emitSentence(sentences, words, sentenceStart, i);
        sentenceStart = i + 1;
        continue;
      }

      if (gapMs >= _hardPauseGapMs && wordCount >= 2) {
        _emitSentence(sentences, words, sentenceStart, i);
        sentenceStart = i + 1;
        continue;
      }

      if (gapMs >= _clausePauseGapMs &&
          _endsWithClausePunctuation(current.word) &&
          wordCount >= _clausePauseMinWords) {
        _emitSentence(sentences, words, sentenceStart, i);
        sentenceStart = i + 1;
        continue;
      }

      if (wordCount >= _softMaxWords &&
          (_endsWithClausePunctuation(current.word) ||
              gapMs >= _softMaxGapMs)) {
        _emitSentence(sentences, words, sentenceStart, i);
        sentenceStart = i + 1;
        continue;
      }

      if (wordCount >= _hardMaxWords) {
        final splitIndex = _findBacktrackSplitIndex(words, sentenceStart, i);
        _emitSentence(sentences, words, sentenceStart, splitIndex);
        sentenceStart = splitIndex + 1;
        // 若回溯点早于当前词，将循环索引退回至新句子起始前一位，继续评估剩余词。
        i = splitIndex;
      }
    }

    return sentences;
  }

  /// 在超长句尾部回溯窗口内寻找最自然的切分位置（返回该句最后一个词的索引）。
  static int _findBacktrackSplitIndex(
    List<WordTimestamp> words,
    int sentenceStart,
    int currentIndex,
  ) {
    final minIndex = (currentIndex - _backtrackWindow + 1) > sentenceStart
        ? (currentIndex - _backtrackWindow + 1)
        : sentenceStart;

    // 1. 优先选窗口内最后一个带从句标点的位置。
    for (var j = currentIndex; j >= minIndex; j--) {
      if (_endsWithClausePunctuation(words[j].word)) {
        return j;
      }
    }

    // 2. 其次选窗口内停顿间隔最大且 ≥ 150ms 的边界。
    var bestGapIndex = -1;
    var bestGapMs = _backtrackMinGapMs - 1;
    for (var j = currentIndex; j >= minIndex; j--) {
      if (j + 1 >= words.length) continue;
      final gapMs =
          words[j + 1].startTime.inMilliseconds -
          words[j].endTime.inMilliseconds;
      if (gapMs > bestGapMs) {
        bestGapMs = gapMs;
        bestGapIndex = j;
      }
    }
    if (bestGapIndex >= 0) {
      return bestGapIndex;
    }

    // 3. 其次选窗口内从句引导词之前的位置（确保前句至少保留 1 个词）。
    for (var j = currentIndex; j > minIndex; j--) {
      final normalized = _stripEdgePunctuation(words[j].word).toLowerCase();
      if (_clauseConjunctions.contains(normalized) && j - 1 >= sentenceStart) {
        return j - 1;
      }
    }

    // 4. 兜底在当前硬上限词处切分。
    return currentIndex;
  }

  static bool _isHardSentenceEnd(
    String currentWord,
    String nextWord,
    int gapMs,
  ) {
    final stripped = _stripTrailingClosers(currentWord.trim());
    if (stripped.isEmpty) return false;

    final lastChar = stripped[stripped.length - 1];
    if (!_sentenceEndPunctuation.contains(lastChar)) {
      return false;
    }

    // 省略号（... 或 …）以及 ? / ! / 。 / ？ / ！ 直接判定为句末。
    if (lastChar != '.' || stripped.endsWith('...')) {
      return true;
    }

    final cleanToken = stripped.replaceAll(_leadingOpenCharsPattern, '');
    final lowerToken = cleanToken.toLowerCase();
    final isProtectedAbbreviation =
        _abbreviations.contains(lowerToken) ||
        _acronymPattern.hasMatch(cleanToken) ||
        _ordinalNumberPattern.hasMatch(cleanToken);

    if (!isProtectedAbbreviation) {
      return true;
    }

    // 若缩写词后有明显停顿且下一词大写开头，视为缩写恰落在句尾。
    final nextClean = nextWord.trim().replaceAll(_leadingOpenCharsPattern, '');
    return gapMs >= _abbreviationSentenceEndGapMs &&
        _leadingUpperPattern.hasMatch(nextClean);
  }

  static bool _endsWithClausePunctuation(String word) {
    final stripped = _stripTrailingClosers(word.trim());
    if (stripped.isEmpty) return false;
    return _clausePunctuation.contains(stripped[stripped.length - 1]);
  }

  static String _stripTrailingClosers(String token) {
    var end = token.length;
    while (end > 0 && _trailingClosingChars.contains(token[end - 1])) {
      end--;
    }
    return token.substring(0, end);
  }

  static String _stripEdgePunctuation(String token) {
    final trimmed = token.trim().replaceAll(_leadingOpenCharsPattern, '');
    return trimmed.replaceAll(RegExp(r'[^A-Za-z0-9\u4e00-\u9fff]+$'), '');
  }

  static void _emitSentence(
    List<TranscriptSentence> target,
    List<WordTimestamp> words,
    int startIndex,
    int endIndex,
  ) {
    if (startIndex > endIndex ||
        startIndex < 0 ||
        endIndex >= words.length) {
      return;
    }

    final text = _joinWordTexts(words, startIndex, endIndex);
    if (text.isEmpty) return;

    final startTime = words[startIndex].startTime;
    final rawEndTime = words[endIndex].endTime;
    final endTime =
        rawEndTime > startTime ? rawEndTime : startTime + _minSentenceDuration;

    target.add(
      TranscriptSentence(
        text: text,
        startTime: startTime,
        endTime: endTime,
        startWordIndex: startIndex,
        endWordIndex: endIndex,
      ),
    );
  }

  static String _joinWordTexts(
    List<WordTimestamp> words,
    int startIndex,
    int endIndex,
  ) {
    final buffer = StringBuffer();
    String? previousToken;

    for (var i = startIndex; i <= endIndex; i++) {
      final token = words[i].word.trim();
      if (token.isEmpty) continue;

      if (previousToken != null && _needsSpaceBetween(previousToken, token)) {
        buffer.write(' ');
      }
      buffer.write(token);
      previousToken = token;
    }

    return buffer.toString().trim();
  }

  static bool _needsSpaceBetween(String left, String right) {
    if (_purePunctuationPattern.hasMatch(right)) return false;
    final leftLast = left[left.length - 1];
    final rightFirst = right[0];
    if (_cjkCharPattern.hasMatch(leftLast) &&
        _cjkCharPattern.hasMatch(rightFirst)) {
      return false;
    }
    return true;
  }

  static List<TranscriptSentence> _mergeShortSentences(
    List<TranscriptSentence> sentences,
  ) {
    if (sentences.length <= 1) return sentences;

    final merged = <TranscriptSentence>[sentences.first];
    for (var i = 1; i < sentences.length; i++) {
      final prev = merged.last;
      final curr = sentences[i];

      final prevWordCount = _wordCountOf(prev);
      final currWordCount = _wordCountOf(curr);
      final gapMs =
          curr.startTime.inMilliseconds - prev.endTime.inMilliseconds;
      final combinedDurationMs =
          curr.endTime.inMilliseconds - prev.startTime.inMilliseconds;

      final shouldMerge =
          gapMs <= _mergeMaxGapMs &&
          (prevWordCount <= _mergeShortSentenceWords ||
              currWordCount <= _mergeShortSentenceWords) &&
          (prevWordCount + currWordCount) <= _mergeMaxWords &&
          combinedDurationMs <= _mergeMaxDurationMs;

      if (shouldMerge) {
        final joinSpace = _needsSpaceBetween(prev.text, curr.text) ? ' ' : '';
        final startIdx = prev.startWordIndex;
        final endIdx = curr.endWordIndex;
        merged[merged.length - 1] = TranscriptSentence(
          text: '${prev.text}$joinSpace${curr.text}'.trim(),
          startTime: prev.startTime,
          endTime: curr.endTime > prev.startTime
              ? curr.endTime
              : prev.startTime + _minSentenceDuration,
          startWordIndex: startIdx,
          endWordIndex: endIdx,
        );
      } else {
        merged.add(curr);
      }
    }

    return merged;
  }

  static int _wordCountOf(TranscriptSentence sentence) {
    if (sentence.startWordIndex != null && sentence.endWordIndex != null) {
      return sentence.endWordIndex! - sentence.startWordIndex! + 1;
    }
    final trimmed = sentence.text.trim();
    if (trimmed.isEmpty) return 0;
    return trimmed.split(RegExp(r'\s+')).length;
  }

  static List<TranscriptSentence> _segmentFallback({
    Map<String, dynamic>? results,
    required String fullText,
  }) {
    // 1. 优先尝试 paragraphs 中的原生句子列表。
    final paragraphSentences = _extractParagraphSentences(results);
    if (paragraphSentences.isNotEmpty) {
      return paragraphSentences;
    }

    // 2. 其次回退到 utterances。
    final utteranceSentences = _extractUtteranceSentences(results);
    if (utteranceSentences.isNotEmpty) {
      return utteranceSentences;
    }

    // 3. 最后使用 fullText 作为单句兜底。
    final trimmedFullText = fullText.trim();
    if (trimmedFullText.isEmpty) {
      return const [];
    }
    return [
      TranscriptSentence(
        text: trimmedFullText,
        startTime: Duration.zero,
        endTime: _minSentenceDuration,
      ),
    ];
  }

  static List<TranscriptSentence> _extractParagraphSentences(
    Map<String, dynamic>? results,
  ) {
    if (results == null) return const [];
    final channels = results['channels'];
    if (channels is! List || channels.isEmpty) return const [];
    final firstChannel = channels.first;
    if (firstChannel is! Map<String, dynamic>) return const [];
    final alternatives = firstChannel['alternatives'];
    if (alternatives is! List || alternatives.isEmpty) return const [];
    final firstAlt = alternatives.first;
    if (firstAlt is! Map<String, dynamic>) return const [];
    final paragraphsWrapper = firstAlt['paragraphs'];
    if (paragraphsWrapper is! Map<String, dynamic>) return const [];
    final paragraphs = paragraphsWrapper['paragraphs'];
    if (paragraphs is! List || paragraphs.isEmpty) return const [];

    final output = <TranscriptSentence>[];
    for (final paragraph in paragraphs) {
      if (paragraph is! Map<String, dynamic>) continue;
      final sentences = paragraph['sentences'];
      if (sentences is! List) continue;
      for (final item in sentences) {
        if (item is! Map<String, dynamic>) continue;
        final text = ((item['text'] as String?) ?? '').trim();
        if (text.isEmpty) continue;
        final startMs = (((item['start'] as num?) ?? 0) * 1000).round();
        final rawEndMs = (((item['end'] as num?) ?? 0) * 1000).round();
        final startTime = Duration(milliseconds: startMs);
        final endTime = rawEndMs > startMs
            ? Duration(milliseconds: rawEndMs)
            : startTime + _minSentenceDuration;
        output.add(
          TranscriptSentence(
            text: text,
            startTime: startTime,
            endTime: endTime,
          ),
        );
      }
    }
    return output;
  }

  static List<TranscriptSentence> _extractUtteranceSentences(
    Map<String, dynamic>? results,
  ) {
    if (results == null) return const [];
    final utterances = results['utterances'];
    if (utterances is! List || utterances.isEmpty) return const [];

    final output = <TranscriptSentence>[];
    for (final item in utterances) {
      if (item is! Map<String, dynamic>) continue;
      final text = ((item['transcript'] as String?) ?? '').trim();
      if (text.isEmpty) continue;
      final startMs = (((item['start'] as num?) ?? 0) * 1000).round();
      final rawEndMs = (((item['end'] as num?) ?? 0) * 1000).round();
      final startTime = Duration(milliseconds: startMs);
      final endTime = rawEndMs > startMs
          ? Duration(milliseconds: rawEndMs)
          : startTime + _minSentenceDuration;
      output.add(
        TranscriptSentence(
          text: text,
          startTime: startTime,
          endTime: endTime,
        ),
      );
    }
    return output;
  }
}
