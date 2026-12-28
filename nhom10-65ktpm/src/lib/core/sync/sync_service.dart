import 'dart:async';

import 'package:uuid/uuid.dart';

import '../storage/local_store.dart';

// ============================================================================
// ĐỒNG BỘ OFFLINE-FIRST: HÀNG ĐỢI GỬI (PUSH) VÀ TẢI VỀ GỘP (PULL)
// ============================================================================
// Tổng quan 3 thao tác cốt lõi của file này:
//   1. enqueue(): khi app thay đổi dữ liệu (lưu từ, ôn thẻ, sửa bài...), ghi
//                 thao tác vào hàng đợi bền vững `pending_ops` trong Hive.
//   2. flush():   đọc hàng đợi theo thứ tự cũ -> mới, gửi từng thao tác lên
//                 Firestore; CHỈ xóa khỏi hàng đợi sau khi máy chủ xác nhận.
//   3. pull():    tải các tài liệu thay đổi từ mốc `syncedAt` gần nhất trên
//                 máy chủ về rồi gộp (merge) vào Hive trên máy.
//
// Phân tách trách nhiệm:
//   - File này (`sync_service.dart`): cơ chế hàng đợi, an toàn tài khoản, gửi & tải.
//   - `account_sync.dart`: điều phối thứ tự "gửi trước -> tải sau -> mới công bố XP".
//   - `saved_word.dart`: luật gộp xung đột cụ thể cho từng flashcard.
//
// Gợi ý thứ tự trình bày khi demo/vấn đáp: enqueue -> _flushOnce -> pull.

/// Kiểu hàm gộp 2 phiên bản JSON của cùng một tài liệu:
/// [current] (bản đang lưu) và [incoming] (bản mới tới).
/// Yêu cầu: gọi gộp lặp lại nhiều lần phải cho ra cùng một kết quả (idempotent).
typedef DocMerge = Map<String, dynamic> Function(
  Map<String, dynamic> current,
  Map<String, dynamic> incoming,
);

/// Giao diện trừu tượng cho tầng lưu trữ từ xa (cloud).
/// - Khi chạy thật với Firebase: triển khai bởi `FirestoreRemoteStore`.
/// - Khi chạy unit test: triển khai bởi bản giả lập trong RAM (`FakeRemoteStore`).
abstract class RemoteStore {
  /// Tên trường lưu mốc thời gian MÁY CHỦ nhận tài liệu (`FieldValue.serverTimestamp()`).
  /// Tại sao dùng giờ máy chủ thay vì `updatedAt` của điện thoại?
  /// -> Vì đồng hồ mỗi điện thoại có thể lệch hoặc 1 máy offline lâu mới gửi lên;
  ///    dùng `syncedAt` của máy chủ đảm bảo [SyncService.pull] không bao giờ bỏ sót
  ///    dữ liệu do máy khác gửi muộn.
  static const syncedAtField = 'syncedAt';

  /// Ghi (tạo mới hoặc cập nhật) tài liệu [data] tại đường dẫn [path]
  /// (ví dụ `users/u1/words/star`) và gắn dấu giờ máy chủ [syncedAtField].
  /// Nếu có truyền hàm [merge] (vd: `SavedWord.mergeJson`), phải đọc-gộp-ghi
  /// trong một Firestore Transaction nguyên tử để không ghi đè mất lịch sử học.
  Future<void> upsert(
    String path,
    Map<String, dynamic> data, {
    DocMerge? merge,
  });

  /// Tải tất cả tài liệu trong [collectionPath] có `syncedAt >= syncedSinceMs`
  /// (dùng `>=` thay vì `>` để không bỏ sót tài liệu đến cùng 1 mili giây).
  /// Nếu [syncedSinceMs] == null (lần đầu tải) thì lấy toàn bộ collection.
  Future<RemoteFetch> fetchChangedSince(
    String collectionPath,
    int? syncedSinceMs,
  );
}

/// Kết quả trả về của [RemoteStore.fetchChangedSince].
class RemoteFetch {
  const RemoteFetch(this.docs, {required this.fromServer});

