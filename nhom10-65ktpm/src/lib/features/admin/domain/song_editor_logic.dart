import 'dart:math';

import '../../songs/domain/lrc_parser.dart';
import '../../songs/domain/song.dart';

// ============================================================================
// LOGIC NGHIỆP VỤ THUẦN CỦA MÀN BIÊN TẬP BÀI HÁT (song_editor_logic.dart)
// ============================================================================
// Thiết kế: tách toàn bộ tính toán, định dạng LRC và kiểm tra hợp lệ ra khỏi
// Widget UI (`song_editor_screen.dart`) -> không phụ thuộc Flutter nên chạy
// unit test (`admin_editor_logic_test.dart`) cực nhanh và dễ giải thích.
//
// Gồm 5 nhóm hàm:
//   1. Tạo id bài hát không dấu, không trùng   : slugify, newSongId
//   2. Chuẩn hóa dữ liệu ô nhập                : resizeTranslations, parseKeywords
//   3. Xuất lại LRC và căn chỉnh mốc thời gian : formatLrc, retimeLine
//   4. Đối tượng bản nháp form                 : SongDraft
//   5. Kiểm tra lỗi & cảnh báo trước khi lưu   : validateDraft và 3 validator lẻ

// ====================================================== 1. TẠO ID BÀI HÁT

// Bảng ánh xạ 1-1 để bỏ dấu tiếng Việt: ký tự thứ i ở `_vnFrom` đổi sang ký tự thứ i ở `_vnTo`.
const _vnFrom = 'àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ';
const _vnTo = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';

/// Biến tên bài hát [input] thành mã slug thân thiện URL/ID:
/// chữ thường, không dấu, nối bằng dấu `-`, dài tối đa 40 ký tự.
/// Ví dụ: `"Ngày Mới (Remix)!"` -> `"ngay-moi-remix"`.
/// Nếu bỏ hết ký tự đặc biệt mà rỗng thì trả về mặc định `'song'`.
String slugify(String input) {
  // Chuyển từng ký tự sang chữ thường và bỏ dấu tiếng Việt theo bảng ánh xạ.
  final plain = StringBuffer();
  for (final ch in input.toLowerCase().split('')) {
    final i = _vnFrom.indexOf(ch);
    plain.write(i >= 0 ? _vnTo[i] : ch);
  }
  // Thay mọi chuỗi ký tự không phải chữ/số Latin bằng 1 dấu `-`, đồng thời cắt `-` thừa ở hai đầu.
  final slug = plain
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  if (slug.isEmpty) return 'song';
  if (slug.length <= 40) return slug;
  // Nếu vượt quá 40 ký tự thì cắt bớt và xóa dấu `-` lửng ở cuối nếu vô tình cắt trúng.
  return slug.substring(0, 40).replaceAll(RegExp(r'-+$'), '');
}

/// Sinh mã bài hát mới duy nhất có dạng `<slug>-<4 ký tự ngẫu nhiên>`,
/// đảm bảo không trùng với bất kỳ mã nào trong [existingIds].
/// Tham số [random] cho phép unit test truyền seed cố định để kiểm chứng kết quả.
String newSongId(String title, Iterable<String> existingIds, {Random? random}) {
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final rnd = random ?? Random();
  final taken = existingIds.toSet(); // Đổi sang Set để kiểm tra trùng O(1)
  final base = slugify(title);
  // Lặp cho tới khi sinh được hậu tố 4 ký tự chưa tồn tại trong thư viện.
  while (true) {
    final suffix = List.generate(4, (_) => chars[rnd.nextInt(chars.length)]).join();
    final id = '$base-$suffix';
    if (!taken.contains(id)) return id;
  }
}

// ========================================================= 2. XỬ LÝ Ô NHẬP

/// Điều chỉnh độ dài danh sách bản dịch [translations] sao cho khớp chính xác
/// với số dòng lời [lineCount]: thiếu thì đệm chuỗi rỗng `''`, thừa thì cắt bớt.
List<String> resizeTranslations(List<String> translations, int lineCount) => [
  for (var i = 0; i < lineCount; i++) i < translations.length ? translations[i] : '',
];

