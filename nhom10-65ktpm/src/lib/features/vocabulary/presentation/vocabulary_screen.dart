// =============================================================================
// TAB "TỪ VỰNG" - VocabularyScreen (Tầng Presentation)
// - Nguồn dữ liệu: theo dõi `savedWordsProvider` & `dueWordsProvider` (dựa trên
//   stream `watch()` của Hive) -> lưu/ôn/xóa/đồng bộ tự động cập nhật màn hình ngay.
// - Cấu trúc file:
//   * `filterWords()` & `playWordContext()`: 2 hàm tiện ích dùng chung (cả `ReviewScreen` dùng).
//   * `VocabularyScreen`: tìm kiếm, lọc theo bài hát, danh sách từ, nút nổi "Ôn X từ".
//   * `_WordTile`: 1 dòng thẻ từ (vuốt trái để xóa mềm, bấm loa nghe TTS, chạm mở chi tiết).
//   * `_WordDetail`: bottom sheet xem nghĩa, thông số SM-2, danh sách câu hát + nghe lại đoạn nhạc.
// =============================================================================
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/providers.dart';
import '../../../core/router.dart';
import '../../../core/ui/widgets.dart';
import '../../player/presentation/player_controller.dart';
import '../domain/saved_word.dart';

/// Ý nghĩa: hàm thuần lọc danh sách [words] theo từ khóa [query] (khớp từ tiếng Anh hoặc nghĩa)
/// và theo mã bài hát [songId] (`null` = lấy tất cả bài).
/// Tác dụng: tách thành hàm độc lập để dễ đọc và unit test không cần dựng UI.
List<SavedWord> filterWords(
  List<SavedWord> words, {
  String query = '',
  String? songId,
}) {
  final q = query.trim().toLowerCase();

  final result = <SavedWord>[];
  for (final word in words) {
    final matchesSong = songId == null || word.songIds.contains(songId);
    final matchesQuery =
        word.word.contains(q) || word.meaning.toLowerCase().contains(q);
    if (matchesSong && matchesQuery) result.add(word);
  }
  return result;
}

/// Ý nghĩa: phát lại đúng đoạn nhạc chứa câu hát [lyric] từ `startMs` đến `endMs`.
/// Tác dụng: dùng chung ở cả `_WordDetail` và `ReviewScreen`; tái sử dụng `PlayerController`
/// của M1 (không tạo thêm trình phát âm thanh thứ 2).
Future<void> playWordContext(WidgetRef ref, WordContext lyric) async {
  final song = await ref.read(songRepositoryProvider).byId(lyric.songId);
  if (song == null) {
    showMessage('Bài hát không còn trong thư viện');
    return;
  }

  final player = ref.read(playerControllerProvider.notifier);
  await player.open(song);
  await player.playSegment(
    Duration(milliseconds: lyric.startMs),
    Duration(milliseconds: lyric.endMs),
  );
}

/// Màn hình chính của Tab "Từ vựng" trong thanh điều hướng dưới.
class VocabularyScreen extends ConsumerStatefulWidget {
  const VocabularyScreen({super.key});

  @override
  ConsumerState<VocabularyScreen> createState() => _VocabularyScreenState();
}

class _VocabularyScreenState extends ConsumerState<VocabularyScreen> {
  String _query = ''; // Từ khóa đang gõ ở ô tìm kiếm
  String? _songId; // Bài hát đang chọn lọc; null = tất cả bài

  /// Ý nghĩa: theo dõi toàn bộ thẻ và số thẻ đến hạn ôn để dựng giao diện tự động cập nhật.
  @override
  Widget build(BuildContext context) {
    // ref.watch: khi box Hive đổi (lưu/ôn/xóa/sync), màn hình tự vẽ lại ngay.
    final words = ref.watch(savedWordsProvider);
    final dueWords = ref.watch(dueWordsProvider).value ?? [];
    final dueCount = dueWords.length;

    return Scaffold(
      appBar: AppBar(title: const Text('Từ vựng')),
      // Chỉ hiện nút nổi "Ôn X từ" khi có ít nhất 1 thẻ đã đến hạn theo SM-2.
      floatingActionButton: dueCount > 0 ? _reviewButton(dueCount) : null,
      body: words.when(
        loading: () => const LoadingView(),
        error: (e, _) => ErrorView(error: e),
        data: (allWords) {
          if (allWords.isEmpty) return _emptyDeck();
          return _wordList(allWords, dueCount);
        },
      ),
    );
  }

  /// Ý nghĩa: nút nổi góc dưới phải, bấm vào mở màn hình ôn flashcard (`Routes.review`).
  Widget _reviewButton(int dueCount) {
    return FloatingActionButton.extended(
      key: const Key('start-review'),
      // `context.push`: đẩy màn mới đè lên trên nên có nút Back quay lại tab Từ vựng.
      onPressed: () => context.push(Routes.review),
      icon: const Icon(Icons.style),
      label: Text('Ôn $dueCount từ'),
    );
  }