  /// Danh sách các tài liệu dạng Map JSON tải được.
  final List<Map<String, dynamic>> docs;

  /// `true` nếu dữ liệu thực sự đọc từ máy chủ; `false` nếu Firestore chỉ trả
  /// về từ bộ nhớ đệm offline (cache -> có thể đã lỗi thời).
  final bool fromServer;
}

/// Ngoại lệ ném ra khi [SyncService.pull] phát hiện dữ liệu đọc từ cache offline
/// thay vì máy chủ, nhằm ngăn việc cập nhật con trỏ tải sai hoặc công bố XP cũ.
class StaleRemoteReadException implements Exception {
  const StaleRemoteReadException(this.collectionPath);

  final String collectionPath;

  @override
  String toString() =>
      'StaleRemoteReadException: $collectionPath was not read from the server';
}

/// Dịch vụ đồng bộ dùng chung một hàng đợi Hive (`pending_ops`) cho mọi tài khoản
/// trên thiết bị, nhưng luôn kiểm tra phiên đăng nhập để:
/// - Chỉ gửi dữ liệu thuộc về tài khoản ĐANG đăng nhập.
/// - Tài khoản A có thao tác đang chờ -> đăng xuất -> B đăng nhập: dữ liệu A
///   vẫn nằm nguyên an toàn trong hàng đợi, không lộ sang B và không chặn B gửi.
/// - Khi A đăng nhập lại, hàng đợi tiếp tục đẩy các thao tác chờ của A lên cloud.
class SyncService {
  SyncService(
    this._store,
    this._remote, {
    String? Function()? account,
    this.writeTimeout = const Duration(seconds: 10),
    this._mergers = const {},
  }) : _session = account;

  /// Tên box Hive chứa các thao tác đang chờ gửi lên máy chủ.
  static const pendingBox = 'pending_ops';

  /// Tên box Hive lưu metadata đồng bộ (ví dụ mốc `synced` của lần pull gần nhất).
  static const _metaBox = 'sync_meta';

  final LocalStore _store;

  /// Kết nối tới cloud; bằng `null` khi app chạy chế độ local/demo (không bật Firebase).
  final RemoteStore? _remote;

  /// Bộ sinh mã ngẫu nhiên UUID v4 để khóa hàng đợi không bao giờ trùng nhau.
  final _uuid = const Uuid();

  /// Hàm lấy `uid` của tài khoản đang đăng nhập ngay tại thời điểm gọi (`null` nếu
  /// đang là khách hoặc đã đăng xuất). Nếu test không truyền (`null`) thì cho phép gửi hết.
  final String? Function()? _session;

  /// Thời gian chờ tối đa cho 1 lệnh ghi lên cloud (mặc định 10 giây).
  /// Lý do bắt buộc có timeout: khi mất mạng, lệnh `set()` thường của Firestore
  /// không ném lỗi mà treo mãi chờ có mạng lại; không có timeout sẽ treo cả hàng đợi.
  /// (Riêng lệnh có `merge` chạy bằng transaction sẽ báo lỗi ngay khi offline.)
  final Duration writeTimeout;

  /// Bảng ánh xạ tên collection -> hàm gộp riêng (ví dụ `'words': SavedWord.mergeJson`).
  /// Với collection không khai báo ở đây: khi gửi sẽ ghi đè cloud, khi tải về
  /// sẽ dùng hàm [resolve] mặc định (bản nào `updatedAt` mới hơn thì thắng).
  final Map<String, DocMerge> _mergers;

  /// Cơ chế chống chạy chồng chéo (single-flight):
  /// - `_running`: Future của lượt flush đang chạy hiện tại.
  /// - `_next`: Future của duy nhất 1 lượt kế tiếp đang xếp hàng chờ `_running` xong.
  /// - `_nextUid`: tài khoản cần đồng bộ cho lượt kế tiếp.
  Future<int>? _running;
  Future<int>? _next;
  String? _nextUid;

