// =============================================================================
// MÔ HÌNH DỮ LIỆU THẺ FLASHCARD (Tầng Domain)
// - `WordContext`: 1 câu hát chứa từ + mốc `startMs..endMs` để nghe lại đoạn nhạc.
// - `SavedWord`:   1 thẻ flashcard hoàn chỉnh (nghĩa, các câu hát, lịch SM-2, xóa mềm).
// - `SavedWord.mergeJson`: quy tắc gộp xung đột khi đồng bộ cùng 1 thẻ trên nhiều máy.
// - Ai dùng file này: `VocabularyRepository` (lưu/đọc Hive), 3 màn UI (hiển thị),
//   và `SyncService` (đăng ký `SavedWord.mergeJson` trong `providers.dart`).
// =============================================================================
import 'dart:math' as math;

import 'sm2.dart';

/// Hàm phụ đọc số nguyên từ Map JSON; nếu thiếu trường thì trả về 0 để không lỗi null.
/// Dùng `as num?` thay vì `as int?` vì JSON từ Firestore/JS có thể trả số dạng `double` hoặc `int`.
int _readInt(Map<String, dynamic> json, String key) {
  final value = json[key] as num?;
  return value?.toInt() ?? 0;
}

/// Hàm phụ đọc chuỗi từ Map JSON; nếu thiếu trường thì trả về '' để không lỗi null.
String _readText(Map<String, dynamic> json, String key) {
  return json[key] as String? ?? '';
}

/// Lưu ngữ cảnh 1 câu hát nơi người học đã bấm lưu từ.
class WordContext {
  const WordContext({
    required this.songId,
    required this.songTitle,
    required this.lineIndex,
    required this.line,
    this.lineVi = '',
    required this.startMs,
    required this.endMs,
  });

  final String songId;
  final String songTitle; // Lưu sẵn tên bài để hiện nhanh, không phải truy vấn lại
  final int lineIndex; // Câu thứ mấy trong bài
  final String line; // Câu tiếng Anh
  final String lineVi; // Bản dịch tiếng Việt
  final int startMs; // Mốc bắt đầu câu hát (mili giây) -> dùng phát lại đoạn nhạc
  final int endMs; // Mốc kết thúc câu hát (mili giây)

  /// Ý nghĩa: khóa định danh duy nhất của câu hát (`songId#lineIndex`).
  /// Tác dụng: dùng trong `VocabularyRepository.save()` và `_joinContexts()` để tránh lưu lặp cùng 1 câu.
  String get key => '$songId#$lineIndex';

  /// Chuyển Map JSON (từ Hive/Firestore) thành đối tượng `WordContext`.
  factory WordContext.fromJson(Map<String, dynamic> json) {
    return WordContext(
      songId: json['songId'] as String,
      songTitle: _readText(json, 'songTitle'),
      lineIndex: (json['lineIndex'] as num).toInt(),
      line: _readText(json, 'line'),
      lineVi: _readText(json, 'lineVi'),
      startMs: _readInt(json, 'startMs'),
      endMs: _readInt(json, 'endMs'),
    );
  }

  /// Chuyển `WordContext` sang Map JSON để lưu vào Hive hoặc gửi lên Firestore.
  Map<String, dynamic> toJson() {
    return {
      'songId': songId,
      'songTitle': songTitle,
      'lineIndex': lineIndex,
      'line': line,
      'lineVi': lineVi,
      'startMs': startMs,
      'endMs': endMs,
    };
  }
}

/// Mô hình 1 thẻ flashcard (`users/{uid}/words/{id}`).
/// Các trường đều là `final` (bất biến): muốn cập nhật trường nào thì tạo bản sao bằng [copyWith].
class SavedWord {
  const SavedWord({
    required this.id,
    required this.word,
    required this.ipa,
    required this.pos,
    required this.meaning,
    this.example = '',
    this.exampleVi = '',
    this.contexts = const [],
    required this.sm2,
    this.reviewCount = 0,
    this.lapses = 0,
    required this.createdAt,
    required this.updatedAt,
    this.isDeleted = false,
  });

