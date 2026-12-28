import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';
import '../../../core/ui/widgets.dart';
import '../../songs/domain/lrc_parser.dart';
import '../../songs/domain/song.dart';
import '../data/admin_media_store.dart';
import '../domain/song_editor_logic.dart';
import 'lyrics_sync_preview_screen.dart';

// ============================================================================
// MÀN HÌNH FORM THÊM / SỬA BÀI HÁT CHO QUẢN TRỊ VIÊN (SongEditorScreen)
// ============================================================================
// Dùng chung cho cả 2 chế độ:
//   - Thêm bài mới : `songId == null`
//   - Sửa bài cũ   : `songId != null` -> gọi `_load()` đọc bài cũ điền lên form.
//
// Luồng làm việc tổng quát:
//   1) `_load()` (nếu sửa) -> `_fillForm()` điền dữ liệu cũ vào các controller.
//   2) Admin nhập thông tin, chọn tệp nhạc/ảnh/LRC (`_pickAudio`, `_pickCover`, `_pickLrc`).
//      Mỗi khi ô lời LRC đổi, `_syncTranslations()` tự động thêm/bớt số ô dịch tương ứng.
//   3) Bấm "Kiểm tra lời đồng bộ" -> `_openPreview()` mở `LyricsSyncPreviewScreen`
//      nghe thử và nhận lại LRC đã căn mốc + thời lượng bài hát.
//   4) Bấm "Lưu" -> `_save()` kiểm tra hợp lệ (`validateDraft`), tạo id nếu mới,
//      lưu tệp lâu dài qua `AdminMediaStore`, rồi gọi `SongRepository.save()`.
//
// Bố cục file: nửa trên là logic/trạng thái, nửa dưới là các hàm dựng từng khối UI.

class SongEditorScreen extends ConsumerStatefulWidget {
  const SongEditorScreen({super.key, this.songId});

  /// Mã bài hát cần sửa; nếu bằng `null` thì form mở ở chế độ "Thêm bài hát mới".
  final String? songId;

  @override
  ConsumerState<SongEditorScreen> createState() => _SongEditorScreenState();
}

class _SongEditorScreenState extends ConsumerState<SongEditorScreen> {
  // Khóa điều khiển Form để gọi `_formKey.currentState?.validate()` kiểm tra tất cả ô nhập.
  final _formKey = GlobalKey<FormState>();

  // Các controller giữ nội dung văn bản của từng ô nhập liệu.
  final _title = TextEditingController();
  final _artist = TextEditingController();
  final _license = TextEditingController();
  final _keywords = TextEditingController();
  final _audio = TextEditingController();
  final _cover = TextEditingController();
  final _lrc = TextEditingController();

  /// Danh sách controller ô dịch tiếng Việt: luôn duy trì độ dài bằng đúng `_lines.length`
  /// (phần tử thứ `i` là bản dịch của dòng lời `_lines[i]`).
  final List<TextEditingController> _translations = [];
  List<LrcLine> _lines = const []; // Các dòng lời hợp lệ vừa parse từ `_lrc.text`

  // Các lựa chọn dạng chip / dropdown / công tắc.
  String _level = cefrLevels.first;
  final Set<String> _topics = {};
  String _genre = genreLabels.keys.first;
  bool _hidden = false;

  Song? _base; // Lưu bản gốc bài hát khi đang sửa (`null` nếu đang thêm bài mới)
  bool _loading = false; // true khi đang nạp bài hát cũ từ kho
  String? _loadError; // Chuỗi lỗi nếu nạp bài cũ thất bại
  bool _saving = false; // true khi đang chép tệp và lưu -> khóa nút chống bấm đúp
  Duration _detectedDuration = Duration.zero; // Độ dài bài đo được ở màn nghe thử

  /// Tiện ích kiểm tra form đang ở chế độ thêm mới (`true`) hay sửa bài cũ (`false`).
  bool get _isNew => widget.songId == null;

  /// Gắn listener theo dõi ô lời LRC; nếu đang sửa bài cũ thì bắt đầu tải dữ liệu bài đó.
  @override
  void initState() {
    super.initState();
    // Mỗi khi văn bản LRC thay đổi (do gõ, dán, nhập file hay nhận từ màn preview),
    // `_syncTranslations` lập tức đồng bộ lại số lượng ô bản dịch.
    _lrc.addListener(_syncTranslations);
    if (!_isNew) {
      _loading = true;
      _load();
    }
  }

