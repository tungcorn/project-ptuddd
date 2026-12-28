// =============================================================================
// MÀN HÌNH ÔN TẬP FLASHCARD SM-2 - ReviewScreen (Tầng Presentation)
// - Ai mở màn này: bấm nút nổi "Ôn X từ" ở `VocabularyScreen` (route `/review`).
// - Luồng 1 phiên ôn tập:
//   1. `initState()` -> `_loadQueue()` chụp 1 lần danh sách thẻ đến hạn `due()` vào `_queue`.
//   2. Hiện mặt trước (`_CardFront`) -> chạm thẻ / bấm "Xem nghĩa" -> `_FlipCard` lật 3D sang mặt sau.
//   3. Hiện 4 nút Quên/Khó/Nhớ/Dễ (`_gradeButton()` gọi thử `Sm2.review` để hiện trước số ngày).
//   4. Bấm chọn -> `_grade()` gọi `VocabularyRepository.review()` lưu SM-2 mới -> sang thẻ tiếp.
//   5. Hết `_queue` -> hiện màn tổng kết (`_Summary`).
// =============================================================================
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../core/ui/widgets.dart';
import '../domain/saved_word.dart';
import '../domain/sm2.dart';
import 'vocabulary_screen.dart';

class ReviewScreen extends ConsumerStatefulWidget {
  const ReviewScreen({super.key});

  @override
  ConsumerState<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends ConsumerState<ReviewScreen> {
  List<SavedWord>? _queue; // Danh sách thẻ của phiên hiện tại; null = đang tải từ Hive
  int _index = 0; // Chỉ số thẻ đang ôn (đếm từ 0)
  bool _flipped = false; // false = đang xem mặt trước, true = đã lật sang mặt nghĩa
  bool _busy = false; // Đang ghi kết quả ôn -> khóa 4 nút chấm chống bấm đúp
  final List<ReviewGrade> _results = []; // Lưu lại các mức đã bấm để hiện màn tổng kết

  @override
  void initState() {
    super.initState();
    _loadQueue();
  }

  /// Ý nghĩa: tải danh sách thẻ đến hạn ĐÚNG 1 LẦN lúc mở màn hình.
  /// Tác dụng: cố ý không dùng `ref.watch(dueWordsProvider)`, vì vừa ôn xong 1 thẻ
  /// thì thẻ đó biến mất khỏi `dueWordsProvider` làm danh sách co lại và lệch `_index`.
  Future<void> _loadQueue() async {
    final words = await ref.read(vocabularyRepositoryProvider).due();
    if (mounted) setState(() => _queue = words);
  }

  /// Ý nghĩa: xử lý khi người học bấm 1 trong 4 nút Quên / Khó / Nhớ / Dễ.
  /// Tác dụng: gọi `VocabularyRepository.review()` tính SM-2 & lưu Hive/queue/XP,
  /// ghi nhận vào `_results`, rồi tăng `_index` và úp thẻ lại sang từ tiếp theo.
  Future<void> _grade(ReviewGrade grade) async {
    final word = _queue![_index];
    setState(() => _busy = true);
    try {
      await ref.read(vocabularyRepositoryProvider).review(word.id, grade);
      _results.add(grade);
      setState(() {
        _index++;
        _flipped = false;
      });
    } catch (e) {
      showMessage('Không lưu được kết quả ôn: $e');
    } finally {
      // Luôn mở khóa 4 nút trong `finally` dù lưu thành công hay gặp lỗi.
      if (mounted) setState(() => _busy = false);
    }
  }

  // ---------------------------------------------------------------- Giao diện

  /// Ý nghĩa: vẽ khung màn hình với tiêu đề tự đổi thành "Ôn tập 2/5" khi đang ôn.
  @override
  Widget build(BuildContext context) {
    final queue = _queue;

    var title = 'Ôn tập flashcard';
    if (queue != null && _index < queue.length) {
      title = 'Ôn tập ${_index + 1}/${queue.length}';
    }

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: _body(queue),
    );
  }

  /// Ý nghĩa: điều phối 4 trạng thái của phiên ôn: đang tải / không có thẻ / đã ôn hết / đang ôn.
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

