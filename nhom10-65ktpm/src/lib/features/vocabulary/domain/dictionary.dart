import 'dart:convert';

import '../../../core/text/text_utils.dart';

// ============================================================================
// TỪ ĐIỂN OFFLINE ANH - VIỆT
// ============================================================================
// - Nhiệm vụ: nhận từ người học chạm vào trong lời bài hát (ví dụ "stars",
//   "walking"), tìm ra "từ gốc" (lemma: "star", "walk") cùng nghĩa/phiên âm.
// - Ý nghĩa thiết kế: lấy `lemma` làm khóa duy nhất (id) cho flashcard, giúp
//   "stars" và "star" gom chung vào 1 thẻ thay vì tạo 2 thẻ trùng lặp.

/// Đại diện cho một mục từ đầy đủ trong từ điển Anh – Việt.
class DictionaryEntry {
  const DictionaryEntry({
    required this.lemma,
    required this.ipa,
    required this.pos,
    required this.vi,
    this.example = '',
    this.exampleVi = '',
  });

  final String lemma; // Từ gốc (vd: "star")
  final String ipa; // Phiên âm quốc tế (vd: "/stɑːr/")
  final String pos; // Từ loại (vd: "noun", "verb")
  final String vi; // Nghĩa tiếng Việt
  final String example; // Câu ví dụ tiếng Anh (có thể rỗng)
  final String exampleVi; // Bản dịch câu ví dụ tiếng Việt (có thể rỗng)

  /// Chuyển một bản ghi JSON trong `dictionary.json` thành [DictionaryEntry].
  /// [lemma] là key của map bên ngoài nên truyền riêng vào; các trường thiếu
  /// sẽ mặc định là chuỗi rỗng `''` để tránh lỗi null.
  factory DictionaryEntry.fromJson(String lemma, Map<String, dynamic> j) =>
      DictionaryEntry(
        lemma: lemma,
        ipa: j['ipa'] as String? ?? '',
        pos: j['pos'] as String? ?? '',
        vi: j['vi'] as String? ?? '',
        example: j['example'] as String? ?? '',
        exampleVi: j['exampleVi'] as String? ?? '',
      );
}

/// Kết quả trả về sau khi tra một từ trong [SongDictionary.lookup].
class LookupResult {
  const LookupResult({required this.surface, required this.lemma, this.entry});

  /// Dạng từ đúng như xuất hiện trong lời bài hát (đã chuẩn hóa chữ thường,
  /// bỏ dấu câu ở hai đầu), ví dụ "stars".
  final String surface;

  /// Từ gốc tìm được hoặc đoán được, ví dụ "star".
  final String lemma;

  /// Thông tin nghĩa từ điển; bằng `null` nếu từ này không có trong từ điển offline.
  final DictionaryEntry? entry;

  /// Tiện ích kiểm tra nhanh xem có tra thấy nghĩa trong từ điển hay không.
  bool get found => entry != null;
}

/// Từ điển offline nạp từ `assets/content/dictionary.json`.
/// Cấu trúc file JSON gồm 2 bảng (Map):
/// - `forms`: ánh xạ dạng biến thể -> từ gốc (vd: `"stars": "star"`, `"went": "go"`).
/// - `entries`: ánh xạ từ gốc -> đối tượng chứa ipa, pos, vi, example...
class SongDictionary {
  /// Constructor riêng tư (`._`) để bắt buộc khởi tạo qua [fromJsonString].
  SongDictionary._(this._forms, this._entries);

  /// Phân tích chuỗi JSON đọc từ asset thành đối tượng [SongDictionary].
  factory SongDictionary.fromJsonString(String source) {
    // Giải mã chuỗi JSON thành Map Dart.
    final json = jsonDecode(source) as Map<String, dynamic>;
    return SongDictionary._(
      // Ép kiểu bảng `forms` về Map<String, String> để tra cứu O(1).
      Map<String, String>.from(json['forms'] as Map),
      // Duyệt từng mục trong bảng `entries` để dựng Map<String, DictionaryEntry>.
      {
        for (final e in (json['entries'] as Map).entries)
          e.key as String: DictionaryEntry.fromJson(
            e.key as String,
            // Bọc Map.from để đảm bảo key là String thay vì dynamic.
            Map<String, dynamic>.from(e.value as Map),
          ),
      },
    );
  }

  /// Bảng ánh xạ biến thể -> từ gốc (vd: "crying" -> "cry").
  final Map<String, String> _forms;

  /// Bảng ánh xạ từ gốc -> chi tiết nghĩa.
  final Map<String, DictionaryEntry> _entries;

  /// Tổng số từ gốc có trong từ điển (dùng cho thống kê/test).
  int get size => _entries.length;

  /// Tra trực tiếp mục từ bằng từ gốc [lemma] (chuẩn hóa trước khi tra).
  DictionaryEntry? entry(String lemma) => _entries[normalizeWord(lemma)];

