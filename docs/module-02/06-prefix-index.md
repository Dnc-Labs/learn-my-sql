# Bài 6: Prefix Index

## Mục tiêu

Hiểu cách tạo index chỉ trên **N ký tự đầu** của cột VARCHAR/TEXT, giúp tiết kiệm dung lượng mà vẫn đảm bảo hiệu quả tìm kiếm. Biết cách chọn N tối ưu và nắm rõ các hạn chế.

---

## Lý thuyết

### Prefix Index là gì?

Khi cột `VARCHAR(255)` hoặc `TEXT` quá dài, việc index toàn bộ giá trị tốn nhiều dung lượng. **Prefix Index** chỉ lấy **N ký tự đầu tiên** để đưa vào B-Tree:

```
Full Index (email VARCHAR(100)):
┌──────────────────────────────┐
│ admin@company.com.vn         │ ← toàn bộ giá trị
│ alice@gmail.com              │
│ bob.nguyen@shopee.vn         │
│ contact@tiki.vn              │
└──────────────────────────────┘

Prefix Index (email(15)):
┌─────────────────┐
│ admin@company.c │ ← chỉ 15 ký tự đầu
│ alice@gmail.com │
│ bob.nguyen@shop │
│ contact@tiki.vn │
└─────────────────┘
```

**Syntax:**

```sql
ALTER TABLE t ADD INDEX idx_col_prefix (column_name(N));
```

### Trade-off: Dung lượng vs Selectivity

```
N quá ngắn (3):          N vừa đủ (15):           N quá dài (50):
┌─────┐                  ┌─────────────────┐      ┌──────────────────────────────┐
│ adm │ ← trùng nhiều    │ admin@company.c │      │ admin@company.com.vn         │
│ adm │                  │ alice@gmail.com │      │ alice@gmail.com              │
│ ali │                  │ bob.nguyen@shop │      │ bob.nguyen@shopee.vn         │
│ ali │                  │ contact@tiki.vn │      │ contact@tiki.vn              │
└─────┘                  └─────────────────┘      └──────────────────────────────┘
  ❌ Selectivity thấp      ✅ Cân bằng tốt          ❌ Tốn dung lượng, gần = full
```

### Cách tìm N tối ưu

So sánh số lượng `DISTINCT` của `LEFT(col, N)` với `DISTINCT` toàn bộ cột. Khi ratio đạt **~90-95%** → đó là N tối ưu:

```sql
SELECT
  COUNT(DISTINCT LEFT(col, N)) / COUNT(DISTINCT col) AS ratio
FROM table_name;
-- ratio ≥ 0.90 → N đủ tốt
```

### Hạn chế quan trọng

```
┌─────────────────────────────┬──────────────────────────────────────────┐
│ Hạn chế                    │ Giải thích                               │
├─────────────────────────────┼──────────────────────────────────────────┤
│ ❌ Không dùng cho ORDER BY  │ Prefix không đủ dữ liệu để sort đúng   │
│ ❌ Không dùng cho GROUP BY  │ Tương tự, không đủ dữ liệu để group    │
│ ❌ Không là Covering Index  │ Luôn phải bookmark lookup về clustered  │
│ ❌ Không hỗ trợ LIKE '%x'  │ Prefix chỉ match từ đầu                │
│ ❌ WHERE = cần verify       │ Phải đọc row gốc kiểm tra full value   │
└─────────────────────────────┴──────────────────────────────────────────┘
```

---

## Thực hành

Bảng `users` (~7.7M rows), cột `email VARCHAR(100)` đã có full index `idx_email`.

### Bước 1: Tìm prefix length tối ưu cho email

```sql
-- Query 1: prefix 5, 10
SELECT
  COUNT(DISTINCT email) AS full_distinct,
  COUNT(DISTINCT LEFT(email, 5)) AS prefix_5,
  COUNT(DISTINCT LEFT(email, 10)) AS prefix_10
FROM sandbox.users;

-- Query 2: prefix 15, 20
SELECT
  COUNT(DISTINCT LEFT(email, 15)) AS prefix_15,
  COUNT(DISTINCT LEFT(email, 20)) AS prefix_20
FROM sandbox.users;
```

Kết quả:

```
┌─────────────────┬─────────────┬───────────┐
│ Prefix Length   │ Distinct    │ Ratio     │
├─────────────────┼─────────────┼───────────┤
│ Full (100)      │ 7,715,443   │ 100%      │
│ LEFT(email, 5)  │ 9           │ ~0.0001%  │
│ LEFT(email, 10) │ 984,989     │ 12.8%     │
│ LEFT(email, 15) │ 7,715,443   │ 100% ✅   │
│ LEFT(email, 20) │ 7,715,443   │ 100%      │
└─────────────────┴─────────────┴───────────┘
```

