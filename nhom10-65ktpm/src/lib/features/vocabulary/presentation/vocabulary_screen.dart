import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../core/providers.dart';
import '../../../core/router.dart';
import '../../../core/ui/widgets.dart';
import '../../player/presentation/player_controller.dart';
import '../domain/saved_word.dart';

// ============================================================================
// MÀN HÌNH DANH SÁCH TỪ VỰNG ĐÃ LƯU (VocabularyScreen)
// ============================================================================
// - Theo dõi `savedWordsProvider` và `dueWordsProvider` (dựa trên stream Hive)
//   nên tự cập nhật ngay lập tức khi lưu từ, ôn flashcard, xóa từ hoặc đồng bộ.
// - Cấu trúc file:
//   * filterWords() / playWordContext(): hàm tiện ích dùng chung (cả ReviewScreen dùng).
//   * VocabularyScreen: ô tìm kiếm, bộ lọc theo bài hát, danh sách từ, nút "Ôn X từ".
//   * _WordTile: 1 thẻ từ trong danh sách (vuốt trái để xóa, chạm để xem chi tiết).
//   * _WordDetail: bottom sheet chi tiết từ (nghĩa, thông số SM-2, các câu hát + nghe lại).

/// Lọc danh sách [words] theo từ khóa tìm kiếm [query] (khớp theo từ tiếng Anh
/// hoặc nghĩa tiếng Việt, không phân biệt hoa thường) và theo bài hát [songId].
/// Tách ra làm hàm thuần (top-level) để unit test có thể kiểm thử độc lập.
List<SavedWord> filterWords(List<SavedWord> words, {String query = '', String? songId}) {
  final q = query.trim().toLowerCase();
  return words.where((w) {
    // Nếu đang chọn lọc theo 1 bài hát cụ thể mà từ không thuộc bài đó -> loại.
    if (songId != null && !w.songIds.contains(songId)) return false;
    // Nếu không nhập từ khóa tìm kiếm -> giữ lại.
    if (q.isEmpty) return true;
    // Khớp một phần trong từ tiếng Anh hoặc trong nghĩa tiếng Việt.
    return w.word.contains(q) || w.meaning.toLowerCase().contains(q);
  }).toList();
}

/// Phát lại đúng đoạn nhạc chứa từ vựng dựa trên mốc `startMs`..`endMs` của [WordContext].
/// Dùng chung cho cả màn chi tiết từ (`_WordDetail`) và màn ôn flashcard (`ReviewScreen`).
Future<void> playWordContext(WidgetRef ref, WordContext c) async {
  // Tìm lại bài hát trong thư viện theo `songId`.
  final song = await ref.read(songRepositoryProvider).byId(c.songId);
  if (song == null) {
    showMessage('Bài hát không còn trong thư viện');
    return;
  }
  // Dùng chung `playerControllerProvider` của M1 (không tạo thêm AudioPlayer thứ 2).
  final player = ref.read(playerControllerProvider.notifier);
  await player.open(song);
  // Phát đúng đoạn từ đầu câu tới cuối câu rồi tự dừng.
  await player.playSegment(
    Duration(milliseconds: c.startMs),
    Duration(milliseconds: c.endMs),
  );
}

/// Tab "Từ vựng" trong thanh điều hướng chính của ứng dụng.
class VocabularyScreen extends ConsumerStatefulWidget {
  const VocabularyScreen({super.key});

  @override
  ConsumerState<VocabularyScreen> createState() => _VocabularyScreenState();
}

class _VocabularyScreenState extends ConsumerState<VocabularyScreen> {
  String _query = ''; // Nội dung người dùng đang gõ ở ô tìm kiếm
  String? _songId; // Bài hát đang chọn để lọc (`null` = hiển thị tất cả bài hát)

  /// Dựng màn hình gồm AppBar, nút nổi "Ôn X từ" (khi có thẻ đến hạn) và danh sách từ.
  @override
  Widget build(BuildContext context) {
    // Theo dõi toàn bộ từ đã lưu (AsyncValue) để tự vẽ lại khi dữ liệu đổi.
    final words = ref.watch(savedWordsProvider);
    // Đếm số thẻ đã đến hạn ôn theo lịch SM-2.
    final dueCount = (ref.watch(dueWordsProvider).value ?? const []).length;
    return Scaffold(
      appBar: AppBar(title: const Text('Từ vựng')),
      // Chỉ hiện nút nổi "Ôn X từ" khi có ít nhất 1 thẻ cần ôn.
      floatingActionButton: dueCount == 0 ? null : _reviewButton(dueCount),
      body: words.when(
        loading: () => const LoadingView(),
        error: (e, _) => ErrorView(error: e),
        // Phân biệt 2 trạng thái: chưa lưu từ nào -> hướng dẫn sang thư viện; có từ -> hiện danh sách.
        data: (all) => all.isEmpty ? _emptyDeck() : _wordList(all, dueCount),
      ),
    );
  }

