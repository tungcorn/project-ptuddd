// =============================================================================
// THUẬT TOÁN ÔN TẬP LẶP LẠI NGẮT QUÃNG SM-2 (Tầng Domain - thuần tính toán)
// - Ý nghĩa: tính xem bao nhiêu ngày nữa người học cần ôn lại một thẻ flashcard.
//   Nhớ tốt -> giãn lịch dần (1 -> 6 -> 15 -> 38 ngày); Quên -> quay lại 1 ngày.
// - Ai gọi file này:
//   1. `ReviewScreen._gradeButton()` gọi chạy thử để hiện trước số ngày trên 4 nút.
//   2. `VocabularyRepository.review()` gọi để tính lịch mới thật rồi lưu xuống Hive.
// =============================================================================

/// 4 nút đánh giá trí nhớ ở mặt sau flashcard.
/// Mỗi nút gắn điểm nhớ `quality` (thang 0..5 của SM-2) và nhãn hiển thị `label`.
enum ReviewGrade {
  forgot(1, 'Quên'), // Quên -> reset chuỗi nhớ về 0, ôn lại sau 1 ngày
  hard(3, 'Khó'), // Nhớ chật vật -> giảm độ dễ EF (-0.14)
  good(4, 'Nhớ'), // Nhớ bình thường -> giữ nguyên độ dễ EF
  easy(5, 'Dễ'); // Nhớ nhanh -> tăng độ dễ EF (+0.10) để giãn lịch nhanh hơn

  const ReviewGrade(this.quality, this.label);

  final int quality;
  final String label;

  /// Tác dụng: phân biệt nhớ (q >= 3) hay quên (q < 3) để tăng `lapses`, tính XP và tổng kết.
  bool get isCorrect => quality >= 3;
}

/// Lưu trạng thái lịch ôn hiện tại của 1 thẻ flashcard (mặc định thẻ mới: EF = 2.5).
class Sm2State {
  const Sm2State({
    this.easeFactor = 2.5,
    this.intervalDays = 0,
    this.repetitions = 0,
    required this.dueAt,
  });

  /// Độ dễ của từ (EF). Càng lớn thì số ngày chờ nhân giãn càng nhanh.
  final double easeFactor;

  /// Khoảng cách chờ tới lần ôn tiếp theo (đơn vị: ngày).
  final int intervalDays;

  /// Số lần nhớ liên tiếp của riêng thẻ này. Bấm "Quên" thì quay về 0.
  final int repetitions;

  /// Mốc ngày giờ cụ thể mà thẻ đến hạn ôn lại.
  final DateTime dueAt;

  /// Tác dụng: kiểm tra thẻ đã đến/quá hạn ôn tại thời điểm [now] chưa (`dueAt <= now`).
  /// Được gọi ở `VocabularyRepository.due()` và `VocabularyScreen._subtitle()`.
  bool isDue(DateTime now) => !dueAt.isAfter(now);
}

/// Bộ công thức tính lịch ôn SM-2 (không phụ thuộc UI hay Hive -> rất dễ viết unit test).
class Sm2 {
  /// Ngưỡng sàn của EF theo chuẩn SM-2, không cho độ dễ tụt thấp hơn 1.3.
  static const double minEase = 1.3;

  /// Ý nghĩa: hàm chính nhận lịch cũ [old], điểm nhớ [quality] và thời điểm [now]
  /// để trả về lịch ôn [Sm2State] mới.
  /// Tác dụng: thực hiện đúng 3 bước: tính EF mới -> tính repetitions -> tính số ngày chờ.
  static Sm2State review(Sm2State old, int quality, DateTime now) {
    assert(quality >= 0 && quality <= 5);
    final q = quality.clamp(0, 5);

    // Bước 1: tính độ dễ EF mới dựa vào EF cũ và điểm q.
    final ease = _nextEase(old.easeFactor, q);

    // Bước 2: cập nhật chuỗi nhớ liên tiếp (quên -> 0, nhớ -> cộng 1).
    int repetitions;
    if (q < 3) {
      repetitions = 0; // Quên -> đếm lại từ đầu
    } else {
      repetitions = old.repetitions + 1;
    }

    // Bước 3: tính số ngày chờ tới lần ôn kế tiếp.
    final days = _nextInterval(repetitions, old.intervalDays, ease);

    return Sm2State(
      // Làm tròn 4 chữ số thập phân để tránh số lẻ dấu phẩy động kiểu 2.5000000001.
      easeFactor: double.parse(ease.toStringAsFixed(4)),
      intervalDays: days,
      repetitions: repetitions,
      dueAt: now.add(Duration(days: days)),
    );
  }

  /// Ý nghĩa: tính độ dễ EF mới theo công thức chuẩn SM-2:
  ///   `EF mới = EF cũ + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02))`
  /// Tác dụng: Quên -0.54 | Khó -0.14 | Nhớ +0 | Dễ +0.10, chặn dưới bằng `minEase` (1.3).
  /// (Ghi chú vấn đáp: bản gốc giữ nguyên EF khi quên, ở đây cho giảm để từ hay quên lặp dày hơn.)
  static double _nextEase(double oldEase, int q) {
    final missing = 5 - q; // Còn thiếu mấy điểm so với điểm tối đa (5)
    final change = 0.1 - missing * (0.08 + missing * 0.02);
    final newEase = oldEase + change;

    if (newEase < minEase) return minEase;
    return newEase;
  }

  /// Ý nghĩa: quyết định số ngày chờ đến lần ôn tiếp theo từ `repetitions` và `ease`.
  /// Tác dụng: lần 0/1 -> 1 ngày; lần 2 -> 6 ngày; từ lần 3 -> `round(oldDays * ease)`.
  /// Ví dụ bấm "Nhớ" liên tục (EF = 2.5): 1 ngày -> 6 ngày -> 15 ngày -> 38 ngày.
  static int _nextInterval(int repetitions, int oldDays, double ease) {
    if (repetitions <= 1) return 1; // Vừa quên, hoặc mới nhớ lần đầu
    if (repetitions == 2) return 6; // Nhớ lần thứ 2 liên tiếp
    return (oldDays * ease).round(); // Từ lần thứ 3: nhân giãn với độ dễ
  }
}
