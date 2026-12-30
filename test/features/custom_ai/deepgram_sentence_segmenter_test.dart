import 'package:echo_loop/features/custom_ai/services/deepgram_sentence_segmenter.dart';
import 'package:echo_loop/models/word_timestamp.dart';
import 'package:flutter_test/flutter_test.dart';

/// 按顺序生成带时间戳的词列表（默认词长 300ms、词间隔 50ms）。
List<WordTimestamp> _buildWords(
  List<String> tokens, {
  int startMs = 0,
  int wordDurationMs = 300,
  Map<int, int> gapAfterIndexMs = const {},
}) {
  final result = <WordTimestamp>[];
  var cursor = startMs;
  for (var i = 0; i < tokens.length; i++) {
    final end = cursor + wordDurationMs;
    result.add(
      WordTimestamp(
        word: tokens[i],
        startTime: Duration(milliseconds: cursor),
        endTime: Duration(milliseconds: end),
      ),
    );
    cursor = end + (gapAfterIndexMs[i] ?? 50);
  }
  return result;
}

void main() {
  group('DeepgramSentenceSegmenter', () {
    test('连续无停顿多句按句末标点精确拆句并对齐词索引与时间', () {
      final words = _buildWords([
        'Hello',
        'world.',
        'How',
        'are',
        'you?',
        'Great!',
      ]);

      final sentences = DeepgramSentenceSegmenter.segment(words: words);

      expect(sentences.length, 3);
      expect(sentences[0].text, 'Hello world.');
      expect(sentences[0].startWordIndex, 0);
      expect(sentences[0].endWordIndex, 1);
      expect(sentences[0].startTime, words[0].startTime);
      expect(sentences[0].endTime, words[1].endTime);

      expect(sentences[1].text, 'How are you?');
      expect(sentences[1].startWordIndex, 2);
      expect(sentences[1].endWordIndex, 4);
      expect(sentences[1].startTime, words[2].startTime);
      expect(sentences[1].endTime, words[4].endTime);

      expect(sentences[2].text, 'Great!');
      expect(sentences[2].startWordIndex, 5);
      expect(sentences[2].endWordIndex, 5);
      expect(sentences[2].startTime, words[5].startTime);
      expect(sentences[2].endTime, words[5].endTime);
    });

    test('保护常见缩写不被误切，但缩写句尾加明显停顿与大写新句时切分', () {
      final words = _buildWords(
        [
          'Dr.',
          'Smith',
          'and',
          'Mr.',
          'Lee',
          'visited',
          'the',
          'U.S.',
          'economy',
          'report.',
          'He',
          'lives',
          'in',
          'the',
          'U.S.',
          'Next',
          'year',
          'he',
          'moves.',
        ],
        gapAfterIndexMs: {14: 700},
      );

      final sentences = DeepgramSentenceSegmenter.segment(words: words);

      expect(sentences.length, 3);
      expect(
        sentences[0].text,
        'Dr. Smith and Mr. Lee visited the U.S. economy report.',
      );
      expect(sentences[1].text, 'He lives in the U.S.');
      expect(sentences[2].text, 'Next year he moves.');
    });

    test('句中 0.9s 犹豫卡壳且无标点时不被误切', () {
      final words = _buildWords(
        ['I', 'think', 'we', 'should', 'go', 'now.'],
        gapAfterIndexMs: {2: 900},
      );

      final sentences = DeepgramSentenceSegmenter.segment(words: words);

      expect(sentences.length, 1);
      expect(sentences.first.text, 'I think we should go now.');
      expect(sentences.first.startWordIndex, 0);
      expect(sentences.first.endWordIndex, 5);
    });

    test('无标点但停顿达到 1.2s 且词数 >= 2 时断句', () {
      final words = _buildWords(
        ['Okay', 'then', 'lets', 'start', 'now'],
        gapAfterIndexMs: {1: 1200},
      );

      final sentences = DeepgramSentenceSegmenter.segment(words: words);

      expect(sentences.length, 2);
      expect(sentences[0].text, 'Okay then');
      expect(sentences[1].text, 'lets start now');
    });

    test('超长无标点长句（>32 词）在窗口内从句标点或停顿处合理拆分', () {
      final tokens = List<String>.generate(36, (i) => 'word${i + 1}');
      tokens[25] = 'word26,';
      final words = _buildWords(tokens);

      final sentences = DeepgramSentenceSegmenter.segment(words: words);

      expect(sentences.length, greaterThanOrEqualTo(2));
      expect(sentences.first.endWordIndex, 25);
      expect(sentences.first.text.endsWith('word26,'), isTrue);
      expect(sentences.last.endWordIndex, 35);
    });

    test('autoMergeShortSentences 控制相邻短句是否合并', () {
      final words = _buildWords(
        ['Yes.', 'I', 'agree', 'with', 'that', 'idea.'],
        gapAfterIndexMs: {0: 200},
      );

      final unmerged = DeepgramSentenceSegmenter.segment(
        words: words,
        autoMergeShortSentences: false,
      );
      expect(unmerged.length, 2);

      final merged = DeepgramSentenceSegmenter.segment(
        words: words,
        autoMergeShortSentences: true,
      );
      expect(merged.length, 1);
      expect(merged.first.text, 'Yes. I agree with that idea.');
      expect(merged.first.startWordIndex, 0);
      expect(merged.first.endWordIndex, 5);
    });

    test('结尾带引号或括号的句子正常识别句末标点', () {
      final words = _buildWords([
        'She',
        'said',
        '"Hello',
        'world."',
        'Then',
        'she',
        '(left!)',
        'Done.',
      ]);

      final sentences = DeepgramSentenceSegmenter.segment(words: words);

      expect(sentences.length, 3);
      expect(sentences[0].text, 'She said "Hello world."');
      expect(sentences[1].text, 'Then she (left!)');
      expect(sentences[2].text, 'Done.');
    });

    test('words 为空时按 paragraphs -> utterances -> fullText 顺序兜底', () {
      final fromParagraphs = DeepgramSentenceSegmenter.segment(
        words: const [],
        results: {
          'channels': [
            {
              'alternatives': [
                {
                  'paragraphs': {
                    'paragraphs': [
                      {
                        'sentences': [
                          {'text': 'First sentence.', 'start': 0.1, 'end': 1.2},
                          {'text': 'Second sentence.', 'start': 1.3, 'end': 2.5},
                        ],
                      },
                    ],
                  },
                },
              ],
            },
          ],
          'utterances': [
            {'transcript': 'Should not be used.', 'start': 0.0, 'end': 3.0},
          ],
        },
        fullText: 'Fallback full text.',
      );
      expect(fromParagraphs.length, 2);
      expect(fromParagraphs[0].text, 'First sentence.');
      expect(fromParagraphs[1].text, 'Second sentence.');

      final fromUtterances = DeepgramSentenceSegmenter.segment(
        words: const [],
        results: {
          'utterances': [
            {'transcript': 'Utterance one.', 'start': 0.2, 'end': 1.5},
          ],
        },
        fullText: 'Fallback full text.',
      );
      expect(fromUtterances.length, 1);
      expect(fromUtterances[0].text, 'Utterance one.');
      expect(fromUtterances[0].startTime, const Duration(milliseconds: 200));
      expect(fromUtterances[0].endTime, const Duration(milliseconds: 1500));

      final fromFullText = DeepgramSentenceSegmenter.segment(
        words: const [],
        results: const {},
        fullText: '  Only full text.  ',
      );
      expect(fromFullText.length, 1);
      expect(fromFullText[0].text, 'Only full text.');
    });
  });
}
