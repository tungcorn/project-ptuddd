# Sơ Đồ Luồng Chạy Chi Tiết – Module Từ Vựng, Tra Từ & Flashcard SM-2 (M2)

> **Tác giả:** Nguyễn Hải Ninh (`HaiNinh1`) – Nhóm 10 · 65KTPM  
> **Phạm vi:** Toàn bộ 7 file trong `nhom10-65ktpm/src/lib/features/vocabulary/` (đã đồng bộ tên hàm theo bản code mới nhất) cùng các điểm kết nối trực tiếp với **Player (M1)**, **Hive & SyncService (M2)** và **Tiến độ/XP (M4)**.

---

## 1. Sơ Đồ Kiến Trúc Tổng Thể Toàn Module

Toàn bộ module đi theo mô hình **Feature-first + Clean Architecture rút gọn (3 tầng)** kết hợp **Repository Pattern** và **Riverpod**:
- **`presentation/` (3 màn hình):** Chỉ hiển thị UI và nhận thao tác chạm, **không tự đụng Hive hay Firestore**.
- **`data/` (`vocabulary_repository.dart`):** Cổng đọc/ghi duy nhất theo nguyên tắc **Offline-First** (`_write()` ghi Hive trước → xếp hàng `SyncService` nếu `!_isGuest` → phát sự kiện XP sang M4).
- **`domain/` (3 file thuần Dart):** Chứa cấu trúc dữ liệu và thuật toán thuần túy, không phụ thuộc Flutter hay database.

```mermaid
flowchart TD
  subgraph M1["Mô-đun M1 (Player)"]
    PS["player_screen.dart\nChạm từ trong lời / Chip Từ khóa"]:::ext
    PC["PlayerController\nPhát đoạn nhạc startMs..endMs"]:::ext
  end

  subgraph UI["Tầng Giao diện (lib/features/vocabulary/presentation/)"]
    WLS["word_lookup_sheet.dart\nshowWordLookup / _translateWord / _save / _saveButton"]:::ui
    VS["vocabulary_screen.dart\nfilterWords / playWordContext / _WordTile / _WordDetail"]:::ui
    RS["review_screen.dart\n_loadQueue / _FlipCard / _gradeButton / _grade"]:::ui
  end

  subgraph DATA["Tầng Kho dữ liệu (lib/features/vocabulary/data/)"]
    VR["vocabulary_repository.dart\nsave / review / delete / words / due / _write / _emitWordSaved"]:::data
  end

  subgraph DOMAIN["Tầng Logic thuần (lib/features/vocabulary/domain/)"]
    DICT["dictionary.dart\nlookup (3 cách) / guessLemmas / _cutEnd / _verbGuesses"]:::logic
    SW["saved_word.dart\nWordContext / SavedWord / mergeJson / _pickMoreReviewed / _pickNewer"]:::logic
    SM2["sm2.dart\nReviewGrade / Sm2State / Sm2.review / _nextEase / _nextInterval"]:::logic
  end

  subgraph INFRA["Hạ tầng dùng chung & M4"]
    HIVE["LocalStore (Hive CE)\nBox words_{uid}"]:::store
    SYNC["SyncService & AccountSync\nBox pending_ops <-> Firestore"]:::store
    M4["AppEventBus -> ProgressService (M4)\nCộng XP chống trùng & Streak"]:::ext
  end

  PS -->|"showWordLookup(word, song, line)"| WLS
  WLS -->|"dict.lookup(word)"| DICT
  WLS -->|"repository.save(lemma, context)"| VR

  VS -->|"ref.watch(savedWords / dueWords)\n& _deleteWord() -> delete(id)"| VR
  VS -->|"playWordContext()"| PC
  VS -->|"Bấm _reviewButton() (/review)"| RS

  RS -->|"_loadQueue() gọi due()\n& _grade() gọi review()"| VR
  RS -->|"_gradeButton() chạy thử Sm2.review()"| SM2
  RS -->|"_listenButtons() -> playWordContext()"| PC

  VR -->|"Tạo / copyWith / JSON"| SW
  VR -->|"Tính lịch ôn mới"| SM2
  VR -->|"1. _write(): put() xuống Hive"| HIVE
  VR -->|"2. _write(): enqueue() nếu !_isGuest"| SYNC
  VR -->|"3. _emitWordSaved() / review event"| M4
  SYNC -->|"mergeJson() khi push/pull"| SW
  HIVE -.->|"watch() + liveQuery tự vẽ lại UI"| VS

  classDef ui fill:#1e3a5f,stroke:#60a5fa,stroke-width:2px,color:#ffffff
  classDef data fill:#14532d,stroke:#4ade80,stroke-width:2px,color:#ffffff
  classDef logic fill:#3b2f63,stroke:#c084fc,stroke-width:2px,color:#ffffff
  classDef store fill:#5c3a14,stroke:#fbbf24,stroke-width:2px,color:#ffffff
  classDef ext fill:#334155,stroke:#94a3b8,stroke-width:2px,color:#ffffff
```

