# Tài Liệu Giải Thích Code – Phần Việc Của Nguyễn Hải Ninh (M2)

> **Dự án:** SingLearn – Ứng dụng học tiếng Anh qua bài hát (Nhóm 10 · 65KTPM)  
> **Phạm vi trực tiếp quản lý:** **3 module – 14 file mã nguồn chính** (`vocabulary/`, `sync/`, `admin/`), kèm kho từ điển offline và bộ kiểm thử tương ứng.  
> **Sơ đồ luồng chi tiết module Từ vựng & Flashcard SM-2:** [SO_DO_LUONG_VOCABULARY_NINH.md](SO_DO_LUONG_VOCABULARY_NINH.md)

---

## 1. Bức Tranh Tổng Quan Kiến Trúc

Phần việc của bạn chia thành **3 mảng rõ ràng**, tách bạch theo kiến trúc **Domain (logic thuần) – Data (lưu trữ/đồng bộ) – Presentation (giao diện)**:

```text
1. TỪ VỰNG & SM-2 (7 file - lib/features/vocabulary/)
   ├─ Giao diện (UI): word_lookup_sheet.dart · vocabulary_screen.dart · review_screen.dart
   ├─ Kho dữ liệu:    vocabulary_repository.dart  ──► Hive (words_{uid}) + SyncService + AppEventBus (XP)
   └─ Logic thuần:    dictionary.dart (từ điển) · saved_word.dart (thẻ & gộp) · sm2.dart (lịch ôn)

2. ĐỒNG BỘ OFFLINE-FIRST (2 file - lib/core/sync/)
   ├─ account_sync.dart  (điều phối 3 bước: Gửi -> Tải -> Mới công bố XP)
   └─ sync_service.dart  (hàng đợi pending_ops trong Hive <-> Firestore)

3. QUẢN TRỊ BÀI HÁT (5 file - lib/features/admin/)
   ├─ Giao diện (UI): admin_songs_screen.dart -> song_editor_screen.dart <-> lyrics_sync_preview_screen.dart
   ├─ Lưu media:      admin_media_store.dart  (chép nhạc/ảnh ra khỏi cache tạm / tải Storage)
   └─ Logic thuần:    song_editor_logic.dart  (tạo ID, kiểm tra form, căn mốc LRC)
```

### Sơ đồ luồng 1: Tra từ, Lưu từ & Ôn Flashcard SM-2

```mermaid
flowchart LR
  WLS["word_lookup_sheet.dart\n(Bảng tra và lưu từ)"]:::ui --> DICT["dictionary.dart\n(Từ điển offline)"]:::logic
  WLS --> VR["vocabulary_repository.dart\n(Kho từ vựng trung tâm)"]:::data
  VS["vocabulary_screen.dart\n(Danh sách và lọc từ)"]:::ui --> VR
  RS["review_screen.dart\n(Ôn flashcard 3D)"]:::ui --> VR
  RS --> SM2["sm2.dart\n(Thuật toán SM-2)"]:::logic
  VR --> SW["saved_word.dart\n(Thẻ từ và gộp xung đột)"]:::logic
  VR --> SM2
  VR --> HIVE["Hive: words_{uid}\n(Lưu cục bộ)"]:::store
  VR --> SYNC["SyncService\n(Hàng đợi cloud)"]:::store
  VR --> BUS["AppEventBus -> M4\n(Cộng XP và Streak)"]:::store

  classDef ui fill:#1e3a5f,stroke:#60a5fa,stroke-width:2px,color:#ffffff
  classDef data fill:#14532d,stroke:#4ade80,stroke-width:2px,color:#ffffff
  classDef logic fill:#3b2f63,stroke:#c084fc,stroke-width:2px,color:#ffffff
  classDef store fill:#5c3a14,stroke:#fbbf24,stroke-width:2px,color:#ffffff
  linkStyle default stroke:#94a3b8,stroke-width:2px
```

### Sơ đồ luồng 2: Đồng bộ Offline-First theo tài khoản

```mermaid
flowchart LR
  TRIG["Mở app / Có mạng /\nBấm Đồng bộ ngay"]:::ui --> AS["account_sync.dart\n(Điều phối theo tài khoản)"]:::data
  AS -->|"Bước 1: Gửi"| SS["sync_service.dart\n(flush và pull)"]:::data
  SS <-->|"pending_ops / sync_meta"| HIVE["Hive\n(Lưu trên máy)"]:::store
  SS <-->|"upsert / fetchChangedSince"| FS["Firestore\n(Máy chủ Cloud)"]:::store
  AS -->|"Bước 2: Tải thành công"| XP["Bước 3: Công bố XP\n(hồ sơ công khai)"]:::logic

  classDef ui fill:#1e3a5f,stroke:#60a5fa,stroke-width:2px,color:#ffffff
  classDef data fill:#14532d,stroke:#4ade80,stroke-width:2px,color:#ffffff
  classDef logic fill:#3b2f63,stroke:#c084fc,stroke-width:2px,color:#ffffff
  classDef store fill:#5c3a14,stroke:#fbbf24,stroke-width:2px,color:#ffffff
  linkStyle default stroke:#94a3b8,stroke-width:2px
```

### Sơ đồ luồng 3: Quản trị nội dung bài hát (Admin)

