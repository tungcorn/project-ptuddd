// =============================================================================
// TỪ ĐIỂN OFFLINE ANH - VIỆT (Tầng Domain - chỉ tra cứu, không đụng UI/Hive)
// - Ai gọi file này: `dictionaryProvider` (đọc JSON lúc mở app) và
//   `WordLookupSheet` (gọi `dict.lookup(word)` khi người học chạm 1 từ).
// - Luồng xử lý: chạm "stars" -> đổi chữ thường -> tìm từ gốc "star" (3 cách)
//   -> trả về LookupResult(surface, lemma, entry) để hiện nghĩa và làm ID thẻ.
// =============================================================================
import 'dart:convert';

import '../../../core/text/text_utils.dart';

/// Mô hình 1 mục từ trong từ điển Anh - Việt (từ gốc, phiên âm, từ loại, nghĩa, ví dụ).
class DictionaryEntry {
  const DictionaryEntry({
    required this.lemma,
    required this.ipa,
    required this.pos,
    required this.vi,
    this.example = '',
    this.exampleVi = '',
  });

  final String lemma; // Từ gốc: "star"
  final String ipa; // Phiên âm: "/stɑːr/"
  final String pos; // Từ loại: "noun"
  final String vi; // Nghĩa tiếng Việt
  final String example; // Câu ví dụ
  final String exampleVi; // Bản dịch câu ví dụ

  /// Ý nghĩa: chuyển 1 mục từ dạng Map JSON (đọc từ dictionary.json) sang object Dart.
  /// Tác dụng: trường nào trong JSON bị thiếu sẽ tự gán chuỗi rỗng '' để tránh lỗi null.
  factory DictionaryEntry.fromJson(String lemma, Map<String, dynamic> json) {
    return DictionaryEntry(
      lemma: lemma,
      ipa: json['ipa'] as String? ?? '',
      pos: json['pos'] as String? ?? '',
      vi: json['vi'] as String? ?? '',
      example: json['example'] as String? ?? '',
      exampleVi: json['exampleVi'] as String? ?? '',
    );
  }
}

/// Kết quả trả về sau khi tra 1 từ, gửi cho `WordLookupSheet` hiển thị và lưu thẻ.
class LookupResult {
  const LookupResult({required this.surface, required this.lemma, this.entry});

  final String surface; // Từ nguyên văn trong lời bài hát (đã đổi chữ thường): "stars"
  final String lemma; // Từ gốc tìm/đoán được (dùng làm ID thẻ chống trùng): "star"
  final DictionaryEntry? entry; // Nghĩa từ điển; bằng null nếu từ điển offline chưa có

  /// Tác dụng: kiểm tra nhanh xem từ có trong từ điển offline hay không.
  bool get found => entry != null;
}

/// Kho từ điển offline đọc từ `assets/content/dictionary.json`, gồm 2 bảng Map:
/// - `_forms`: từ đã chia/biến đổi -> từ gốc (vd: "went" -> "go", "stars" -> "star")
/// - `_entries`: từ gốc -> chi tiết nghĩa `DictionaryEntry`
class SongDictionary {
  /// Constructor riêng tư (`._`): ép mọi nơi phải tạo từ điển qua `fromJsonString`.
  SongDictionary._(this._forms, this._entries);

  final Map<String, String> _forms;
  final Map<String, DictionaryEntry> _entries;

  /// Ý nghĩa: đọc toàn bộ chuỗi file `dictionary.json` thành đối tượng `SongDictionary`.
  /// Tác dụng: được `dictionaryProvider` gọi 1 lần duy nhất để nạp từ điển vào RAM.
  factory SongDictionary.fromJsonString(String source) {
    final json = jsonDecode(source) as Map<String, dynamic>;
    final forms = Map<String, String>.from(json['forms'] as Map);
    final rawEntries = Map<String, dynamic>.from(json['entries'] as Map);

    final entries = <String, DictionaryEntry>{};
    rawEntries.forEach((lemma, value) {
      final entryJson = Map<String, dynamic>.from(value as Map);
      entries[lemma] = DictionaryEntry.fromJson(lemma, entryJson);
    });

    return SongDictionary._(forms, entries);
  }

  /// Tác dụng: trả về tổng số từ gốc trong từ điển (dùng cho test/thống kê).
  int get size => _entries.length;

  /// Ý nghĩa: lấy trực tiếp mục từ khi đã biết chắc từ gốc `lemma`.
  DictionaryEntry? entry(String lemma) => _entries[normalizeWord(lemma)];