---

## 2. Luồng 1: Nghe Nhạc → Chạm Từ → Tra Từ → Lưu Flashcard → Cộng XP

Điểm bắt đầu nằm ở `player_screen.dart` tại 2 vị trí:
1. Chạm trực tiếp vào từ gạch chân trong lời bài hát (`_LineTile` dùng `tokenizeLine()` + `TapGestureRecognizer`).
2. Chạm vào chip **Từ khóa** (`ActionChip`) ở thanh ngang phía dưới lời bài hát.

```mermaid
sequenceDiagram
  actor User as Người học
  participant Player as player_screen.dart (M1)
  participant Sheet as word_lookup_sheet.dart
  participant Dict as dictionary.dart
  participant Repo as vocabulary_repository.dart
  participant Hive as Hive (words_uid)
  participant Sync as SyncService (pending_ops)
  participant Bus as AppEventBus / M4 XP

  User->>Player: Chạm vào từ "stars" trong câu hát
  Player->>Sheet: showWordLookup(context, word: "stars", song, line)
  Sheet->>Dict: dict.lookup("stars")
  Note over Dict: Cách 1: tra _forms["stars"] -> "star"
  Note over Dict: Cách 2: tra thẳng _entries
  Note over Dict: Cách 3: guessLemmas() dùng _cutEnd() & _verbGuesses()
  Dict-->>Sheet: LookupResult(surface: "stars", lemma: "star", entry)

  alt Có trong từ điển offline (entry != null)
    Sheet-->>User: _dictionaryMeaning(): hiện IPA, từ loại, nghĩa, ví dụ + loa TTS
  else Không có trong từ điển offline (entry == null)
    Sheet-->>User: _missingMeaning(): bấm "Dịch máy" (_translateWord) hoặc tự nhập
  end

  User->>Sheet: Bấm nút _saveButton() -> gọi _save(result)
  Sheet->>Repo: save(lemma: "star", meaning, context: _currentContext())
  Repo->>Hive: byId("star") để lấy oldCard (kể cả đã xóa mềm)

  alt Thẻ đang sống (oldCard != null && !oldCard.isDeleted)
    alt Không có câu hát mới hoặc đã trùng c.key (songId#lineIndex)
      Repo-->>Sheet: Trả SaveWordOutcome.alreadySaved (dừng, không ghi/không XP)
    else Câu hát mới
      Note over Repo: copyWith nối thêm context, giữ nguyên lịch SM-2 -> contextAdded
    end
  else Chưa có thẻ hoặc từng xóa mềm (oldCard == null || oldCard.isDeleted)
    Note over Repo: Tạo SavedWord mới với Sm2State(dueAt: now) -> created / restored
  end

  Repo->>Hive: _write() -> put("words_{uid}", "star", json)
  opt Không phải khách (!_isGuest)
    Repo->>Sync: _write() -> enqueue("users/{uid}/words/star", json)
  end
  Repo->>Bus: _emitWordSaved() -> LearningEvent(id: "word:star")
  Note over Bus: Kiểm tra xp_ledger_{uid}["word:star"] -> +10 XP tối đa 1 lần/từ
  Repo-->>Sheet: Trả SaveWordOutcome -> _outcomeMessage() hiện SnackBar
  Hive-->>User: watch() tự bắn dữ liệu mới cập nhật VocabularyScreen
```