  /// Ý nghĩa: màn hình trống khi chưa có từ nào, gợi ý nút chuyển sang tab Thư viện bài hát.
  Widget _emptyDeck() {
    return EmptyState(
      icon: Icons.bookmark_border,
      title: 'Chưa có từ nào',
      message:
          'Mở một bài hát, chạm vào từ trong lời và chọn “Lưu vào flashcard”.',
      action: FilledButton.tonal(
        // `context.go`: chuyển hẳn sang tab Bài hát (không xếp chồng màn hình như `push`).
        onPressed: () => context.go(Routes.songs),
        child: const Text('Đến thư viện bài hát'),
      ),
    );
  }

  /// Ý nghĩa: khung hiển thị khi đã có từ -> ô tìm kiếm + dropdown lọc bài + dòng đếm + ListView.
  Widget _wordList(List<SavedWord> allWords, int dueCount) {
    final shownWords = filterWords(allWords, query: _query, songId: _songId);

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: TextField(
            key: const Key('vocab-search'),
            decoration: const InputDecoration(
              hintText: 'Tìm từ hoặc nghĩa',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (value) => setState(() => _query = value),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Expanded(child: _songFilter(allWords)),
              const SizedBox(width: 12),
              Text(
                '${shownWords.length}/${allWords.length} từ · $dueCount cần ôn',
                style: Theme.of(context).textTheme.labelMedium,
              ),
            ],
          ),
        ),
        Expanded(
          child: shownWords.isEmpty
              ? const EmptyState(
                  icon: Icons.search_off,
                  title: 'Không tìm thấy từ phù hợp',
                )
              // `ListView.builder`: chỉ dựng những thẻ đang hiện trong khung nhìn -> cuộn mượt dù có hàng trăm từ.
              : ListView.builder(
                  // Chừa 96px ở đáy để nút nổi "Ôn X từ" không che mất thẻ cuối danh sách.
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
                  itemCount: shownWords.length,
                  itemBuilder: (_, i) => _WordTile(word: shownWords[i]),
                ),
        ),
      ],
    );
  }

  /// Ý nghĩa: dropdown lọc theo bài hát, tự gom danh sách các bài thực sự có từ đã lưu.
  Widget _songFilter(List<SavedWord> allWords) {
    // Dùng Map `songId -> songTitle` để tự động loại trùng bài hát.
    final songTitles = <String, String>{};
    for (final word in allWords) {
      for (final lyric in word.contexts) {
        songTitles[lyric.songId] = lyric.songTitle;
      }
    }

    return DropdownButton<String?>(
      isExpanded: true,
      value: _songId,
      hint: const Text('Tất cả bài hát'),
      items: [
        const DropdownMenuItem(value: null, child: Text('Tất cả bài hát')),
        for (final song in songTitles.entries)
          DropdownMenuItem(
            value: song.key,
            child: Text(song.value, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (value) => setState(() => _songId = value),
    );
  }
}

/// 1 thẻ từ trong danh sách: hỗ trợ nghe phát âm, chạm mở chi tiết và vuốt trái để xóa mềm.
class _WordTile extends ConsumerWidget {
  const _WordTile({required this.word});

  final SavedWord word;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Dismissible: bọc Card để hỗ trợ cử chỉ vuốt sang trái xóa.
    // `confirmDismiss` chạy trước để hỏi xác nhận; chỉ khi trả `true` thì `onDismissed` mới chạy.
    return Dismissible(
      key: Key('word-${word.id}'),
      direction: DismissDirection.endToStart, // Chỉ cho vuốt từ phải sang trái
      background: _deleteBackground(context),
      confirmDismiss: (_) => _confirmDelete(context),
      onDismissed: (_) => _deleteWord(ref),
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 4),
        child: ListTile(
          title: _title(context),
          subtitle: Text(
            _subtitle(),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          isThreeLine: true,
          trailing: IconButton(
            tooltip: 'Nghe phát âm',
            icon: const Icon(Icons.volume_up_outlined),
            onPressed: () => ref.read(speechServiceProvider).speak(word.word),
          ),
          onTap: () => _openDetail(context, ref),
        ),
      ),
    );
  }

  /// Nền đỏ kèm biểu tượng thùng rác lộ ra phía sau khi người dùng kéo vuốt sang trái.
  Widget _deleteBackground(BuildContext context) {
    return Container(
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.only(right: 24),
      color: Theme.of(context).colorScheme.errorContainer,
      child: const Icon(Icons.delete),
    );
  }

  /// Hàng tiêu đề của thẻ: từ tiếng Anh in đậm đặt cạnh phiên âm IPA.
  Widget _title(BuildContext context) {
    return Row(
      children: [
        Flexible(
          child: Text(
            word.word,
            style: const TextStyle(fontWeight: FontWeight.w700),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(width: 8),
        if (word.ipa.isNotEmpty)
          Flexible(
            child: Text(
              word.ipa,
              style: Theme.of(context).textTheme.bodySmall,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    );
  }

  /// Ý nghĩa: tạo dòng phụ gồm nghĩa tiếng Việt + trạng thái lịch ôn SM-2 + số câu hát đã lưu.
  String _subtitle() {
    String schedule;
    if (word.sm2.isDue(DateTime.now())) {
      schedule = 'Cần ôn ngay';
    } else {
      schedule = 'Ôn lại: ${DateFormat('dd/MM').format(word.sm2.dueAt)}';
    }
    return '${word.meaning}\n$schedule · ${word.contexts.length} câu hát';
  }

  /// Ý nghĩa: mở bottom sheet `_WordDetail` xem toàn bộ chi tiết thẻ và danh sách câu hát.
  void _openDetail(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _WordDetail(
        word: word,
        onDelete: () async {
          Navigator.pop(context); // Đóng sheet chi tiết trước rồi mới hiện hộp thoại hỏi xóa
          final confirmed = await _confirmDelete(context);
          if (confirmed) await _deleteWord(ref);
        },
      ),
    );
  }

  /// Gọi `VocabularyRepository.delete()` để xóa mềm (`isDeleted = true`) và xếp hàng đồng bộ.
  Future<void> _deleteWord(WidgetRef ref) {
    return ref.read(vocabularyRepositoryProvider).delete(word.id);
  }

  /// Ý nghĩa: hiện hộp thoại xác nhận trước khi xóa để tránh vuốt nhầm.
  /// Tác dụng: trả `true` nếu bấm "Xóa", trả `false` nếu bấm "Hủy" hoặc chạm ra ngoài.
  Future<bool> _confirmDelete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Xóa “${word.word}”?'),
        content: const Text('Từ sẽ bị xóa khỏi flashcard và lịch ôn tập.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Xóa'),
          ),
        ],
      ),
    );
    // Chạm ra ngoài hộp thoại thì confirmed = null -> coi như không xóa.
    return confirmed ?? false;
  }
}

