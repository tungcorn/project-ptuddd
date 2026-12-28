import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../../../core/cloud/firebase_services.dart';
import '../../songs/domain/song.dart';

// ============================================================================
// LƯU TRỮ LÂU DÀI TỆP NHẠC VÀ ẢNH BÌA DO ADMIN CHỌN (AdminMediaStore)
// ============================================================================
// Vấn đề thực tế trên Android/iOS:
//   Khi admin dùng FilePicker chọn tệp MP3 hoặc ảnh từ máy, đường dẫn trả về
//   thường nằm trong thư mục cache tạm của hệ điều hành và có thể bị xóa bất cứ
//   lúc nào. Nếu lưu thẳng đường dẫn đó vào bài hát thì lần sau mở app sẽ mất nhạc/ảnh.
// Giải pháp:
//   Bước 1: Sao chép tệp sang thư mục tài liệu bền vững của riêng ứng dụng:
//           `<documents>/admin_media/<songId>_<tên tệp>`.
//   Bước 2: Nếu có cấu hình Firebase Storage (`uploader != null`), tải tệp lên
//           cloud tại `songs/<songId>/<tên tệp>` và trả về URL tải về để mọi máy
//           cùng phát được.

class AdminMediaStore {
  /// - [uploader]: dịch vụ tải lên cloud (null nếu chưa bật Firebase Storage).
  /// - [documentsDir]: hàm lấy thư mục lưu trữ lâu dài (cho phép test truyền thư mục giả).
  AdminMediaStore({this.uploader, Future<Directory> Function()? documentsDir})
    : _documentsDir = documentsDir ?? getApplicationDocumentsDirectory;

  /// Null khi chạy local hoặc chưa bật Storage -> tệp chỉ lưu cục bộ trên máy.
  final CloudMediaUploader? uploader;

  /// Mặc định gọi `getApplicationDocumentsDirectory` của plugin `path_provider`.
  final Future<Directory> Function() _documentsDir;

  /// Nhận đường dẫn [ref] mà admin nhập/chọn và mã bài [songId];
  /// trả về đường dẫn cuối cùng (đường dẫn file trong app hoặc URL cloud) để lưu vào [Song].
  Future<String> persist(String ref, String songId) async {
    // Nếu `ref` là URL `https://...` hoặc asset có sẵn trong app (`assets/...`)
    // thì không phải tệp rời trên máy -> giữ nguyên, không cần sao chép.
    if (mediaKindOf(ref) != MediaKind.file) return ref;

    // Tiền tố `<songId>_` tránh 2 bài hát có tệp cùng tên (vd: `cover.jpg`) ghi đè nhau.
    final prefix = '${songId}_';
    // Tách lấy tên tệp gốc ở cuối đường dẫn (hỗ trợ cả dấu `\` của Windows và `/` của Android/Linux).
    final name = ref.split(RegExp(r'[\\/]')).last;
    final folder = Directory('${(await _documentsDir()).path}/admin_media');

    // Bước 1: kiểm tra xem tệp này đã từng được chép vào `admin_media` với đúng tiền tố
    // ở lần lưu trước chưa (tránh chép lặp thành `<songId>_<songId>_file.mp3`).
    final alreadyStored =
        name.startsWith(prefix) &&
        File(ref).parent.path.replaceAll('\\', '/').endsWith('/admin_media');
    var local = ref;
    if (!alreadyStored) {
      // Tạo thư mục `admin_media` nếu chưa tồn tại, rồi chép tệp vào đó.
      await folder.create(recursive: true);
      local = (await File(ref).copy('${folder.path}/$prefix$name')).path;
    }

    // Bước 2: nếu chưa bật Storage thì trả về đường dẫn cục bộ vừa lưu.
    final cloud = uploader;
    if (cloud == null) return local;
    // Bỏ tiền tố `<songId>_` khi đặt tên trên cloud vì đường dẫn cloud đã chia thư mục theo `songs/$songId/`.
    final remoteName = name.startsWith(prefix) ? name.substring(prefix.length) : name;
    return cloud.upload(local, 'songs/$songId/$remoteName');
  }
}