  /// Tập các khóa thao tác đã gửi đi nhưng bị quá giờ (timeout) nên chưa biết
  /// máy chủ đã nhận hay chưa. Dùng để không gửi trùng lặp khi request cũ còn treo.
  final _unanswered = <String>{};

  /// `true` nếu ứng dụng đang bật đồng bộ cloud (có `RemoteStore`).
  bool get isEnabled => _remote != null;

  /// Lấy `uid` tài khoản hiện tại từ phiên đăng nhập.
  String? get account => _session?.call();

  // ====================================================== 1. XẾP HÀNG ĐỢI

  /// Đưa một thao tác ghi ([path], [data]) vào hàng đợi bền vững trong Hive.
  /// Nếu đang chạy chế độ local (`_remote == null`) thì bỏ qua ngay.
  Future<void> enqueue(String path, Map<String, dynamic> data) async {
    if (_remote == null) return;

    // Tạo khóa gồm: [timestamp micro giây đệm 20 chữ số 0] + "_" + [UUID].
    // Nhờ đệm đủ 20 chữ số 0 ở đầu, sắp xếp theo bảng chữ cái (lexicographical sort)
    // đảm bảo đúng 100% thứ tự thời gian thao tác từ cũ đến mới; UUID tránh trùng key
    // nếu 2 thao tác xảy ra trong cùng 1 micro giây.
    final createdAt = DateTime.now().microsecondsSinceEpoch;
    final key = '${createdAt.toString().padLeft(20, '0')}_${_uuid.v4()}';

    final author = account;
    await _store.put(pendingBox, key, {
      'path': path,
      'data': data,
      // Đường dẫn riêng (`users/{uid}/...`) đã chứa sẵn uid chủ sở hữu.
      // Đường dẫn dùng chung (như `songs/{id}` do admin sửa) không có uid trong path,
      // nên phải ghi thêm trường `'by'` để biết ai tạo thao tác này.
      if (author != null && ownerOf(path) == null) 'by': author,
    });
  }

  // ================================================ 2. KIỂM TRA QUYỀN SỞ HỮU

  /// Tách `uid` chủ sở hữu từ đường dẫn tài liệu:
  /// - `users/u1/words/star` -> trả về `'u1'`.
  /// - `songs/happy-day` (dữ liệu chung) -> trả về `null`.
  static String? ownerOf(String path) {
    final parts = path.split('/');
    return parts.length >= 2 && parts.first == 'users' ? parts[1] : null;
  }

  /// Xác định lượt đồng bộ hiện tại có được phép gửi không và gửi cho `uid` nào.
  /// Trả về record `(send: false, ...)` nếu đã đăng xuất hoặc [uid] yêu cầu khác
  /// với tài khoản đang đăng nhập thực tế (tránh phiên B gửi nhầm dữ liệu của A).
  ({bool send, String? uid}) _target(String? uid) {
    final session = _session;
    // Nếu không cài `_session` (thường ở unit test đơn giản) thì cho gửi trực tiếp.
    if (session == null) return (send: true, uid: uid);

    final current = session();
    final signedOut = current == null;
    final otherAccount = uid != null && uid != current;
    if (signedOut || otherAccount) return (send: false, uid: uid);
    return (send: true, uid: current);
  }

  /// Kiểm tra một thao tác [op] trong hàng đợi có thuộc quyền gửi của [uid] không.
  /// Chủ sở hữu được lấy từ đường dẫn (`ownerOf`) hoặc trường `'by'` (nếu là đường dẫn chung).
  static bool _sendableBy(Map<String, dynamic> op, String? uid) {
    if (uid == null) return true;
    final owner = ownerOf(op['path'] as String) ?? op['by'] as String?;
    // Chỉ cho gửi nếu thao tác không gắn chủ cũ (`owner == null`) hoặc trùng đúng `uid`.
    return owner == null || owner == uid;
  }