```mermaid
flowchart LR
  ADM["admin_songs_screen.dart\n(Danh sách bài Admin)"]:::ui --> EDT["song_editor_screen.dart\n(Form thêm / sửa bài)"]:::ui
  EDT <-->|"Nghe thử và trả LRC"| PRV["lyrics_sync_preview_screen.dart\n(Gán mốc thời gian LRC)"]:::ui
  EDT --> MED["admin_media_store.dart\n(Chép nhạc và ảnh bền vững)"]:::data
  EDT --> LOG["song_editor_logic.dart\n(Validate form và căn LRC)"]:::logic
  PRV --> LOG
  EDT --> REPO["SongRepository\n(Hive và hàng đợi sync)"]:::store

  classDef ui fill:#1e3a5f,stroke:#60a5fa,stroke-width:2px,color:#ffffff
  classDef data fill:#14532d,stroke:#4ade80,stroke-width:2px,color:#ffffff
  classDef logic fill:#3b2f63,stroke:#c084fc,stroke-width:2px,color:#ffffff
  classDef store fill:#5c3a14,stroke:#fbbf24,stroke-width:2px,color:#ffffff
  linkStyle default stroke:#94a3b8,stroke-width:2px
```

---

## 2. Giải Thích Nhanh Các Khái Niệm Nền Tảng Trong Code

Đọc qua 6 khái niệm này giúp bạn đọc mọi dòng code trong dự án không bị bỡ ngỡ:

| Khái niệm | Hiểu nhanh là gì & dùng để làm gì trong dự án |
| --- | --- |
| **Hive (`LocalStore`)** | Cơ sở dữ liệu NoSQL cục bộ dạng `key -> value` lưu ngay trên máy dưới dạng chuỗi JSON trong các **Box** (`words_{uid}`, `pending_ops`, `sync_meta`). Giúp app chạy mượt khi mất mạng, đóng app mở lại không mất dữ liệu và tự báo cho UI vẽ lại qua `watch()`. |
| **Widget & hàm `build()`** | Mọi thứ hiển thị trên màn hình Flutter (chữ, nút, ô nhập, danh sách) đều là `Widget`. Hàm `Widget build(BuildContext context)` vẽ lại giao diện mỗi khi `setState()` được gọi hoặc dữ liệu `ref.watch()` thay đổi. Các hàm nhỏ trả về `Widget` / `List<Widget>` (như `_header()`, `_saveButton()`, `_infoSection()`) dùng để chia nhỏ giao diện cho gọn, dễ đọc. |
| **Riverpod (`ref.watch` vs `ref.read`)** | Thư viện quản lý trạng thái & truyền dữ liệu dùng chung giữa các màn hình. Dùng **`ref.watch(...)`** bên trong `build()` để UI tự cập nhật khi dữ liệu đổi; dùng **`ref.read(...)`** bên trong hàm bấm nút (`_save`, `_grade`, `_toggleHidden`) để đọc 1 lần và gọi hàm. |
| **Offline-First** | Mọi thao tác lưu/ôn/xóa đều **ghi vào Hive trước** (người dùng thấy kết quả ngay lập tức dù mất mạng), rồi mới xếp vào hàng đợi `pending_ops` để đẩy lên Firestore sau. |
| **Từ gốc (`lemma`)** | Dạng nguyên thể của từ (ví dụ `"stars" -> "star"`, `"walking" -> "walk"`, `"went" -> "go"`). Dùng `lemma` làm `id` của flashcard để lưu nhiều biến thể của cùng 1 từ vẫn gom về đúng 1 thẻ duy nhất. |
| **Xóa mềm (`isDeleted`) & Ẩn mềm (`hidden`)** | Không xóa hẳn bản ghi khỏi database mà chỉ đánh dấu cờ `true`. Nhờ đó: (1) xóa từ vựng vẫn đồng bộ sang được các máy khác; (2) ẩn bài hát không làm hỏng lịch sử học/ngữ cảnh từ vựng của người học đã lưu từ đó. |

---

## 3. Chi Tiết Mảng 1 – Từ Vựng, Tra Từ & Flashcard SM-2 (7 file)

### 3.1. [sm2.dart](src/lib/features/vocabulary/domain/sm2.dart)
- **Ý nghĩa file:** Cài đặt thuật toán lặp lại ngắt quãng **SM-2** thuần tính toán (không chạm UI, không chạm Hive) để quyết định sau khi ôn xong 1 thẻ thì bao nhiêu ngày sau cần ôn lại.
- **Thành phần & tác dụng chính:**
  - `enum ReviewGrade`: 4 mức người học tự chấm khi lật thẻ: `forgot` (Quên, `q = 1`), `hard` (Khó, `q = 3`), `good` (Nhớ, `q = 4`), `easy` (Dễ, `q = 5`). Getter `isCorrect` quy ước `q >= 3` là nhớ.
  - `class Sm2State`: lưu 4 thông số bất biến của 1 thẻ: `easeFactor` (hệ số dễ EF, mặc định `2.5`), `intervalDays` (khoảng cách ngày chờ), `repetitions` (chuỗi nhớ liên tiếp), `dueAt` (ngày đến hạn). Hàm `isDue(now)` kiểm tra thẻ đã đến/quá hạn ôn chưa (`!dueAt.isAfter(now)`).
  - `Sm2.review(s, quality, now)`: hàm chính tính ra `Sm2State` mới theo 3 bước: tính EF mới → cập nhật `repetitions` (quên thì reset 0, nhớ thì +1) → tính số ngày chờ `interval` → cộng vào `now` ra `dueAt`.
  - `Sm2._nextEase(ease, q)`: công thức `EF' = EF + (0.1 - (5 - q)(0.08 + (5 - q)*0.02))`, chặn dưới bằng `minEase = 1.3`. (Quên -0.54, Khó -0.14, Nhớ +0, Dễ +0.1).
  - `Sm2._nextInterval(repetitions, previousDays, ef)`: Quên hoặc nhớ lần 1 → **1 ngày**; nhớ lần 2 → **6 ngày**; từ lần 3 trở đi → `previousDays * ef` làm tròn (vd bấm Nhớ liên tục: 1 → 6 → 15 → 38 ngày).

