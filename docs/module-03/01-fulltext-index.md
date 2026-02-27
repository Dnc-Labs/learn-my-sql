# Bài 1: Fulltext Index — Tìm kiếm văn bản trong MySQL

## Mục tiêu

Hiểu cách MySQL tìm kiếm text dài (body, description, content), so sánh LIKE vs FULLTEXT Index, cách tính Relevance Score, và Boolean Mode.

---

## Lý thuyết

### Vấn đề: LIKE '%keyword%' quá chậm

Khi cần tìm kiếm trong cột text dài (body bài viết, mô tả sản phẩm...), `LIKE '%keyword%'` buộc MySQL phải **quét toàn bộ bảng** (Full Table Scan) vì wildcard `%` ở đầu khiến B-Tree index vô dụng.

### Giải pháp: FULLTEXT Index + Inverted Index

FULLTEXT Index dùng cấu trúc **Inverted Index** — khác hoàn toàn B-Tree:

```
┌─────────────────────────────────────────────┐
│            INVERTED INDEX                   │
├──────────────┬──────────────────────────────┤
│ Keyword      │ Xuất hiện ở rows nào         │
├──────────────┼──────────────────────────────┤
│ optimization │ row 5, 12, 89, 1024...       │
│ database     │ row 1, 3, 7, 42...           │
│ performance  │ row 2, 15, 200...            │
└──────────────┴──────────────────────────────┘

So sánh:
  LIKE '%keyword%'  → quét từng row 1→50K (tuần tự)
  FULLTEXT          → tra bảng "từ → rows" (gần như tức thì)
```

### Tokenization — Keyword được tạo ra như thế nào?

Khi tạo FULLTEXT Index, MySQL đọc từng row và thực hiện:

```
Original: "MySQL optimization improves the database performance"

Bước 1: Tách theo khoảng trắng/dấu câu
  → ["MySQL", "optimization", "improves", "the", "database", "performance"]

Bước 2: Chuyển lowercase
  → ["mysql", "optimization", "improves", "the", "database", "performance"]

Bước 3: Loại bỏ STOPWORDS (36 từ mặc định: a, the, is, at, on, for...)
  → ["mysql", "optimization", "improves", "database", "performance"]
       ⚠️ "the" bị loại

Bước 4: Kiểm tra MIN TOKEN SIZE (mặc định = 3 ký tự)
  → Từ < 3 ký tự bị loại (ví dụ: "is", "at", "AI", "VN")
```

**Một từ muốn trở thành keyword trong inverted index phải thỏa:**

| Điều kiện | Giá trị mặc định |
|---|---|
| Không phải stopword | 36 stopwords mặc định |
| Độ dài >= `innodb_ft_min_token_size` | 3 ký tự |
| Độ dài <= `innodb_ft_max_token_size` | 84 ký tự |

> **Lưu ý:** FULLTEXT không phù hợp cho từ viết tắt ngắn (AI, VN, IT) vì < 3 ký tự. Cần chỉnh `innodb_ft_min_token_size` rồi rebuild index.

---

## Thực hành

### Bước 1: Tạo bảng articles (50K rows)

Bảng `articles` đã được tạo sẵn với 50K rows, mỗi row có `title` và `body` chứa nội dung text.

### Bước 2: LIKE '%keyword%' — Full Table Scan

```sql
SELECT * FROM articles
WHERE body LIKE '%optimization%';
```

- Kết quả: **~0.075 sec**
- EXPLAIN: `type: ALL` (full table scan, quét 50K rows)

### Bước 3: Tạo FULLTEXT Index + MATCH AGAINST

```sql
-- Tạo fulltext index
ALTER TABLE articles ADD FULLTEXT INDEX ft_body(body);

-- Tìm kiếm bằng fulltext
SELECT * FROM articles
WHERE MATCH(body) AGAINST('optimization');
```

- Kết quả: **~0.023 sec** (nhanh hơn ~3.3x)
- EXPLAIN: `type: fulltext`, dùng index `ft_body`

### Bước 4: Relevance Score

```sql
SELECT
    id, title,
    MATCH(body) AGAINST('optimization') AS relevance
FROM articles
WHERE MATCH(body) AGAINST('optimization')
ORDER BY relevance DESC
LIMIT 10;
```

**Cách tính score: TF × IDF**

| Yếu tố | Ý nghĩa |
|---|---|
| **TF** (Term Frequency) | Từ xuất hiện nhiều lần trong row → score cao |
| **IDF** (Inverse Document Frequency) | Từ hiếm trong toàn bảng → score cao |
| **Document Length** | Body ngắn mà chứa keyword → score cao |

