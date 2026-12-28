import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../songs/domain/song.dart';
import '../data/vocabulary_repository.dart';
import '../domain/dictionary.dart';
import '../domain/saved_word.dart';

// ============================================================================
// BẢNG TRA TỪ NHANH (Bottom Sheet) - WordLookupSheet
// ============================================================================
// - Khi nào mở: người học chạm vào một từ trong lời bài hát (ở PlayerScreen)
//   hoặc chạm vào một chip "Từ khóa" trong chi tiết bài hát.
// - Luồng hoạt động chính:
//   1) `showWordLookup()` mở bottom sheet chứa `WordLookupSheet`.
//   2) `build()` lấy từ điển offline (`dictionaryProvider`) và gọi `dict.lookup(word)`.
//   3) Nếu có trong từ điển -> hiện phiên âm, từ loại, nghĩa, ví dụ.
//      Nếu chưa có -> cho phép bấm "Dịch máy" (`_translateWord`) hoặc tự nhập nghĩa.
//   4) Bấm "Lưu vào flashcard" -> `_save()` gọi `VocabularyRepository.save()`.

/// Hàm tiện ích mở bảng tra từ dạng kéo lên từ đáy màn hình (ModalBottomSheet).
/// - [word]: từ người học vừa chạm.
/// - [song], [line]: bài hát và câu lời chứa từ đó (có thể null khi chạm từ khóa).
Future<void> showWordLookup(
  BuildContext context, {
  required String word,
  Song? song,
  LyricLine? line,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true, // Cho phép bảng mở rộng khi bàn phím hiện lên
      showDragHandle: true, // Hiện thanh ngang nhỏ trên đầu để người dùng kéo đóng
      builder: (_) => WordLookupSheet(word: word, song: song, line: line),
    );

/// Widget bảng tra từ. Dùng `ConsumerStatefulWidget` để vừa truy cập được
/// Riverpod providers (`ref`) vừa giữ được trạng thái cục bộ (đang lưu, đang dịch...).
class WordLookupSheet extends ConsumerStatefulWidget {
  const WordLookupSheet({super.key, required this.word, this.song, this.line});

  final String word; // Từ gốc hoặc dạng chia mà người học chạm
  final Song? song; // Bài hát hiện tại (null nếu tra không gắn với bài/câu)
  final LyricLine? line; // Câu lời chứa từ (null nếu tra từ danh sách từ khóa)

  @override
  ConsumerState<WordLookupSheet> createState() => _WordLookupSheetState();
}

class _WordLookupSheetState extends ConsumerState<WordLookupSheet> {
  bool _saving = false; // true khi đang ghi vào kho -> khóa nút Lưu tránh bấm đúp
  bool? _saved; // true sau khi vừa lưu thành công ngay trong phiên mở bảng này
  bool _translating = false; // true khi đang tải gói hoặc chạy dịch máy
  String? _machineMeaning; // Nghĩa tiếng Việt do dịch máy (ML Kit) trả về
  final _manualMeaning = TextEditingController(); // Bộ điều khiển ô tự nhập nghĩa

  /// Giải phóng bộ nhớ của TextEditingController khi bảng tra từ bị đóng.
  @override
  void dispose() {
    _manualMeaning.dispose();
    super.dispose();
  }

  // ------------------------------------------------------ Xử lý thao tác

  /// Gọi dịch vụ dịch máy (on-device ML Kit) khi từ không có trong từ điển offline.
  /// Lần đầu sử dụng sẽ tự kiểm tra và tải gói ngôn ngữ Anh-Việt (chỉ cần mạng 1 lần).
  Future<void> _translateWord(String text) async {
    setState(() => _translating = true);
    // Dùng `ref.read` (không dùng `watch`) vì đây là hàm xử lý sự kiện bấm nút.
    final translator = ref.read(translationServiceProvider);
    try {
      // Kiểm tra gói dịch đã có sẵn trên máy chưa; chưa có thì tải về.
      if (!await translator.isModelReady()) {
        showMessage('Đang tải gói dịch Anh–Việt (một lần, cần mạng)…');
        if (!await translator.downloadModel()) {
          throw Exception('không tải được gói dịch');
        }
      }
      // Thực hiện dịch từ sang tiếng Việt.
      final result = await translator.translate(text);
      // Kiểm tra `mounted` phòng trường hợp người dùng đã đóng sheet trong lúc chờ dịch.
      if (mounted) setState(() => _machineMeaning = result);
    } catch (e) {
      showMessage('Không dịch được: $e');
    } finally {
      // Luôn mở lại trạng thái nút dù dịch thành công hay thất bại.
      if (mounted) setState(() => _translating = false);
    }
  }

  /// Thu thập nghĩa + ngữ cảnh câu hát rồi lưu flashcard vào [VocabularyRepository].
  Future<void> _save(LookupResult result) async {
    final entry = result.entry;

    // Xác định nghĩa lưu vào thẻ theo thứ tự ưu tiên:
    // 1) Nghĩa chuẩn từ từ điển offline
    // 2) Nghĩa vừa dịch máy
    // 3) Nghĩa người học tự gõ vào ô nhập
    final meaning = entry?.vi ?? _machineMeaning ?? _manualMeaning.text.trim();
    if (meaning.isEmpty) {
      showMessage('Nhập hoặc dịch nghĩa trước khi lưu');
      return;
    }

    setState(() => _saving = true);
    try {
      // Gọi Repository lưu theo `result.lemma` (từ gốc) để không tạo thẻ trùng.
      final outcome = await ref.read(vocabularyRepositoryProvider).save(
            lemma: result.lemma,
            ipa: entry?.ipa ?? '',
            pos: entry?.pos ?? '',
            meaning: meaning,
            example: entry?.example ?? '',
            exampleVi: entry?.exampleVi ?? '',
            context: _currentContext(),
          );
      // Hiện SnackBar tương ứng với kết quả (tạo mới / thêm câu hát / đã có / khôi phục).
      showMessage(_outcomeMessage(outcome, result.lemma));
      if (mounted) setState(() => _saved = true);
    } catch (e) {
      showMessage('Lưu thất bại: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Tạo đối tượng [WordContext] từ bài hát và câu lời hiện tại.
  /// Trả về `null` nếu thiếu bài hát hoặc câu lời (ví dụ chạm "Từ khóa" ở đầu bài).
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
      // Lưu mốc thời gian dạng mili giây để sau này phát lại đúng đoạn nhạc chứa từ.
      startMs: line.start.inMilliseconds,
      endMs: line.end.inMilliseconds,
    );
  }

  /// Chuyển enum [SaveWordOutcome] thành câu thông báo dễ hiểu cho người học.
  String _outcomeMessage(SaveWordOutcome outcome, String lemma) =>
      switch (outcome) {
        SaveWordOutcome.created => 'Đã lưu “$lemma” vào flashcard',
        SaveWordOutcome.contextAdded => 'Đã thêm câu hát mới cho “$lemma”',
        SaveWordOutcome.alreadySaved => '“$lemma” đã có trong flashcard',
        SaveWordOutcome.restored => 'Đã khôi phục “$lemma” vào flashcard',
      };

  // ----------------------------------------------------------- Giao diện

  /// Vẽ khung bảng tra từ và theo dõi trạng thái nạp từ điển (`dictionaryProvider`).
  @override
  Widget build(BuildContext context) {
    // `ref.watch` để widget tự vẽ lại khi từ điển nạp xong từ asset JSON.
    final dictionary = ref.watch(dictionaryProvider);
    return SafeArea(
      child: Padding(
        // Cộng thêm `viewInsetsOf(context).bottom` (chiều cao bàn phím ảo)
        // để ô "Tự nhập nghĩa" không bị bàn phím che khuất.
        padding: EdgeInsets.fromLTRB(
            20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
        // AsyncValue.when xử lý đủ 3 trạng thái: đang tải, lỗi, đã có dữ liệu.
        child: dictionary.when(
          loading: () => const SizedBox(
              height: 160, child: Center(child: CircularProgressIndicator())),
          error: (e, _) => Text('Không mở được từ điển: $e'),
          // Khi từ điển sẵn sàng, tra từ `widget.word` rồi truyền kết quả sang `_content`.
          data: (dict) => _content(dict.lookup(widget.word)),
        ),
      ),
    );
  }

  /// Bố cục dọc nội dung chính bên trong bảng tra từ.
  Widget _content(LookupResult result) {
    final entry = result.entry;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min, // Chỉ chiếm đúng chiều cao nội dung
        children: [
          _header(result), // Tên từ gốc + nút loa nghe phát âm
          const SizedBox(height: 8),
          // Nếu tra thấy trong từ điển offline -> hiện nghĩa chuẩn; ngược lại -> dịch máy/nhập tay.
          if (entry != null)
            ..._dictionaryMeaning(entry)
          else
            ..._missingMeaning(result),
          // Nếu mở từ một câu hát cụ thể thì hiển thị trích dẫn câu hát đó bên dưới.
          if (widget.line != null) ..._lyricLine(widget.line!),
          const SizedBox(height: 16),
          _saveButton(result), // Nút lưu vào flashcard
        ],
      ),
    );
  }

  /// Phần đầu bảng: hiển thị từ gốc (`lemma`), dạng xuất hiện trong bài (nếu khác)
  /// và nút loa gọi TTS (`speechServiceProvider`) đọc mẫu phát âm.
  Widget _header(LookupResult result) {
    final text = Theme.of(context).textTheme;
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(result.lemma,
              key: const Key('lookup-lemma'),
              style: text.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
          // Ví dụ chạm "stars" -> lemma là "star", hiện thêm dòng "Dạng trong bài: stars".
          if (result.surface != result.lemma)
            Text('Dạng trong bài: “${result.surface}”', style: text.bodySmall),
        ]),
      ),
      IconButton.filledTonal(
        tooltip: 'Nghe phát âm',
        icon: const Icon(Icons.volume_up),
        onPressed: () => ref.read(speechServiceProvider).speak(result.lemma),
      ),
    ]);
  }

  /// Hiển thị thông tin lấy từ từ điển offline: phiên âm IPA, chip từ loại,
  /// nghĩa tiếng Việt và câu ví dụ (nếu có).
  List<Widget> _dictionaryMeaning(DictionaryEntry entry) {
    final text = Theme.of(context).textTheme;
    return [
      Wrap(spacing: 8, children: [
        if (entry.ipa.isNotEmpty) Text(entry.ipa, style: text.titleMedium),
        if (entry.pos.isNotEmpty)
          Chip(label: Text(entry.pos), visualDensity: VisualDensity.compact),
      ]),
      const SizedBox(height: 8),
      Text(entry.vi, key: const Key('lookup-meaning'), style: text.titleMedium),
      if (entry.example.isNotEmpty) ...[
        const SizedBox(height: 12),
        Text('Ví dụ', style: text.labelLarge),
        Text(entry.example, style: const TextStyle(fontStyle: FontStyle.italic)),
        if (entry.exampleVi.isNotEmpty)
          Text(entry.exampleVi, style: text.bodySmall),
      ],
    ];
  }

  /// Khối giao diện dự phòng khi từ không có trong từ điển offline:
  /// hiện kết quả dịch máy (nếu vừa dịch xong) hoặc cặp ô tự nhập + nút "Dịch máy".
  List<Widget> _missingMeaning(LookupResult result) {
    final text = Theme.of(context).textTheme;
    return [
      Text('Từ này chưa có trong từ điển offline.', style: text.bodyMedium),
      const SizedBox(height: 8),
      if (_machineMeaning != null)
        Text('Dịch máy: $_machineMeaning', style: text.titleMedium)
      else
        Row(children: [
          Expanded(
            child: TextField(
              controller: _manualMeaning,
              decoration: const InputDecoration(labelText: 'Tự nhập nghĩa'),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            // Khóa nút khi đang dịch; dịch theo `result.surface` (dạng nguyên văn trong bài).
            onPressed:
                _translating ? null : () => _translateWord(result.surface),
            child: Text(_translating ? 'Đang dịch…' : 'Dịch máy'),
          ),
        ]),
    ];
  }

  /// Hiển thị câu lời tiếng Anh và bản dịch tiếng Việt nơi người học chạm vào từ.
  List<Widget> _lyricLine(LyricLine line) {
    final text = Theme.of(context).textTheme;
    return [
      const Divider(height: 24),
      Text('Trong câu hát', style: text.labelLarge),
      Text(line.en),
      if (line.vi.isNotEmpty) Text(line.vi, style: text.bodySmall),
    ];
  }

  /// Nút hành động chính ở đáy bảng: đổi nhãn và trạng thái khóa tùy việc từ
  /// đã lưu trong kho hay chưa.
  Widget _saveButton(LookupResult result) {
    // Theo dõi danh sách từ đã lưu để biết từ này có sẵn trong flashcard chưa.
    final savedWords = ref.watch(savedWordsProvider).value;
    // Ưu tiên biến `_saved` (vừa lưu ngay trong sheet), nếu null mới dò trong kho.
    final alreadySaved =
        _saved ?? (savedWords?.any((w) => w.id == result.lemma) ?? false);

    // Nếu từ đã lưu rồi mà không có câu hát mới (`widget.line == null`) thì
    // không còn gì để bổ sung -> khóa nút Lưu.
    final nothingToAdd = alreadySaved && widget.line == null;
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        key: const Key('lookup-save'),
        onPressed: _saving || nothingToAdd ? null : () => _save(result),
        icon: Icon(
            alreadySaved ? Icons.bookmark_added : Icons.bookmark_add_outlined),
        label: Text(alreadySaved
            ? 'Đã lưu · thêm ngữ cảnh câu này'
            : 'Lưu vào flashcard'),
      ),
    );
  }
}