### 3.2. [dictionary.dart](src/lib/features/vocabulary/domain/dictionary.dart)
- **Ý nghĩa file:** Nạp và tra cứu từ điển Anh–Việt offline từ `assets/content/dictionary.json`, biến từ người học chạm trong lời bài hát thành từ gốc (`lemma`) kèm phiên âm, từ loại, nghĩa và ví dụ.
- **Thành phần & tác dụng chính:**
  - `class DictionaryEntry`: mô hình 1 mục từ điển (`lemma`, `ipa`, `pos`, `vi`, `example`, `exampleVi`) kèm `fromJson()` đọc từ JSON.
  - `class LookupResult`: kết quả tra gồm `surface` (dạng xuất hiện trong bài, vd `"stars"`), `lemma` (từ gốc, vd `"star"`), `entry` (`null` nếu không có trong từ điển offline), getter `found`.
  - `SongDictionary.fromJsonString(source)`: giải mã JSON thành 2 bảng tra nhanh `O(1)`: `_forms` (biến thể → từ gốc) và `_entries` (từ gốc → nghĩa).
  - `entry(lemma)`: tra trực tiếp mục từ theo từ gốc.
  - `lookup(word)`: chiến lược tra 3 cách từ chắc chắn đến phỏng đoán: (1) tra bảng `_forms` (xử lý được cả bất quy tắc như `went -> go`) → (2) tra thẳng `_entries` → (3) gọi `guessLemmas()` cắt đuôi để tìm. Không thấy thì trả `entry = null` để UI bật dịch máy/nhập tay.
  - `guessLemmas(w)`, `_cutEnd(word, count)`, `_verbGuesses(stem)`: sinh ứng viên từ gốc theo luật hậu tố tiếng Anh (`'s`, `-ies`, `-es`, `-s`, `-ied`, `-ed`, `-ing`, `-est`, `-er`, `-ly`), xử lý đủ 3 dạng thân động từ (`walked -> walk`, `loved -> love`, `stopped -> stop`).

### 3.3. [saved_word.dart](src/lib/features/vocabulary/domain/saved_word.dart)
- **Ý nghĩa file:** Định nghĩa cấu trúc dữ liệu của một flashcard (`SavedWord`), câu hát chứa từ (`WordContext`) và thuật toán gộp xung đột (`mergeJson`) khi đồng bộ giữa nhiều thiết bị.
- **Thành phần & tác dụng chính:**
  - `_readInt(json, key)` & `_readText(json, key)`: hàm phụ đọc an toàn số nguyên (mặc định `0`) và chuỗi (mặc định `''`) từ JSON.
  - `class WordContext`: lưu `songId`, `songTitle`, `lineIndex`, `line`, `lineVi`, và mốc thời gian `startMs`..`endMs` để nghe lại đúng đoạn nhạc. Getter `key = '$songId#$lineIndex'` dùng để nhận diện câu hát trùng.
  - `class SavedWord`: lưu 1 flashcard bất biến gồm `id` (= từ gốc `lemma`), thông tin nghĩa, danh sách `contexts`, lịch `sm2`, bộ đếm `reviewCount`/`lapses`, mốc `createdAt`/`updatedAt`, cờ xóa mềm `isDeleted`. Hỗ trợ `fromJson()`, `toJson()`, `copyWith()`, và `songIds` (dùng lọc theo bài hát).
  - `SavedWord.mergeJson(current, incoming)`: gộp 2 phiên bản của cùng 1 thẻ từ 2 máy.
    - Nếu 1 bên xóa mềm, 1 bên chưa → gọi `_pickNewer()` chọn bản có `updatedAt` mới hơn thắng trọn vẹn.
    - Nếu cùng sống/cùng xóa → gọi `_pickMoreReviewed()` giữ lịch SM-2 của bản có `reviewCount` lớn hơn (bằng nhau thì gọi `_pickNewer()`), đồng thời nối danh sách câu hát bằng `_joinContexts()` không trùng.
  - `_pickMoreReviewed()`, `_pickNewer()`, `_contentText()`, `_joinContexts()`: các hàm phụ đảm bảo phép gộp có tính **giao hoán** và **lũy đẳng** (gộp theo thứ tự nào hay gộp nhiều lần đều ra 1 kết quả thống nhất trên mọi máy).