  /// Tra cứu một từ [word] người học vừa chạm vào.
  /// Chiến lược 3 tầng từ chính xác nhất -> dự phòng (fallback):
  /// 1) Tra trong bảng biến thể `_forms` (xử lý tốt cả từ bất quy tắc như went -> go).
  /// 2) Tra thẳng trong bảng từ gốc `_entries`.
  /// 3) Đoán từ gốc bằng luật cắt hậu tố (-s, -es, -ed, -ing, -ly...) qua [guessLemmas].
  /// Nếu cả 3 đều không thấy, trả về [LookupResult] với `entry = null` để UI
  /// cho phép người học tự nhập nghĩa hoặc bấm dịch máy.
  LookupResult lookup(String word) {
    // Chuẩn hóa từ đầu vào: đổi chữ thường, loại bỏ ký tự thừa hai đầu.
    final w = normalizeWord(word);

    // Cách 1: kiểm tra xem `w` có phải dạng biến thể đã biết trong `_forms` không.
    final lemma = _forms[w];
    if (lemma != null && _entries.containsKey(lemma)) {
      return LookupResult(surface: w, lemma: lemma, entry: _entries[lemma]);
    }

    // Cách 2: bản thân `w` đã là từ gốc có sẵn trong `_entries`.
    if (_entries.containsKey(w)) {
      return LookupResult(surface: w, lemma: w, entry: _entries[w]);
    }

    // Cách 3: sinh danh sách ứng viên từ gốc bằng luật cắt đuôi tiếng Anh.
    final guesses = guessLemmas(w);
    for (final guess in guesses) {
      // Thử ánh xạ thêm qua `_forms` (phòng trường hợp sau khi cắt vẫn là biến thể)
      // rồi tìm trong `_entries`.
      final candidate = _forms[guess] ?? guess;
      final found = _entries[candidate];
      if (found != null) {
        return LookupResult(surface: w, lemma: candidate, entry: found);
      }
    }

    // Không tìm thấy trong từ điển offline: trả về `entry = null`.
    // Nếu đoán được ứng viên thì lấy ứng viên đầu làm lemma gợi ý, ngược lại giữ nguyên `w`.
    return LookupResult(surface: w, lemma: guesses.isEmpty ? w : guesses.first);
  }

  /// Sinh danh sách các từ gốc khả dĩ của [w] bằng luật hình thái tiếng Anh cơ bản.
  /// Các ứng viên có độ tin cậy cao hơn được thêm vào trước.
  static List<String> guessLemmas(String w) {
    final out = <String>[];

    // Hàm phụ thêm ứng viên: chỉ nhận từ dài >= 2 ký tự, khác từ gốc và chưa bị trùng.
    void add(String s) {
      if (s.length >= 2 && s != w && !out.contains(s)) out.add(s);
    }

    // Hàm phụ cắt bỏ `count` ký tự ở cuối từ `w`.
    String cut(int count) => w.substring(0, w.length - count);

    // Hàm phụ tách gốc động từ cho đuôi -ed và -ing:
    // - walked -> walk (giữ nguyên thân `stem`)
    // - loved  -> love (thêm lại chữ `e` bị lược)
    // - stopped -> stop (bỏ phụ âm cuối bị gấp đôi: `stopp` -> `stop`)
    void addVerbStem(String stem) {
      add(stem);
      add('${stem}e');
      // Kiểm tra 2 ký tự cuối của thân có giống nhau không (vd: "stopp", "runn").
      final doubled =
          stem.length > 2 && stem[stem.length - 1] == stem[stem.length - 2];
      if (doubled) add(stem.substring(0, stem.length - 1));
    }

    // Sở hữu cách: "mother's" -> "mother".
    if (w.endsWith("'s")) add(cut(2));
    // Số nhiều/động từ ngôi 3 kết thúc bằng -ies: "skies" -> "sky".
    if (w.endsWith('ies')) add('${cut(3)}y');
    // Hậu tố -es: "watches" -> "watch".
    if (w.endsWith('es')) add(cut(2));
    // Hậu tố -s nhưng tránh cắt từ tận cùng -ss (vd: "glass" không cắt thành "glas").
    if (w.endsWith('s') && !w.endsWith('ss')) add(cut(1));
    // Quá khứ -ied: "cried" -> "cry".
    if (w.endsWith('ied')) add('${cut(3)}y');
    // Quá khứ/phân từ -ed: áp dụng cả 3 biến thể gốc động từ.
    if (w.endsWith('ed')) addVerbStem(cut(2));
    // Dạng tiếp diễn -ing: áp dụng cả 3 biến thể gốc động từ.
    if (w.endsWith('ing')) addVerbStem(cut(3));
    // So sánh nhất -est: "brightest" -> "bright".
    if (w.endsWith('est')) add(cut(3));
    // So sánh hơn / danh từ chỉ người -er: "faster" -> "fast".
    if (w.endsWith('er')) add(cut(2));
    // Trạng từ -ly: "softly" -> "soft".
    if (w.endsWith('ly')) add(cut(2));
    return out;
  }
}