  /// Ý nghĩa: bố cục chính khi đang ôn 1 thẻ: thanh tiến độ + thẻ lật 3D + nút nghe + nút chấm.
  Widget _reviewing(SavedWord word, int total) {
    // Lấy câu hát lưu gần nhất (`last`) làm ngữ cảnh gợi nhớ trên thẻ.
    final lyric = word.contexts.isEmpty ? null : word.contexts.last;

    return SafeArea(
      child: Column(
        children: [
          // Thanh tiến độ từ 0.0 đến 1.0 = số thẻ đã ôn / tổng số thẻ.
          LinearProgressIndicator(value: _index / total),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.all(16),
              // `GestureDetector`: bắt cú chạm vào bất kỳ chỗ nào trên thẻ để lật qua lại.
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
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _listenButtons(word, lyric),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: _flipped ? _gradeButtons(word) : _showAnswerButton(),
          ),
        ],
      ),
    );
  }

  /// Ý nghĩa: hàng nút nghe phát âm (TTS) và nghe lại đúng đoạn nhạc chứa từ (`playWordContext`).
  Widget _listenButtons(SavedWord word, WordContext? lyric) {
    return Wrap(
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
  }

  /// Nút "Xem nghĩa" ở đáy màn hình khi thẻ đang úp ở mặt trước.
  Widget _showAnswerButton() {
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        key: const Key('show-answer'),
        onPressed: () => setState(() => _flipped = true),
        child: const Text('Xem nghĩa'),
      ),
    );
  }

  /// Ý nghĩa: dựng hàng ngang 4 nút Quên / Khó / Nhớ / Dễ sau khi người học đã lật thẻ.
  Widget _gradeButtons(SavedWord word) {
    return Row(
      children: [
        for (final grade in ReviewGrade.values)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: _gradeButton(word, grade),
            ),
          ),
      ],
    );
  }

  /// Ý nghĩa: vẽ 1 nút chấm điểm kèm số ngày hẹn ôn lại tính thử bằng `Sm2.review()`.
  /// Tác dụng: giúp người học thấy ngay tác động của SM-2 ("1 ngày", "6 ngày"...) trước khi bấm.
  Widget _gradeButton(SavedWord word, ReviewGrade grade) {
    // Chạy thử (dry-run) công thức SM-2 để hiện số ngày xem trước, CHƯA lưu vào Hive.
    final preview = Sm2.review(word.sm2, grade.quality, DateTime.now());
    final days = math.max(1, preview.intervalDays);

    return FilledButton.tonal(
      key: Key('grade-${grade.name}'),
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(vertical: 10),
        backgroundColor: _gradeColor(grade),
      ),
      // `onPressed: null` khi `_busy == true` sẽ khóa nút để chống bấm đúp cùng 1 thẻ.
      onPressed: _busy ? null : () => _grade(grade),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            grade.label,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          Text('$days ngày', style: Theme.of(context).textTheme.labelSmall),
        ],
      ),
    );
  }

  /// Chọn màu nền theo Material Theme cho 4 mức đánh giá từ đỏ (Quên) tới xanh chủ đạo (Dễ).
  Color _gradeColor(ReviewGrade grade) {
    final colors = Theme.of(context).colorScheme;
    switch (grade) {
      case ReviewGrade.forgot:
        return colors.errorContainer;
      case ReviewGrade.hard:
        return colors.tertiaryContainer;
      case ReviewGrade.good:
        return colors.secondaryContainer;
      case ReviewGrade.easy:
        return colors.primaryContainer;
    }
  }
}

/// Widget tạo hiệu ứng lật thẻ 3D quanh trục dọc Y trong 350ms (0° mặt trước -> 180° mặt sau).
class _FlipCard extends StatelessWidget {
  const _FlipCard({
    required this.flipped,
    required this.front,
    required this.back,
  });

  final bool flipped;
  final Widget front;
  final Widget back;