### 3.4. [vocabulary_repository.dart](src/lib/features/vocabulary/data/vocabulary_repository.dart)
- **Ý nghĩa file:** Tầng kho dữ liệu trung tâm của mảng từ vựng. Mọi màn hình đều gọi qua file này để đọc/ghi, đảm bảo tách biệt giữa các tài khoản (`words_{uid}`), hoạt động offline-first và báo sự kiện sang mô-đun Tiến độ (M4).
- **Thành phần & tác dụng chính:**
  - `enum SaveWordOutcome`: 4 kết quả khi lưu (`created`, `contextAdded`, `alreadySaved`, `restored`) để UI hiện đúng thông báo.
  - `_box` & `_isGuest`: tạo box riêng `words_$uid` cho từng user; nếu là tài khoản `guest` thì không xếp hàng đồng bộ cloud.
  - Nhóm hàm đọc: `watch()` (stream báo khi box đổi để UI tự vẽ lại), `words()` (tất cả thẻ chưa xóa, mới nhất đứng trước), `due()` (các thẻ đã đến hạn ôn, quá hạn lâu nhất đứng trước), `byId(id)` (tìm kể cả thẻ đã xóa mềm), `isSaved(lemma)`.
  - `_write(word)` & `_emitWordSaved(id, context)`: cổng ghi duy nhất — ghi vào Hive trước rồi (nếu `!_isGuest`) gọi `_sync.enqueue('users/$uid/words/${word.id}', ...)`; sau đó phát sự kiện `word:$id` sang M4 để thưởng XP 1 lần/từ.
  - `save(...)`: tách gọn 2 nhánh: (1) thẻ đang sống → nếu trùng câu hát trả `alreadySaved`, nếu câu hát mới thì nối thêm `WordContext`, giữ nguyên lịch SM-2 (`contextAdded`); (2) chưa có hoặc từng xóa mềm → tạo thẻ mới với hạn ôn ngay bây giờ (`created` / `restored`).
  - `review(id, grade)`: gọi `Sm2.review()` tính lịch mới, tăng `reviewCount` (và `lapses` nếu bấm Quên), ghi qua `_write()`, phát sự kiện XP gắn theo ngày `dayKey(now)` để mỗi từ chỉ thưởng XP ôn 1 lần/ngày.
  - `delete(id)`: xóa mềm (`isDeleted: true`) qua `_write()` để việc xóa được đồng bộ.
  - `pull()`: gọi `_sync.pull('users/$uid/words', _box)` kéo từ mới từ cloud về và tự gộp.

### 3.5. [word_lookup_sheet.dart](src/lib/features/vocabulary/presentation/word_lookup_sheet.dart)
- **Ý nghĩa file:** Giao diện bảng tra từ dạng kéo từ đáy màn hình (Bottom Sheet) khi người học chạm một từ trong lời bài hát hoặc mục từ khóa.
- **Thành phần & tác dụng chính:**
  - `showWordLookup(...)`: hàm tiện ích mở `showModalBottomSheet` chứa `WordLookupSheet`.
  - `_translateWord(text)`: gọi dịch vụ dịch máy (ML Kit) khi từ không có trong từ điển offline; lần đầu tự kiểm tra và tải gói ngôn ngữ Anh–Việt.
  - `_save(result)`: chọn nghĩa theo thứ tự ưu tiên **từ điển offline → dịch máy → người học tự nhập**, đóng gói ngữ cảnh bằng `_currentContext()`, gọi `VocabularyRepository.save()` và hiện thông báo qua `_outcomeMessage()`.
  - Các hàm dựng UI: `build()` (theo dõi `dictionaryProvider` và cộng `keyboardHeight` để không che ô nhập), `_content()`, `_header()` (hiện từ gốc, dạng trong bài và nút loa TTS), `_dictionaryMeaning()`, `_missingMeaning()`, `_lyricLine()`, `_saveButton()` (tự đổi nhãn sang "Đã lưu · thêm ngữ cảnh câu này" hoặc khóa nút `isLocked` nếu không còn gì để thêm).

### 3.6. [vocabulary_screen.dart](src/lib/features/vocabulary/presentation/vocabulary_screen.dart)
- **Ý nghĩa file:** Tab "Từ vựng" hiển thị toàn bộ flashcard đã lưu, cho phép tìm kiếm, lọc theo bài hát, nghe phát âm, nghe lại câu hát, xóa từ và bắt đầu ôn tập.
- **Thành phần & tác dụng chính:**
  - `filterWords(words, query, songId)`: hàm thuần lọc danh sách theo từ tiếng Anh / nghĩa tiếng Việt và theo bài hát.
  - `playWordContext(ref, lyric)`: hàm dùng chung (cả `ReviewScreen` dùng) mở bài hát trong trình phát của M1 và phát đúng đoạn `startMs..endMs` chứa từ.
  - `VocabularyScreen`: theo dõi `savedWordsProvider` và `dueWordsProvider`; có ô tìm kiếm, dropdown `_songFilter()` (chỉ liệt kê bài có chứa từ đã lưu), dòng đếm thống kê và nút nổi `_reviewButton()` ("Ôn X từ").
  - `_WordTile`: một thẻ từ trong danh sách, bọc trong `Dismissible` để vuốt trái xóa (`_deleteBackground()`, `_confirmDelete()`, `_deleteWord()`), nút loa phát âm, `_title()` (từ + IPA), `_subtitle()` (nghĩa + ngày ôn + số câu hát), chạm vào gọi `_openDetail()`.
  - `_WordDetail`: bottom sheet chi tiết hiển thị đầy đủ nghĩa, ví dụ, thông số SM-2 (`EF`, khoảng cách ngày, số lần ôn), danh sách câu hát kèm nút phát đoạn nhạc (`_lyricTile()`) và nút xóa.