  /// Ý nghĩa: hàm tra từ chính khi người học chạm 1 từ trong lời bài hát.
  /// Tác dụng: thử lần lượt 3 cách từ chính xác nhất đến đoán theo luật, thấy là trả ngay;
  /// nếu cả 3 đều không có thì trả `entry = null` để UI bật Dịch máy hoặc tự nhập nghĩa.
  LookupResult lookup(String word) {
    final w = normalizeWord(word); // Đổi chữ thường & chuẩn hóa dấu nháy

    // Cách 1: từ đã biến đổi có sẵn trong bảng `_forms` (vd "went" -> "go").
    final lemma = _forms[w];
    if (lemma != null && _entries.containsKey(lemma)) {
      return LookupResult(surface: w, lemma: lemma, entry: _entries[lemma]);
    }

    // Cách 2: từ người học chạm chính là từ gốc trong `_entries` (vd "star").
    if (_entries.containsKey(w)) {
      return LookupResult(surface: w, lemma: w, entry: _entries[w]);
    }

    // Cách 3: cắt hậu tố tiếng Anh bằng `guessLemmas` rồi tra lại (vd "diamonds" -> "diamond").
    final guesses = guessLemmas(w);
    for (final guess in guesses) {
      // `??`: nếu sau khi cắt đuôi vẫn là biến thể trong `_forms` thì đổi tiếp, không thì dùng `guess`.
      final candidate = _forms[guess] ?? guess;
      final entry = _entries[candidate];
      if (entry != null) {
        return LookupResult(surface: w, lemma: candidate, entry: entry);
      }
    }

    // Không có trong từ điển offline -> vẫn trả `lemma` đoán tốt nhất để làm ID thẻ.
    if (guesses.isEmpty) return LookupResult(surface: w, lemma: w);
    return LookupResult(surface: w, lemma: guesses.first);
  }

  /// Ý nghĩa: sinh danh sách các từ gốc khả dĩ của [w] bằng luật cắt đuôi tiếng Anh.
  /// Tác dụng: giúp tra được cả những từ chia số nhiều/thì/trạng từ không nằm sẵn trong `_forms`.
  static List<String> guessLemmas(String w) {
    final guesses = <String>[];

    if (w.endsWith("'s")) guesses.add(_cutEnd(w, 2)); // mother's -> mother
    if (w.endsWith('ies')) guesses.add('${_cutEnd(w, 3)}y'); // skies -> sky
    if (w.endsWith('es')) guesses.add(_cutEnd(w, 2)); // watches -> watch
    if (w.endsWith('s') && !w.endsWith('ss')) {
      guesses.add(_cutEnd(w, 1)); // stars -> star (tránh cắt "glass" -> "glas")
    }
    if (w.endsWith('ied')) guesses.add('${_cutEnd(w, 3)}y'); // cried -> cry
    if (w.endsWith('ed')) guesses.addAll(_verbGuesses(_cutEnd(w, 2)));
    if (w.endsWith('ing')) guesses.addAll(_verbGuesses(_cutEnd(w, 3)));
    if (w.endsWith('est')) guesses.add(_cutEnd(w, 3)); // brightest -> bright
    if (w.endsWith('er')) guesses.add(_cutEnd(w, 2)); // faster -> fast
    if (w.endsWith('ly')) guesses.add(_cutEnd(w, 2)); // softly -> soft

    // Lọc sạch: bỏ từ quá ngắn (<2 ký tự), bỏ từ giống hệt đầu vào và bỏ kết quả trùng.
    final result = <String>[];
    for (final guess in guesses) {
      if (guess.length < 2) continue;
      if (guess == w) continue;
      if (result.contains(guess)) continue;
      result.add(guess);
    }
    return result;
  }

  /// Hàm phụ: cắt bỏ [count] ký tự ở cuối chuỗi [word] cho code trong `guessLemmas` gọn gàng.
  static String _cutEnd(String word, int count) {
    return word.substring(0, word.length - count);
  }

  /// Hàm phụ: sinh tối đa 3 dạng động từ gốc sau khi đã cắt đuôi `-ed` hoặc `-ing`.
  /// Tác dụng: xử lý đủ 3 trường hợp động từ tiếng Anh (walked->walk, loved->love, stopped->stop).
  static List<String> _verbGuesses(String stem) {
    final guesses = [
      stem, // walked -> walk
      '${stem}e', // loved -> lov -> love
    ];

    // Nếu 2 chữ cuối của thân giống nhau (vd "stopp", "runn") -> bỏ bớt 1 chữ -> "stop", "run".
    if (stem.length > 2) {
      final last = stem[stem.length - 1];
      final beforeLast = stem[stem.length - 2];
      if (last == beforeLast) guesses.add(_cutEnd(stem, 1));
    }
    return guesses;
  }
}
