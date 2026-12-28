import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ui/widgets.dart';
import '../../player/presentation/player_controller.dart';
import '../../songs/data/song_repository.dart';
import '../../songs/domain/lrc_parser.dart';
import '../../songs/domain/song.dart';
import '../domain/song_editor_logic.dart';

// ============================================================================
// MÀN HÌNH "KIỂM TRA LỜI ĐỒNG BỘ" (LyricsSyncPreviewScreen)
// ============================================================================
// Vai trò: cho phép admin nghe thử bài hát đang biên tập (chưa cần lưu) và
// căn chỉnh lại mốc thời gian LRC trực tiếp theo nhịp nhạc đang chạy.
//
// Cách dùng cho admin:
//   - Chạm một câu lời -> chọn câu đó và tua nhạc tới đầu câu.
//   - Khi nhạc chạy đúng tới đầu câu đang chọn -> bấm "Gán mốc" -> gọi
//     `retimeLine()` cập nhật timestamp câu đó rồi tự nhảy xuống câu kế tiếp.
//   - Khi bấm "Xong" hoặc nút Back -> dừng nhạc và trả [SyncPreviewResult]
//     (lời LRC mới + độ dài bài đo được) về cho `SongEditorScreen`.
//     Màn này KHÔNG tự ghi vào kho bài hát.

/// Kết quả trả về cho [SongEditorScreen] khi đóng màn kiểm tra đồng bộ.
class SyncPreviewResult {
  const SyncPreviewResult(this.lrcText, this.duration);

  /// Chuỗi LRC sau khi admin đã gán lại các mốc thời gian.
  final String lrcText;

  /// Tổng thời lượng bài hát do trình phát nhạc đọc được (bằng 0 nếu chưa tải kịp).
  final Duration duration;
}

class LyricsSyncPreviewScreen extends ConsumerStatefulWidget {
  const LyricsSyncPreviewScreen({super.key, required this.song});

  /// Đối tượng [Song] tạm thời dựng từ dữ liệu đang nhập trên form (chưa lưu).
  final Song song;

  @override
  ConsumerState<LyricsSyncPreviewScreen> createState() => _LyricsSyncPreviewScreenState();
}

class _LyricsSyncPreviewScreenState extends ConsumerState<LyricsSyncPreviewScreen> {
  late String _lrc = widget.song.lrcText ?? ''; // Văn bản LRC hiện tại (thay đổi mỗi lần bấm Gán mốc)
  late SongLyrics _lyrics; // Danh sách câu lời + bản dịch đã parse từ `_lrc` để hiển thị
  int _selected = 0; // Chỉ số câu đang được chọn để gán mốc tiếp theo
  bool _changed = false; // true nếu admin đã bấm gán mốc ít nhất 1 lần (hiện nhãn "Đã sửa")
  late final PlayerController _player; // Tham chiếu trực tiếp tới bộ điều khiển phát nhạc của M1

  /// Khởi tạo lời bài hát và mở phát thử bản nhạc tạm ngay khi vào màn hình.
  @override
  void initState() {
    super.initState();
    _rebuildLyrics();
    _player = ref.read(playerControllerProvider.notifier);

    // Tạo id tạm duy nhất gắn timestamp (`__preview_$now`):
    // Lý do: 1) `PlayerController.open` sẽ bỏ qua nếu id trùng bài đang mở sẵn;
    //        2) `SongRepository` cache lời theo id bài hát -> id mới ép nạp lại
    //           đúng tệp nhạc và lời nháp mới nhất từ form.
    final now = DateTime.now().millisecondsSinceEpoch;
    final temp = Song.fromJson({
      ...widget.song.toJson(),
      'id': '${widget.song.id}__preview_$now',
      'updatedAt': now,
    });
    // Dùng `Future.microtask` để gọi `open` ngay sau khi `initState` kết thúc
    // (tránh sửa trạng thái Riverpod provider ngay trong lúc widget đang khởi tạo).
    Future.microtask(() => _player.open(temp, autoplay: true));
  }

  /// Phân tích lại chuỗi `_lrc` hiện tại kết hợp bản dịch trong `widget.song`
  /// thành đối tượng [SongLyrics] để ListView vẽ lại các mốc thời gian mới.
  void _rebuildLyrics() {
    _lyrics = SongRepository.buildLyrics(
      widget.song.copyWith(lrcText: _lrc),
      LrcParser.parse(_lrc),
    );
  }

  // ------------------------------------------------------ Xử lý thao tác

  /// Xử lý nút "Gán mốc": đặt thời điểm bắt đầu của câu `_selected` thành vị trí
  /// phát nhạc hiện tại [position], giữ thứ tự tăng dần nhờ [retimeLine], rồi tự
  /// động chuyển con trỏ `_selected` xuống câu kế tiếp để admin gán liên tục.
  void _mark(Duration position) {
    if (_lyrics.lines.isEmpty) return;
    setState(() {
      _lrc = retimeLine(_lrc, _selected, position);
      _rebuildLyrics();
      _changed = true;
      // Tự nhảy xuống câu tiếp theo nếu chưa phải câu cuối cùng.
      if (_selected < _lyrics.lines.length - 1) _selected++;
    });
  }

  /// Xử lý khi admin chạm vào một dòng lời: chọn dòng [index] và tua nhạc về đúng đầu câu đó.
  void _select(int index) {
    setState(() => _selected = index);
    _player.seek(_lyrics.lines[index].start);
  }