Giống Google: trang chứa từ hiếm nhiều lần → xếp hạng cao nhất.

**Kết quả thực nghiệm:**

| Query | Score |
|---|---|
| `AGAINST('optimization')` — 1 từ | 0.3905 |
| `AGAINST('optimization performance')` — 2 từ | 0.5401 (cộng dồn) |

> `MATCH()` xuất hiện 2 lần (SELECT + WHERE) nhưng MySQL chỉ tính 1 lần, không bị double cost.

### Bước 5: Boolean Mode

Thay vì Natural Language Mode (mặc định), Boolean Mode cho phép kiểm soát logic tìm kiếm:

```
┌────────────┬──────────────────────────────────────────┐
│ Toán tử    │ Ý nghĩa                                 │
├────────────┼──────────────────────────────────────────┤
│ +word      │ BẮT BUỘC phải có từ này                 │
│ -word      │ KHÔNG ĐƯỢC có từ này                     │
│ word*      │ Wildcard — bắt đầu bằng "word"          │
│ "a b"      │ Exact phrase — tìm chính xác cụm từ     │
│ word       │ Không dấu — NÊN có (tăng score)         │
└────────────┴──────────────────────────────────────────┘
```

**Toán tử + (bắt buộc):**

```sql
-- Phải có CẢ HAI từ
SELECT id, title,
    MATCH(body) AGAINST('+optimization +performance' IN BOOLEAN MODE) AS relevance
FROM articles
WHERE MATCH(body) AGAINST('+optimization +performance' IN BOOLEAN MODE)
ORDER BY relevance DESC
LIMIT 10;
-- → Score: 0.5401, chỉ rows chứa CẢ HAI từ
```

**Toán tử - (loại trừ):**

```sql
-- Có "optimization" nhưng KHÔNG CÓ "performance"
SELECT id, title,
    MATCH(body) AGAINST('+optimization -performance' IN BOOLEAN MODE) AS relevance
FROM articles
WHERE MATCH(body) AGAINST('+optimization -performance' IN BOOLEAN MODE)
ORDER BY relevance DESC
LIMIT 10;
-- → Score: 0.1952, danh sách rows hoàn toàn khác
```

**Toán tử * (wildcard):**

```sql
-- Tìm từ bắt đầu bằng "optim" → optimization, optimizing, optimize...
SELECT id, title,
    MATCH(body) AGAINST('optim*' IN BOOLEAN MODE) AS relevance
FROM articles
WHERE MATCH(body) AGAINST('optim*' IN BOOLEAN MODE)
ORDER BY relevance DESC
LIMIT 10;
```

**Toán tử "exact phrase":**

```sql
-- Tìm chính xác cụm "database optimization" liền nhau, đúng thứ tự
SELECT id, title,
    MATCH(body) AGAINST('"database optimization"' IN BOOLEAN MODE) AS relevance
FROM articles
WHERE MATCH(body) AGAINST('"database optimization"' IN BOOLEAN MODE)
ORDER BY relevance DESC
LIMIT 10;
-- → Chỉ match rows có 2 từ liền nhau đúng thứ tự
```

**Kết hợp toán tử:**

```sql
-- Ví dụ thực tế: tìm kiếm trên Tiki
AGAINST('+laptop +gaming -secondhand "ram 16gb"' IN BOOLEAN MODE)
-- Phải có: laptop, gaming
-- Loại: secondhand
-- Chính xác cụm: "ram 16gb"
```

---

## So sánh Natural Language Mode vs Boolean Mode

| | Natural Language Mode | Boolean Mode |
|---|---|---|
| **Syntax** | `AGAINST('keyword')` | `AGAINST('...' IN BOOLEAN MODE)` |
| **Toán tử +, -, *, ""** | Không hỗ trợ | Hỗ trợ |
| **Relevance Score** | Tự động sắp xếp theo score | Có score, kết hợp với toán tử |
| **Dùng khi** | Tìm kiếm đơn giản | Cần kiểm soát logic chính xác |

---

## Kết luận

| Phương pháp | Tốc độ | Khi nào dùng |
|---|---|---|
| `LIKE '%keyword%'` | Chậm (full scan) | Bảng nhỏ, query đơn giản, hiếm khi chạy |
| `FULLTEXT` Natural Language | Nhanh | Tìm kiếm content, blog, mô tả sản phẩm |
| `FULLTEXT` Boolean Mode | Nhanh + chính xác | Search box nâng cao, filter phức tạp |

### Production Notes

