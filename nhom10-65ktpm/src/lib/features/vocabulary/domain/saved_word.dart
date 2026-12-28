import 'sm2.dart';

// ============================================================================
// MÔ HÌNH DỮ LIỆU FLASHCARD (SavedWord) VÀ NGỮ CẢNH CÂU HÁT (WordContext)
// ============================================================================
// - WordContext: lưu câu hát mà người học đã gặp và bấm lưu từ đó, kèm mốc
//   thời gian (startMs..endMs) để phát lại đúng đoạn nhạc khi ôn.
// - SavedWord: đại diện cho 1 flashcard hoàn chỉnh = thông tin từ điển + danh
//   sách câu hát đã gặp + lịch ôn SM-2 + cờ xóa mềm phục vụ đồng bộ.
// - SavedWord.mergeJson: thuật toán gộp xung đột (conflict resolution) khi cùng
//   một thẻ bị sửa trên 2 thiết bị rồi đồng bộ về cùng một nơi.

/// Lưu ngữ cảnh một câu hát nơi người học đã chạm để lưu từ.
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

  final String songId; // Mã bài hát chứa câu này
  final String songTitle; // Tên bài hát (lưu sẵn để hiển thị nhanh không cần truy vấn lại)
  final int lineIndex; // Số thứ tự dòng lời trong bài
  final String line; // Câu lời tiếng Anh
  final String lineVi; // Bản dịch tiếng Việt của câu lời

  /// Mốc bắt đầu và kết thúc của câu hát (mili giây), dùng cho nút "Nghe đoạn nhạc".
  final int startMs;
  final int endMs;

  /// Khóa định danh duy nhất của ngữ cảnh: cùng bài hát + cùng dòng lời thì coi là trùng.
  /// Dùng để tránh lưu lặp cùng một câu hát hai lần vào một flashcard.
  String get key => '$songId#$lineIndex';

  /// Đọc [WordContext] từ JSON (khi lấy từ Hive hoặc Firestore).
  factory WordContext.fromJson(Map<String, dynamic> j) => WordContext(
        songId: j['songId'] as String,
        songTitle: j['songTitle'] as String? ?? '',
        lineIndex: (j['lineIndex'] as num).toInt(),
        line: j['line'] as String? ?? '',
        lineVi: j['lineVi'] as String? ?? '',
        startMs: (j['startMs'] as num?)?.toInt() ?? 0,
        endMs: (j['endMs'] as num?)?.toInt() ?? 0,
      );

  /// Chuyển [WordContext] sang Map JSON để lưu vào Hive hoặc đẩy lên Firestore.
  Map<String, dynamic> toJson() => {
        'songId': songId,
        'songTitle': songTitle,
        'lineIndex': lineIndex,
        'line': line,
        'lineVi': lineVi,
        'startMs': startMs,
        'endMs': endMs,
      };
}

