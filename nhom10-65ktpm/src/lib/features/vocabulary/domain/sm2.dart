import 'dart:math' as math;

// ============================================================================
// THUẬT TOÁN ÔN TẬP LẶP LẠI NGẮT QUÃNG SM-2 (SuperMemo 2)
// ============================================================================
// - Đầu vào: trạng thái ôn cũ của thẻ (Sm2State) + mức độ nhớ người học chọn.
// - Đầu ra:  trạng thái mới, quan trọng nhất là ngày ôn tiếp theo (dueAt).
// - Thiết kế: file thuần tính toán (pure logic), không đọc/ghi Hive hay đụng
//   vào UI -> rất dễ viết unit test và giải thích công thức độc lập.

/// 4 mức đánh giá khi người học lật thẻ flashcard để tự chấm trí nhớ.
/// Mỗi mức gắn với một điểm chất lượng [quality] (q từ 0..5 trong SM-2)
/// và nhãn tiếng Việt [label] để hiển thị lên 4 nút bấm.
enum ReviewGrade {
  forgot(1, 'Quên'), // Không nhớ -> sẽ phải ôn lại từ đầu
  hard(3, 'Khó'), // Nhớ nhưng chật vật -> giảm độ dễ EF một chút
  good(4, 'Nhớ'), // Nhớ bình thường -> giữ nguyên độ dễ EF
  easy(5, 'Dễ'); // Nhớ rất nhanh -> tăng độ dễ EF để giãn lịch nhanh hơn

  /// Khởi tạo hằng số enum kèm điểm chất lượng và nhãn hiển thị.
  const ReviewGrade(this.quality, this.label);

  /// Điểm nhớ q (1, 3, 4 hoặc 5) đưa vào công thức SM-2.
  final int quality;

  /// Chữ hiển thị trên nút ở màn hình ôn tập (ReviewScreen).
  final String label;

  /// Quy ước của SM-2: q >= 3 được coi là nhớ (trả lời đúng), q < 3 là quên.
  bool get isCorrect => quality >= 3;
}

/// Lưu trạng thái lịch ôn hiện tại của một thẻ từ vựng.
/// Dùng `const` / `final` (bất biến): mỗi lần ôn sẽ tạo ra một [Sm2State] mới
/// thay vì sửa trực tiếp object cũ.
class Sm2State {
  /// Mặc định cho thẻ mới tạo: EF = 2.5 (chuẩn SM-2), khoảng cách = 0 ngày,
  /// số lần nhớ liên tiếp = 0, và [dueAt] bắt buộc truyền vào (thường là hiện tại
  /// để thẻ mới lưu xong có thể ôn ngay).
  const Sm2State({
    this.easeFactor = 2.5,
    this.intervalDays = 0,
    this.repetitions = 0,
    required this.dueAt,
  });

  /// Hệ số dễ (Ease Factor - EF): mặc định 2.5, tối thiểu 1.3.
  /// EF càng lớn thì số ngày chờ tới lần ôn tiếp theo nhân lên càng nhanh.
  final double easeFactor;

  /// Khoảng cách chờ tới lần ôn sau, tính theo đơn vị ngày.
  final int intervalDays;

  /// Số lần ôn NHỚ liên tiếp (streak của riêng thẻ này).
  /// Nếu người học bấm "Quên" (q < 3) thì biến này quay về 0.
  final int repetitions;

  /// Mốc thời gian cụ thể mà thẻ đến hạn ôn lại.
  final DateTime dueAt;

  /// Kiểm tra tại thời điểm [now] thẻ đã đến hạn ôn chưa.
  /// `!dueAt.isAfter(now)` nghĩa là `dueAt <= now` (đúng hạn hoặc đã quá hạn).
  bool isDue(DateTime now) => !dueAt.isAfter(now);
}

/// Lớp chứa các hàm tĩnh (static) thực hiện phép tính SM-2.
class Sm2 {
  /// Ngưỡng sàn của hệ số dễ EF theo chuẩn SM-2 để thẻ khó không bị co lịch mãi.
  static const double minEase = 1.3;

