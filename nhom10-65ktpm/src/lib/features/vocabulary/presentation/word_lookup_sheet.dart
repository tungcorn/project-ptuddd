// =============================================================================
// BẢNG TRA TỪ & LƯU FLASHCARD - WordLookupSheet (Tầng Presentation)
// - Ai gọi file này: `player_screen.dart` (M1) gọi `showWordLookup(...)` khi người học
//   chạm vào 1 từ trong câu hát hoặc chạm chip "Từ khóa".
// - Luồng xử lý:
//   1. Mở bottom sheet -> `build()` đọc từ điển offline (`dictionaryProvider`) và gọi `lookup()`.
//   2. Có nghĩa -> hiện IPA, từ loại, nghĩa, ví dụ; thiếu -> cho bấm "Dịch máy" (ML Kit) hoặc tự nhập.
//   3. Bấm "Lưu vào flashcard" -> `_save()` gọi `VocabularyRepository.save()` + hiện SnackBar kết quả.
// =============================================================================
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../songs/domain/song.dart';
import '../data/vocabulary_repository.dart';
import '../domain/dictionary.dart';
import '../domain/saved_word.dart';

/// Ý nghĩa: hàm cổng mở bảng tra từ trượt từ đáy màn hình (ModalBottomSheet).
/// Tác dụng: là điểm nối để `PlayerScreen` gọi sang module Từ vựng mà không cần dựng UI.
/// `[song]` và `[line]` có thể bằng `null` nếu người học chạm từ mục không gắn câu cụ thể.
Future<void> showWordLookup(
  BuildContext context, {
  required String word,
  Song? song,
  LyricLine? line,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true, // Cho phép bảng nâng cao khi bàn phím hiện lên
    showDragHandle: true, // Thanh gạch ngang trên đỉnh để kéo đóng
    builder: (_) => WordLookupSheet(word: word, song: song, line: line),
  );
}

/// Dùng `ConsumerStatefulWidget` vì vừa cần Riverpod (`ref`) vừa giữ state nội bộ (đang lưu/đang dịch).
class WordLookupSheet extends ConsumerStatefulWidget {
  const WordLookupSheet({super.key, required this.word, this.song, this.line});

  final String word; // Từ người học vừa chạm
  final Song? song; // Bài hát đang nghe (có thể null)
  final LyricLine? line; // Câu hát chứa từ (có thể null)

  @override
  ConsumerState<WordLookupSheet> createState() => _WordLookupSheetState();
}

class _WordLookupSheetState extends ConsumerState<WordLookupSheet> {
  bool _saving = false; // Đang ghi vào Hive -> khóa nút Lưu tránh bấm đúp
  bool _saved = false; // Đã lưu thành công ngay trong lần mở bảng này
  bool _translating = false; // Đang tải model/dịch máy -> khóa nút "Dịch máy"
  String? _machineMeaning; // Nghĩa tiếng Việt do ML Kit dịch về
  final _manualMeaning = TextEditingController(); // Bộ điều khiển ô "Tự nhập nghĩa"

  /// Tác dụng: giải phóng `TextEditingController` khi đóng bảng để tránh rò rỉ bộ nhớ.
  @override
  void dispose() {
    _manualMeaning.dispose();
    super.dispose();
  }

  // ------------------------------------------------------------ Xử lý bấm nút

  /// Ý nghĩa: dịch dự phòng bằng Google ML Kit khi từ chưa có trong từ điển offline.
  /// Tác dụng: kiểm tra máy đã có gói Anh-Việt chưa (chưa có thì tải 1 lần cần mạng),
  /// sau đó dịch offline và cập nhật `_machineMeaning` (có kiểm tra `mounted` tránh crash khi đóng bảng).
  Future<void> _translateWord(String text) async {
    setState(() => _translating = true);
    // Dùng `ref.read` (không dùng `ref.watch`) trong hàm bấm nút vì chỉ cần lấy dịch vụ 1 lần.
    final translator = ref.read(translationServiceProvider);
    try {
      final isReady = await translator.isModelReady();
      if (!isReady) {
        showMessage('Đang tải gói dịch Anh–Việt (một lần, cần mạng)…');
        final downloaded = await translator.downloadModel();
        if (!downloaded) throw Exception('không tải được gói dịch');
      }
      final result = await translator.translate(text);
      // mounted = bảng vẫn đang mở (người dùng có thể đã vuốt đóng trong lúc chờ dịch).
      if (mounted) setState(() => _machineMeaning = result);
    } catch (e) {
      showMessage('Không dịch được: $e');
    } finally {
      // Khối `finally` luôn chạy dù thành công hay lỗi -> đảm bảo nút "Dịch máy" không bị khóa kẹt.
      if (mounted) setState(() => _translating = false);
    }
  }