  // -------------------------------------------------------- Mở và đóng form

  /// Tải thông tin bài hát cũ theo `widget.songId` cùng nội dung lời LRC để điền lên form.
  Future<void> _load() async {
    try {
      final repo = ref.read(songRepositoryProvider);
      final song = await repo.byId(widget.songId!);
      if (song == null) throw StateError('Không tìm thấy bài hát "${widget.songId}"');
      var lrc = '';
      try {
        // Đọc nguồn lời LRC (từ `lrcText` đã lưu hoặc đọc file asset `.lrc` ban đầu).
        lrc = await repo.lrcSource(song);
      } catch (_) {
        // Nếu tải lời gặp lỗi (ví dụ mất mạng với bài cũ), vẫn cho mở form để admin dán lại lời.
      }
      if (!mounted) return;
      _fillForm(song, lrc);
      setState(() => _loading = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = '$e';
        });
      }
    }
  }

  /// Điền toàn bộ dữ liệu từ bài gốc [song] và văn bản [lrc] vào các ô nhập trên form.
  void _fillForm(Song song, String lrc) {
    _base = song;
    _title.text = song.title;
    _artist.text = song.artist;
    _license.text = song.license;
    _keywords.text = song.keywords.join(', ');
    _audio.text = song.audio;
    _cover.text = song.cover ?? '';
    _level = cefrLevels.contains(song.level) ? song.level : cefrLevels.first;
    _topics
      ..clear()
      ..addAll(song.topics);
    _genre = song.genre;
    _hidden = song.hidden;
    // Quan trọng: gán `_lrc.text` TRƯỚC khi điền bản dịch, vì thao tác này kích hoạt
    // ngay `_syncTranslations()` tạo ra đủ `_lines.length` ô `_translations`.
    _lrc.text = lrc;
    final tr = resizeTranslations(song.translations, _lines.length);
    for (var i = 0; i < tr.length; i++) {
      _translations[i].text = tr[i];
    }
  }

  /// Listener chạy mỗi khi nội dung `_lrc` thay đổi:
  /// parse lại các dòng lời hợp lệ, rồi thêm mới hoặc giải phóng bớt `TextEditingController`
  /// trong `_translations` sao cho số ô dịch luôn khớp đúng số dòng lời.
  void _syncTranslations() {
    final lines = LrcParser.parse(_lrc.text).lines;
    final n = lines.length;
    while (_translations.length < n) {
      _translations.add(TextEditingController());
    }
    while (_translations.length > n) {
      // Bắt buộc gọi `.dispose()` cho controller thừa để tránh rò rỉ bộ nhớ.
      _translations.removeLast().dispose();
    }
    setState(() => _lines = lines);
  }

  /// Giải phóng toàn bộ `TextEditingController` (cả cố định lẫn động) khi thoát màn hình.
  @override
  void dispose() {
    for (final c in [
      _title,
      _artist,
      _license,
      _keywords,
      _audio,
      _cover,
      _lrc,
      ..._translations,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Gom toàn bộ giá trị đang nhập trên form thành một đối tượng [SongDraft]
  /// để đưa đi kiểm tra hợp lệ (`validateDraft`), nghe thử hoặc lưu.
  SongDraft _draft() => SongDraft(
    title: _title.text,
    artist: _artist.text,
    level: _level,
    // Giữ thứ tự chuẩn của `topicLabels`, đồng thời giữ lại các chủ đề lạ (nếu bài cũ có).
    topics: topicLabels.keys.where(_topics.contains).toList()
      ..addAll(_topics.where((t) => !topicLabels.containsKey(t))),
    genre: _genre,
    license: _license.text,
    keywords: parseKeywords(_keywords.text),
    audio: _audio.text.trim(),
    cover: _cover.text.trim(),
    lrcText: _lrc.text,
    translations: [for (final c in _translations) c.text.trim()],
    hidden: _hidden,
  );

  // ------------------------------------------------------------ Chọn tệp

  /// Hàm dùng chung mở hộp thoại chọn tệp của thiết bị (`FilePicker`) theo [type].
  /// Trả về đường dẫn tệp người dùng chọn, hoặc `null` nếu hủy / gặp lỗi.
  Future<String?> _pick(FileType type, {List<String>? extensions}) async {
    try {
      final files = await FilePicker.pickFiles(type: type, allowedExtensions: extensions);
      if (files.isEmpty) return null;
      final path = files.first.path;
      if (path == null) showMessage('Không đọc được tệp đã chọn');
      return path;
    } catch (e) {
      showMessage('Không mở được trình chọn tệp: $e');
      return null;
    }
  }

  /// Chọn tệp âm thanh từ máy và điền đường dẫn vào ô "Tệp nhạc".
  Future<void> _pickAudio() async {
    final path = await _pick(FileType.audio);
    if (path != null) setState(() => _audio.text = path);
  }

  /// Chọn tệp ảnh từ máy, điền vào ô "Ảnh bìa" và gọi `setState` để khung xem trước cập nhật ảnh ngay.
  Future<void> _pickCover() async {
    final path = await _pick(FileType.image);
    if (path != null) setState(() => _cover.text = path);
  }

  /// Chọn tệp `.lrc` hoặc `.txt`, đọc toàn bộ nội dung văn bản vào ô `_lrc`
  /// (tự động kéo theo `_syncTranslations` sinh các ô dịch).
  Future<void> _pickLrc() async {
    final path = await _pick(FileType.custom, extensions: const ['lrc', 'txt']);
    if (path == null) return;
    try {
      final text = await File(path).readAsString();
      _lrc.text = text;
      if (LrcParser.parse(text).lines.isEmpty) {
        showMessage('Tệp không có dòng LRC hợp lệ');
      }
    } catch (e) {
      showMessage('Không đọc được tệp LRC: $e');
    }
  }

  // --------------------------------------------------- Nghe thử và lưu

  /// Mở màn [LyricsSyncPreviewScreen] để admin nghe thử và gán mốc thời gian lời.
  /// Khi màn preview đóng, nếu có thay đổi LRC hoặc đo được độ dài bài hát thì cập nhật ngược vào form.
  Future<void> _openPreview() async {
    final d = _draft();
    // Cần có ít nhất đường dẫn nhạc hợp lệ và lời LRC hợp lệ mới nghe thử được.
    final problem =
        mediaRefError(d.audio, required: true, label: 'tệp nhạc') ?? lrcError(d.lrcText);
    if (problem != null) {
      showMessage(problem);
      return;
    }
    // Dựng đối tượng Song tạm từ dữ liệu hiện tại của form.
    final temp = d.toSong(
      _base?.id ?? (slugify(d.title)),
      base: _base,
      durationMs: _base?.durationMs ?? 0,
    );
    // Đẩy sang màn kiểm tra đồng bộ và chờ nhận kết quả `SyncPreviewResult`.
    final result = await Navigator.of(context).push<SyncPreviewResult>(
      MaterialPageRoute(builder: (_) => LyricsSyncPreviewScreen(song: temp)),
    );
    if (result == null || !mounted) return;
    // Ghi nhận độ dài bài hát đo được để lưu vào `durationMs` khi bấm Lưu.
    if (result.duration > Duration.zero) _detectedDuration = result.duration;
    // Nếu admin có căn lại mốc thời gian -> cập nhật ô `_lrc` và thông báo.
    if (result.lrcText != _lrc.text) {
      _lrc.text = result.lrcText;
      showMessage('Đã cập nhật mốc thời gian lời bài hát');
    }
  }

  /// Hộp thoại hỏi lại admin khi form chỉ có cảnh báo (vd: còn vài câu chưa nhập bản dịch).
  Future<bool> _confirm(String message) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Lưu bài hát?'),
          content: Text(message),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Quay lại')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Vẫn lưu')),
          ],
        ),
      ) ??
      false;

  /// Quy trình 4 bước lưu bài hát:
  /// 1) Kiểm tra form & logic (`validateDraft`); dừng nếu có lỗi, hỏi xác nhận nếu có cảnh báo.
  /// 2) Xác định mã bài hát: sửa bài cũ giữ nguyên id, thêm bài mới sinh id không trùng.
  /// 3) Lưu tệp nhạc và ảnh bìa sang thư mục bền vững / cloud bằng [AdminMediaStore].
  /// 4) Ghi bài hát xuống `SongRepository` (Hive + hàng đợi đồng bộ cloud) rồi quay về danh sách.
  Future<void> _save() async {
    if (_saving) return;

    // Bước 1: chạy cả validator hiển thị đỏ trên từng ô lẫn kiểm tra tổng thể `validateDraft`.
    final formOk = _formKey.currentState?.validate() ?? false;
    final draft = _draft();
    final check = validateDraft(draft);
    if (!formOk || !check.ok) {
      showMessage(check.errors.isEmpty ? 'Vui lòng kiểm tra lại các trường' : check.errors.first);
      return;
    }
    // Nếu có cảnh báo (vd: còn câu chưa dịch) và admin chọn "Quay lại" -> dừng lưu.
    if (check.warnings.isNotEmpty &&
        !await _confirm(
          '${check.warnings.join('\n')}.\nNgười học sẽ không thấy nghĩa của các câu này.',
        )) {
      return;
    }

    setState(() => _saving = true);
    try {
      final repo = ref.read(songRepositoryProvider);
      final base = _base;

      // Bước 2: bài cũ giữ nguyên id để cập nhật đúng bản ghi; bài mới tạo id duy nhất.
      final id = base?.id ?? newSongId(draft.title, (await repo.allSongs()).map((s) => s.id));

      // Bước 3: sao chép tệp cục bộ ra khỏi vùng cache tạm (và tải lên Storage nếu bật).
      final media = AdminMediaStore(uploader: ref.read(mediaUploaderProvider));
      final audio = await media.persist(draft.audio, id);
      final cover = draft.cover.isEmpty ? '' : await media.persist(draft.cover, id);

      // Bước 4: dựng đối tượng Song hoàn chỉnh rồi lưu vào kho (ghi Hive -> enqueue sync).
      final song = draft
          .withMedia(audio: audio, cover: cover)
          .toSong(id, base: base, durationMs: _durationMs(draft));
      final saved = await repo.save(song);
      _base = saved;
      showMessage(
        saved.hidden ? 'Đã lưu "${saved.title}" (đang ẩn)' : 'Đã lưu và xuất bản "${saved.title}"',
      );
      if (mounted) await Navigator.of(context).maybePop();
    } catch (e) {
      showMessage('Lưu thất bại: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Xác định thời lượng `durationMs` lưu kèm bài hát:
  /// ưu tiên thời lượng thật vừa đo ở màn nghe thử -> kế tiếp giữ thời lượng cũ nếu
  /// admin không thay tệp nhạc khác -> ngược lại để 0 (sẽ tự cập nhật khi phát).
  int _durationMs(SongDraft draft) {
    if (_detectedDuration > Duration.zero) return _detectedDuration.inMilliseconds;
    final base = _base;
    if (base != null && base.audio == draft.audio) return base.durationMs;
    return 0;
  }

  // ----------------------------------------------------------- Giao diện

  /// Khoảng cách dọc chuẩn giữa các ô nhập liệu trong form.
  static const _gap = SizedBox(height: 12);

  /// Dựng giao diện form: kiểm tra quyền admin -> kiểm tra trạng thái tải -> hiển thị 4 phần form.
  @override
  Widget build(BuildContext context) {
    // Chặn truy cập nếu chưa nạp xong phiên đăng nhập hoặc không phải quản trị viên.
    if (ref.watch(authStateProvider) is AsyncLoading) {
      return _message('Quản lý bài hát', const LoadingView());
    }
    final user = ref.watch(currentUserProvider);
    if (user == null || !user.isAdmin) {
      return _message(
        'Quản lý bài hát',
        const EmptyState(
          icon: Icons.lock_outline,
          title: 'Chỉ quản trị viên nội dung mới truy cập được',
        ),
      );
    }

    final title = _isNew ? 'Thêm bài hát' : 'Sửa bài hát';
    if (_loading) return _message(title, const LoadingView());
    if (_loadError != null) return _message(title, ErrorView(error: _loadError!));

    return Scaffold(
      appBar: AppBar(title: Text(title), actions: _appBarActions()),
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ..._infoSection(), // Phần 1: Thông tin bài hát (tên, ca sĩ, trình độ, chủ đề...)
              ..._mediaSection(), // Phần 2: Tệp nhạc và ảnh bìa + xem trước ảnh
              ..._lyricsSection(), // Phần 3: Ô nhập lời LRC + mở tệp .lrc + nút kiểm tra đồng bộ
              ..._translationSection(), // Phần 4: Các ô bản dịch tiếng Việt khớp từng dòng lời
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _saving ? null : _save,
                icon: const Icon(Icons.save_outlined),
                label: Text(_hidden ? 'Lưu (đang ẩn)' : 'Lưu và xuất bản'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Khung Scaffold rút gọn dùng khi cần hiển thị trạng thái chờ, lỗi hoặc khóa quyền.
  Widget _message(String title, Widget body) =>
      Scaffold(appBar: AppBar(title: Text(title)), body: body);

  /// Hai nút hành động nhanh trên thanh AppBar: mở màn kiểm tra lời đồng bộ và nút Lưu.
  List<Widget> _appBarActions() => [
    IconButton(
      tooltip: 'Kiểm tra lời đồng bộ',
      onPressed: _saving ? null : _openPreview,
      icon: const Icon(Icons.play_circle_outline),
    ),
    TextButton(
      key: const ValueKey('save_song'),
      onPressed: _saving ? null : _save,
      child: _saving
          ? const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Text('Lưu'),
    ),
  ];

  /// Phần 1 của form: tên bài, ca sĩ, trình độ CEFR, chủ đề, thể loại, từ khóa,
  /// nguồn/giấy phép bản quyền và công tắc ẩn/hiện bài hát.
  List<Widget> _infoSection() {
    final text = Theme.of(context).textTheme;
    // Nếu bài cũ có mã thể loại ngoài danh sách mặc định, bổ sung tạm vào map để Dropdown không lỗi.
    final genres = {...genreLabels, if (!genreLabels.containsKey(_genre)) _genre: _genre};
    return [
      const SectionTitle('Thông tin bài hát'),
      TextFormField(
        key: const ValueKey('field_title'),
        controller: _title,
        decoration: const InputDecoration(labelText: 'Tên bài hát *'),
        validator: (v) => requiredText(v, 'tên bài hát'),
      ),
      _gap,
      TextFormField(
        key: const ValueKey('field_artist'),
        controller: _artist,
        decoration: const InputDecoration(labelText: 'Ca sĩ / tác giả *'),
        validator: (v) => requiredText(v, 'ca sĩ / tác giả'),
      ),
      _gap,
      // Chọn đơn 1 trình độ CEFR bằng nhóm ChoiceChip.
      Text('Trình độ', style: text.labelLarge),
      Wrap(
        spacing: 8,
        children: [
          for (final l in cefrLevels)
            ChoiceChip(
              label: Text(l),
              selected: _level == l,
              onSelected: (_) => setState(() => _level = l),
            ),
        ],
      ),
      _gap,
      // Chọn nhiều chủ đề bằng nhóm FilterChip.
      Text('Chủ đề', style: text.labelLarge),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final e in topicLabels.entries)
            FilterChip(
              label: Text(e.value),
              selected: _topics.contains(e.key),
              onSelected: (on) =>
                  setState(() => on ? _topics.add(e.key) : _topics.remove(e.key)),
            ),
        ],
      ),
      _gap,
      DropdownButtonFormField<String>(
        initialValue: _genre,
        decoration: const InputDecoration(labelText: 'Thể loại'),
        items: [
          for (final e in genres.entries)
            DropdownMenuItem(value: e.key, child: Text(e.value)),
        ],
        onChanged: (v) => setState(() => _genre = v ?? _genre),
      ),
      _gap,
      TextFormField(
        key: const ValueKey('field_keywords'),
        controller: _keywords,
        decoration: const InputDecoration(
          labelText: 'Từ khóa',
          helperText: 'Phân cách bằng dấu phẩy, ví dụ: family, mother, love',
        ),
      ),
      _gap,
      TextFormField(
        key: const ValueKey('field_license'),
        controller: _license,
        decoration: const InputDecoration(
          labelText: 'Nguồn / giấy phép *',
          helperText: 'Chỉ đăng nội dung có bản quyền hoặc giấy phép (vd. Public domain, CC BY 4.0)',
          helperMaxLines: 2,
        ),
        validator: (v) => requiredText(v, 'nguồn / giấy phép'),
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Ẩn bài hát'),
        subtitle: const Text('Bài đang ẩn không hiển thị với người học'),
        value: _hidden,
        onChanged: (v) => setState(() => _hidden = v),
      ),
    ];
  }

  /// Phần 2 của form: chọn hoặc dán URL tệp nhạc và ảnh bìa, kèm ô xem trước ảnh bìa bên phải.
  List<Widget> _mediaSection() => [
    const SectionTitle('Tệp nhạc và ảnh bìa'),
    TextFormField(
      key: const ValueKey('field_audio'),
      controller: _audio,
      decoration: InputDecoration(
        labelText: 'Tệp nhạc *',
        hintText: 'https://... hoặc chọn tệp',
        suffixIcon: IconButton(
          tooltip: 'Chọn tệp nhạc',
          onPressed: _pickAudio,
          icon: const Icon(Icons.audio_file_outlined),
        ),
      ),
      validator: (v) => mediaRefError(v, required: true, label: 'tệp nhạc'),
    ),
    _gap,
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: TextFormField(
            key: const ValueKey('field_cover'),
            controller: _cover,
            // Gọi `setState` rỗng để `SongCover` bên cạnh vẽ lại ngay khi admin dán/sửa URL ảnh.
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Ảnh bìa',
              hintText: 'https://... hoặc chọn ảnh',
              suffixIcon: IconButton(
                tooltip: 'Chọn ảnh bìa',
                onPressed: _pickCover,
                icon: const Icon(Icons.image_outlined),
              ),
            ),
            validator: (v) => mediaRefError(v, required: false, label: 'ảnh bìa'),
          ),
        ),
        const SizedBox(width: 12),
        // Widget xem trước ảnh bìa dựng từ một đối tượng Song tạm.
        SongCover(
          song: Song(
            id: 'cover',
            title: '',
            artist: '',
            level: _level,
            topics: const [],
            genre: _genre,
            durationMs: 0,
            audio: '',
            cover: _cover.text.trim().isEmpty ? null : _cover.text.trim(),
            color: _base?.color ?? '#00796b',
          ),
        ),
      ],
    ),
  ];

  /// Phần 3 của form: nút nạp tệp `.lrc`, ô nhập văn bản LRC nhiều dòng (font monospace),
  /// đếm số dòng hợp lệ trực tiếp và nút mở màn "Kiểm tra lời đồng bộ".
  List<Widget> _lyricsSection() => [
    SectionTitle(
      'Lời bài hát (LRC)',
      trailing: TextButton.icon(
        onPressed: _pickLrc,
        icon: const Icon(Icons.upload_file),
        label: const Text('Mở tệp .lrc'),
      ),
    ),
    TextFormField(
      key: const ValueKey('field_lrc'),
      controller: _lrc,
      minLines: 6,
      maxLines: 14,
      keyboardType: TextInputType.multiline,
      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
      decoration: InputDecoration(
        hintText: '[00:01.00]Dòng lời thứ nhất\n[00:05.50]Dòng lời thứ hai',
        helperText: '${_lines.length} dòng lời hợp lệ',
        alignLabelWithHint: true,
      ),
      validator: lrcError,
    ),
    _gap,
    OutlinedButton.icon(
      key: const ValueKey('open_preview'),
      onPressed: _saving ? null : _openPreview,
      icon: const Icon(Icons.graphic_eq),
      label: const Text('Kiểm tra lời đồng bộ'),
    ),
  ];

  /// Phần 4 của form: tự động sinh đúng `_lines.length` ô nhập bản dịch tiếng Việt,
  /// nhãn mỗi ô hiển thị sẵn số thứ tự và câu lời tiếng Anh tương ứng.
  List<Widget> _translationSection() {
    final text = Theme.of(context).textTheme;
    return [
      SectionTitle('Bản dịch tiếng Việt (${_lines.length} câu)'),
      if (_lines.isEmpty)
        Text('Nhập lời LRC để thêm bản dịch cho từng câu.', style: text.bodySmall)
      else
        for (var i = 0; i < _lines.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: TextFormField(
              key: ValueKey('field_tr_$i'),
              controller: _translations[i],
              decoration: InputDecoration(
                labelText: '${i + 1}. ${_lines[i].text}',
                isDense: true,
              ),
            ),
          ),
    ];
  }
}