  /// Hàm chính: tính trạng thái lịch ôn mới sau một lần người học chấm thẻ.
  /// - [s]: trạng thái SM-2 trước khi ôn.
  /// - [quality]: điểm nhớ (0..5), lấy từ `ReviewGrade.quality`.
  /// - [now]: thời điểm hiện tại (truyền từ ngoài vào để test có thể giả lập ngày giờ).
  static Sm2State review(Sm2State s, int quality, DateTime now) {
    // Trong chế độ debug, báo lỗi ngay nếu truyền điểm nằm ngoài khoảng 0..5.
    assert(quality >= 0 && quality <= 5);
    // Ở bản release vẫn ép giá trị vào đoạn [0, 5] để công thức không bị sai lệch.
    final q = quality.clamp(0, 5);

    // Bước 1: tính hệ số dễ EF mới dựa vào EF cũ và điểm q vừa bấm.
    final ef = _nextEase(s.easeFactor, q);

    // Bước 2: cập nhật chuỗi nhớ liên tiếp.
    // Nếu q < 3 (bấm Quên) thì reset về 0; ngược lại cộng thêm 1 lần nhớ.
    final repetitions = q < 3 ? 0 : s.repetitions + 1;

    // Bước 3: tính số ngày chờ tới lần ôn kế tiếp dựa trên số lần nhớ và EF mới.
    final interval = _nextInterval(repetitions, s.intervalDays, ef);

    // Trả về trạng thái mới:
    return Sm2State(
      // Làm tròn EF về 4 chữ số thập phân để tránh sai số dấu phẩy động (vd: 2.50000000001).
      easeFactor: double.parse(ef.toStringAsFixed(4)),
      intervalDays: interval,
      repetitions: repetitions,
      // Cộng thêm `interval` ngày vào thời điểm hiện tại để ra ngày đến hạn mới.
      dueAt: now.add(Duration(days: interval)),
    );
  }

  /// Tính hệ số dễ EF mới theo công thức chuẩn SM-2:
  ///   EF' = EF + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02))
  /// Thay 4 mức nút vào ta được mức thay đổi EF:
  ///   - Quên (q=1): -0.54
  ///   - Khó  (q=3): -0.14
  ///   - Nhớ  (q=4):  0.00 (giữ nguyên)
  ///   - Dễ   (q=5): +0.10
  /// Lưu ý khi vấn đáp: SM-2 gốc giữ nguyên EF khi q < 3; ở đây cho giảm cả khi
  /// bấm Quên để những từ hay quên được giảm độ dễ và lặp lại dày hơn.
  static double _nextEase(double ease, int q) {
    // Áp dụng công thức cộng/trừ delta vào hệ số dễ cũ.
    final next = ease + (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02));
    // Chặn dưới bằng minEase (1.3), không cho EF tụt thấp hơn.
    return math.max(minEase, next);
  }

  /// Tính số ngày chờ (interval) cho lần ôn kế tiếp:
  /// - Quên (repetitions = 0) hoặc mới nhớ lần đầu (repetitions = 1) -> ôn lại sau 1 ngày.
  /// - Nhớ lần 2 liên tiếp (repetitions = 2) -> ôn lại sau 6 ngày.
  /// - Từ lần 3 trở đi -> lấy khoảng cách cũ nhân với EF mới rồi làm tròn.
  /// Ví dụ bấm "Nhớ" liên tiếp (EF = 2.5): 1 ngày -> 6 ngày -> 15 ngày -> 38 ngày.
  static int _nextInterval(int repetitions, int previousDays, double ef) {
    // Lần 0 (quên) hoặc lần 1 (mới nhớ lần đầu): luôn chờ 1 ngày.
    if (repetitions <= 1) return 1;
    // Lần 2 liên tiếp: chuẩn SM-2 cố định là 6 ngày.
    if (repetitions == 2) return 6;
    // Lần 3 trở lên: nhân giãn theo hệ số dễ EF và làm tròn thành số ngày nguyên.
    return (previousDays * ef).round();
  }
}
