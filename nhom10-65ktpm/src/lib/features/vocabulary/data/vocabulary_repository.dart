import '../../../core/events/app_event_bus.dart';
import '../../../core/storage/local_store.dart';
import '../../../core/sync/sync_service.dart';
import '../../../core/text/text_utils.dart';
import '../domain/saved_word.dart';
import '../domain/sm2.dart';

// ============================================================================
// KHO TỪ VỰNG (VocabularyRepository) - TRUNG TÂM XỬ LÝ NGHIỆP VỤ TỪ VỰNG
// ============================================================================
// Vai trò: tầng Data/Repository che giấu chi tiết lưu trữ offline & đồng bộ.
// Các màn hình (WordLookupSheet, VocabularyScreen, ReviewScreen) chỉ gọi hàm ở
// đây chứ không tự động chạm vào Hive hay Firestore.
//
// Luồng ghi chuẩn (Offline-First):
//   save()   lưu từ mới / thêm câu hát  ┐
//   review() chấm điểm ôn SM-2          ├─> _write() -> ghi Hive -> xếp hàng SyncService -> Firestore
//   delete() đánh dấu xóa mềm           ┘
//
// Giao tiếp với mô-đun M4 (Tiến độ / XP):
//   save() và review() KHÔNG tự cộng XP mà phát sự kiện qua AppEventBus để
//   ProgressService (M4) xử lý thưởng và chống cộng trùng theo mã sự kiện.

/// Kết quả trả về của hàm [VocabularyRepository.save] để giao diện hiển thị
/// câu thông báo (SnackBar) chính xác với từng tình huống.
enum SaveWordOutcome {
  /// Từ chưa từng lưu -> vừa tạo thẻ flashcard mới.
  created,

  /// Thẻ đã tồn tại, vừa bổ sung thêm 1 câu hát mới (không tạo thẻ trùng).
  contextAdded,

  /// Đã có cả thẻ lẫn đúng câu hát này rồi -> bỏ qua, không ghi lại.
  alreadySaved,

  /// Thẻ trước đây từng bị xóa mềm, nay người học lưu lại -> khôi phục với lịch ôn mới.
  restored,
}