  /// Ý nghĩa: xử lý khi bấm nút "Lưu vào flashcard".
  /// Tác dụng: chọn nghĩa theo ưu tiên (từ điển -> dịch máy -> tự nhập), gọi
  /// `VocabularyRepository.save()` theo từ gốc `result.lemma` và hiện SnackBar theo kết quả.
  Future<void> _save(LookupResult result) async {
    final entry = result.entry;

    // Thứ tự ưu tiên lấy nghĩa: từ điển offline -> dịch máy ML Kit -> người học tự gõ.
    final meaning = entry?.vi ?? _machineMeaning ?? _manualMeaning.text.trim();
    if (meaning.isEmpty) {
      showMessage('Nhập hoặc dịch nghĩa trước khi lưu');
      return;
    }

    setState(() => _saving = true);
    try {
      final repository = ref.read(vocabularyRepositoryProvider);
      final outcome = await repository.save(
        lemma: result.lemma,
        ipa: entry?.ipa ?? '',
        pos: entry?.pos ?? '',
        meaning: meaning,
        example: entry?.example ?? '',
        exampleVi: entry?.exampleVi ?? '',
        context: _currentContext(),
      );
      showMessage(_outcomeMessage(outcome, result.lemma));
      if (mounted) setState(() => _saved = true);
    } catch (e) {
      showMessage('Lưu thất bại: $e');
    } finally {
      // Đặt trong `finally` để dù lưu xong hay báo lỗi thì nút Lưu vẫn mở khóa lại.
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Ý nghĩa: đóng gói bài hát và câu hát hiện tại thành đối tượng `WordContext`.
  /// Tác dụng: lưu kèm `startMs..endMs` để sau này nghe lại đúng đoạn nhạc; trả `null` nếu thiếu bài/câu.
  WordContext? _currentContext() {
    final song = widget.song;
    final line = widget.line;
    if (song == null || line == null) return null;

    return WordContext(
      songId: song.id,
      songTitle: song.title,
      lineIndex: line.index,
      line: line.en,
      lineVi: line.vi,
      startMs: line.start.inMilliseconds,
      endMs: line.end.inMilliseconds,
    );
  }

  /// Ý nghĩa: đổi enum `SaveWordOutcome` (4 trường hợp) thành câu thông báo tiếng Việt hiển thị lên SnackBar.
  String _outcomeMessage(SaveWordOutcome outcome, String lemma) {
    switch (outcome) {
      case SaveWordOutcome.created:
        return 'Đã lưu “$lemma” vào flashcard';
      case SaveWordOutcome.contextAdded:
        return 'Đã thêm câu hát mới cho “$lemma”';
      case SaveWordOutcome.alreadySaved:
        return '“$lemma” đã có trong flashcard';
      case SaveWordOutcome.restored:
        return 'Đã khôi phục “$lemma” vào flashcard';
    }
  }

  // ---------------------------------------------------------------- Giao diện

  /// Ý nghĩa: dựng khung bảng tra từ, lắng nghe `dictionaryProvider` (đang tải / lỗi / sẵn sàng).
  /// Tác dụng: cộng thêm chiều cao bàn phím (`keyboardHeight`) vào padding đáy để không che ô tự nhập nghĩa.
  @override
  Widget build(BuildContext context) {
    final dictionary = ref.watch(dictionaryProvider);
    final keyboardHeight = MediaQuery.viewInsetsOf(context).bottom;

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + keyboardHeight),
        child: dictionary.when(
          loading: () => const SizedBox(
            height: 160,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, _) => Text('Không mở được từ điển: $e'),
          data: (dict) => _content(dict.lookup(widget.word)),
        ),
      ),
    );
  }

  /// Ý nghĩa: bố cục dọc toàn bộ nội dung bảng (tiêu đề -> nghĩa/dịch -> câu hát -> nút Lưu).
  Widget _content(LookupResult result) {
    final entry = result.entry;
    final line = widget.line;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _header(result),
          const SizedBox(height: 8),
          if (entry != null)
            _dictionaryMeaning(entry)
          else
            _missingMeaning(result),
          if (line != null) _lyricLine(line),
          const SizedBox(height: 16),
          _saveButton(result),
        ],
      ),
    );
  }

  /// Ý nghĩa: phần đầu bảng gồm từ gốc (`lemma`), dạng trong bài (nếu khác) và nút loa đọc phát âm TTS.
  Widget _header(LookupResult result) {
    final text = Theme.of(context).textTheme;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                result.lemma,
                key: const Key('lookup-lemma'),
                style: text.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              if (result.surface != result.lemma)
                Text(
                  'Dạng trong bài: “${result.surface}”',
                  style: text.bodySmall,
                ),
            ],
          ),
        ),
        IconButton.filledTonal(
          tooltip: 'Nghe phát âm',
          icon: const Icon(Icons.volume_up),
          onPressed: () => ref.read(speechServiceProvider).speak(result.lemma),
        ),
      ],
    );
  }

  /// Ý nghĩa: khối hiển thị khi tra thấy trong từ điển offline (phiên âm IPA, từ loại, nghĩa, ví dụ).
  Widget _dictionaryMeaning(DictionaryEntry entry) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            if (entry.ipa.isNotEmpty) Text(entry.ipa, style: text.titleMedium),
            if (entry.pos.isNotEmpty)
              Chip(
                label: Text(entry.pos),
                visualDensity: VisualDensity.compact,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          entry.vi,
          key: const Key('lookup-meaning'),
          style: text.titleMedium,
        ),
        // `...[ ]`: toán tử spread trải nhiều widget con vào chung danh sách `children` của Column.
        if (entry.example.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text('Ví dụ', style: text.labelLarge),
          Text(
            entry.example,
            style: const TextStyle(fontStyle: FontStyle.italic),
          ),
          if (entry.exampleVi.isNotEmpty)
            Text(entry.exampleVi, style: text.bodySmall),
        ],
      ],
    );
  }

  /// Ý nghĩa: khối dự phòng khi từ không có trong từ điển offline.
  /// Tác dụng: hiện kết quả dịch máy (nếu vừa dịch) hoặc cho người học tự nhập / bấm "Dịch máy".
  Widget _missingMeaning(LookupResult result) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Từ này chưa có trong từ điển offline.', style: text.bodyMedium),
        const SizedBox(height: 8),
        if (_machineMeaning != null)
          Text('Dịch máy: $_machineMeaning', style: text.titleMedium)
        else
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _manualMeaning,
                  decoration: const InputDecoration(labelText: 'Tự nhập nghĩa'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                // Truyền `result.surface` (nguyên văn trong bài) để dịch máy sát ngữ cảnh hơn.
                onPressed: _translating
                    ? null
                    : () => _translateWord(result.surface),
                child: Text(_translating ? 'Đang dịch…' : 'Dịch máy'),
              ),
            ],
          ),
      ],
    );
  }

  /// Ý nghĩa: khối trích dẫn câu hát tiếng Anh + bản dịch tiếng Việt chứa từ đang tra.
  Widget _lyricLine(LyricLine line) {
    final text = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(height: 24),
        Text('Trong câu hát', style: text.labelLarge),
        Text(line.en),
        if (line.vi.isNotEmpty) Text(line.vi, style: text.bodySmall),
      ],
    );
  }

  /// Ý nghĩa: nút lưu ở đáy bảng; tự kiểm tra từ đã có trong kho chưa (`savedWordsProvider`).
  /// Tác dụng: đổi nhãn sang "Đã lưu · thêm ngữ cảnh câu này" nếu đã có từ, và khóa nút
  /// nếu từ đã có mà không có câu hát mới (`nothingToAdd`).
  Widget _saveButton(LookupResult result) {
    final savedWords = ref.watch(savedWordsProvider).value ?? [];
    final isInDeck = savedWords.any((word) => word.id == result.lemma);
    final alreadySaved = _saved || isInDeck;

    final nothingToAdd = alreadySaved && widget.line == null;
    final isLocked = _saving || nothingToAdd;

    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        key: const Key('lookup-save'),
        // Trong Flutter, gán `onPressed: null` sẽ tự động khóa và làm mờ nút bấm.
        onPressed: isLocked ? null : () => _save(result),
        icon: Icon(
          alreadySaved ? Icons.bookmark_added : Icons.bookmark_add_outlined,
        ),
        label: Text(
          alreadySaved ? 'Đã lưu · thêm ngữ cảnh câu này' : 'Lưu vào flashcard',
        ),
      ),
    );
  }
}