/// Đại diện cho một thẻ flashcard của người học.
/// Thiết kế bất biến (immutable): muốn thay đổi bất kỳ trường nào thì tạo bản
/// sao mới bằng [copyWith], giúp tránh lỗi thay đổi dữ liệu ngoài ý muốn.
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

  /// Từ gốc đã chuẩn hóa (lemma). Lấy từ gốc làm id giúp đảm bảo mỗi từ
  /// chỉ tồn tại đúng 1 flashcard duy nhất (không tạo thẻ trùng khi lưu lại).
  final String id;

  final String word; // Từ hiển thị trên mặt trước flashcard
  final String ipa; // Phiên âm
  final String pos; // Từ loại
  final String meaning; // Nghĩa tiếng Việt trên mặt sau flashcard
  final String example; // Câu ví dụ tiếng Anh
  final String exampleVi; // Bản dịch câu ví dụ

  /// Danh sách các câu hát mà người học từng lưu từ này (1 từ có thể xuất hiện ở nhiều bài).
  final List<WordContext> contexts;

  /// Trạng thái lịch ôn SM-2 hiện tại của thẻ.
  final Sm2State sm2;

  final int reviewCount; // Tổng số lần đã ôn thẻ này (dùng cả khi gộp đồng bộ)
  final int lapses; // Số lần người học bấm "Quên"

  /// Mốc tạo và mốc cập nhật gần nhất theo đồng hồ máy (mili giây từ epoch).
  final int createdAt;
  final int updatedAt;

  /// Cờ xóa mềm (soft delete / tombstone): khi người học xóa thẻ, ta không xóa
  /// hẳn bản ghi mà đặt `isDeleted = true` để thay đổi xóa này được đồng bộ sang
  /// các máy khác (nếu xóa cứng thì khi pull máy kia lại đẩy thẻ cũ về).
  final bool isDeleted;

  /// Tập hợp mã các bài hát có chứa từ này (dùng cho bộ lọc theo bài hát ở VocabularyScreen).
  Set<String> get songIds => {for (final c in contexts) c.songId};

  // ------------------------------------------------- Chuyển đổi qua lại với JSON

  /// Tạo đối tượng [SavedWord] từ Map JSON (đọc từ Hive hoặc Firestore).
  factory SavedWord.fromJson(Map<String, dynamic> j) => SavedWord(
        id: j['id'] as String,
        word: j['word'] as String,
        ipa: j['ipa'] as String? ?? '',
        pos: j['pos'] as String? ?? '',
        meaning: j['meaning'] as String? ?? '',
        example: j['example'] as String? ?? '',
        exampleVi: j['exampleVi'] as String? ?? '',
        // Chuyển từng phần tử trong mảng JSON `contexts` về WordContext.
        contexts: [
          for (final c in j['contexts'] as List? ?? const [])
            WordContext.fromJson(Map<String, dynamic>.from(c as Map)),
        ],
        // Dựng lại đối tượng Sm2State từ các trường phẳng (ef, interval, repetitions, dueAt).
        sm2: Sm2State(
          easeFactor: (j['ef'] as num?)?.toDouble() ?? 2.5,
          intervalDays: (j['interval'] as num?)?.toInt() ?? 0,
          repetitions: (j['repetitions'] as num?)?.toInt() ?? 0,
          dueAt: DateTime.fromMillisecondsSinceEpoch(
            (j['dueAt'] as num?)?.toInt() ?? 0,
          ),
        ),
        reviewCount: (j['reviewCount'] as num?)?.toInt() ?? 0,
        lapses: (j['lapses'] as num?)?.toInt() ?? 0,
        createdAt: (j['createdAt'] as num?)?.toInt() ?? 0,
        updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
        isDeleted: j['isDeleted'] as bool? ?? false,
      );

  /// Chuyển [SavedWord] sang Map JSON phẳng để lưu xuống Hive và đồng bộ Firestore.
  Map<String, dynamic> toJson() => {
        'id': id,
        'word': word,
        'ipa': ipa,
        'pos': pos,
        'meaning': meaning,
        'example': example,
        'exampleVi': exampleVi,
        'contexts': [for (final c in contexts) c.toJson()],
        // Trải phẳng các trường của Sm2State ra cùng cấp JSON cho gọn schema.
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

  // --------------------------------------------- Gộp xung đột khi đồng bộ

  /// Gộp 2 phiên bản của cùng một flashcard ([current] và [incoming]) khi đồng bộ
  /// giữa nhiều thiết bị (được đăng ký vào `SyncService._mergers['words']`).
  ///
  /// Tính chất toán học quan trọng (để dễ giải thích khi vấn đáp):
  /// - Giao hoán (commutative): `merge(a, b)` và `merge(b, a)` chọn cùng lịch ôn.
  /// - Lũy đẳng (idempotent): gộp lại nhiều lần không làm thay đổi thêm kết quả.
  /// Nhờ vậy dù các máy đồng bộ theo thứ tự nào thì cuối cùng đều hội tụ về cùng 1 thẻ.
  static Map<String, dynamic> mergeJson(
    Map<String, dynamic> current,
    Map<String, dynamic> incoming,
  ) {
    // Parse cả 2 bản JSON sang SavedWord để so sánh an toàn theo kiểu dữ liệu.
    final a = SavedWord.fromJson(current);
    final b = SavedWord.fromJson(incoming);

    // Trường hợp 1: một bản đã xóa mềm, bản kia vẫn còn sống.
    // Không thể trộn lịch của thẻ sống với thẻ đã xóa -> bản sửa sau thắng trọn vẹn.
    if (a.isDeleted != b.isDeleted) {
      final later = _compareUpdated(a, b) >= 0 ? a : b;
      return later.toJson();
    }

    // Trường hợp 2: cả 2 cùng sống (hoặc cùng xóa).
    // Chọn bản có lịch sử ôn nhiều hơn (bằng nhau thì chọn bản sửa sau) làm `winner`
    // để giữ lịch SM-2 tiến xa hơn, đồng thời gom thêm các câu hát từ bản `other`.
    final aWins = _compareHistory(a, b) >= 0;
    final winner = aWins ? a : b;
    final other = aWins ? b : a;
    // Giữ mốc tạo sớm nhất (lần đầu lưu từ) và mốc cập nhật muộn nhất.
    final createdFirst = winner.createdAt < other.createdAt;
    final updatedLast = winner.updatedAt > other.updatedAt;
    return winner
        .copyWith(
          // Hợp nhất danh sách câu hát từ cả 2 máy để không mất ngữ cảnh nào.
          contexts: _joinContexts(winner.contexts, other.contexts),
          createdAt: createdFirst ? winner.createdAt : other.createdAt,
          updatedAt: updatedLast ? winner.updatedAt : other.updatedAt,
        )
        .toJson();
  }

  /// Nối 2 danh sách câu hát [first] và [second], tự động loại bỏ câu bị trùng `key`.
  static List<WordContext> _joinContexts(
    List<WordContext> first,
    List<WordContext> second,
  ) {
    // Đưa toàn bộ khóa (songId#lineIndex) của danh sách đầu vào Set để tra cứu O(1).
    final seen = {for (final c in first) c.key};
    return [
      ...first,
      for (final c in second)
        // `seen.add(c.key)` vừa thêm khóa mới vừa trả về `true` nếu chưa tồn tại,
        // trả về `false` nếu đã có -> tự động lọc trùng.
        if (seen.add(c.key)) c,
    ];
  }

  /// So sánh tiến độ ôn giữa [a] và [b].
  /// Quy tắc: trả về số dương (> 0) nếu [a] thắng, số âm (< 0) nếu [b] thắng.
  /// Ưu tiên bản có `reviewCount` lớn hơn (tránh máy ít ôn ghi đè máy đã ôn nhiều);
  /// nếu số lần ôn bằng nhau thì so tới thời gian sửa [updatedAt].
  static int _compareHistory(SavedWord a, SavedWord b) {
    final reviews = a.reviewCount.compareTo(b.reviewCount);
    return reviews != 0 ? reviews : _compareUpdated(a, b);
  }

  /// So sánh thời gian sửa [updatedAt] giữa [a] và [b].
  /// Nếu trùng cả mili giây thì vẫn phải có quy tắc phân định tất định (deterministic)
  /// để mọi thiết bị đều chọn giống hệt nhau:
  /// 1) Ưu tiên bản đã xóa mềm (`isDeleted == true`).
  /// 2) So sánh chuỗi nội dung JSON (đã bỏ `contexts` và `createdAt`).
  static int _compareUpdated(SavedWord a, SavedWord b) {
    final time = a.updatedAt.compareTo(b.updatedAt);
    if (time != 0) return time;
    // Cùng thời gian mà khác trạng thái xóa: bản xóa thắng để đồng nhất mọi máy.
    if (a.isDeleted != b.isDeleted) return a.isDeleted ? 1 : -1;

    // Loại bỏ `contexts` và `createdAt` trước khi so chuỗi vì 2 trường này sẽ
    // bị gộp/thay đổi sau khi merge -> đảm bảo gọi merge lại vẫn ra cùng thứ tự.
    String content(SavedWord w) =>
        (w.toJson()
              ..remove('contexts')
              ..remove('createdAt'))
            .toString();
    return content(a).compareTo(content(b));
  }

  /// Tạo bản sao của thẻ với một vài trường được thay đổi; trường nào không
  /// truyền sẽ giữ nguyên giá trị hiện tại (`?? this.xxx`).
  SavedWord copyWith({
    List<WordContext>? contexts,
    Sm2State? sm2,
    int? reviewCount,
    int? lapses,
    int? updatedAt,
    bool? isDeleted,
    String? meaning,
    int? createdAt,
  }) =>
      SavedWord(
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