### 3.7. [review_screen.dart](src/lib/features/vocabulary/presentation/review_screen.dart)
- **Ý nghĩa file:** Màn hình ôn tập flashcard theo thuật toán SM-2 với hiệu ứng lật thẻ 3D.
- **Thành phần & tác dụng chính:**
  - `initState()` & `_loadQueue()`: chụp 1 lần danh sách thẻ đến hạn từ `due()` vào `_queue` để việc ôn xong 1 thẻ không làm danh sách nhảy chỉ số giữa phiên.
  - `_grade(grade)`: khóa nút (`_busy = true`), gọi `VocabularyRepository.review()`, ghi nhận vào `_results`, tăng `_index` sang thẻ tiếp theo và úp thẻ lại.
  - `_body(queue)`: điều phối 4 trạng thái (đang tải / không có thẻ cần ôn / đã ôn hết hiện `_Summary` / đang ôn hiện `_reviewing`).
  - `_listenButtons()`: nút nghe phát âm TTS và nút "Nghe đoạn nhạc" của câu hát lưu gần nhất.
  - `_gradeButtons(word)`, `_gradeButton(word, grade)`, `_gradeColor(grade)`: vẽ 4 nút Quên / Khó / Nhớ / Dễ, trên mỗi nút gọi chạy thử `Sm2.review()` (không lưu) để hiện sẵn số ngày ôn lại (`1 ngày`, `6 ngày`, `15 ngày`...).
  - `_FlipCard` & `_rotatedCard()`: hiệu ứng lật thẻ 3D quanh trục Y dùng `TweenAnimationBuilder` và `Matrix4`; qua mốc 90 độ (`progress >= 0.5`) thì đổi sang mặt sau và dùng `fixMirror` xoay bù 180 độ để chữ không bị ngược gương.
  - `_CardFront`, `_CardBack`, `_Summary`: giao diện mặt trước (từ + câu hát), mặt sau (nghĩa + phiên âm + ví dụ + dịch câu hát) và màn tổng kết số từ nhớ.

---

## 4. Chi Tiết Mảng 2 – Đồng Bộ Offline-First Theo Tài Khoản (2 file)

### 4.1. [sync_service.dart](src/lib/core/sync/sync_service.dart)
- **Ý nghĩa file:** Động cơ đồng bộ offline-first cốt lõi: xếp hàng đợi bền vững trong Hive, gửi lên cloud theo đúng tài khoản đang đăng nhập, và tải phần mới từ cloud về gộp vào máy.
- **Thành phần & tác dụng chính:**
  - `typedef DocMerge`, `abstract class RemoteStore`, `class RemoteFetch`, `class StaleRemoteReadException`: định nghĩa giao diện kết nối cloud (app dùng Firestore, unit test dùng bản giả lập trong RAM). Đặc biệt `RemoteStore.syncedAtField = 'syncedAt'` là giờ máy chủ, và `fromServer = false` sẽ bị từ chối bằng `StaleRemoteReadException` để không gộp dữ liệu cache cũ.
  - `enqueue(path, data)`: ghi thao tác vào box `pending_ops` với khóa `<timestamp 20 chữ số>_<UUID>` đảm bảo sắp xếp đúng thứ tự thời gian (FIFO). Nếu là đường dẫn chung (như `songs/...`) thì ghi thêm `'by': author`.
  - `ownerOf(path)`, `_target(uid)`, `_sendableBy(op, uid)`, `pendingCount()`: tách chủ sở hữu từ `users/{uid}/...` hoặc `'by'`, đảm bảo **tài khoản B không bao giờ gửi hoặc thấy thao tác chờ của tài khoản A**, nhưng thao tác của A vẫn được giữ nguyên trong Hive chờ A đăng nhập lại.
  - `flush()` & `_start()`: cơ chế **single-flight + coalesce** (`_running` và `_next`) — tại 1 thời điểm chỉ chạy 1 lượt gửi, mọi lời gọi `flush()` chồng lên sẽ gom chung vào 1 lượt kế tiếp chạy ngay sau đó.
  - `_flushOnce(uid)`: duyệt hàng đợi từ cũ đến mới qua 5 bước: (1) lọc quyền & giữ thứ tự từng tài liệu bằng tập `held`; (2) bỏ qua/dừng nếu thao tác đang treo quá giờ (`_unanswered`); (3) kiểm tra lại phiên đăng nhập ngay trước khi gửi; (4) gọi `remote.upsert(..., merge: _mergerFor(...))` kèm `writeTimeout` (10s) tránh treo khi mất mạng; (5) **chỉ xóa khỏi Hive sau khi server xác nhận**.
  - `_awaitLate(key, write)`: theo dõi ngầm request đã bị timeout — nếu sau đó xác nhận muộn thì xóa khỏi Hive rồi gọi `flush()` gửi tiếp phần còn lại; nếu lỗi thì gỡ khỏi `_unanswered` để lần sau thử lại.
  - `pull(collectionPath, localBox)`: đọc con trỏ `synced` từ `sync_meta` → gọi `fetchChangedSince(path, since)` → kiểm tra `fromServer == true` → tháo `syncedAt`, cập nhật con trỏ lớn nhất, gộp từng tài liệu bằng `_mergerFor` (hoặc `resolve` mặc định theo `updatedAt`) → chỉ ghi Hive khi dữ liệu thực sự thay đổi (`_sameData`) → lưu con trỏ mới.
  - `resolve()`, `_mergerFor()`, `_sameData()`: gộp mặc định Last-Write-Wins, tra cứu hàm gộp theo tên collection, và so sánh sâu JSON.