1. **FULLTEXT chỉ hỗ trợ InnoDB và MyISAM** (InnoDB từ MySQL 5.6+)
2. **Không hỗ trợ tốt tiếng Việt** — mặc định tách theo khoảng trắng, tiếng Việt cần ngram parser: `WITH PARSER ngram`
3. **Với bảng lớn (> 1M rows)**: cân nhắc dùng Elasticsearch/OpenSearch thay vì MySQL FULLTEXT
4. **INSERT/UPDATE chậm hơn** khi có FULLTEXT Index vì phải cập nhật inverted index
5. **Min token size = 3**: từ viết tắt < 3 ký tự không được index (cần chỉnh config nếu cần)

---

## Q&A trong quá trình học

### Q1: Inverted index chỉ ra keyword xuất hiện ở rows nào, vậy keyword là gì, được tạo ra như thế nào?

**A:** Keyword được tạo qua quá trình **Tokenization** — MySQL đọc text trong mỗi row và thực hiện 4 bước:
1. Tách theo khoảng trắng/dấu câu
2. Chuyển lowercase
3. Loại bỏ stopwords (36 từ mặc định: a, the, is, at, on, for...)
4. Loại từ có độ dài < `innodb_ft_min_token_size` (mặc định 3 ký tự)

Chỉ những từ vượt qua cả 4 bước mới trở thành keyword trong inverted index.

### Q2: Nếu nhập text "a bc" thì sao? FULLTEXT có index không?

**A:** Không! Cả hai token đều bị loại:
- `"a"` → stopword + chỉ 1 ký tự → loại
- `"bc"` → chỉ 2 ký tự (< 3, min token size) → loại

→ Dù body chứa "a bc", query `MATCH(body) AGAINST('a bc')` sẽ trả về **0 kết quả**.

FULLTEXT Index chỉ hoạt động với **từng từ riêng lẻ** (word-based), không phải cụm ký tự bất kỳ.

### Q3: Tại sao Relevance Score giống nhau giữa tất cả rows?

**A:** Vì data `articles` được generate đồng đều — mỗi row chứa keyword với tần suất và độ dài body gần như nhau → TF và IDF giống nhau → score giống nhau.

Trong thực tế (bài viết blog, sản phẩm Shopee, mô tả Tiki...) data sẽ **không đồng đều** → score khác nhau rõ rệt giữa các row.

---

## Câu hỏi suy ngẫm

### Câu 1: Trên Shopee/Tiki, khi user tìm "áo thun nam giá rẻ", hệ thống nên dùng Natural Language Mode hay Boolean Mode? Tại sao?

**Trả lời:** Dùng Boolean Mode, vì khi search chứa các từ riêng biệt như "áo thun", "nam", "giá rẻ" thì Boolean Mode cho phép kiểm soát logic tốt hơn (bắt buộc có từ nào, loại từ nào) so với việc tìm đúng cụm từ.

**Review:** Đúng hướng! Bổ sung thêm: thực tế **cả hai mode đều được dùng kết hợp**:
- **Boolean Mode (filter):** `AGAINST('+áo +thun +nam' IN BOOLEAN MODE)` → loại bỏ kết quả không liên quan
- **Natural Language Mode (ranking):** trong các kết quả đã filter, sắp xếp theo relevance score → row chứa "giá rẻ" nhiều hơn lên trên

> Shopee/Tiki thực tế dùng Elasticsearch chứ không dùng MySQL FULLTEXT, nhưng logic Boolean + Ranking vẫn giống nhau.

### Câu 2: Nếu bảng `articles` có 10 triệu rows, sẽ dùng MySQL FULLTEXT hay Elasticsearch?

**Trả lời:** Dùng Elasticsearch.

**Review:** Đúng! Các yếu tố quyết định:

| Yếu tố | MySQL FULLTEXT | Elasticsearch |
|---|---|---|
| Data size | < 1M rows | > 1M rows |
| QPS (query/sec) | Thấp (< 100) | Cao (hàng nghìn) |
| Tiếng Việt | Kém (cần ngram) | Tốt (plugin riêng) |
| Đồng nghĩa/gợi ý | Không hỗ trợ | Synonym, suggest |
| Phân tán | Không | Cluster nhiều node |
| Real-time update | Chậm (rebuild) | Near real-time |
| Chi phí vận hành | Đơn giản | Phức tạp hơn |

**Tóm lại:** MySQL FULLTEXT phù hợp cho app nhỏ, search đơn giản. Khi cần search phức tạp, data lớn, traffic cao → Elasticsearch/OpenSearch.