/// Phân tách chuỗi từ khóa ngăn cách bằng dấu phẩy thành danh sách sạch:
/// cắt khoảng trắng thừa, bỏ mục rỗng và lọc trùng không phân biệt chữ hoa/thường.
/// Ví dụ: `"family, love, Family, "` -> `['family', 'love']`.
List<String> parseKeywords(String input) {
  final seen = <String>{};
  return [
    for (final k in input.split(',').map((e) => e.trim()))
      // `seen.add(k.toLowerCase())` trả về `true` chỉ ở lần gặp đầu tiên.
      if (k.isNotEmpty && seen.add(k.toLowerCase())) k,
  ];
}

// =================================================== 3. CĂN THỜI GIAN LỜI

/// Chuyển ngược đối tượng [LrcDocument] thành chuỗi văn bản chuẩn `.lrc`.
/// Lưu ý quan trọng: bỏ qua thẻ `[offset:...]` vì [LrcParser.parse] đã cộng sẵn
/// độ lệch `offset` vào mốc `line.start` rồi; nếu ghi lại thẻ `offset` thì lần
/// đọc sau lời bài hát sẽ bị lệch thời gian gấp đôi!
String formatLrc(LrcDocument doc) {
  final out = StringBuffer();
  // Ghi lại các thẻ metadata như [ti:...], [ar:...], bỏ qua `offset`.
  for (final tag in doc.tags.entries) {
    if (tag.key == 'offset') continue;
    out.writeln('[${tag.key}:${tag.value}]');
  }
  // Ghi từng dòng lời theo định dạng `[mm:ss.xx]nội dung câu`.
  for (final line in doc.lines) {
    out.writeln('${LrcParser.format(line.start)}${line.text}');
  }
  // Nếu có mốc kết thúc bài (`doc.end`), ghi thêm một dòng timestamp rỗng ở cuối.
  if (doc.end != null) out.writeln(LrcParser.format(doc.end!));
  return out.toString();
}

/// Dời mốc bắt đầu của câu thứ [lineIndex] trong [lrcText] sang vị trí [at]
/// và trả về chuỗi LRC mới.
/// Ràng buộc giữ tính hợp lệ: các mốc thời gian trong LRC phải tăng dần nghiêm ngặt
/// (cách nhau tối thiểu 10 ms), nên nếu cần hàm sẽ tự đẩy các câu phía sau lùi lại
/// hoặc kéo các câu phía trước sớm lên để thứ tự câu không bao giờ bị đảo lộn.
String retimeLine(String lrcText, int lineIndex, Duration at) {
  // Độ phân giải nhỏ nhất của chuẩn LRC `[mm:ss.xx]` là 1 phần trăm giây = 10 ms.
  const gap = Duration(milliseconds: 10);
  final doc = LrcParser.parse(lrcText);
  // Chỉ số ngoài phạm vi -> giữ nguyên LRC cũ.
  if (lineIndex < 0 || lineIndex >= doc.lines.length) return lrcText;

  // Bước 1: trích mảng mốc thời gian hiện tại và gán mốc mới cho câu `lineIndex`.
  // Làm tròn xuống bội số 10 ms (`~/ 10 * 10`) để khớp định dạng 2 chữ số thập phân của LRC,
  // đồng thời không cho nhỏ hơn 0.
  final starts = [for (final l in doc.lines) l.start];
  final rounded = Duration(milliseconds: (at.inMilliseconds ~/ 10) * 10);
  starts[lineIndex] = rounded < Duration.zero ? Duration.zero : rounded;

  // Bước 2: đẩy các câu phía sau — mỗi câu sau phải bắt đầu sau câu liền trước ít nhất 10 ms.
  for (var i = lineIndex + 1; i < starts.length; i++) {
    final earliest = starts[i - 1] + gap;
    if (starts[i] < earliest) starts[i] = earliest;
  }

  // Bước 3: kéo các câu phía trước — mỗi câu trước phải sớm hơn câu liền sau ít nhất 10 ms
  // (vẫn chặn dưới tại 0 để không ra thời gian âm).
  for (var i = lineIndex - 1; i >= 0; i--) {
    final latest = starts[i + 1] - gap;
    if (starts[i] > latest) starts[i] = latest < Duration.zero ? Duration.zero : latest;
  }

  // Bước 4: kiểm tra mốc kết thúc `doc.end` — nếu câu cuối bị đẩy vượt quá `doc.end`
  // thì bỏ `doc.end` đi vì mốc kết thúc không còn hợp lệ nữa.
  final end = doc.end;
  final endStillValid = end != null && end > starts.last;

  // Đóng gói lại thành LrcDocument mới và xuất ra văn bản LRC.
  return formatLrc(
    LrcDocument(
      lines: [for (var i = 0; i < doc.lines.length; i++) LrcLine(starts[i], doc.lines[i].text)],
      tags: doc.tags,
      end: endStillValid ? end : null,
    ),
  );
}

