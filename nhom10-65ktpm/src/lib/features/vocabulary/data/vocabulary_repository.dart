// =============================================================================
// KHO TỪ VỰNG - VocabularyRepository (Tầng Data - nơi duy nhất đọc/ghi flashcard)
// - Ai gọi file này: 3 màn UI (`WordLookupSheet`, `VocabularyScreen`, `ReviewScreen`)
//   và `AccountSync` (khi gọi `pull()`). Các màn hình KHÔNG tự đụng Hive/Firestore.
// - Luồng ghi chuẩn (Offline-First):
//   1. Ghi vào máy (Hive box `words_{uid}`) -> mất mạng vẫn chạy, UI tự cập nhật qua `watch()`.
//   2. Nếu không phải khách (`!_isGuest`) -> xếp hàng `SyncService.enqueue()` chờ gửi cloud.
//   3. Phát sự kiện học tập qua `AppEventBus` -> mô-đun Tiến độ (M4) nghe và cộng XP chống trùng.
// =============================================================================
import '../../../core/events/app_event_bus.dart';
import '../../../core/storage/local_store.dart';
import '../../../core/sync/sync_service.dart';
import '../../../core/text/text_utils.dart';
import '../domain/saved_word.dart';
import '../domain/sm2.dart';

/// 4 kết quả khi gọi `save()`, trả về cho `WordLookupSheet` để hiện đúng thông báo SnackBar.
enum SaveWordOutcome {
  created, // Chưa từng có -> vừa tạo thẻ mới
  contextAdded, // Thẻ đã có -> chỉ nối thêm câu hát mới (giữ nguyên lịch SM-2)
  alreadySaved, // Đã có cả thẻ lẫn đúng câu hát -> không ghi lại, không cộng XP
  restored, // Thẻ từng xóa mềm -> khôi phục lại với lịch ôn mới
}