  /// Tạm dừng nhạc, đóng màn hình và gửi [SyncPreviewResult] về `SongEditorScreen`.
  void _finish() {
    // Đọc độ dài bài hát mà trình phát đo được để form lưu lại vào `durationMs`.
    final duration = ref.read(playerControllerProvider).duration;
    _player.pause();
    Navigator.of(context).pop(SyncPreviewResult(_lrc, duration));
  }

  // ----------------------------------------------------------- Giao diện

  /// Dựng màn hình kiểm tra lời đồng bộ, bọc trong [PopScope] để chặn hành vi
  /// thoát mặc định và luôn đi qua [_finish] khi bấm Back.
  @override
  Widget build(BuildContext context) {
    // Lắng nghe trạng thái phát nhạc (vị trí hiện tại, tổng thời lượng, đang phát/dừng, lỗi).
    final player = ref.watch(playerControllerProvider);
    return PopScope(
      // `canPop: false` bắt sự kiện nút Back hệ thống / mũi tên quay lại trên AppBar
      // để luôn gọi `_finish()` trả lại `_lrc` đã căn, không làm mất công chỉnh sửa.
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _finish();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Kiểm tra lời đồng bộ'),
          actions: [TextButton(onPressed: _finish, child: const Text('Xong'))],
        ),
        body: Column(
          children: [
            // Nếu không mở được tệp nhạc / URL lỗi -> hiện banner báo lỗi ở trên cùng.
            if (player.error != null) _errorBanner(player.error!),
            // Hiện thanh tiến độ chạy ngang khi trình phát đang nạp âm thanh.
            if (player.loading) const LinearProgressIndicator(),
            // Dòng hướng dẫn ngắn cho admin cách thao tác chọn câu & gán mốc.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                'Đánh dấu thời gian: chạm một câu để chọn và tua tới câu đó. Khi nhạc đến đầu câu đã chọn, '
                'nhấn "Gán mốc" để đặt lại thời gian (tự chuyển sang câu tiếp theo).',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            // Danh sách các câu lời tự tô sáng theo vị trí nhạc hiện tại.
            Expanded(child: _lineList(player.position)),
            // Thanh điều khiển phát/dừng, thời gian và nút "Gán mốc" ở đáy màn hình.
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: _controls(player),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Banner thông báo lỗi phát nhạc (vd: sai URL hoặc tệp hỏng) kèm nút Đóng nhanh.
  Widget _errorBanner(String error) => MaterialBanner(
    content: Text(error),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(SyncPreviewResult(_lrc, Duration.zero)),
        child: const Text('Đóng'),
      ),
    ],
  );

  /// Danh sách tất cả dòng lời LRC:
  /// - Câu đang hát tại [position] (tìm bằng `LrcParser.activeIndex`): in đậm + màu nhấn `primary`.
  /// - Câu đang được admin chọn (`_selected`): tô nền `secondaryContainer`.
  Widget _lineList(Duration position) {
    final theme = Theme.of(context);
    final lines = _lyrics.lines;
    if (lines.isEmpty) {
      return const EmptyState(icon: Icons.lyrics_outlined, title: 'Chưa có dòng lời nào');
    }
    // Tìm chỉ số câu đang vang lên tại thời điểm `position` của bài hát.
    final playing = LrcParser.activeIndex(_lyrics.starts, position);
    return ListView.builder(
      itemCount: lines.length,
      itemBuilder: (context, i) {
        final line = lines[i];
        return ListTile(
          key: ValueKey('preview_line_$i'),
          selected: i == _selected,
          selectedTileColor: theme.colorScheme.secondaryContainer,
          // Hiển thị mốc timestamp `[mm:ss.xx]` bên trái; `tabularFigures` giữ các chữ số đều chiều ngang.
          leading: Text(
            LrcParser.format(line.start),
            style: theme.textTheme.labelSmall?.copyWith(
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          title: Text(
            line.en,
            style: TextStyle(
              fontWeight: i == playing ? FontWeight.w700 : FontWeight.normal,
              color: i == playing ? theme.colorScheme.primary : null,
            ),
          ),
          subtitle: line.vi.isEmpty ? null : Text(line.vi),
          onTap: () => _select(i),
        );
      },
    );
  }

  /// Thanh điều khiển dưới đáy gồm: nút Phát/Tạm dừng, bộ đếm thời gian + trạng thái
  /// "Đã sửa" xếp dọc (co giãn bằng `Expanded` để không tràn ngang trên màn hình hẹp 360px),
  /// và nút "Gán mốc câu N".
  Widget _controls(PlayerState player) {
    final theme = Theme.of(context);
    return Row(
      children: [
        IconButton.filledTonal(
          tooltip: player.playing ? 'Tạm dừng' : 'Phát',
          onPressed: player.loading ? null : _player.togglePlay,
          icon: Icon(player.playing ? Icons.pause : Icons.play_arrow),
        ),
        const SizedBox(width: 8),
        // Bọc trong `Expanded` + `Column` xếp dọc để hiển thị gọn trên màn hình nhỏ (360x640).
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${formatDuration(player.position)} / ${formatDuration(player.duration)}',
                style: theme.textTheme.bodyMedium,
              ),
              if (_changed)
                Text('Đã sửa', style: TextStyle(color: theme.colorScheme.tertiary)),
            ],
          ),
        ),
        const SizedBox(width: 8),
        FilledButton.icon(
          key: const ValueKey('mark_time'),
          onPressed: _lyrics.lines.isEmpty ? null : () => _mark(player.position),
          icon: const Icon(Icons.timer_outlined),
          label: Text('Gán mốc câu ${_selected + 1}'),
        ),
      ],
    );
  }
}