- **prefix(5) = 9**: Email bắt đầu bằng `user_`, `admin`... chỉ 9 pattern → vô dụng
- **prefix(10) = 984K**: Chỉ 12.8% → vẫn quá thấp
- **prefix(15) = 7.7M**: Đạt 100% → **sweet spot!**

### Bước 2: So sánh dung lượng Full Index vs Prefix Index

```sql
-- Tạo prefix index
ALTER TABLE sandbox.users ADD INDEX idx_email_prefix15 (email(15));

-- So sánh size
SELECT
  index_name,
  ROUND(stat_value * @@innodb_page_size / 1024 / 1024, 2) AS size_mb
FROM mysql.innodb_index_stats
WHERE database_name = 'sandbox'
  AND table_name = 'users'
  AND stat_name = 'size';
```

Kết quả:

```
┌─────────────────────┬──────────┐
│ Index               │ Size MB  │
├─────────────────────┼──────────┤
│ PRIMARY             │ 502.00   │
│ idx_email (full)    │ 281.98   │
│ idx_email_prefix15  │ 254.94   │
└─────────────────────┴──────────┘
```

Tiết kiệm: **281.98 - 254.94 = ~27 MB (~9.6%)**

**Tại sao chỉ 9.6%?** Mỗi entry trong secondary index gồm:

```
┌──────────────────┬──────────┬──────────┐
│ Index Key        │ PK (id)  │ Overhead │
│ (email prefix)   │ 4 bytes  │ ~13 bytes│
└──────────────────┴──────────┴──────────┘

Full:    ~25 bytes (avg email) + 4 + 13 = ~42 bytes/entry
Prefix:  15 bytes              + 4 + 13 = ~32 bytes/entry
```

PK + overhead là chi phí cố định. Với cột dài hơn (URL 255 chars), tiết kiệm sẽ lớn hơn rất nhiều.

### Bước 3: So sánh EXPLAIN — WHERE =

```sql
-- Full index
EXPLAIN SELECT * FROM sandbox.users FORCE INDEX (idx_email)
WHERE email = 'user1000000@example.com';

-- Prefix index
EXPLAIN SELECT * FROM sandbox.users FORCE INDEX (idx_email_prefix15)
WHERE email = 'user1000000@example.com';
```

Kết quả:

```
┌─────────────────────┬──────────┬──────┬───────────────┐
│ Index               │ key_len  │ rows │ Extra         │
├─────────────────────┼──────────┼──────┼───────────────┤
│ idx_email (full)    │ 403      │ 1    │ NULL          │
│ idx_email_prefix15  │ 63       │ 1    │ Using where   │
└─────────────────────┴──────────┴──────┴───────────────┘
```

- **key_len 403 vs 63**: Full = 100×4+3, Prefix = 15×4+3
- **Using where**: Prefix index tìm row qua prefix, nhưng phải quay về clustered index verify full email

```
Full Index:                         Prefix Index:
B-Tree tìm chính xác:              B-Tree tìm prefix:
"user1000000@example.com"           "user1000000@ex"
     │                                   │
     ▼                                   ▼
  ✅ Match → trả về luôn             Có thể match nhiều row
                                         │
                                         ▼
                                    Quay về row gốc verify
                                    full email → "Using where"
```

### Bước 4: Chứng minh Prefix Index KHÔNG hỗ trợ ORDER BY

```sql
-- Full index + ORDER BY
EXPLAIN SELECT * FROM sandbox.users FORCE INDEX (idx_email)
ORDER BY email LIMIT 10;

-- Prefix index + ORDER BY
EXPLAIN SELECT * FROM sandbox.users FORCE INDEX (idx_email_prefix15)
ORDER BY email LIMIT 10;
```

Kết quả:

```
┌─────────────────────┬───────┬──────┬───────────────────┐
│ Index               │ type  │ rows │ Extra             │
├─────────────────────┼───────┼──────┼───────────────────┤
│ idx_email (full)    │ index │ 10   │ NULL              │
│ idx_email_prefix15  │ ALL   │ 7.8M │ Using filesort   │
└─────────────────────┴───────┴──────┴───────────────────┘
```

Prefix Index bị MySQL **bỏ hoàn toàn** vì thứ tự prefix ≠ thứ tự full value:

```
Prefix: "admin@company.c" < "admin@company.o"  (so sánh theo prefix)
Full:   "admin@company.com" < "admin@company.org"  (so sánh full)

→ Thứ tự có thể giống, nhưng MySQL KHÔNG THỂ đảm bảo
→ Bỏ index, full scan 7.8M rows + filesort ❌
```

### Dọn dẹp

```sql
ALTER TABLE sandbox.users DROP INDEX idx_email_prefix15;
```

---

## Tổng kết

