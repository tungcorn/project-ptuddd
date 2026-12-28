import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../core/ui/widgets.dart';
import '../domain/saved_word.dart';
import '../domain/sm2.dart';
import 'vocabulary_screen.dart';

// ============================================================================
// MÀN HÌNH ÔN TẬP FLASHCARD THEO THUẬT TOÁN SM-2 (ReviewScreen)
// ============================================================================
// Luồng một phiên ôn tập:
//   1) `initState()` lấy một bản chụp (snapshot) các thẻ đến hạn từ `VocabularyRepository.due()`.
//   2) Hiện mặt trước (`_CardFront`: từ tiếng Anh + câu hát), kèm nút phát âm / nghe đoạn nhạc.
//   3) Người học chạm thẻ hoặc bấm "Xem nghĩa" -> hiệu ứng lật 3D (`_FlipCard`) sang mặt sau (`_CardBack`).
//   4) Hiện 4 nút Quên / Khó / Nhớ / Dễ kèm số ngày ôn lại tính thử bằng `Sm2.review()`.
//   5) Bấm 1 nút -> `_grade()` gọi `VocabularyRepository.review()`, cập nhật lịch SM-2 & chuyển thẻ kế.
//   6) Hết hàng đợi -> hiện màn tổng kết (`_Summary`).

class ReviewScreen extends ConsumerStatefulWidget {
  const ReviewScreen({super.key});