  /// Đếm số thao tác đang nằm chờ trong hàng đợi thuộc về tài khoản đang đăng nhập.
  /// Số này hiển thị ở màn hình Cài đặt để người dùng biết còn bao nhiêu thay đổi chưa sync.
  Future<int> pendingCount({String? uid}) async {
    if (_remote == null) return 0;
    final target = _target(uid);
    if (!target.send) return 0;
    return (await _store.entries(pendingBox)).values
        .where((op) => _sendableBy(op, target.uid))
        .length;
  }

  // ======================================================= 3. GỬI LÊN CLOUD

  /// Gửi các thao tác chờ lên cloud và trả về số thao tác đã gửi thành công.
  ///
  /// Cơ chế gộp hàng đợi chạy (single-flight + coalesce):
  /// - Tại một thời điểm chỉ có tối đa 1 lượt `_flushOnce` chạy thật.
  /// - Nếu đang có lượt chạy (`_running != null`) mà có nhiều lời gọi `flush()` mới
  ///   (vd: vừa lưu 3 từ liên tiếp), chúng không chạy song song gây loạn thứ tự và
  ///   cũng không bị bỏ qua, mà dùng chung MỘT lượt kế tiếp (`_next`) chạy ngay khi
  ///   lượt hiện tại kết thúc.
  Future<int> flush({String? uid}) {
    if (_remote == null) return Future.value(0);

    // Đã có sẵn 1 lượt kế tiếp đang chờ -> cập nhật uid mới nhất và dùng chung Future đó.
    final next = _next;
    if (next != null) {
      _nextUid = uid;
      return next;
    }

    // Chưa có lượt nào chạy -> chạy ngay lập tức.
    final running = _running;
    if (running == null) return _start(uid);

    // Đang có lượt chạy -> gắn lịch 1 lượt `_next` nối tiếp sau khi `running` xong
    // (dù `running` thành công hay ném lỗi thì vẫn tiếp tục chạy lượt mới).
    _nextUid = uid;
    return _next = running.then<void>((_) {}, onError: (Object _) {}).then((_) {
      _next = null;
      return _start(_nextUid);
    });
  }