---

## 3. Luồng 2: Tab Từ Vựng (`vocabulary_screen.dart`) – Xem, Lọc, Nghe Lại & Xóa Mềm

```mermaid
flowchart TD
  Open["Mở Tab Từ vựng\n(VocabularyScreen)"]:::ui --> Watch["ref.watch(savedWordsProvider)\n& ref.watch(dueWordsProvider)"]:::data
  Watch --> Live["liveQuery() nghe stream repo.watch()\nGọi words() & due() từ Hive words_{uid}"]:::data
  Live --> Empty{"allWords.isEmpty?"}
  Empty -->|"Có"| Guide["_emptyDeck()\nNút sang Thư viện bài hát"]:::ui
  Empty -->|"Không"| Show["_wordList(): hiện danh sách\n+ _reviewButton(dueCount) nếu dueCount > 0"]:::ui

  Show --> Filter["Gõ tìm kiếm / Chọn _songFilter()\n-> filterWords(allWords, query, songId)"]:::logic
  Show --> Tap["Chạm _WordTile -> _openDetail()\nMở _WordDetail (nghĩa, EF/interval SM-2, câu hát)"]:::ui
  Tap --> Play["Bấm Play ở _lyricTile()\n-> playWordContext(ref, lyric)"]:::ui
  Play --> M1["PlayerController.open(song)\nplaySegment(startMs, endMs)"]:::ext

  Show --> Swipe["Vuốt trái Dismissible (_deleteBackground)\nhoặc bấm 'Xóa từ' trong _WordDetail"]:::ui
  Swipe --> Confirm{"_confirmDelete() hỏi xác nhận?"}
  Confirm -->|"Hủy / chạm ngoài"| Stay["Giữ nguyên thẻ"]:::ui
  Confirm -->|"Xóa"| Del["_deleteWord() -> repository.delete(id)\nĐặt isDeleted = true, cập nhật updatedAt"]:::data
  Del --> Write["_write(): ghi Hive + enqueue() nếu !_isGuest\n-> watch() tự ẩn thẻ khỏi UI"]:::store

  Show --> GoReview["Bấm _reviewButton()\n-> context.push('/review')"]:::ui

  classDef ui fill:#1e3a5f,stroke:#60a5fa,stroke-width:2px,color:#ffffff
  classDef data fill:#14532d,stroke:#4ade80,stroke-width:2px,color:#ffffff
  classDef logic fill:#3b2f63,stroke:#c084fc,stroke-width:2px,color:#ffffff
  classDef store fill:#5c3a14,stroke:#fbbf24,stroke-width:2px,color:#ffffff
  classDef ext fill:#334155,stroke:#94a3b8,stroke-width:2px,color:#ffffff
```

---

## 4. Luồng 3: Ôn Tập Flashcard Lật 3D & Thuật Toán SM-2 (`review_screen.dart` + `sm2.dart`)