// ==================================================== 4. DỮ LIỆU TRONG FORM

/// Gói toàn bộ dữ liệu admin đang nhập dở trên [SongEditorScreen] (chưa lưu xuống kho).
class SongDraft {
  const SongDraft({
    required this.title,
    required this.artist,
    required this.level,
    required this.topics,
    required this.genre,
    required this.license,
    required this.keywords,
    required this.audio,
    required this.cover,
    required this.lrcText,
    required this.translations,
    this.hidden = false,
  });

  final String title; // Tên bài hát
  final String artist; // Ca sĩ / tác giả
  final String level; // Trình độ CEFR (A1..B2)
  final List<String> topics; // Danh sách chủ đề đã chọn
  final String genre; // Thể loại nhạc
  final String license; // Nguồn / giấy phép bản quyền
  final List<String> keywords; // Từ khóa nổi bật của bài

  /// Đường dẫn nhạc/ảnh bìa: có thể là tệp trên máy, asset trong app, hoặc URL `http(s)`.
  final String audio;
  final String cover;
  final String lrcText; // Toàn bộ văn bản lời LRC
  final List<String> translations; // Danh sách bản dịch tiếng Việt tương ứng từng dòng lời
  final bool hidden; // true = ẩn bài khỏi người học

  /// Tạo bản sao của bản nháp nhưng thay đường dẫn [audio] và [cover] mới
  /// (gọi sau khi [AdminMediaStore.persist] đã chép tệp / tải lên cloud xong).
  SongDraft withMedia({required String audio, required String cover}) => SongDraft(
    title: title,
    artist: artist,
    level: level,
    topics: topics,
    genre: genre,
    license: license,
    keywords: keywords,
    audio: audio,
    cover: cover,
    lrcText: lrcText,
    translations: translations,
    hidden: hidden,
  );

  /// Chuyển bản nháp thành đối tượng [Song] hoàn chỉnh để lưu vào `SongRepository`.
  /// Các trường form không chỉnh sửa trực tiếp (màu nền, đường dẫn asset lrc cũ,
  /// cờ bài đi kèm `bundled`, `updatedAt`) sẽ kế thừa từ bài gốc [base] (nếu đang sửa bài cũ).
  Song toSong(String id, {Song? base, int durationMs = 0}) => Song(
    id: id,
    title: title.trim(),
    artist: artist.trim(),
    level: level,
    topics: topics,
    genre: genre,
    durationMs: durationMs,
    audio: audio.trim(),
    lrc: base?.lrc ?? '',
    lrcText: lrcText,
    cover: cover.trim().isEmpty ? null : cover.trim(),
    color: base?.color ?? '#00796b',
    license: license.trim(),
    keywords: keywords,
    translations: translations,
    hidden: hidden,
    bundled: base?.bundled ?? false,
    updatedAt: base?.updatedAt ?? 0,
  );
}

// ============================================== 5. KIỂM TRA TRƯỚC KHI LƯU

/// Kết quả kiểm tra toàn bộ form [SongDraft]:
/// - [errors]: lỗi nghiêm trọng, BẮT BUỘC sửa mới cho lưu.
/// - [warnings]: cảnh báo nhẹ (vd: còn câu chưa dịch), hỏi xác nhận nếu admin vẫn muốn lưu.
class DraftValidation {
  const DraftValidation(this.errors, this.warnings);