  /// Khởi chạy một lượt [_flushOnce], lưu tham chiếu vào [_running] và tự dọn
  /// [_running] về `null` khi lượt đó kết thúc.
  Future<int> _start(String? uid) {
    final run = _flushOnce(uid);
    _running = run;
    // Dùng `identical(_running, run)` để chỉ xóa đúng tham chiếu của chính lượt này.
    run.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(_running, run)) _running = null;
    });
    return run;
  }

  /// Thực thi một lượt quét hàng đợi `pending_ops` theo thứ tự từ cũ đến mới.
  Future<int> _flushOnce(String? uid) async {
    final remote = _remote!;
    final target = _target(uid);
    if (!target.send) return 0;

    final ops = await _store.entries(pendingBox);
    // Tập các `path` đang bị giữ lại trong lượt này: nếu 1 thao tác cũ trên `path`
    // chưa gửi được (khác tài khoản hoặc lỗi dữ liệu chung), mọi thao tác mới hơn
    // trên cùng `path` cũng phải chờ, tránh bản cũ về sau lại ghi đè bản mới.
    final held = <String>{};
    var pushed = 0;

    // Sắp xếp khóa tăng dần = đúng thứ tự thời gian enqueue (FIFO).
    for (final key in ops.keys.toList()..sort()) {
      final op = ops[key]!;
      final path = op['path'] as String;

      // Bước 1: kiểm tra quyền gửi và thứ tự theo từng tài liệu.
      // Nếu không thuộc tài khoản hiện tại -> đánh dấu `held` và bỏ qua (giữ nguyên trong Hive).
      if (held.contains(path)) continue;
      if (!_sendableBy(op, target.uid)) {
        held.add(path);
        continue;
      }

      // Bước 2: tránh gửi trùng lặp thao tác đã quá giờ nhưng chưa có phản hồi cuối.
      // Dừng vòng lặp (`break`) để giữ thứ tự ghi.
      if (_unanswered.contains(key)) break;
      // Kiểm tra lại trong Hive: nếu thao tác này vừa được xác nhận muộn và xóa bởi
      // `_awaitLate` trong lúc vòng lặp đang chạy thì bỏ qua, không gửi lại.
      if (await _store.get(pendingBox, key) == null) continue;

      // Bước 3: kiểm tra lại phiên đăng nhập NGAY TRƯỚC khi gửi từng thao tác.
      // Nếu người dùng vừa đăng xuất hoặc đổi tài khoản giữa chừng -> dừng ngay.
      final current = _target(uid);
      if (!current.send || current.uid != target.uid) break;

      // Bước 4: gửi tài liệu lên cloud (kèm hàm gộp nếu collection có đăng ký merger)
      // và đặt giới hạn thời gian `writeTimeout` để không treo khi mất mạng.
      final write = remote.upsert(
        path,
        Map<String, dynamic>.from(op['data'] as Map),
        merge: _mergerFor(path, document: true),
      );
      try {
        await write.timeout(writeTimeout);
      } on TimeoutException {
        // Quá giờ: chuyển sang nghe kết quả ngầm bằng `_awaitLate` và dừng lượt hiện tại.
        _awaitLate(key, write);
        break;
      } catch (_) {
        // Xử lý lỗi mạng hoặc lỗi quyền:
        // - Nếu là dữ liệu chung (`ownerOf(path) == null`, vd: admin không có quyền sửa 1 bài):
        //   chỉ giữ lại riêng tài liệu đó để không chặn các dữ liệu cá nhân phía sau.
        // - Nếu là dữ liệu riêng của người dùng: dừng cả lượt, giữ nguyên trong hàng đợi chờ retry.
        if (ownerOf(path) == null) {
          held.add(path);
          continue;
        }
        break;
      }

      // Bước 5: máy chủ đã xác nhận thành công -> lúc này MỚI xóa khỏi hàng đợi.
      await _store.delete(pendingBox, key);
      pushed++;
    }
    return pushed;
  }

  /// Theo dõi ngầm một lệnh ghi [write] đã bị `TimeoutException`.
  /// - Ghi [key] vào `_unanswered` để các lượt flush sau không gửi lặp lại.
  /// - Nếu về sau lệnh ghi đó xác nhận thành công muộn: xóa khỏi Hive, gỡ khỏi
  ///   `_unanswered`, rồi gọi `flush()` để tiếp tục đẩy các thao tác phía sau.
  /// - Nếu về sau thất bại: chỉ gỡ khỏi `_unanswered` để lần đồng bộ kế tiếp thử lại
  ///   (không gọi `flush()` ngay để tránh vòng lặp retry vô hạn khi không có mạng).
  void _awaitLate(String key, Future<void> write) {
    _unanswered.add(key);
    write
        .then<void>(
          (_) async {
            try {
              await _store.delete(pendingBox, key);
            } finally {
              _unanswered.remove(key);
            }
            await flush();
          },
          onError: (Object _) => _unanswered.remove(key),
        )
        // Đánh dấu `.ignore()` vì đây là tác vụ chạy nền không có caller await.
        .ignore();
  }

  // ================================================== 4. TẢI VỀ VÀ GỘP (PULL)

  /// Tải các tài liệu thay đổi từ [collectionPath] trên máy chủ về [localBox] trong Hive.
  /// Trả về số lượng tài liệu trên máy thực sự được thêm mới hoặc cập nhật.
  Future<int> pull(String collectionPath, String localBox) async {
    final remote = _remote;
    if (remote == null) return 0;

    // Bước 1: đọc con trỏ thời gian máy chủ (`synced`) của lần pull thành công trước.
    // Lần đầu tiên chưa có con trỏ (`since == null`) -> tải toàn bộ collection.
    final metaKey = 'pull:$collectionPath';
    final since = (await _store.get(_metaBox, metaKey))?['synced'] as int?;

    // Bước 2: gọi máy chủ lấy các tài liệu có `syncedAt >= since`.
    // Nếu dữ liệu trả về không phải từ máy chủ (chỉ từ cache offline) -> ném lỗi ngay
    // để không gộp nhầm dữ liệu cũ và không dịch con trỏ sai.
    final fetch = await remote.fetchChangedSince(collectionPath, since);
    if (!fetch.fromServer) throw StaleRemoteReadException(collectionPath);

    // Bước 3: duyệt từng tài liệu tải về, cập nhật con trỏ và gộp vào Hive.
    // Nếu collection có hàm gộp riêng (vd: `words` -> `SavedWord.mergeJson`) thì dùng;
    // không có thì dùng hàm mặc định [resolve] (so sánh `updatedAt`).
    final merge = _mergerFor(collectionPath, document: false) ?? resolve;
    var changed = 0;
    var cursor = since ?? 0;
    for (final fetched in fetch.docs) {
      // Tạo bản sao để tháo trường `syncedAt` (metadata của server) trước khi lưu vào Hive.
      final doc = Map<String, dynamic>.from(fetched);
      final syncedAt = (doc.remove(RemoteStore.syncedAtField) as num?)?.toInt();
      // Dịch con trỏ lên mốc `syncedAt` lớn nhất gặp được trong đợt tải này.
      if (syncedAt != null && syncedAt > cursor) cursor = syncedAt;

      final id = doc['id'] as String;
      final local = await _store.get(localBox, id);
      // Nếu trên máy chưa có thì lấy thẳng `doc`; đã có thì gộp `local` với `doc`.
      final merged = local == null ? doc : merge(local, doc);
      // Chỉ ghi xuống Hive khi bản ghi mới hoặc dữ liệu thực sự khác bản cũ
      // (tránh phát sự kiện `watch()` thừa làm giao diện nháy/vẽ lại vô ích).
      if (local == null || !_sameData(merged, local)) {
        await _store.put(localBox, id, merged);
        changed++;
      }
    }

    // Bước 4: lưu mốc con trỏ mới vào box `_metaBox` để lần pull tiếp theo chỉ tải phần mới.
    await _store.put(_metaBox, metaKey, {'synced': cursor});
    return changed;
  }

  /// Chiến lược gộp mặc định (Last-Write-Wins):
  /// bản nào có `updatedAt` lớn hơn thì thắng; nếu bằng nhau thì giữ bản cục bộ [local].
  static Map<String, dynamic> resolve(
    Map<String, dynamic>? local,
    Map<String, dynamic> remote,
  ) {
    if (local == null) return remote;
    final localTime = (local['updatedAt'] as num?)?.toInt() ?? 0;
    final remoteTime = (remote['updatedAt'] as num?)?.toInt() ?? 0;
    return remoteTime > localTime ? remote : local;
  }

  /// Tìm hàm gộp ([DocMerge]) tương ứng với tên collection của [path].
  /// - Khi `document: true` (đường dẫn tài liệu như `users/u1/words/star`):
  ///   tên collection là phần tử áp chót (`parts.length - 2` -> `'words'`).
  /// - Khi `document: false` (đường dẫn collection như `users/u1/words`):
  ///   tên collection là phần tử cuối cùng (`parts.length - 1` -> `'words'`).
  DocMerge? _mergerFor(String path, {required bool document}) {
    final parts = path.split('/');
    final index = parts.length - (document ? 2 : 1);
    return index < 0 ? null : _mergers[parts[index]];
  }

  /// So sánh sâu (deep equality) hai cấu trúc dữ liệu JSON (Map, List, giá trị nguyên thủy).
  /// Dùng trong [pull] để kiểm tra dữ liệu sau khi gộp có khác dữ liệu đang lưu trong Hive không.
  static bool _sameData(Object? a, Object? b) {
    if (a is Map && b is Map) {
      return a.length == b.length &&
          a.keys.every((k) => b.containsKey(k) && _sameData(a[k], b[k]));
    }
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_sameData(a[i], b[i])) return false;
      }
      return true;
    }
    return a == b;
  }
}
