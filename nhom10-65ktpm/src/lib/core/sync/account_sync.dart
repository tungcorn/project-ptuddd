import 'dart:async';

import 'sync_service.dart';

// ============================================================================
// ĐIỀU PHỐI QUY TRÌNH ĐỒNG BỘ THEO TÀI KHOẢN (AccountSync)
// ============================================================================
// Tại sao cần lớp này bên trên SyncService?
// Vì đồng bộ một tài khoản không chỉ là gửi lẻ tẻ mà phải chạy đúng 3 bước:
//   Bước 1: Gửi toàn bộ thay đổi đang chờ của tài khoản lên cloud   [_send()]
//   Bước 2: Tải dữ liệu mới nhất từ cloud về máy (từ vựng, tiến độ, XP, bài hát)
//   Bước 3: Cập nhật hồ sơ công khai (XP/bảng xếp hạng)            [_downloadThenPublish()]
//
// Điểm quan trọng nhất khi vấn đáp:
//   Bước 3 CHỈ được chạy sau khi Bước 2 tải thành công từ máy chủ (đối chiếu xong).
//   Nếu không có chốt chặn này, người dùng cài app trên máy mới (XP cục bộ = 0)
//   có thể đẩy nhầm XP = 0 lên ghi đè mất điểm XP thật đang có trên cloud!
//
// Điểm gom chung:
//   Mọi tình huống kích hoạt đồng bộ (có mạng lại, mở lại app, đưa app xuống nền,
//   đăng nhập, kéo để làm mới, bấm nút "Đồng bộ ngay") đều gọi chung `syncNow()`.
//   Riêng lúc đăng xuất chỉ gọi `SyncService.flush()` để gửi nốt hàng đợi, không tải về.

/// Kết quả trả về sau mỗi lượt đồng bộ của [AccountSync.syncNow], giúp giao diện
/// (màn Cài đặt) hiển thị trạng thái trung thực thay vì luôn báo "Đã đồng bộ".
class SyncOutcome {
  const SyncOutcome({
    required this.pushed,
    required this.remaining,
    this.sendFailed = false,
    this.pullFailed = false,
    this.signedIn = true,
  });

  final int pushed; // Số thao tác đã gửi thành công trong lượt này
  final int remaining; // Số thao tác của tài khoản vẫn còn chờ trong hàng đợi
  final bool sendFailed; // true nếu bước gửi (hoặc đếm chờ) gặp lỗi / quá giờ
  final bool pullFailed; // true nếu bước tải về từ máy chủ gặp lỗi / quá giờ
  final bool signedIn; // false nếu đang là khách hoặc đã đăng xuất

  /// Chỉ coi là đồng bộ hoàn tất khi: đã đăng nhập, không còn gì chờ gửi,
  /// và cả bước gửi lẫn bước tải đều không lỗi.
  bool get complete => signedIn && remaining == 0 && !sendFailed && !pullFailed;

  /// Sinh câu thông báo tiếng Việt rõ ràng cho người dùng theo đúng thực tế kết quả.
  /// Nguyên tắc: không bao giờ báo "Đã đồng bộ" khi còn thay đổi chưa gửi hoặc pull lỗi.
  String get message {
    if (!signedIn) return 'Đăng nhập tài khoản để đồng bộ dữ liệu';
    if (remaining > 0 || sendFailed) {
      // Nếu đã kịp gửi được một phần trước khi rớt mạng, báo rõ số đã gửi + số còn lại.
      final sent = pushed > 0 ? 'Đã gửi $pushed thay đổi; ' : '';
      final left = remaining > 0
          ? 'còn $remaining thay đổi chưa đồng bộ'
          : 'chưa gửi được lên máy chủ';
      return '$sent$left. Kiểm tra kết nối rồi thử lại.';
    }
    if (pullFailed) {
      return 'Đã gửi hết thay đổi nhưng chưa tải được dữ liệu mới. '
          'Kiểm tra kết nối rồi thử lại.';
    }
    return pushed > 0
        ? 'Đã đồng bộ $pushed thay đổi'
        : 'Dữ liệu đã được đồng bộ';
  }
}

/// Bộ điều phối đồng bộ cho tài khoản đang đăng nhập.
class AccountSync {
  AccountSync({
    required this._sync,
    required this._account,
    required this._pull,
    required void Function(String uid) publishProfile,
    this.sendLimit = const Duration(seconds: 20),
    this.pullLimit = const Duration(seconds: 20),
  }) : _publish = publishProfile;

  final SyncService _sync; // Tầng hàng đợi gửi/nhận bên dưới

  /// Callback hỏi `uid` tài khoản hiện tại; trả về `null` nếu là khách hoặc đã đăng xuất.
  final String? Function() _account;

  /// Callback tải toàn bộ dữ liệu cloud của [uid] (từ vựng, tiến độ bài hát, XP, bài hát).
  /// Bắt buộc ném lỗi nếu không tải được từ máy chủ thật (vd: `StaleRemoteReadException`).
  final Future<void> Function(String uid) _pull;

  /// Callback công bố hồ sơ công khai (XP/streak lên bảng xếp hạng), chạy không chờ (fire-and-forget).
  final void Function(String uid) _publish;

  /// Giới hạn thời gian (mặc định 20 giây) cho mỗi pha gửi và tải để UI không bao giờ bị treo khi mất mạng.
  final Duration sendLimit;
  final Duration pullLimit;