### 4.2. [account_sync.dart](src/lib/core/sync/account_sync.dart)
- **Ý nghĩa file:** Lớp điều phối quy trình đồng bộ đầy đủ cho 1 tài khoản, gom mọi điểm kích hoạt (mở lại app, có mạng lại, kéo làm mới, đăng nhập, nút "Đồng bộ ngay") vào chung một cửa.
- **Thành phần & tác dụng chính:**
  - `class SyncOutcome`: lưu kết quả chi tiết (`pushed`, `remaining`, `sendFailed`, `pullFailed`, `signedIn`), getter `complete` và `message` để báo trung thực cho người dùng (không bao giờ báo "Đã đồng bộ" khi còn thay đổi chưa gửi hoặc tải về bị lỗi).
  - `isReconciled(uid)`: kiểm tra tài khoản đã tải đối chiếu thành công từ máy chủ ít nhất 1 lần trong phiên chưa (chế độ local thì luôn `true`).
  - `pending()`: đếm số thao tác chờ gửi của tài khoản hiện tại để hiển thị ở màn Cài đặt.
  - `syncNow()` & `_start()`: chống chạy chồng chéo (`_running`/`_next`) giống `SyncService.flush`.
  - `_run()`: chạy tuần tự 3 bước chặt chẽ:
    1. `_send(uid)`: đẩy hàng đợi `flush` trong giới hạn `sendLimit` (20s).
    2. `_downloadThenPublish(uid)`: kiểm tra tài khoản trước và sau khi `_pull(uid)` (trong `pullLimit` 20s) để chống đổi tài khoản giữa chừng; **chỉ khi tải từ server thành công** mới thêm vào `_reconciled` và gọi `_publish(uid)` cập nhật XP công khai (ngăn máy mới cài có XP = 0 ghi đè mất XP thật trên cloud).
    3. `_countWaiting(uid)`: đếm lại số thao tác còn tồn để trả về `SyncOutcome`.

---

## 5. Chi Tiết Mảng 3 – Quản Trị Nội Dung Bài Hát (5 file)

### 5.1. [admin_media_store.dart](src/lib/features/admin/data/admin_media_store.dart)
- **Ý nghĩa file:** Lưu trữ bền vững tệp nhạc và ảnh bìa mà admin chọn từ thiết bị (tránh việc tệp nằm ở cache tạm bị hệ điều hành xóa mất).
- **Thành phần & tác dụng chính:**
  - `AdminMediaStore.persist(ref, songId)`:
    - Nếu `ref` là URL `https://...` hoặc asset có sẵn trong app → trả về luôn, không chép.
    - Bước 1: kiểm tra xem đã từng chép vào `<documents>/admin_media/<songId>_<tên tệp>` chưa; nếu chưa thì tạo thư mục và sao chép vào đó (gắn tiền tố `songId_` tránh trùng tên giữa các bài).
    - Bước 2: nếu có bật Firebase Storage (`uploader != null`), tải tệp lên `songs/$songId/<tên tệp>` và trả về URL cloud.

### 5.2. [song_editor_logic.dart](src/lib/features/admin/domain/song_editor_logic.dart)
- **Ý nghĩa file:** Tập hợp toàn bộ logic thuần của màn biên tập bài hát (tách khỏi UI để chạy unit test nhanh và rõ ràng).
- **Thành phần & tác dụng chính:**
  - `slugify(input)` & `newSongId(title, existingIds)`: đổi tên bài có dấu tiếng Việt sang dạng không dấu nối bằng `-` (tối đa 40 ký tự), gắn thêm 4 ký tự ngẫu nhiên đảm bảo không trùng ID nào đã có.
  - `resizeTranslations(translations, lineCount)`: cân chỉnh số dòng bản dịch cho khớp chính xác số dòng lời LRC (thiếu thì đệm `''`, thừa thì cắt).
  - `parseKeywords(input)`: tách chuỗi từ khóa theo dấu phẩy, cắt khoảng trắng, bỏ rỗng và loại trùng không phân biệt hoa thường.
  - `formatLrc(doc)`: xuất `LrcDocument` ngược ra văn bản `.lrc`; cố ý bỏ thẻ `offset` vì lúc parse đã cộng sẵn độ lệch rồi (ghi lại sẽ bị lệch gấp đôi).
  - `retimeLine(lrcText, lineIndex, at)`: gán lại mốc thời gian câu thứ `lineIndex` tại `at` (làm tròn xuống bội 10 ms theo chuẩn LRC), tự đẩy các câu phía sau lùi tối thiểu 10 ms và kéo các câu phía trước sớm tối thiểu 10 ms để thứ tự thời gian luôn tăng dần hợp lệ; tự bỏ `doc.end` nếu câu cuối vượt quá mốc kết thúc.
  - `class SongDraft`: đóng gói toàn bộ giá trị form đang nhập dở, có `withMedia()` (thay đường dẫn sau khi `AdminMediaStore` lưu xong) và `toSong()` (tạo đối tượng `Song`, kế thừa màu sắc/cờ cũ từ `base`).
  - `class DraftValidation`, `requiredText()`, `mediaRefError()`, `lrcError()`, `validateDraft(d)`: kiểm tra hợp lệ trước khi lưu, phân biệt **lỗi nghiêm trọng (`errors` – chặn lưu)** và **cảnh báo (`warnings` – hỏi xác nhận như câu chưa có bản dịch)**.