  /// Ý nghĩa: chạy hoạt ảnh mượt `progress` từ 0 (úp) đến 1 (lật) rồi giao cho `_rotatedCard` xoay.
  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: flipped ? 1 : 0),
      duration: const Duration(milliseconds: 350),
      builder: (context, progress, _) => _rotatedCard(context, progress),
    );
  }

  /// Ý nghĩa: xoay thẻ theo góc `progress * pi`; qua mốc 90° (`progress >= 0.5`) đổi sang mặt sau.
  /// Tác dụng: dùng ma trận phối cảnh (3,2)=0.001 tạo chiều sâu 3D và `fixMirror` xoay bù 180°
  /// để chữ ở mặt sau đọc xuôi bình thường (không bị lật ngược như soi gương).
  Widget _rotatedCard(BuildContext context, double progress) {
    final colors = Theme.of(context).colorScheme;
    final showBack = progress >= 0.5;

    final rotation = Matrix4.identity();
    rotation.setEntry(3, 2, 0.001); // Tạo hiệu ứng phối cảnh 3D
    rotation.rotateY(progress * math.pi);

    final fixMirror = Matrix4.rotationY(showBack ? math.pi : 0);

    return Transform(
      alignment: Alignment.center,
      transform: rotation,
      child: Transform(
        alignment: Alignment.center,
        transform: fixMirror,
        child: Card(
          color: showBack ? colors.secondaryContainer : colors.primaryContainer,
          child: SizedBox.expand(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: showBack ? back : front,
            ),
          ),
        ),
      ),
    );
  }
}

/// Mặt trước của flashcard: từ tiếng Anh cỡ lớn + câu hát gợi nhớ ngữ cảnh.
class _CardFront extends StatelessWidget {
  const _CardFront({required this.word, required this.lyric});

  final SavedWord word;
  final WordContext? lyric;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    // Chép ra biến cục bộ để Dart kiểm tra chắc chắn `lyric != null` bên trong `if`.
    final lyric = this.lyric;

    return Column(
      children: [
        const SizedBox(height: 24),
        Text(
          word.word,
          key: const Key('card-front'),
          style: text.displaySmall?.copyWith(fontWeight: FontWeight.w800),
        ),
        if (lyric != null) ...[
          const SizedBox(height: 24),
          Text(
            '“${lyric.line}”',
            textAlign: TextAlign.center,
            style: text.titleMedium,
          ),
          Text(lyric.songTitle, style: text.bodySmall),
        ],
        const SizedBox(height: 24),
        Text('Chạm để lật thẻ', style: text.labelMedium),
      ],
    );
  }
}

/// Mặt sau của flashcard: nghĩa tiếng Việt, phiên âm IPA, từ loại, câu ví dụ và bản dịch câu hát.
class _CardBack extends StatelessWidget {
  const _CardBack({required this.word, required this.lyric});

  final SavedWord word;
  final WordContext? lyric;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final lyric = this.lyric;

    return Column(
      children: [
        Text(
          word.meaning,
          key: const Key('card-back'),
          textAlign: TextAlign.center,
          style: text.headlineSmall,
        ),
        const SizedBox(height: 12),
        Text('${word.ipa}  ${word.pos}', style: text.titleMedium),
        if (word.example.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            word.example,
            textAlign: TextAlign.center,
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
          Text(word.exampleVi, textAlign: TextAlign.center),
        ],
        if (lyric != null && lyric.lineVi.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            lyric.lineVi,
            textAlign: TextAlign.center,
            style: text.bodySmall,
          ),
        ],
      ],
    );
  }
}

/// Màn hình tổng kết sau khi ôn hết toàn bộ `_queue`: đếm số từ nhớ (`isCorrect == true`, tức q >= 3).
class _Summary extends StatelessWidget {
  const _Summary({required this.results});

  final List<ReviewGrade> results;

  @override
  Widget build(BuildContext context) {
    final correct = results.where((grade) => grade.isCorrect).length;
    return EmptyState(
      icon: Icons.celebration,
      title: 'Hoàn thành phiên ôn tập!',
      message:
          'Nhớ $correct/${results.length} từ. '
          'Lịch ôn tiếp theo đã được cập nhật theo SM-2.',
      action: FilledButton(
        // `maybePop()`: đóng màn hình ôn tập quay về tab Từ vựng an toàn.
        onPressed: () => Navigator.of(context).maybePop(),
        child: const Text('Xong'),
      ),
    );
  }
}