```
┌──────────────────────┬──────────────────┬──────────────────────────────┐
│ Tiêu chí             │ Full Index       │ Prefix Index                 │
├──────────────────────┼──────────────────┼──────────────────────────────┤
│ Dung lượng           │ Lớn              │ Nhỏ hơn (tiết kiệm)         │
│ WHERE = exact match  │ ✅ Tốt           │ ✅ Tốt (+ verify)            │
│ WHERE LIKE 'abc%'    │ ✅ Tốt           │ ✅ Tốt (nếu pattern ≤ N)     │
│ ORDER BY             │ ✅ Hỗ trợ        │ ❌ KHÔNG hỗ trợ              │
│ GROUP BY             │ ✅ Hỗ trợ        │ ❌ KHÔNG hỗ trợ              │
│ Covering Index       │ ✅ Có thể        │ ❌ KHÔNG BAO GIỜ             │
│ Tốc độ write         │ Chậm hơn         │ Nhanh hơn (index nhỏ)       │
└──────────────────────┴──────────────────┴──────────────────────────────┘
```

**Khi nào dùng Prefix Index?**

```
✅ Cột VARCHAR/TEXT rất dài (URL, description, address)
✅ Query chỉ dùng WHERE = hoặc LIKE 'abc%'
✅ KHÔNG cần ORDER BY / GROUP BY trên cột đó
✅ Bảng rất lớn, cần tiết kiệm storage

❌ KHÔNG dùng khi cần ORDER BY / GROUP BY
❌ KHÔNG dùng khi cần Covering Index
❌ KHÔNG dùng khi cột ngắn (VARCHAR(20)) — full index đủ nhỏ rồi
```

---

## Production Notes

1. **URL indexing (Shopee/Tiki)**: Bảng `product_urls` có cột `url VARCHAR(500)`. Full index quá lớn → dùng `INDEX url(50)` để tìm kiếm theo URL. Tiết kiệm ~80% storage so với full index.

2. **Chọn N bằng thực nghiệm**: Luôn chạy `COUNT(DISTINCT LEFT(col, N))` với nhiều N khác nhau. Đừng đoán — data thực tế có thể bất ngờ (ví dụ email prefix(5) chỉ có 9 distinct!).

3. **Alternative: Hash Index**: Nếu chỉ cần exact match (`WHERE url = '...'`), cân nhắc thêm cột `url_hash = CRC32(url)` rồi index cột hash (4 bytes) thay vì prefix. Nhanh hơn và nhỏ hơn, nhưng không hỗ trợ range query.

4. **TEXT/BLOB bắt buộc dùng Prefix**: MySQL **không cho phép** full index trên cột TEXT/BLOB. Bắt buộc phải chỉ định prefix length: `INDEX (description(100))`.

---

## Câu hỏi suy ngẫm

### Câu 1

**Q:** Bảng `articles` có cột `title VARCHAR(200)`. Bạn cần query:
- `WHERE title = '...'` (tìm bài viết)
- `ORDER BY title` (sort theo tên)

Bạn có nên dùng Prefix Index trên `title` không?

**A:** **Không!** Vì cần `ORDER BY title` → Prefix Index không hỗ trợ ORDER BY → MySQL sẽ bỏ index và filesort toàn bộ bảng. Trường hợp này phải dùng **Full Index** trên `title`.

### Câu 2

**Q:** Bảng `logs` (500M rows) có cột `request_url TEXT` chứa URL dài trung bình 120 ký tự. Query chỉ dùng `WHERE request_url = '...'`. Bạn sẽ chọn cách nào?

- A) Prefix Index `request_url(50)`
- B) Thêm cột `url_hash INT` + index trên hash
- C) Full Index trên `request_url`

**A:**
- **C sai** — MySQL không cho full index trên TEXT
- **A được** — Prefix Index tiết kiệm, nhưng cần kiểm tra selectivity tại prefix(50)
- **B tối ưu nhất** — `CRC32(request_url)` chỉ 4 bytes, index cực nhỏ, exact match cực nhanh. Cần thêm `WHERE url_hash = CRC32('...') AND request_url = '...'` để handle hash collision

→ Trong production (Grab tracking, Shopee click logs), option B là lựa chọn phổ biến nhất cho bảng log lớn.

### Câu 3 (Bonus)

**Q:** Tại sao prefix(5) trên cột email chỉ cho ra 9 distinct values trong 7.7M rows?

**A:** Vì email trong bảng test được generate theo pattern: `user1@...`, `user2@...`, `admin@...`, v.v. 5 ký tự đầu chỉ capture phần `user_` hoặc `admin` — gần như tất cả email bắt đầu giống nhau. Đây là minh chứng rõ ràng: **phải kiểm tra selectivity bằng data thật, không được đoán**.