/// Bottom sheet chi tiết 1 thẻ: hiện nghĩa, ví dụ, thông số SM-2, tất cả câu hát + nút nghe lại và nút xóa.
class _WordDetail extends ConsumerWidget {
  const _WordDetail({required this.word, required this.onDelete});

  final SavedWord word;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    final ease = word.sm2.easeFactor.toStringAsFixed(2);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Khối 1: Từ, phiên âm, từ loại, nghĩa và ví dụ.
            Text(
              word.word,
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800),
            ),
            Text('${word.ipa}  ${word.pos}', style: text.bodyMedium),
            const SizedBox(height: 8),
            Text(word.meaning, style: text.titleMedium),
            if (word.example.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                word.example,
                style: const TextStyle(fontStyle: FontStyle.italic),
              ),
              Text(word.exampleVi, style: text.bodySmall),
            ],
            const Divider(height: 24),

            // Khối 2: Thông số SM-2 hiện tại (giúp người học và giảng viên kiểm chứng thuật toán).
            Text(
              'Lịch ôn SM-2: EF $ease · '
              'khoảng cách ${word.sm2.intervalDays} ngày · '
              'đã ôn ${word.reviewCount} lần',
            ),
            const SizedBox(height: 12),

            // Khối 3: Danh sách các câu hát chứa từ này, mỗi câu có nút nghe lại đoạn nhạc.
            Text('Câu hát chứa từ', style: text.labelLarge),
            for (final lyric in word.contexts) _lyricTile(ref, lyric),
            const SizedBox(height: 8),

            OutlinedButton.icon(
              onPressed: onDelete,
              icon: const Icon(Icons.delete_outline),
              label: const Text('Xóa từ'),
            ),
          ],
        ),
      ),
    );
  }

  /// Một dòng câu hát trong sheet chi tiết, kèm nút Play gọi `playWordContext()` nghe lại đoạn nhạc.
  Widget _lyricTile(WidgetRef ref, WordContext lyric) {
    var subtitle = lyric.songTitle;
    if (lyric.lineVi.isNotEmpty) subtitle += '\n${lyric.lineVi}';

    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(lyric.line),
      subtitle: Text(subtitle),
      trailing: IconButton(
        tooltip: 'Phát đoạn nhạc chứa từ',
        icon: const Icon(Icons.play_circle_outline),
        onPressed: () => playWordContext(ref, lyric),
      ),
    );
  }
}