  @override
  ConsumerState<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends ConsumerState<ReviewScreen> {
  List<SavedWord>? _queue; // Danh sách thẻ của phiên hiện tại (`null` = đang tải từ Hive)
  int _index = 0; // Chỉ số thẻ đang ôn (0 .. _queue.length - 1)
  bool _flipped = false; // `false` = đang xem mặt trước, `true` = đã lật sang mặt nghĩa
  bool _busy = false; // `true` khi đang ghi kết quả ôn -> khóa 4 nút tránh bấm đúp
  final _results = <ReviewGrade>[]; // Ghi lại các mức điểm đã bấm để tổng kết cuối phiên

  /// Tải danh sách thẻ đến hạn đúng 1 lần lúc mở màn hình.
  /// Lý do không dùng `ref.watch(dueWordsProvider)`: nếu watch trực tiếp, mỗi khi
  /// ôn xong 1 thẻ thì thẻ đó lập tức biến mất khỏi `dueWordsProvider` làm danh sách
  /// bị co lại và nhảy chỉ số `_index` sai lệch giữa phiên.
  @override
  void initState() {
    super.initState();
    ref.read(vocabularyRepositoryProvider).due().then((list) {
      if (mounted) setState(() => _queue = list);
    });
  }

  /// Xử lý khi người học chọn mức nhớ (Quên / Khó / Nhớ / Dễ) cho thẻ hiện tại.
  Future<void> _grade(ReviewGrade grade) async {
    final word = _queue![_index];
    setState(() => _busy = true);
    try {
      // Tính lại lịch SM-2, lưu vào Hive, xếp hàng đồng bộ và phát sự kiện XP.
      await ref.read(vocabularyRepositoryProvider).review(word.id, grade);
      // Lưu kết quả vào danh sách thống kê cuối phiên.
      _results.add(grade);
      // Chuyển sang thẻ tiếp theo và úp thẻ lại về mặt trước.
      setState(() {
        _index++;
        _flipped = false;
      });
    } catch (e) {
      showMessage('Không lưu được kết quả ôn: $e');
    } finally {
      // Luôn mở khóa nút sau khi thao tác kết thúc.
      if (mounted) setState(() => _busy = false);
    }
  }

  // ----------------------------------------------------------- Giao diện

  /// Dựng khung màn hình với tiêu đề hiển thị tiến độ (vd: "Ôn tập 2/5").
  @override
  Widget build(BuildContext context) {
    final queue = _queue;
    // Đang trong quá trình ôn nếu đã tải xong và chưa đi hết danh sách.
    final reviewing = queue != null && _index < queue.length;
    return Scaffold(
      appBar: AppBar(
        title: Text(reviewing
            ? 'Ôn tập ${_index + 1}/${queue.length}'
            : 'Ôn tập flashcard'),
      ),
      body: _body(queue),
    );
  }

  /// Điều phối 4 trạng thái của phiên ôn:
  /// 1) `queue == null` -> đang tải.
  /// 2) `queue.isEmpty` -> không có thẻ nào đến hạn hôm nay.
  /// 3) `_index >= queue.length` -> đã ôn hết hàng đợi -> hiện màn tổng kết.
  /// 4) Còn thẻ -> hiện thẻ hiện tại để ôn.
  Widget _body(List<SavedWord>? queue) {
    if (queue == null) return const LoadingView();
    if (queue.isEmpty) {
      return const EmptyState(
        icon: Icons.check_circle_outline,
        title: 'Không có từ cần ôn',
        message: 'Hãy quay lại vào ngày ôn tiếp theo theo lịch SM-2.',
      );
    }
    if (_index >= queue.length) return _Summary(results: _results);
    return _reviewing(queue[_index], queue.length);
  }

  /// Giao diện chính khi đang ôn một thẻ [word] trong tổng số [total] thẻ.
  Widget _reviewing(SavedWord word, int total) {
    // Lấy câu hát được lưu gần nhất (`last`) làm ngữ cảnh gợi nhớ trên thẻ.
    final lyric = word.contexts.isEmpty ? null : word.contexts.last;
    return SafeArea(
      child: Column(
        children: [
          // Thanh tiến độ ở sát trên cùng: tỉ lệ số thẻ đã hoàn thành / tổng số thẻ.
          LinearProgressIndicator(value: _index / total),
          // Vùng giữa: thẻ flashcard, chạm vào bất kỳ đâu trên thẻ để lật qua lại.
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: GestureDetector(
                key: const Key('flashcard'),
                onTap: () => setState(() => _flipped = !_flipped),
                child: _FlipCard(
                  flipped: _flipped,
                  front: _CardFront(word: word, lyric: lyric),
                  back: _CardBack(word: word, lyric: lyric),
                ),
              ),
            ),
          ),
          // Hàng nút nghe: đọc phát âm TTS và phát lại đúng đoạn nhạc chứa từ.
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _listenButtons(word, lyric),
          ),
          // Khu vực đáy: chưa lật thì hiện nút "Xem nghĩa"; lật rồi thì hiện 4 nút chấm mức nhớ.
          Padding(
            padding: const EdgeInsets.all(12),
            child: _flipped ? _gradeButtons(word) : _showAnswerButton(),
          ),
        ],
      ),
    );
  }

  /// Cặp nút nghe phát âm (TTS) và nghe đoạn nhạc chứa câu hát (nếu thẻ có ngữ cảnh).
  Widget _listenButtons(SavedWord word, WordContext? lyric) => Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => ref.read(speechServiceProvider).speak(word.word),
            icon: const Icon(Icons.volume_up),
            label: const Text('Phát âm'),
          ),
          if (lyric != null)
            OutlinedButton.icon(
              onPressed: () => playWordContext(ref, lyric),
              icon: const Icon(Icons.music_note),
              label: const Text('Nghe đoạn nhạc'),
            ),
        ],
      );

  /// Nút lật thẻ hiển thị khi người học đang ở mặt trước.
  Widget _showAnswerButton() => SizedBox(
        width: double.infinity,
        child: FilledButton(
          key: const Key('show-answer'),
          onPressed: () => setState(() => _flipped = true),
          child: const Text('Xem nghĩa'),
        ),
      );

  /// Hàng 4 nút đánh giá trí nhớ (Quên / Khó / Nhớ / Dễ).
  /// Trên mỗi nút hiện sẵn số ngày sẽ hẹn ôn lại nếu chọn mức đó, giúp người học
  /// thấy ngay tác động của thuật toán SM-2 trước khi bấm.
  Widget _gradeButtons(SavedWord word) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final now = DateTime.now();

    // Chạy thử (dry-run) đúng hàm `Sm2.review` để tính số ngày xem trước, KHÔNG lưu gì.
    String previewDays(ReviewGrade grade) {
      final days = Sm2.review(word.sm2, grade.quality, now).intervalDays;
      return days <= 1 ? '1 ngày' : '$days ngày';
    }

    // Chọn màu nền phân biệt rõ 4 mức độ từ đỏ (Quên) tới xanh chủ đạo (Dễ).
    Color background(ReviewGrade grade) => switch (grade) {
          ReviewGrade.forgot => colors.errorContainer,
          ReviewGrade.hard => colors.tertiaryContainer,
          ReviewGrade.good => colors.secondaryContainer,
          ReviewGrade.easy => colors.primaryContainer,
        };

    return Row(children: [
      for (final grade in ReviewGrade.values)
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: FilledButton.tonal(
              key: Key('grade-${grade.name}'),
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 10),
                backgroundColor: background(grade),
              ),
              // Khóa nút khi `_busy == true` để tránh ghi trùng 2 lần cho cùng 1 thẻ.
              onPressed: _busy ? null : () => _grade(grade),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(grade.label,
                    style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(previewDays(grade), style: theme.textTheme.labelSmall),
              ]),
            ),
          ),
        ),
    ]);
  }
}