  final String id; // Chính là từ gốc (lemma) chuẩn hóa -> mỗi từ chỉ có 1 thẻ duy nhất
  final String word; // Từ hiển thị trên thẻ
  final String ipa; // Phiên âm
  final String pos; // Từ loại
  final String meaning; // Nghĩa tiếng Việt
  final String example; // Câu ví dụ
  final String exampleVi; // Bản dịch câu ví dụ
  final List<WordContext> contexts; // Danh sách các câu hát đã gặp từ này

  final Sm2State sm2; // Lịch ôn SM-2 hiện tại
  final int reviewCount; // Tổng số lần đã ôn (cũng dùng để ưu tiên khi gộp 2 máy)
  final int lapses; // Số lần bấm "Quên"

  final int createdAt; // Thời điểm tạo thẻ (mili giây)
  final int updatedAt; // Thời điểm sửa gần nhất (mili giây)

  /// Cờ xóa mềm (tombstone): không xóa hẳn khỏi Hive mà đặt `isDeleted = true`
  /// để trạng thái xóa được đồng bộ sang các máy khác (tránh bị máy kia kéo ngược lại).
  final bool isDeleted;

  /// Tác dụng: gom thành Set mã các bài hát chứa từ này, dùng cho bộ lọc theo bài ở `VocabularyScreen`.
  Set<String> get songIds => contexts.map((c) => c.songId).toSet();

  // ------------------------------------------------------------ Đọc / ghi JSON

  /// Đọc JSON từ Hive/Firestore thành `SavedWord` (gom 4 trường phẳng `ef/interval/repetitions/dueAt` về `Sm2State`).
  factory SavedWord.fromJson(Map<String, dynamic> json) {
    final contexts = <WordContext>[];
    for (final item in json['contexts'] as List? ?? []) {
      final contextJson = Map<String, dynamic>.from(item as Map);
      contexts.add(WordContext.fromJson(contextJson));
    }

    final ease = json['ef'] as num?;
    // JSON không lưu được kiểu `DateTime` nên phải đổi từ số nguyên mili giây (`dueAt`) sang `DateTime`.
    final sm2 = Sm2State(
      easeFactor: ease?.toDouble() ?? 2.5,
      intervalDays: _readInt(json, 'interval'),
      repetitions: _readInt(json, 'repetitions'),
      dueAt: DateTime.fromMillisecondsSinceEpoch(_readInt(json, 'dueAt')),
    );

    return SavedWord(
      id: json['id'] as String,
      word: json['word'] as String,
      ipa: _readText(json, 'ipa'),
      pos: _readText(json, 'pos'),
      meaning: _readText(json, 'meaning'),
      example: _readText(json, 'example'),
      exampleVi: _readText(json, 'exampleVi'),
      contexts: contexts,
      sm2: sm2,
      reviewCount: _readInt(json, 'reviewCount'),
      lapses: _readInt(json, 'lapses'),
      createdAt: _readInt(json, 'createdAt'),
      updatedAt: _readInt(json, 'updatedAt'),
      isDeleted: json['isDeleted'] as bool? ?? false,
    );
  }