  final List<String> errors;
  final List<String> warnings;

  /// Form đạt yêu cầu lưu khi danh sách lỗi nghiêm trọng rỗng.
  bool get ok => errors.isEmpty;
}

// Ba hàm validator lẻ bên dưới đều trả về chuỗi thông báo lỗi nếu sai, hoặc `null` nếu hợp lệ.
// Nhờ chuẩn chữ ký này, chúng dùng trực tiếp được cho `TextFormField.validator` lẫn `validateDraft`.

/// Kiểm tra trường văn bản bắt buộc không được để trống (kể cả chỉ gõ dấu cách).
String? requiredText(String? v, String label) =>
    (v == null || v.trim().isEmpty) ? 'Vui lòng nhập $label' : null;

/// Kiểm tra đường dẫn tệp nhạc hoặc ảnh bìa:
/// - Rỗng: chỉ báo lỗi nếu [required] là `true` (nhạc bắt buộc, ảnh bìa tùy chọn).
/// - URL `http://` hoặc `https://`: phải parse được thành URI có tên miền (`host`) hợp lệ.
/// - Scheme lạ khác (vd: `ftp://`, `javascript:`): từ chối để đảm bảo an toàn.
/// - Đường dẫn tệp cục bộ / asset không có `://`: chấp nhận.
String? mediaRefError(String? v, {required bool required, required String label}) {
  final value = v?.trim() ?? '';
  if (value.isEmpty) return required ? 'Vui lòng chọn $label' : null;
  if (value.startsWith('http://') || value.startsWith('https://')) {
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) return 'Đường dẫn không hợp lệ';
    return null;
  }
  if (value.contains('://')) return 'Chỉ hỗ trợ đường dẫn http(s)';
  return null;
}

/// Kiểm tra nội dung lời LRC: không được trống và phải phân tích được ít nhất 1 dòng có timestamp hợp lệ.
String? lrcError(String? v) {
  if (v == null || v.trim().isEmpty) return 'Vui lòng nhập lời LRC';
  if (LrcParser.parse(v).lines.isEmpty) {
    return 'Lời LRC chưa có dòng nào hợp lệ (dạng [mm:ss.xx] lời)';
  }
  return null;
}

/// Kiểm tra tổng thể bản nháp [d] trước khi tiến hành sao chép tệp và lưu bài hát.
DraftValidation validateDraft(SongDraft d) {
  // Cú pháp Dart null-aware element (`?hàm(...)`): nếu validator trả về `null`
  // (hợp lệ) thì bỏ qua; nếu trả về chuỗi lỗi thì tự động thêm vào danh sách `errors`.
  final errors = <String>[
    ?requiredText(d.title, 'tên bài hát'),
    ?requiredText(d.artist, 'ca sĩ / tác giả'),
    ?requiredText(d.license, 'nguồn / giấy phép'),
    ?mediaRefError(d.audio, required: true, label: 'tệp nhạc'),
    ?mediaRefError(d.cover, required: false, label: 'ảnh bìa'),
    ?lrcError(d.lrcText),
  ];
  final warnings = <String>[];

  // Đảm bảo trình độ nằm trong danh sách chuẩn CEFR (A1, A2, B1, B2, C1, C2).
  if (!cefrLevels.contains(d.level)) errors.add('Trình độ không hợp lệ');

  // Kiểm tra sự tương ứng giữa số dòng lời LRC và danh sách bản dịch tiếng Việt:
  // - Khác độ dài -> lỗi cấu trúc (chặn lưu).
  // - Đủ độ dài nhưng có ô dịch còn bỏ trống -> chỉ cảnh báo để admin tự quyết định.
  final lineCount = LrcParser.parse(d.lrcText).lines.length;
  if (lineCount > 0) {
    if (d.translations.length != lineCount) {
      errors.add('Số bản dịch (${d.translations.length}) khác số dòng lời ($lineCount)');
    } else {
      final empty = d.translations.where((t) => t.trim().isEmpty).length;
      if (empty > 0) warnings.add('Còn $empty/$lineCount câu chưa có bản dịch');
    }
  }
  return DraftValidation(errors, warnings);
}
