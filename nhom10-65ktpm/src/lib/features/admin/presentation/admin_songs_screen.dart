import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/providers.dart';
import '../../../core/router.dart';
import '../../../core/ui/widgets.dart';
import '../../songs/domain/song.dart';

// ============================================================================
// MÀN HÌNH QUẢN LÝ DANH SÁCH BÀI HÁT CHO QUẢN TRỊ VIÊN (AdminSongsScreen)
// ============================================================================
// - Chỉ tài khoản có quyền `user.isAdmin == true` mới vào được; người học
//   thường nếu mở trực tiếp sẽ bị chặn bằng màn hình khóa.
// - Khác với thư viện của người học: màn này đọc `allSongsProvider` nên hiện
//   TOÀN BỘ bài hát kể cả bài đang ẩn (`hidden == true`).
// - Chức năng: tìm kiếm nhanh, bật/tắt ẩn bài hát (không xóa mất dữ liệu),
//   bấm vào bài để mở form sửa (`SongEditorScreen`), bấm FAB để thêm bài mới.

class AdminSongsScreen extends ConsumerStatefulWidget {
  const AdminSongsScreen({super.key});

  @override
  ConsumerState<AdminSongsScreen> createState() => _AdminSongsScreenState();
}

class _AdminSongsScreenState extends ConsumerState<AdminSongsScreen> {
  String _query = ''; // Từ khóa admin đang gõ trong ô tìm kiếm
  final Set<String> _busy = {}; // Tập id các bài đang lưu trạng thái ẩn/hiện (để hiện vòng xoay riêng từng dòng)

  /// Kiểm tra bài hát [s] có khớp với từ khóa `_query` không
  /// (so theo tên bài, ca sĩ, đúng trình độ CEFR, hoặc từ khóa của bài).
  bool _matches(Song s) {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return true;
    return s.title.toLowerCase().contains(q) ||
        s.artist.toLowerCase().contains(q) ||
        s.level.toLowerCase() == q ||
        s.keywords.any((k) => k.toLowerCase().contains(q));
  }

  /// Đảo trạng thái ẩn/hiện của [song] và lưu xuống `SongRepository`.
  /// Thiết kế ẩn mềm (đổi cờ `hidden`) thay vì xóa cứng để không làm hỏng
  /// ngữ cảnh câu hát/lịch sử học của người học đã từng lưu từ ở bài này.
  Future<void> _toggleHidden(Song song) async {
    // Đánh dấu riêng dòng này đang xử lý để hiện CircularProgressIndicator thay cho nút mắt.
    setState(() => _busy.add(song.id));
    try {
      await ref.read(songRepositoryProvider).save(song.copyWith(hidden: !song.hidden));
      showMessage(song.hidden ? 'Đã hiện "${song.title}"' : 'Đã ẩn "${song.title}"');
    } catch (e) {
      showMessage('Không cập nhật được: $e');
    } finally {
      if (mounted) setState(() => _busy.remove(song.id));
    }
  }

  // ----------------------------------------------------------- Giao diện