  /// Chuyển `SavedWord` sang Map JSON phẳng (trải các trường của `sm2` ra cùng cấp) để lưu Hive/Firestore.
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'word': word,
      'ipa': ipa,
      'pos': pos,
      'meaning': meaning,
      'example': example,
      'exampleVi': exampleVi,
      'contexts': contexts.map((c) => c.toJson()).toList(),
      'ef': sm2.easeFactor,
      'interval': sm2.intervalDays,
      'repetitions': sm2.repetitions,
      'dueAt': sm2.dueAt.millisecondsSinceEpoch,
      'reviewCount': reviewCount,
      'lapses': lapses,
      'createdAt': createdAt,
      'updatedAt': updatedAt,
      'isDeleted': isDeleted,
    };
  }

  /// Ý nghĩa: tạo bản sao của thẻ, chỉ thay những trường được truyền vào (trường khác giữ nguyên).
  /// Tác dụng: dùng khi thêm câu hát (`save`), cập nhật lịch SM-2 (`review`), xóa mềm (`delete`) và gộp (`mergeJson`).
  SavedWord copyWith({
    String? meaning,
    List<WordContext>? contexts,
    Sm2State? sm2,
    int? reviewCount,
    int? lapses,
    int? createdAt,
    int? updatedAt,
    bool? isDeleted,
  }) {
    return SavedWord(
      id: id,
      word: word,
      ipa: ipa,
      pos: pos,
      meaning: meaning ?? this.meaning,
      example: example,
      exampleVi: exampleVi,
      contexts: contexts ?? this.contexts,
      sm2: sm2 ?? this.sm2,
      reviewCount: reviewCount ?? this.reviewCount,
      lapses: lapses ?? this.lapses,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }

  // ------------------------------------------- Gộp thẻ khi đồng bộ nhiều máy

  /// Ý nghĩa: gộp 2 phiên bản [current] và [incoming] của cùng 1 thẻ từ 2 thiết bị.
  /// Tác dụng: được `SyncService` gọi khi đẩy (Transaction) và kéo về, ngăn máy mới cài
  /// (0 lần ôn) ghi đè làm mất lịch SM-2 đã ôn nhiều lần trên cloud.
  /// Đảm bảo giao hoán `merge(A, B) == merge(B, A)` và lũy đẳng `merge(merge(A, B), B) == merge(A, B)`.
  static Map<String, dynamic> mergeJson(
    Map<String, dynamic> current,
    Map<String, dynamic> incoming,
  ) {
    final a = SavedWord.fromJson(current);
    final b = SavedWord.fromJson(incoming);

    // Trường hợp 1: 1 bên xóa mềm, 1 bên còn sống -> bản sửa sau cùng thắng nguyên thẻ.
    if (a.isDeleted != b.isDeleted) {
      return _pickNewer(a, b).toJson();
    }

    // Trường hợp 2: cùng sống (hoặc cùng xóa) -> giữ lịch của bản ôn nhiều hơn, hợp câu hát 2 bên.
    final winner = _pickMoreReviewed(a, b);
    // `identical(winner, a)`: kiểm tra `winner` có đúng là `a` không để lấy đối tượng còn lại làm `other`.
    final other = identical(winner, a) ? b : a;
    final merged = winner.copyWith(
      contexts: _joinContexts(winner.contexts, other.contexts),
      createdAt: math.min(a.createdAt, b.createdAt),
      updatedAt: math.max(a.updatedAt, b.updatedAt),
    );
    return merged.toJson();
  }

  /// Hàm phụ: chọn bản có `reviewCount` lớn hơn để giữ lịch SM-2; bằng nhau thì gọi `_pickNewer`.
  static SavedWord _pickMoreReviewed(SavedWord a, SavedWord b) {
    if (a.reviewCount > b.reviewCount) return a;
    if (b.reviewCount > a.reviewCount) return b;
    return _pickNewer(a, b);
  }

  /// Hàm phụ: chọn bản có `updatedAt` lớn hơn; nếu trùng mili giây vẫn có luật phân định cố định
  /// (ưu tiên `isDeleted`, rồi so `_contentText`) để mọi máy luôn chọn ra đúng 1 bản giống nhau.
  static SavedWord _pickNewer(SavedWord a, SavedWord b) {
    if (a.updatedAt > b.updatedAt) return a;
    if (b.updatedAt > a.updatedAt) return b;

    // Hai bản sửa cùng lúc: ưu tiên bản đã xóa.
    if (a.isDeleted && !b.isDeleted) return a;
    if (b.isDeleted && !a.isDeleted) return b;

    // Vẫn bằng nhau: so chuỗi nội dung theo bảng chữ cái để đảm bảo tính giao hoán.
    final order = _contentText(a).compareTo(_contentText(b));
    return order >= 0 ? a : b;
  }

  /// Hàm phụ: đổi thẻ sang chuỗi để so sánh khi trùng `updatedAt`.
  /// Lý do bỏ `contexts` và `createdAt`: 2 trường này bị thay đổi sau khi gộp, bỏ ra để gộp lại lần 2 vẫn ra cùng thứ tự.
  static String _contentText(SavedWord word) {
    final json = word.toJson();
    json.remove('contexts');
    json.remove('createdAt');
    return json.toString();
  }

  /// Hàm phụ: nối danh sách câu hát của 2 thiết bị, tự bỏ câu trùng theo `c.key` (`songId#lineIndex`).
  static List<WordContext> _joinContexts(
    List<WordContext> first,
    List<WordContext> second,
  ) {
    final joined = [...first];
    for (final context in second) {
      final exists = joined.any((c) => c.key == context.key);
      if (!exists) joined.add(context);
    }
    return joined;
  }
}