  /// Tập các `uid` đã tải dữ liệu thành công từ máy chủ (đối chiếu xong) ít nhất 1 lần
  /// trong phiên chạy app hiện tại.
  final _reconciled = <String>{};

  /// Cơ chế chống chạy chồng chéo (single-flight), giống thiết kế ở [SyncService.flush]:
  /// `_running` là lượt đang chạy, `_next` là duy nhất 1 lượt kế tiếp đang chờ.
  Future<SyncOutcome>? _running;
  Future<SyncOutcome>? _next;

  /// Có đang bật đồng bộ cloud hay không (chuyển tiếp từ [SyncService.isEnabled]).
  bool get isEnabled => _sync.isEnabled;

  /// Hỏi xem tài khoản [uid] đã được phép công bố XP lên hồ sơ công khai chưa.
  /// - Chế độ local (`!isEnabled`): luôn cho phép.
  /// - Chế độ cloud: chỉ cho phép sau khi đã tải đối chiếu xong với máy chủ (`_reconciled`).
  bool isReconciled(String uid) => !isEnabled || _reconciled.contains(uid);

  /// Đếm số thay đổi đang chờ gửi của tài khoản hiện tại (dùng hiển thị badge ở Cài đặt).
  Future<int> pending() async {
    final uid = _account();
    if (!isEnabled || uid == null) return 0;
    return _sync.pendingCount(uid: uid);
  }

  /// Kích hoạt một lượt đồng bộ đầy đủ (gửi -> tải -> công bố hồ sơ).
  /// Nếu đang có lượt chạy thì không chạy song song mà gom các lời gọi phát sinh
  /// vào chung MỘT lượt `_next` chạy ngay sau khi lượt hiện tại kết thúc.
  Future<SyncOutcome> syncNow() {
    // Đã có lượt kế tiếp xếp hàng sẵn -> trả về luôn Future đó để dùng chung.
    final next = _next;
    if (next != null) return next;

    // Không có lượt nào đang chạy -> bắt đầu ngay.
    final running = _running;
    if (running == null) return _start();

    // Đang có lượt chạy -> nối thêm 1 lượt kế tiếp chạy sau khi `running` hoàn tất.
    return _next = running.then<void>((_) {}, onError: (Object _) {}).then((_) {
      _next = null;
      return _start();
    });
  }

  /// Bắt đầu lượt đồng bộ [_run], lưu vào [_running] và tự giải phóng khi chạy xong.
  Future<SyncOutcome> _start() {
    final run = _run();
    _running = run;
    run.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_running, run)) _running = null;
    });
    return run;
  }

  /// Thực thi tuần tự 3 bước của một lượt đồng bộ đầy đủ.
  Future<SyncOutcome> _run() async {
    final uid = _account();

    // Trường hợp 1: Khách hoặc đã đăng xuất -> không gửi, không tải.
    if (uid == null) {
      return const SyncOutcome(pushed: 0, remaining: 0, signedIn: false);
    }
    // Trường hợp 2: Chạy chế độ local (không bật Firebase) -> máy là nguồn duy nhất,
    // chỉ cần gọi `_publish(uid)` cập nhật hồ sơ cục bộ rồi báo xong.
    if (!isEnabled) {
      _publish(uid);
      return const SyncOutcome(pushed: 0, remaining: 0);
    }

    // Bước 1: Gửi hàng đợi đang chờ của `uid` lên cloud.
    final sent = await _send(uid);
    // Bước 2 & 3: Tải dữ liệu mới từ cloud về; chỉ khi tải thành công mới công bố hồ sơ.
    final downloaded = await _downloadThenPublish(uid);
    // Đếm lại số thao tác vẫn còn tồn trong hàng đợi sau khi gửi.
    final waiting = await _countWaiting(uid);

    return SyncOutcome(
      pushed: sent ?? 0,
      remaining: waiting ?? 0,
      sendFailed: sent == null || waiting == null,
      pullFailed: !downloaded,
    );
  }

  /// Bước 1: Gọi `SyncService.flush` cho riêng [uid] kèm giới hạn thời gian [sendLimit].
  /// Trả về số thao tác đã gửi xong, hoặc `null` nếu gặp lỗi / quá giờ
  /// (các thao tác chưa gửi vẫn nằm an toàn trong hàng đợi Hive).
  Future<int?> _send(String uid) async {
    try {
      return await _sync.flush(uid: uid).timeout(sendLimit);
    } catch (_) {
      return null;
    }
  }

  /// Bước 2 & 3: Tải dữ liệu của [uid] từ máy chủ trong giới hạn [pullLimit].
  /// Kiểm tra `_account() != uid` ở CẢ trước và sau khi tải để đề phòng người dùng
  /// vừa đăng xuất hoặc đổi sang tài khoản khác giữa chừng -> không ghi nhầm hồ sơ.
  Future<bool> _downloadThenPublish(String uid) async {
    if (_account() != uid) return false;
    try {
      await _pull(uid).timeout(pullLimit);
      // Xác nhận lại sau khi await xem người dùng vẫn là `uid` đó không.
      if (_account() != uid) return false;
      // Đánh dấu tài khoản này đã đối chiếu xong với máy chủ -> mở khóa công bố XP.
      _reconciled.add(uid);
      _publish(uid);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Đếm lại số thay đổi còn tồn trong hàng đợi của [uid]; trả về `null` nếu đọc lỗi.
  Future<int?> _countWaiting(String uid) async {
    try {
      return await _sync.pendingCount(uid: uid);
    } catch (_) {
      return null;
    }
  }
}