### 5.3. [admin_songs_screen.dart](src/lib/features/admin/presentation/admin_songs_screen.dart)
- **Ý nghĩa file:** Màn hình quản lý danh sách tất cả bài hát dành riêng cho quản trị viên.
- **Thành phần & tác dụng chính:**
  - `build()`: kiểm tra quyền `user.isAdmin` trước (chặn người học thường bằng màn hình khóa), sau đó đọc `allSongsProvider` (gồm cả bài đang ẩn) và hiện nút nổi "Thêm bài hát".
  - `_matches(s)`: lọc bài hát theo tên, ca sĩ, đúng trình độ CEFR hoặc từ khóa.
  - `_toggleHidden(song)`: đảo cờ `hidden` và lưu xuống `SongRepository`, giữ trạng thái `_busy` riêng cho từng dòng để hiện vòng xoay ngay trên dòng đó.
  - `_searchField()`, `_songList()`, `_songTile()`, `_hiddenBadge()`: giao diện ô tìm kiếm, dòng thống kê tổng số bài / số bài đang ẩn, ảnh bìa làm mờ 40% + nhãn đỏ "Đang ẩn" và nút mắt ẩn/hiện nhanh.

### 5.4. [song_editor_screen.dart](src/lib/features/admin/presentation/song_editor_screen.dart)
- **Ý nghĩa file:** Form thêm mới (`songId == null`) hoặc chỉnh sửa (`songId != null`) chi tiết một bài hát.
- **Thành phần & tác dụng chính:**
  - `initState()` & `dispose()`: gắn listener `_syncTranslations` vào ô `_lrc`, tự động tải bài cũ nếu đang sửa, và giải phóng toàn bộ `TextEditingController` khi thoát để tránh rò rỉ bộ nhớ.
  - `_load()` & `_fillForm()`: đọc bài cũ và nội dung LRC điền lên form (gán `_lrc.text` trước để tự sinh đủ ô dịch rồi mới điền bản dịch).
  - `_syncTranslations()`: chạy mỗi khi lời LRC thay đổi, tự thêm mới hoặc `.dispose()` bớt ô nhập bản dịch cho khớp đúng số dòng lời.
  - `_draft()`: gom toàn bộ dữ liệu các ô nhập thành `SongDraft`.
  - `_pick()`, `_pickAudio()`, `_pickCover()`, `_pickLrc()`: dùng `FilePicker` chọn tệp nhạc, ảnh bìa hoặc đọc nội dung tệp `.lrc`/`.txt` từ thiết bị.
  - `_openPreview()`: kiểm tra nhạc & LRC hợp lệ, mở `LyricsSyncPreviewScreen` với bài tạm và nhận lại `SyncPreviewResult` (cập nhật LRC mới + độ dài bài `_detectedDuration`).
  - `_save()` & `_confirm()` & `_durationMs()`: quy trình 4 bước: (1) validate form & `validateDraft` (hỏi xác nhận nếu có cảnh báo) → (2) giữ ID cũ hoặc sinh ID mới bằng `newSongId` → (3) lưu bền vững nhạc/ảnh bằng `AdminMediaStore.persist` → (4) gọi `SongRepository.save()` (ghi Hive + xếp hàng sync).
  - 4 hàm dựng UI chia theo khối: `_infoSection()`, `_mediaSection()` (có xem trước ảnh bìa trực tiếp), `_lyricsSection()`, `_translationSection()`, cùng `_appBarActions()` và `_message()`.

### 5.5. [lyrics_sync_preview_screen.dart](src/lib/features/admin/presentation/lyrics_sync_preview_screen.dart)
- **Ý nghĩa file:** Màn hình nghe thử bài hát chưa lưu để admin kiểm tra độ khớp lời và gán lại mốc thời gian LRC trực tiếp theo nhạc.
- **Thành phần & tác dụng chính:**
  - `class SyncPreviewResult`: mang chuỗi `lrcText` đã căn lại và `duration` đo được trả về cho `SongEditorScreen`.
  - `initState()`: dựng lời từ `_lrc`, mở phát thử bằng `PlayerController` (của M1) với ID tạm `__preview_<timestamp>` (tránh bị trình phát bỏ qua vì trùng ID cũ hoặc đọc nhầm cache lời cũ).
  - `_rebuildLyrics()`: phân tích lại `_lrc` mỗi lần gán mốc để danh sách hiển thị timestamp mới ngay.
  - `_mark(position)`: gọi `retimeLine()` đặt câu đang chọn tại vị trí nhạc hiện tại, bật cờ `_changed` ("Đã sửa"), rồi tự chuyển sang câu kế tiếp để admin gán liên tục.
  - `_select(index)`: chạm câu nào thì chọn câu đó và tua nhạc tới đầu câu.
  - `_finish()`: lấy tổng thời lượng nhạc, tạm dừng phát và `pop(SyncPreviewResult(...))`. Kết hợp với `PopScope(canPop: false)` để bấm Back hay bấm "Xong" đều không bị mất công căn mốc.
  - `_errorBanner()`, `_lineList()` (tô đậm câu đang hát, tô nền câu đang chọn), `_controls()` (xếp dọc thời gian và nhãn "Đã sửa" trong `Expanded` để không tràn ngang trên màn hình hẹp).

---

## 6. Bộ Kiểm Thử & Dữ Liệu Đi Kèm (Để Mở Khi Thầy Hỏi Kiểm Thử)