  /// Nút nổi ở góc dưới phải để mở màn hình ôn flashcard (`Routes.review`).
  Widget _reviewButton(int dueCount) => FloatingActionButton.extended(
        key: const Key('start-review'),
        onPressed: () => context.push(Routes.review),
        icon: const Icon(Icons.style),
        label: Text('Ôn $dueCount từ'),
      );

  /// Giao diện trống khi người học chưa lưu flashcard nào.
  Widget _emptyDeck() => EmptyState(
        icon: Icons.bookmark_border,
        title: 'Chưa có từ nào',
        message: 'Mở một bài hát, chạm vào từ trong lời và chọn “Lưu vào flashcard”.',
        action: FilledButton.tonal(
          // Điều hướng sang tab thư viện bài hát để bắt đầu học và lưu từ.
          onPressed: () => context.go(Routes.songs),
          child: const Text('Đến thư viện bài hát'),
        ),
      );

  /// Giao diện chính khi đã có từ: ô tìm kiếm + dropdown lọc theo bài + thống kê + ListView.
  Widget _wordList(List<SavedWord> all, int dueCount) {
    // Áp dụng bộ lọc hiện tại (`_query` và `_songId`).
    final shown = filterWords(all, query: _query, songId: _songId);
    return Column(
      children: [
        // Ô nhập từ khóa tìm kiếm theo từ tiếng Anh hoặc nghĩa tiếng Việt.
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
          child: TextField(
            key: const Key('vocab-search'),
            decoration: const InputDecoration(
              hintText: 'Tìm từ hoặc nghĩa',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        // Hàng lọc theo bài hát và dòng đếm "đang hiện / tổng số · số từ cần ôn".
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(children: [
            Expanded(child: _songFilter(all)),
            const SizedBox(width: 12),
            Text('${shown.length}/${all.length} từ · $dueCount cần ôn',
                style: Theme.of(context).textTheme.labelMedium),
          ]),
        ),
        // Danh sách thẻ từ (hoặc thông báo không tìm thấy nếu lọc ra rỗng).
        Expanded(
          child: shown.isEmpty
              ? const EmptyState(
                  icon: Icons.search_off, title: 'Không tìm thấy từ phù hợp')
              : ListView.builder(
                  // Chừa đáy 96px để phần tử cuối không bị nút nổi "Ôn X từ" che mất.
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 96),
                  itemCount: shown.length,
                  itemBuilder: (_, i) => _WordTile(word: shown[i]),
                ),
        ),
      ],
    );
  }

  /// Dropdown lọc từ vựng theo bài hát.
  /// Chỉ gom danh sách các bài hát mà người học thực sự có lưu từ bên trong.
  Widget _songFilter(List<SavedWord> all) {
    // Dựng Map `songId -> songTitle` từ tất cả ngữ cảnh của các thẻ đã lưu
    // (tự động loại trùng nếu nhiều từ cùng nằm trong 1 bài).
    final titleById = <String, String>{
      for (final w in all)
        for (final c in w.contexts) c.songId: c.songTitle,
    };
    return DropdownButton<String?>(
      isExpanded: true,
      value: _songId,
      hint: const Text('Tất cả bài hát'),
      items: [
        const DropdownMenuItem(value: null, child: Text('Tất cả bài hát')),
        for (final song in titleById.entries)
          DropdownMenuItem(
            value: song.key,
            child: Text(song.value, overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (v) => setState(() => _songId = v),
    );
  }
}

/// Một dòng (Card) đại diện cho một thẻ từ vựng trong danh sách.
/// Hỗ trợ: chạm để mở chi tiết, bấm loa nghe phát âm, vuốt sang trái để xóa.
class _WordTile extends ConsumerWidget {
  const _WordTile({required this.word});

  final SavedWord word;

  /// Hộp thoại xác nhận trước khi xóa từ để tránh thao tác nhầm.
  /// Trả về `true` nếu người dùng bấm "Xóa", ngược lại `false`.
  Future<bool> _confirmDelete(BuildContext context) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Xóa “${word.word}”?'),
          content: const Text('Từ sẽ bị xóa khỏi flashcard và lịch ôn tập.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Hủy')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Xóa')),
          ],
        ),
      ) ??
      false;