  /// Kiểm tra quyền admin trước, sau đó mới hiển thị danh sách bài hát và nút thêm mới.
  @override
  Widget build(BuildContext context) {
    final appBar = AppBar(title: const Text('Quản lý bài hát'));

    // Lớp bảo vệ 1: trạng thái đăng nhập chưa nạp xong -> hiện màn hình chờ.
    if (ref.watch(authStateProvider) is AsyncLoading) {
      return Scaffold(appBar: appBar, body: const LoadingView());
    }
    // Lớp bảo vệ 2: chưa đăng nhập hoặc không phải admin -> chặn truy cập.
    final user = ref.watch(currentUserProvider);
    if (user == null || !user.isAdmin) {
      return Scaffold(
        appBar: appBar,
        body: const EmptyState(
          icon: Icons.lock_outline,
          title: 'Chỉ quản trị viên nội dung mới truy cập được',
        ),
      );
    }

    // Theo dõi toàn bộ danh sách bài hát (bao gồm bài ẩn).
    final songs = ref.watch(allSongsProvider);
    return Scaffold(
      appBar: appBar,
      // Nút nổi mở màn thêm bài mới (`editSong(null)` tương ứng `songId == null`).
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push(Routes.editSong(null)),
        icon: const Icon(Icons.add),
        label: const Text('Thêm bài hát'),
      ),
      body: Column(
        children: [
          _searchField(),
          Expanded(
            child: songs.when(
              loading: () => const LoadingView(),
              // Nếu tải lỗi, nút "Thử lại" gọi `ref.invalidate` để ép provider tải lại.
              error: (e, _) => ErrorView(error: e, onRetry: () => ref.invalidate(allSongsProvider)),
              data: _songList,
            ),
          ),
        ],
      ),
    );
  }

  /// Ô nhập từ khóa lọc nhanh danh sách bài hát.
  Widget _searchField() => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: TextField(
      decoration: const InputDecoration(
        prefixIcon: Icon(Icons.search),
        hintText: 'Tìm theo tên, ca sĩ, từ khóa, trình độ',
      ),
      onChanged: (v) => setState(() => _query = v),
    ),
  );

  /// Danh sách bài hát sau khi áp dụng bộ lọc `_matches`, kèm dòng thống kê tổng ở đầu.
  Widget _songList(List<Song> all) {
    final shown = all.where(_matches).toList();
    final hiddenCount = all.where((s) => s.hidden).length;
    if (shown.isEmpty) {
      return const EmptyState(
        icon: Icons.search_off,
        title: 'Không có bài hát phù hợp',
      );
    }
    return ListView.builder(
      // Chừa khoảng trống đáy 88px để bài cuối không bị nút nổi "Thêm bài hát" che mất.
      padding: const EdgeInsets.only(bottom: 88),
      // `shown.length + 1`: phần tử i = 0 là dòng thống kê, i >= 1 là bài hát thứ `i - 1`.
      itemCount: shown.length + 1,
      itemBuilder: (context, i) {
        if (i > 0) return _songTile(shown[i - 1]);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
          child: Text(
            '${all.length} bài hát · $hiddenCount đang ẩn',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        );
      },
    );
  }

  /// Một dòng bài hát trong danh sách quản trị: ảnh bìa (làm mờ nếu đang ẩn),
  /// tên bài, huy hiệu trình độ + nhãn "Đang ẩn", ca sĩ và nút mắt để ẩn/hiện nhanh.
  Widget _songTile(Song s) => ListTile(
    key: ValueKey('admin_song_${s.id}'),
    // Giảm độ đậm ảnh bìa xuống 40% khi bài đang ẩn để admin nhìn lướt phân biệt ngay.
    leading: Opacity(
      opacity: s.hidden ? 0.4 : 1,
      child: SongCover(song: s, size: 48, radius: 8),
    ),
    title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
    subtitle: Row(
      children: [
        LevelBadge(s.level),
        const SizedBox(width: 6),
        if (s.hidden) ...[_hiddenBadge(), const SizedBox(width: 6)],
        Expanded(
          child: Text(s.artist, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    ),
    // Nếu bài này đang gọi `_toggleHidden` -> hiện vòng xoay; ngược lại -> hiện nút mắt.
    trailing: _busy.contains(s.id)
        ? const SizedBox.square(
            dimension: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : IconButton(
            key: ValueKey('toggle_hidden_${s.id}'),
            tooltip: s.hidden ? 'Hiện bài hát' : 'Ẩn bài hát',
            icon: Icon(s.hidden ? Icons.visibility_off_outlined : Icons.visibility_outlined),
            onPressed: () => _toggleHidden(s),
          ),
    // Chạm vào dòng bài hát -> mở màn biên tập để sửa chi tiết bài `s.id`.
    onTap: () => context.push(Routes.editSong(s.id)),
  );

  /// Nhãn màu đỏ nhỏ "Đang ẩn" hiển thị cạnh trình độ CEFR của bài bị ẩn.
  Widget _hiddenBadge() {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        'Đang ẩn',
        style: TextStyle(fontSize: 12, color: colors.onErrorContainer),
      ),
    );
  }
}