/// Quản lý toàn bộ thẻ flashcard của 1 tài khoản (`uid`).
class VocabularyRepository {
  /// Tham số tùy chọn `clock`: khi chạy app mặc định là `DateTime.now`;
  /// khi viết unit test truyền đồng hồ giả để tua ngày kiểm tra lịch SM-2.
  VocabularyRepository({
    required this._store,
    required this._sync,
    required this._bus,
    required this.uid,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final LocalStore _store; // Lưu cục bộ trên máy (Hive)
  final SyncService _sync; // Hàng đợi đồng bộ lên cloud (Firestore)
  final AppEventBus _bus; // Kênh phát sự kiện sang M4 để cộng XP/streak
  final DateTime Function() _now; // Hàm lấy thời gian hiện tại
  final String uid; // Mã tài khoản đang đăng nhập

  /// Tên box Hive riêng cho từng user -> đổi tài khoản A sang B không bị lộ dữ liệu.
  String get _box => 'words_$uid';

  /// Tài khoản khách (`guest...`) chỉ học offline trên máy, không xếp hàng đồng bộ cloud.
  bool get _isGuest => uid.startsWith('guest');

  // ---------------------------------------------------------------------- ĐỌC

  /// Ý nghĩa: stream phát tín hiệu mỗi khi box `words_{uid}` có ghi/sửa/xóa.
  /// Tác dụng: `savedWordsProvider` và `dueWordsProvider` lắng nghe để UI tự vẽ lại.
  Stream<void> watch() => _store.watch(_box);

  /// Ý nghĩa: lấy toàn bộ thẻ còn sống (bỏ `isDeleted == true`), sắp mới tạo nhất lên đầu.
  /// Tác dụng: cấp dữ liệu cho danh sách ở `VocabularyScreen`.
  Future<List<SavedWord>> words() async {
    final result = <SavedWord>[];
    for (final json in await _store.values(_box)) {
      final word = SavedWord.fromJson(json);
      if (!word.isDeleted) result.add(word);
    }
    // So sánh `b` trước `a` để sắp giảm dần (thẻ tạo mới nhất lên đầu).
    result.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return result;
  }

  /// Ý nghĩa: lọc các thẻ đã đến hạn ôn (`dueAt <= now`), sắp thẻ quá hạn lâu nhất lên trước.
  /// Tác dụng: dùng để đếm badge "Ôn X từ" và nạp hàng đợi `_queue` cho `ReviewScreen`.
  Future<List<SavedWord>> due() async {
    final now = _now();
    final allWords = await words();
    final result = allWords.where((word) => word.sm2.isDue(now)).toList();
    // So sánh `a` trước `b` để sắp tăng dần (thẻ đến hạn sớm nhất lên trước).
    result.sort((a, b) => a.sm2.dueAt.compareTo(b.sm2.dueAt));
    return result;
  }

  /// Ý nghĩa: tìm 1 thẻ theo từ gốc (đã chuẩn hóa).
  /// Tác dụng: trả về CẢ thẻ đã xóa mềm để hàm `save()` phân biệt tạo mới hay khôi phục (`restored`).
  Future<SavedWord?> byId(String id) async {
    final json = await _store.get(_box, normalizeWord(id));
    if (json == null) return null;
    return SavedWord.fromJson(json);
  }

  /// Tác dụng: kiểm tra nhanh từ gốc [lemma] hiện có đang nằm trong bộ thẻ sống hay không.
  Future<bool> isSaved(String lemma) async {
    final word = await byId(lemma);
    return word != null && !word.isDeleted;
  }

  // ---------------------------------------------------------------------- GHI

  /// Ý nghĩa: lưu từ [lemma] kèm ngữ cảnh câu hát [context] vào kho flashcard.
  /// Tác dụng: đảm bảo mỗi từ gốc chỉ có 1 thẻ (chống trùng), ghi Hive + queue đồng bộ + phát sự kiện XP.
  Future<SaveWordOutcome> save({
    required String lemma,
    required String ipa,
    required String pos,
    required String meaning,
    String example = '',
    String exampleVi = '',
    WordContext? context,
  }) async {
    final id = normalizeWord(lemma);
    final now = _now();
    final nowMs = now.millisecondsSinceEpoch;
    final oldCard = await byId(id);

    // Trường hợp 1: thẻ đang sống -> KHÔNG tạo thẻ mới, chỉ kiểm tra có thêm câu hát mới không.
    if (oldCard != null && !oldCard.isDeleted) {
      if (context == null) return SaveWordOutcome.alreadySaved;

      // `any(...)`: trả true ngay nếu đã có ít nhất 1 câu trùng `songId#lineIndex`.
      final hasThisLine = oldCard.contexts.any((c) => c.key == context.key);
      if (hasThisLine) return SaveWordOutcome.alreadySaved;

      // Toán tử `...` (spread): sao chép toàn bộ câu cũ sang list mới rồi nối thêm `context`.
      final updatedCard = oldCard.copyWith(
        contexts: [...oldCard.contexts, context],
        updatedAt: nowMs,
      );
      await _write(updatedCard);
      _emitWordSaved(id, context);
      return SaveWordOutcome.contextAdded;
    }

    // Trường hợp 2: chưa từng có thẻ hoặc thẻ từng xóa mềm -> tạo thẻ mới với hạn ôn là ngay bây giờ.
    final newCard = SavedWord(
      id: id,
      word: id,
      ipa: ipa,
      pos: pos,
      meaning: meaning,
      example: example,
      exampleVi: exampleVi,
      contexts: context == null ? [] : [context],
      sm2: Sm2State(dueAt: now), // Hạn ôn là bây giờ -> ôn được ngay
      createdAt: nowMs,
      updatedAt: nowMs,
    );
    await _write(newCard);
    _emitWordSaved(id, context);

    if (oldCard == null) return SaveWordOutcome.created;
    return SaveWordOutcome.restored;
  }

  /// Ý nghĩa: chấm 1 lượt ôn tập cho thẻ [id] theo nút [grade] (Quên/Khó/Nhớ/Dễ).
  /// Tác dụng: gọi `Sm2.review` tính lịch mới, tăng `reviewCount` (và `lapses` nếu quên),
  /// lưu xuống máy/cloud, rồi phát sự kiện XP chống trùng theo từng ngày.
  Future<SavedWord> review(String id, ReviewGrade grade) async {
    final card = await byId(id);
    if (card == null) throw StateError('Word $id not found');

    final now = _now();
    final reviewed = card.copyWith(
      sm2: Sm2.review(card.sm2, grade.quality, now),
      reviewCount: card.reviewCount + 1,
      lapses: grade.isCorrect ? card.lapses : card.lapses + 1,
      updatedAt: now.millisecondsSinceEpoch,
    );
    await _write(reviewed);

    // Mã sự kiện gắn ngày `dayKey(now)`: mỗi từ mỗi ngày chỉ nhận +5 XP lượt nhớ (`ok`) 1 lần;
    // lượt quên (`miss`) tách riêng để ghi nhận hoạt động/streak mà không cộng XP.
    final result = grade.isCorrect ? 'ok' : 'miss';
    _bus.emit(
      LearningEvent(
        id: 'review:$id:${dayKey(now)}:$result',
        type: LearningEventType.flashcardReviewed,
        uid: uid,
        data: {'lemma': id, 'quality': grade.quality},
        at: now,
      ),
    );
    return reviewed;
  }

  /// Ý nghĩa: xóa mềm thẻ [id] bằng cách đặt `isDeleted = true` rồi ghi qua `_write`.
  /// Tác dụng: trạng thái xóa được xếp hàng đồng bộ lên Firestore để ẩn thẻ trên cả máy khác.
  Future<void> delete(String id) async {
    final card = await byId(id);
    if (card == null) return;

    final deletedCard = card.copyWith(
      isDeleted: true,
      updatedAt: _now().millisecondsSinceEpoch,
    );
    await _write(deletedCard);
  }

  /// Ý nghĩa: kéo dữ liệu từ vựng mới trên Firestore (`users/{uid}/words`) về gộp vào box Hive.
  /// Tác dụng: được `AccountSync` gọi khi đăng nhập, mở lại app, có mạng lại hoặc bấm "Đồng bộ ngay".
  Future<void> pull() => _sync.pull('users/$uid/words', _box);

  // ----------------------------------------------------------------- HÀM PHỤ

  /// Cổng ghi dùng chung của `save`, `review`, `delete`:
  /// luôn ghi vào Hive trước (offline-first), rồi xếp vào hàng đợi đồng bộ nếu không phải khách.
  Future<void> _write(SavedWord word) async {
    await _store.put(_box, word.id, word.toJson());
    if (!_isGuest) {
      await _sync.enqueue('users/$uid/words/${word.id}', word.toJson());
    }
  }

  /// Phát sự kiện "vừa lưu từ" sang mô-đun M4 (`ProgressService`).
  /// Tác dụng: mã sự kiện cố định `word:$id` -> mỗi từ gốc chỉ nhận +10 XP đúng 1 lần duy nhất.
  void _emitWordSaved(String id, WordContext? context) {
    _bus.emit(
      LearningEvent(
        id: 'word:$id',
        type: LearningEventType.wordSaved,
        uid: uid,
        data: {'lemma': id, 'songId': context?.songId},
      ),
    );
  }
}