  /// Mở bottom sheet [_WordDetail] hiển thị đầy đủ thông tin và các câu hát của từ.
  void _openDetail(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _WordDetail(
        word: word,
        // Khi bấm "Xóa từ" bên trong sheet chi tiết: đóng sheet -> hỏi xác nhận -> xóa mềm.
        onDelete: () async {
          Navigator.pop(context);
          if (await _confirmDelete(context)) {
            await ref.read(vocabularyRepositoryProvider).delete(word.id);
          }
        },
      ),
    );
  }

  /// Vẽ thẻ từ bọc trong [Dismissible] để hỗ trợ cử chỉ vuốt sang trái xóa.
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Dismissible(
      // Key duy nhất theo id từ để Flutter quản lý hiệu ứng vuốt xóa chính xác.
      key: Key('word-${word.id}'),
      // Chỉ cho vuốt từ phải sang trái (`endToStart`).
      direction: DismissDirection.endToStart,
      // Nền đỏ kèm biểu tượng thùng rác lộ ra khi người dùng kéo thẻ sang trái.
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 24),
        color: theme.colorScheme.errorContainer,
        child: const Icon(Icons.delete),
      ),
      // Hỏi xác nhận trước khi hoàn tất cử chỉ vuốt; trả về false thì thẻ trượt về chỗ cũ.
      confirmDismiss: (_) => _confirmDelete(context),
      // Khi xác nhận xóa -> gọi `delete()` (xóa mềm) trong Repository.
      onDismissed: (_) => ref.read(vocabularyRepositoryProvider).delete(word.id),
      child: Card(
        margin: const EdgeInsets.symmetric(vertical: 4),
        child: ListTile(
          title: _title(theme.textTheme),
          subtitle: Text(_subtitle(), maxLines: 3, overflow: TextOverflow.ellipsis),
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

  /// Hàng tiêu đề của thẻ: từ tiếng Anh in đậm đặt cạnh phiên âm IPA (co gọn nếu dài).
  Widget _title(TextTheme text) => Row(children: [
        Flexible(
          child: Text(word.word,
              style: const TextStyle(fontWeight: FontWeight.w700),
              overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 8),
        if (word.ipa.isNotEmpty)
          Flexible(
            child: Text(word.ipa,
                style: text.bodySmall, overflow: TextOverflow.ellipsis),
          ),
      ]);

  /// Chuỗi phụ 2 dòng: dòng 1 là nghĩa tiếng Việt, dòng 2 là trạng thái lịch ôn SM-2
  /// và số câu hát đã lưu. Ví dụ: "êm đềm\nÔn lại: 27/12 · 2 câu hát".
  String _subtitle() {
    final schedule = word.sm2.isDue(DateTime.now())
        ? 'Cần ôn ngay'
        : 'Ôn lại: ${DateFormat('dd/MM').format(word.sm2.dueAt)}';
    return '${word.meaning}\n$schedule · ${word.contexts.length} câu hát';
  }
}

/// Bottom sheet chi tiết một flashcard: hiển thị nghĩa, ví dụ, thông số SM-2
/// (EF, khoảng cách ngày, số lần ôn), danh sách câu hát kèm nút phát lại đoạn nhạc và nút xóa.
class _WordDetail extends ConsumerWidget {
  const _WordDetail({required this.word, required this.onDelete});

  final SavedWord word;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final text = Theme.of(context).textTheme;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Phần 1: Từ gốc, phiên âm, từ loại, nghĩa và câu ví dụ.
            Text(word.word, style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
            Text('${word.ipa}  ${word.pos}', style: text.bodyMedium),
            const SizedBox(height: 8),
            Text(word.meaning, style: text.titleMedium),
            if (word.example.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(word.example, style: const TextStyle(fontStyle: FontStyle.italic)),
              Text(word.exampleVi, style: text.bodySmall),
            ],
            const Divider(height: 24),

            // Phần 2: Thông số lịch ôn SM-2 hiện tại để người học (và giảng viên) thấy rõ thuật toán hoạt động.
            Text('Lịch ôn SM-2: EF ${word.sm2.easeFactor.toStringAsFixed(2)} · '
                'khoảng cách ${word.sm2.intervalDays} ngày · đã ôn ${word.reviewCount} lần'),
            const SizedBox(height: 12),

            // Phần 3: Tất cả các câu hát chứa từ này, mỗi câu có nút nghe lại đúng đoạn nhạc.
            Text('Câu hát chứa từ', style: text.labelLarge),
            for (final c in word.contexts) _lyricTile(ref, c),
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

  /// Một dòng câu hát trong sheet chi tiết, kèm nút phát lại đoạn nhạc tương ứng.
  Widget _lyricTile(WidgetRef ref, WordContext c) => ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(c.line),
        subtitle: Text('${c.songTitle}${c.lineVi.isNotEmpty ? '\n${c.lineVi}' : ''}'),
        trailing: IconButton(
          tooltip: 'Phát đoạn nhạc chứa từ',
          icon: const Icon(Icons.play_circle_outline),
          onPressed: () => playWordContext(ref, c),
        ),
      );
}