```mermaid
flowchart TD
  Start["Mở ReviewScreen (/review)"]:::ui --> Snap["initState() -> _loadQueue()\nGọi 1 lần repo.due() chụp vào _queue\n(không ref.watch để tránh lệch _index)"]:::data
  Snap --> CheckQ{"_body(queue) kiểm tra trạng thái"}
  CheckQ -->|"queue == null"| Load["LoadingView"]:::ui
  CheckQ -->|"queue.isEmpty"| NoDue["EmptyState: Không có từ cần ôn"]:::ui
  CheckQ -->|"Còn thẻ"| Front["_reviewing(): hiện _CardFront\n(Từ tiếng Anh + câu hát gần nhất)\nKèm _listenButtons() (TTS & Nghe đoạn nhạc)"]:::ui

  Front --> Flip["Chạm thẻ hoặc bấm _showAnswerButton()\n_FlipCard -> _rotatedCard() xoay Y 0..180° (350ms)\nQua 90° dùng fixMirror xoay bù 180°"]:::ui
  Flip --> Back["Hiện _CardBack\n(Nghĩa, IPA, ví dụ, dịch câu hát)"]:::ui
  Back --> Preview["_gradeButtons() -> 4 nút _gradeButton()\nMỗi nút chạy thử Sm2.review() để hiện trước '$days ngày'\nMàu nền lấy từ _gradeColor()"]:::logic

  Preview --> Pick["Người học bấm 1 nút -> _grade(grade)\nKhóa nút (_busy = true)"]:::ui
  Pick --> RepoRev["VocabularyRepository.review(id, grade)"]:::data
  RepoRev --> Calc["Sm2.review(old, q, now)\nBước 1: _nextEase() -> EF' >= 1.3"]:::logic
  Calc --> Branch{"Bước 2: q < 3 (Quên)?"}
  Branch -->|"Có (Quên)"| Reset["repetitions = 0, lapses + 1\nBước 3: _nextInterval() -> 1 ngày"]:::logic
  Branch -->|"Không (Khó/Nhớ/Dễ)"| Grow["repetitions + 1\nBước 3: _nextInterval()\nLần 1: 1 ngày | Lần 2: 6 ngày | Lần 3+: round(oldDays * ease)"]:::logic

  Reset --> SaveRev["dueAt = now + days\n_write(): ghi Hive + enqueue nếu !_isGuest"]:::store
  Grow --> SaveRev
  SaveRev --> EmitXP["emit LearningEvent\nid = review:{id}:{dayKey}:{ok|miss}\n(M4 thưởng +5 XP tối đa 1 lần/từ/ngày)"]:::ext

  EmitXP --> Next["Thêm vào _results, _index++, _flipped = false"]:::ui
  Next --> Done{"_index >= _queue.length?"}
  Done -->|"Chưa"| Front
  Done -->|"Rồi"| Sum["_Summary: Nhớ correct/total từ\nBấm Xong quay về VocabularyScreen"]:::ui

  classDef ui fill:#1e3a5f,stroke:#60a5fa,stroke-width:2px,color:#ffffff
  classDef data fill:#14532d,stroke:#4ade80,stroke-width:2px,color:#ffffff
  classDef logic fill:#3b2f63,stroke:#c084fc,stroke-width:2px,color:#ffffff
  classDef store fill:#5c3a14,stroke:#fbbf24,stroke-width:2px,color:#ffffff
  classDef ext fill:#334155,stroke:#94a3b8,stroke-width:2px,color:#ffffff
```

---

## 5. Luồng 4: Đồng Bộ Đám Mây & Gộp Xung Đột Thẻ Từ (`SyncService` + `SavedWord.mergeJson`)

Khi cùng 1 tài khoản dùng trên 2 thiết bị (hoặc cài app mới lưu lại từ trước khi kịp tải dữ liệu), collection `users/{uid}/words` **không ghi đè Last-Write-Wins** mà dùng hàm gộp `SavedWord.mergeJson` ở cả 2 chiều đẩy và kéo:

```mermaid
flowchart TD
  Push["Chiều Đẩy (Push)\nSyncService.flush(uid)"]:::data --> Tx["FirestoreRemoteStore.upsert(merge: SavedWord.mergeJson)\nChạy runTransaction(): đọc bản server -> gộp -> ghi + syncedAt"]:::store
  Pull["Chiều Kéo (Pull)\nVocabularyRepository.pull()"]:::data --> Query["fetchChangedSince('users/{uid}/words', cursor)\nTruy vấn syncedAt >= cursor (Source.server, chặn cache)"]:::store

  Tx --> Merge["SavedWord.mergeJson(current, incoming)"]:::logic
  Query --> Merge

  Merge --> DelDiff{"a.isDeleted != b.isDeleted?\n(1 bên xóa, 1 bên còn)"}
  DelDiff -->|"Có"| LaterWins["_pickNewer(a, b)\nChọn bản có updatedAt mới hơn\n(trùng giờ -> ưu tiên xóa -> so _contentText)"]:::logic
  DelDiff -->|"Không (cùng sống/xóa)"| Rank["_pickMoreReviewed(a, b)\nƯu tiên bản có reviewCount lớn hơn\n(bằng nhau mới gọi _pickNewer)"]:::logic
  Rank --> Join["Giữ lịch SM-2 của bản thắng\nHợp danh sách câu hát bằng _joinContexts() không trùng\ncreatedAt = min, updatedAt = max"]:::logic
  Join --> SaveLocal["Ghi kết quả hội tụ vào Firestore / Hive\n(Giao hoán & Lũy đẳng trên mọi thiết bị)"]:::store

  classDef data fill:#14532d,stroke:#4ade80,stroke-width:2px,color:#ffffff
  classDef logic fill:#3b2f63,stroke:#c084fc,stroke-width:2px,color:#ffffff
  classDef store fill:#5c3a14,stroke:#fbbf24,stroke-width:2px,color:#ffffff
```

---

## 6. Bảng Tra Nhanh Vị Trí Code & Tên Hàm Khi Thầy Hỏi

| Câu hỏi / Tính năng cần mở | File cần mở | Hàm / Class trọng tâm (bản mới nhất) |
| --- | --- | --- |
| Nghe nhạc rồi chạm vào từ mở bảng tra ở đâu? | [player_screen.dart](src/lib/features/player/presentation/player_screen.dart) | `_LineTile` (`tokenizeLine` + `TapGestureRecognizer`) và `ActionChip` từ khóa gọi `showWordLookup()` |
| Tra từ điển offline & tìm từ gốc `lemma` thế nào? | [dictionary.dart](src/lib/features/vocabulary/domain/dictionary.dart) | `SongDictionary.lookup()` (3 cách), `guessLemmas()`, `_cutEnd()`, `_verbGuesses()` |
| Từ không có trong từ điển offline thì xử lý sao? | [word_lookup_sheet.dart](src/lib/features/vocabulary/presentation/word_lookup_sheet.dart) | `_missingMeaning()`, `_translateWord()` (ML Kit), ưu tiên nghĩa trong `_save()`, `_saveButton()` |
| Cấu trúc thẻ flashcard, đọc JSON & gộp 2 máy? | [saved_word.dart](src/lib/features/vocabulary/domain/saved_word.dart) | `_readInt()`, `_readText()`, `WordContext.key`, `SavedWord.mergeJson()`, `_pickMoreReviewed()`, `_pickNewer()`, `_contentText()`, `_joinContexts()` |
| Lưu Hive, chống tạo thẻ trùng, chống cộng XP trùng? | [vocabulary_repository.dart](src/lib/features/vocabulary/data/vocabulary_repository.dart) | `_box`, `_isGuest`, `_write()`, `_emitWordSaved()`, `save()` (4 `SaveWordOutcome`), `review()`, `delete()` |
| Danh sách từ tự cập nhật, xóa & phát lại đoạn nhạc? | [vocabulary_screen.dart](src/lib/features/vocabulary/presentation/vocabulary_screen.dart) | `filterWords()`, `playWordContext()`, `_songFilter()`, `_WordTile` (`_deleteBackground`, `_confirmDelete`, `_deleteWord`), `_WordDetail` (`_lyricTile`) |
| Lật thẻ 3D & tính ngày ôn tập SM-2? | [review_screen.dart](src/lib/features/vocabulary/presentation/review_screen.dart) & [sm2.dart](src/lib/features/vocabulary/domain/sm2.dart) | `_loadQueue()`, `_FlipCard` (`_rotatedCard`), `_gradeButtons()`, `_gradeButton()`, `_gradeColor()`, `Sm2.review()` (`_nextEase`, `_nextInterval`) |
| Nối Riverpod Provider cho Từ vựng & Đồng bộ? | [providers.dart](src/lib/core/providers.dart) | `dictionaryProvider`, `vocabularyRepositoryProvider`, `savedWordsProvider`, `dueWordsProvider` |