- **Dữ liệu từ điển:** [dictionary.json](src/assets/content/dictionary.json)
- **Unit test:**
  - [sm2_test.dart](src/test/unit/sm2_test.dart) – Kiểm thử công thức SM-2.
  - [vocabulary_progress_test.dart](src/test/unit/vocabulary_progress_test.dart) & [vocabulary_offline_test.dart](src/test/unit/vocabulary_offline_test.dart) – Lưu trùng không tạo thẻ/XP lặp, giữ dữ liệu offline.
  - [sync_service_test.dart](src/test/unit/sync_service_test.dart), [sync_account_test.dart](src/test/unit/sync_account_test.dart), [sync_pull_cursor_test.dart](src/test/unit/sync_pull_cursor_test.dart), [account_sync_test.dart](src/test/unit/account_sync_test.dart) – Hàng đợi theo tài khoản A→B→A, timeout, con trỏ `syncedAt`, chống ghi đè XP.
  - [admin_editor_logic_test.dart](src/test/unit/admin_editor_logic_test.dart) – `slugify`, `retimeLine`, `validateDraft`.
- **Widget test:**
  - [player_vocab_test.dart](src/test/widget/player_vocab_test.dart), [settings_sync_test.dart](src/test/widget/settings_sync_test.dart), [admin_songs_test.dart](src/test/widget/admin_songs_test.dart), [admin_editor_test.dart](src/test/widget/admin_editor_test.dart).
- **Firestore Emulator test & báo cáo kiểm chứng:**
  - [sync_cursor.test.cjs](firebase/test/sync_cursor.test.cjs) và [M2.md](docs/kiem-thu/M2.md).

---

## 7. Gợi Ý Trả Lời Nhanh Khi Vấn Đáp (Q&A)

> [!TIP]
> **Trình tự demo gọn trong 2–3 phút:**
> 1. Mở bài hát → chạm từ → hiện `WordLookupSheet` (giải thích `dictionary.dart` tìm từ gốc `lemma`) → bấm Lưu (chỉ vào `vocabulary_repository.dart`).
> 2. Sang tab Từ vựng (`vocabulary_screen.dart`) → mở chi tiết nghe lại đoạn nhạc → bấm Ôn tập (`review_screen.dart` + `sm2.dart`, chỉ 4 nút tính sẵn số ngày SM-2).
> 3. Mở `sync_service.dart` & `account_sync.dart` giải thích 3 bước `enqueue -> flush -> pull` và chốt chặn không lộ dữ liệu khi đổi tài khoản.
> 4. Vào mục Quản lý bài hát (`admin_songs_screen.dart` → `song_editor_screen.dart` → `lyrics_sync_preview_screen.dart`) demo gán mốc thời gian LRC.

1. **Hỏi: Lưu trùng một từ ở 2 bài hát khác nhau thì sao?**  
   **Đáp:** `SavedWord.id` là từ gốc (`lemma`), nên `VocabularyRepository.save()` nhận ra thẻ đã tồn tại và chỉ thêm câu hát mới (`WordContext`) vào danh sách `contexts`, giữ nguyên lịch SM-2 và không thưởng XP trùng (nhờ mã sự kiện cố định `word:$id`).
2. **Hỏi: Thuật toán SM-2 trong app hoạt động thế nào?**  
   **Đáp:** Mỗi thẻ có hệ số dễ `EF` (khởi đầu 2.5, tối thiểu 1.3), chuỗi nhớ `repetitions` và khoảng cách `intervalDays`. Bấm Quên thì reset chuỗi về 0 và ôn lại sau 1 ngày; nhớ lần 1 → 1 ngày, lần 2 → 6 ngày, từ lần 3 nhân với `EF` mới.
3. **Hỏi: Nếu đang mất mạng thì lưu/ôn từ có bị mất không? Đổi sang tài khoản B thì sao?**  
   **Đáp:** Không mất vì mọi thao tác ghi vào box Hive `words_{uid}` và hàng đợi `pending_ops` trước. Khi A đăng xuất và B đăng nhập, `SyncService` kiểm tra chủ sở hữu từng thao tác (`ownerOf(path)`) nên giữ nguyên hàng đợi của A trong máy, không gửi nhầm dưới tên B và không chặn B; khi A đăng nhập lại sẽ gửi tiếp.
4. **Hỏi: Tại sao `pull()` dùng `syncedAt` của server thay vì `updatedAt` của máy?**  
   **Đáp:** Vì đồng hồ điện thoại có thể lệch hoặc 1 máy offline lâu mới đẩy dữ liệu lên. Dùng mốc giờ máy chủ (`syncedAt >= since`) đảm bảo máy kia không bao giờ bỏ sót dữ liệu gửi muộn.
5. **Hỏi: Tại sao xóa từ không xóa hẳn mà dùng `isDeleted = true`?**  
   **Đáp:** Để đồng bộ được hành động xóa sang thiết bị khác. Nếu xóa cứng trên máy A thì khi `pull()` từ cloud, thẻ cũ từ máy B lại bị kéo ngược về máy A.
6. **Hỏi: Tại sao khi admin chọn tệp nhạc/ảnh lại phải có `AdminMediaStore`?**  
   **Đáp:** Vì `FilePicker` trả về tệp nằm ở vùng cache tạm, hệ điều hành có thể tự xóa sau đó. `AdminMediaStore` sao chép tệp vào thư mục tài liệu riêng của app (`admin_media/`) và tải lên Storage nếu bật.