/// Widget tạo hiệu ứng lật thẻ 3D quanh trục dọc Y trong 350ms:
/// - `progress` chạy từ `0.0` (0 độ, mặt trước) đến `1.0` (180 độ, mặt sau).
/// - Khi đi qua mốc `0.5` (90 độ, thẻ đang nghiêng cạnh), nội dung đổi từ [front] sang [back].
class _FlipCard extends StatelessWidget {
  const _FlipCard({
    required this.flipped,
    required this.front,
    required this.back,
  });

  final bool flipped;
  final Widget front;
  final Widget back;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return TweenAnimationBuilder<double>(
      // Nội suy giá trị `progress` mượt mà về 1 khi lật và về 0 khi úp.
      tween: Tween(begin: 0, end: flipped ? 1 : 0),
      duration: const Duration(milliseconds: 350),
      builder: (context, progress, _) {
        // Quá nửa vòng xoay (90 độ) thì chuyển sang vẽ mặt sau.
        final showBack = progress >= 0.5;
        return Transform(
          alignment: Alignment.center,
          // Ma trận 4x4: đặt phần tử phối cảnh (3,2) = 0.001 tạo chiều sâu 3D rồi xoay trục Y.
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.001)
            ..rotateY(progress * math.pi),
          child: Transform(
            // Khi đã xoay quá 90 độ, thẻ bị nhìn từ phía sau nên chữ sẽ bị lật ngược (soi gương).
            // Xoay bù thêm 180 độ (`math.pi`) riêng cho mặt sau để chữ đọc xuôi bình thường.
            alignment: Alignment.center,
            transform:
                showBack ? Matrix4.rotationY(math.pi) : Matrix4.identity(),
            child: Card(
              // Đổi nhẹ tông màu giữa mặt trước và mặt sau cho dễ nhận biết.
              color:
                  showBack ? colors.secondaryContainer : colors.primaryContainer,
              child: SizedBox.expand(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: showBack ? back : front,
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Nội dung mặt trước của flashcard: từ tiếng Anh cỡ lớn + câu hát gợi nhớ ngữ cảnh.
class _CardFront extends StatelessWidget {
  const _CardFront({required this.word, required this.lyric});

  final SavedWord word;
  final WordContext? lyric;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final lyric = this.lyric;
    return Column(children: [
      const SizedBox(height: 24),
      Text(word.word,
          key: const Key('card-front'),
          style: text.displaySmall?.copyWith(fontWeight: FontWeight.w800)),
      if (lyric != null) ...[
        const SizedBox(height: 24),
        Text('“${lyric.line}”',
            textAlign: TextAlign.center, style: text.titleMedium),
        Text(lyric.songTitle, style: text.bodySmall),
      ],
      const SizedBox(height: 24),
      Text('Chạm để lật thẻ', style: text.labelMedium),
    ]);
  }
}

/// Nội dung mặt sau của flashcard: nghĩa tiếng Việt, phiên âm, từ loại,
/// câu ví dụ và bản dịch câu hát để kiểm tra trí nhớ.
class _CardBack extends StatelessWidget {
  const _CardBack({required this.word, required this.lyric});

  final SavedWord word;
  final WordContext? lyric;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final lyric = this.lyric;
    return Column(children: [
      Text(word.meaning,
          key: const Key('card-back'),
          textAlign: TextAlign.center,
          style: text.headlineSmall),
      const SizedBox(height: 12),
      Text('${word.ipa}  ${word.pos}', style: text.titleMedium),
      if (word.example.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(word.example,
            textAlign: TextAlign.center,
            style: const TextStyle(fontStyle: FontStyle.italic)),
        Text(word.exampleVi, textAlign: TextAlign.center),
      ],
      if (lyric != null && lyric.lineVi.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(lyric.lineVi, textAlign: TextAlign.center, style: text.bodySmall),
      ],
    ]);
  }
}

/// Màn hình tổng kết sau khi ôn xong toàn bộ thẻ trong phiên.
class _Summary extends StatelessWidget {
  const _Summary({required this.results});

  final List<ReviewGrade> results;

  @override
  Widget build(BuildContext context) {
    // Đếm số thẻ người học trả lời mức Khó / Nhớ / Dễ (`isCorrect == true`, tức q >= 3).
    final correct = results.where((g) => g.isCorrect).length;
    return EmptyState(
      icon: Icons.celebration,
      title: 'Hoàn thành phiên ôn tập!',
      message: 'Nhớ $correct/${results.length} từ. '
          'Lịch ôn tiếp theo đã được cập nhật theo SM-2.',
      action: FilledButton(
        onPressed: () => Navigator.of(context).maybePop(),
        child: const Text('Xong'),
      ),
    );
  }
}