/// Quản lý toàn bộ flashcard của một người dùng cụ thể ([uid]).
/// - Lưu cục bộ (Hive): box mang tên `words_{uid}`.
/// - Lưu cloud (Firestore): collection `users/{uid}/words/{id}`.
class VocabularyRepository {
  /// [clock] cho phép unit test truyền vào đồng hồ giả để kiểm tra lịch SM-2
  /// theo ngày mà không phải chờ thời gian thực trôi qua.
  VocabularyRepository({
    required this._store,
    required this._sync,
    required this._bus,
    required this.uid,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  final LocalStore _store; // Tầng lưu trữ cục bộ (Hive)
  final SyncService _sync; // Hàng đợi đồng bộ offline lên cloud
  final AppEventBus _bus; // Kênh phát sự kiện học tập sang mô-đun tiến độ (M4)
  final DateTime Function() _now; // Hàm lấy thời gian hiện tại (mặc định DateTime.now)
  final String uid; // Mã định danh tài khoản hiện tại

  /// Tên box Hive riêng cho từng tài khoản -> chuyển tài khoản không bao giờ lẫn dữ liệu.
  String get _box => 'words_$uid';

  /// Tài khoản khách (`guest...`) chỉ lưu cục bộ trên máy, không đẩy lên cloud.
  bool get _syncs => !uid.startsWith('guest');

  // ---------------------------------------------------------------- Nhóm hàm ĐỌC

  /// Trả về luồng thông báo mỗi khi box `words_{uid}` có thay đổi.
  /// Riverpod provider (`savedWordsProvider`) lắng nghe stream này để UI tự vẽ lại.
  Stream<void> watch() => _store.watch(_box);

  /// Lấy danh sách tất cả thẻ ĐANG HOẠT ĐỘNG (đã lọc bỏ thẻ xóa mềm `isDeleted`),
  /// sắp xếp thẻ mới lưu nhất lên đầu.
  Future<List<SavedWord>> words() async {
    // Đọc toàn bộ bản ghi JSON trong box Hive và chuyển sang đối tượng SavedWord.
    final all = [
      for (final json in await _store.values(_box)) SavedWord.fromJson(json),
    ];
    // Lọc bỏ thẻ đã xóa mềm rồi sắp giảm dần theo `createdAt` (mới nhất đứng trước).
    return all.where((w) => !w.isDeleted).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  /// Lấy danh sách các thẻ ĐÃ ĐẾN HẠN ÔN tại thời điểm hiện tại.
  /// Sắp tăng dần theo `dueAt` để thẻ quá hạn lâu nhất được ưu tiên ôn trước.
  Future<List<SavedWord>> due() async {
    final now = _now();
    return (await words()).where((w) => w.sm2.isDue(now)).toList()
      ..sort((a, b) => a.sm2.dueAt.compareTo(b.sm2.dueAt));
  }

  /// Tìm một thẻ theo từ gốc [id] (chuẩn hóa trước khi tìm).
  /// Lưu ý: trả về cả thẻ đã xóa mềm (`isDeleted == true`) để hàm [save] biết
  /// trường hợp nào là khôi phục (`restored`) thay vì tạo mới hoàn toàn (`created`).
  Future<SavedWord?> byId(String id) async {
    final json = await _store.get(_box, normalizeWord(id));
    return json == null ? null : SavedWord.fromJson(json);
  }

  /// Kiểm tra nhanh từ gốc [lemma] hiện có đang nằm trong bộ thẻ sống hay không.
  Future<bool> isSaved(String lemma) async {
    final w = await byId(lemma);
    return w != null && !w.isDeleted;
  }

  // ---------------------------------------------------------------- Nhóm hàm GHI

  /// Cổng ghi duy nhất theo kiến trúc Offline-First:
  /// 1) Ghi ngay vào Hive trên máy (người dùng thấy kết quả tức thì, dùng được khi mất mạng).
  /// 2) Nếu là tài khoản đăng nhập (`_syncs == true`), xếp thao tác vào hàng đợi
  ///    [SyncService] để đẩy lên Firestore tại đường dẫn `users/{uid}/words/{id}`.
  Future<void> _write(SavedWord w) async {
    await _store.put(_box, w.id, w.toJson());
    if (_syncs) await _sync.enqueue('users/$uid/words/${w.id}', w.toJson());
  }

  /// Lưu từ gốc [lemma] kèm ngữ cảnh câu hát [context] (nếu chạm từ trong lời).
  /// Đảm bảo quy tắc nghiệp vụ: mỗi từ gốc chỉ có 1 thẻ, lưu trùng chỉ bổ sung ngữ cảnh.
  Future<SaveWordOutcome> save({
    required String lemma,
    required String ipa,
    required String pos,
    required String meaning,
    String example = '',
    String exampleVi = '',
    WordContext? context,
  }) async {
    // Chuẩn hóa từ gốc làm khóa duy nhất cho thẻ.
    final id = normalizeWord(lemma);
    final nowMs = _now().millisecondsSinceEpoch;
    // Kiểm tra xem trên máy đã có bản ghi (kể cả đã xóa mềm) cho từ này chưa.
    final existing = await byId(id);

    final SavedWord card;
    final SaveWordOutcome outcome;
    if (existing == null || existing.isDeleted) {
      // Trường hợp 1: chưa từng có thẻ, hoặc thẻ trước đó đã bị xóa mềm.
      // -> Tạo thẻ mới với lịch SM-2 mặc định và `dueAt = hiện tại` để ôn được ngay.
      card = SavedWord(
        id: id,
        word: id,
        ipa: ipa,
        pos: pos,
        meaning: meaning,
        example: example,
        exampleVi: exampleVi,
        // Cú pháp Dart null-aware element `[?context]`: nếu context != null thì
        // tạo list 1 phần tử `[context]`, nếu null thì tạo list rỗng `[]`.
        contexts: [?context],
        sm2: Sm2State(dueAt: _now()),
        createdAt: nowMs,
        updatedAt: nowMs,
      );
      // Phân biệt tạo mới lần đầu hay khôi phục thẻ đã xóa để UI hiện đúng thông báo.
      outcome =
          existing == null ? SaveWordOutcome.created : SaveWordOutcome.restored;
    } else if (context == null ||
        existing.contexts.any((c) => c.key == context.key)) {
      // Trường hợp 2: thẻ đang sống và không có câu hát mới (hoặc đúng câu hát này
      // đã có sẵn trong danh sách `contexts`) -> thoát sớm, không ghi, không phát sự kiện XP.
      return SaveWordOutcome.alreadySaved;
    } else {
      // Trường hợp 3: thẻ đang sống nhưng gặp ở một câu hát mới.
      // -> Chỉ nối thêm câu hát vào `contexts`, GIỮ NGUYÊN lịch ôn SM-2 hiện tại.
      card = existing.copyWith(
        contexts: [...existing.contexts, context],
        updatedAt: nowMs,
      );
      outcome = SaveWordOutcome.contextAdded;
    }

    // Ghi thẻ xuống Hive và đưa vào hàng đợi đồng bộ.
    await _write(card);
    // Phát sự kiện để M4 tính XP lưu từ.
    _bus.emit(LearningEvent(
      // Mã sự kiện cố định là `word:$id` -> ProgressService chống trùng theo id này,
      // nên mỗi từ chỉ được thưởng XP 1 lần duy nhất dù thêm ngữ cảnh hay xóa rồi lưu lại.
      id: 'word:$id',
      type: LearningEventType.wordSaved,
      uid: uid,
      data: {'lemma': id, 'songId': context?.songId},
    ));
    return outcome;
  }

  /// Ghi nhận một lượt ôn flashcard cho thẻ [id] với mức đánh giá [grade].
  /// Tính lại lịch SM-2, tăng bộ đếm, lưu xuống Hive/queue và phát sự kiện XP.
  Future<SavedWord> review(String id, ReviewGrade grade) async {
    // Lấy thẻ hiện tại; nếu không tồn tại thì ném lỗi trạng thái.
    final card = await byId(id);
    if (card == null) throw StateError('Word $id not found');

    final now = _now();
    // Tạo bản sao thẻ với lịch SM-2 mới và số liệu thống kê cập nhật.
    final reviewed = card.copyWith(
      // Gọi thuật toán SM-2 tính EF, intervalDays, repetitions, dueAt mới.
      sm2: Sm2.review(card.sm2, grade.quality, now),
      reviewCount: card.reviewCount + 1, // Tăng tổng số lần ôn
      // Nếu bấm Quên (`!grade.isCorrect`) thì tăng số lần quên `lapses`.
      lapses: grade.isCorrect ? card.lapses : card.lapses + 1,
      updatedAt: now.millisecondsSinceEpoch,
    );
    // Lưu ngay xuống máy và xếp hàng gửi lên cloud.
    await _write(reviewed);

    // Phát sự kiện hoàn thành ôn thẻ sang M4 để cộng XP / duy trì streak.
    _bus.emit(LearningEvent(
      // Mã sự kiện gắn kèm ngày (`dayKey(now)`) -> mỗi từ chỉ được cộng XP ôn
      // tối đa 1 lần trong ngày (chống thưởng lặp khi đồng bộ/retry).
      id: 'review:$id:${dayKey(now)}:${grade.isCorrect ? 'ok' : 'miss'}',
      type: LearningEventType.flashcardReviewed,
      uid: uid,
      data: {'lemma': id, 'quality': grade.quality},
      at: now,
    ));
    return reviewed;
  }

  /// Xóa mềm một thẻ từ vựng theo [id].
  /// Chỉ đặt `isDeleted = true` và cập nhật `updatedAt` rồi ghi qua [_write] để
  /// trạng thái xóa được xếp hàng đồng bộ lên cloud và lan sang các máy khác.
  Future<void> delete(String id) async {
    final card = await byId(id);
    if (card == null) return;
    await _write(card.copyWith(
      isDeleted: true,
      updatedAt: _now().millisecondsSinceEpoch,
    ));
  }

  /// Kéo các thay đổi từ vựng mới nhất từ Firestore (`users/{uid}/words`) về
  /// box Hive `_box` và tự động gộp xung đột bằng `SavedWord.mergeJson`.
  Future<void> pull() => _sync.pull('users/$uid/words', _box);
}
