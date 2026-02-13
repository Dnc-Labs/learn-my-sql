# Lộ trình học MySQL - Tập trung Index & Tối ưu Database (dành cho lập trình viên có kinh nghiệm)

---

## Module 1: MySQL Storage Engine & Kiến trúc bên trong

### Mục tiêu
Hiểu cách MySQL lưu trữ dữ liệu thật sự ở tầng vật lý, phân biệt được InnoDB vs MyISAM, hiểu tại sao InnoDB là mặc định và gần như luôn là lựa chọn đúng trong production.

### Khái niệm chính
- **InnoDB architecture**: Buffer Pool, Redo Log (WAL), Undo Log, Doublewrite Buffer
- **Page**: đơn vị lưu trữ nhỏ nhất (16KB mặc định), cách data được tổ chức trong page
- **Tablespace**: system tablespace vs file-per-table (`innodb_file_per_table`)
- **Row format**: COMPACT, DYNAMIC, COMPRESSED — ảnh hưởng đến cách lưu VARCHAR, TEXT, BLOB
- **MVCC** (Multi-Version Concurrency Control): cách InnoDB cho phép đọc không bị block bởi ghi
- **InnoDB vs MyISAM**: table-level lock vs row-level lock, transaction support, crash recovery

### Tài liệu đề xuất
- [MySQL 8.0 Reference Manual — InnoDB Storage Engine](https://dev.mysql.com/doc/refman/8.0/en/innodb-storage-engine.html)
- [Jeremy Cole — InnoDB blog series](https://blog.jcole.us/innodb/) — phân tích cấu trúc page rất chi tiết
- Book: "High Performance MySQL" (4th Edition) — Chapter 1 & 6

### Bài tập thực hành

1. **Khởi tạo môi trường**: Dựng MySQL 8.0 bằng Docker (dùng thư mục `master/` trong repo này). Tạo database `sandbox` để thực hành xuyên suốt lộ trình.

2. **So sánh engine**: Tạo 2 bảng giống hệt nhau, một InnoDB một MyISAM. INSERT 100K rows, chạy concurrent UPDATE từ 2 session → quan sát lock behavior khác nhau.

3. **Khám phá Buffer Pool**: Bật `innodb_buffer_pool_dump_at_shutdown`, chạy query rồi kiểm tra `SHOW ENGINE INNODB STATUS` — đọc hiểu phần BUFFER POOL AND MEMORY.

4. **Row format**: Tạo bảng với cột VARCHAR(10000), insert dữ liệu lớn, thử đổi ROW_FORMAT giữa DYNAMIC và COMPACT, dùng `innodb_ruby` hoặc đọc `.ibd` file để thấy sự khác biệt.

5. **MVCC trực quan**: Mở 2 terminal, bắt đầu transaction ở cả 2 với `REPEATABLE READ`. Session A update row, session B SELECT cùng row → giải thích tại sao B vẫn thấy data cũ. Commit ở A, B SELECT lại → vẫn data cũ. B commit rồi SELECT lại → thấy data mới. Ghi lại observation.

6. **Crash recovery**: Insert data, `kill -9` MySQL process (trong Docker: `docker kill`), restart → kiểm tra data có còn không. Lặp lại với MyISAM → so sánh.

### Use case thực tế
- **Hệ thống fintech (ví MoMo, ZaloPay)**: Tại sao PHẢI dùng InnoDB — transaction ACID đảm bảo tiền không mất khi crash giữa chừng. Buffer Pool sizing cho hệ thống có working set ~50GB.

---

## Module 2: B-Tree Index — Nền tảng của mọi tối ưu

### Mục tiêu
Hiểu sâu cấu trúc B+Tree, cách InnoDB tổ chức Clustered Index và Secondary Index, từ đó biết khi nào index giúp ích và khi nào không.

### Khái niệm chính
- **B+Tree structure**: internal node chỉ chứa key, leaf node chứa data, leaf node liên kết với nhau (linked list)
- **Clustered Index**: bảng InnoDB = 1 B+Tree lớn, sắp xếp theo PRIMARY KEY. Nếu không có PK → InnoDB tự tạo hidden 6-byte row ID
- **Secondary Index**: leaf node chứa (indexed columns + PK value). Khi query cần thêm cột → phải **bookmark lookup** (quay lại Clustered Index) — đây gọi là **random I/O** rất tốn kém
- **Covering Index**: khi tất cả cột cần thiết đã nằm trong index → không cần bookmark lookup → nhanh hơn nhiều lần
- **Index selectivity / cardinality**: tỷ lệ giá trị unique / tổng số rows — selectivity càng cao, index càng hiệu quả
- **Prefix index**: index một phần đầu của cột VARCHAR dài — tiết kiệm space nhưng giảm selectivity
- **Left-most prefix rule**: composite index (a, b, c) có thể dùng cho query filter theo (a), (a,b), (a,b,c) — nhưng KHÔNG dùng được cho (b), (c), (b,c)

### Tài liệu đề xuất
- [Use The Index, Luke](https://use-the-index-luke.com/) — **PHẢI ĐỌC**, tài liệu miễn phí tốt nhất về index
- [MySQL 8.0 Reference — InnoDB Index](https://dev.mysql.com/doc/refman/8.0/en/innodb-index-types.html)
- Video: [CMU Database Systems — B+Tree Indexes](https://www.youtube.com/watch?v=BcgMU3r6AvA) (Andy Pavlo)

### Bài tập thực hành

1. **Clustered Index visualization**: Tạo bảng `users(id INT AUTO_INCREMENT PK, email, name, created_at)` với 1M rows (dùng procedure hoặc script generate). So sánh tốc độ `SELECT * WHERE id = 500000` vs `SELECT * WHERE email = 'abc@test.com'` (chưa có index trên email).

2. **Secondary Index + bookmark lookup**: Thêm index trên `email`. Chạy `EXPLAIN SELECT * FROM users WHERE email = 'abc@test.com'` — quan sát `type=ref`. Sau đó `EXPLAIN SELECT email FROM users WHERE email = 'abc@test.com'` — quan sát `Extra: Using index` (covering index). Giải thích sự khác biệt.

3. **Composite index & left-most prefix**:
   - Tạo bảng `orders(id, user_id, status, created_at, total_amount)`
   - Thêm index `idx_user_status_created(user_id, status, created_at)`
   - Test các query: `WHERE user_id = 1`, `WHERE user_id = 1 AND status = 'paid'`, `WHERE status = 'paid'`, `WHERE status = 'paid' AND created_at > '2024-01-01'`
   - Dùng EXPLAIN để xác nhận query nào dùng được index, query nào không

4. **Selectivity experiment**: Tạo bảng `logs` 1M rows với cột `level ENUM('INFO','WARN','ERROR')` (95% INFO, 4% WARN, 1% ERROR). Thêm index trên `level`. So sánh EXPLAIN khi `WHERE level = 'INFO'` (MySQL có thể bỏ qua index vì selectivity quá thấp) vs `WHERE level = 'ERROR'`.

5. **Prefix index**: Tạo bảng với cột `url VARCHAR(2000)`. Thử `ALTER TABLE ADD INDEX idx_url(url(50))` vs `idx_url(url(200))` — dùng `SELECT COUNT(DISTINCT LEFT(url, 50)) / COUNT(*), COUNT(DISTINCT LEFT(url, 200)) / COUNT(*)` để chọn prefix length tối ưu.

6. **Index overhead trên write**: Tạo 2 bảng giống nhau, một có 5 index, một không có index. INSERT 500K rows vào mỗi bảng → đo thời gian. Rút ra kết luận về trade-off read vs write.

### Use case thực tế
- **Shopee/Tiki — trang listing sản phẩm**: Query `WHERE category_id = ? AND price BETWEEN ? AND ? ORDER BY created_at DESC LIMIT 20`. Composite index nào tối ưu? Tại sao thứ tự cột trong index quan trọng?
- **Hệ thống log (ELK alternative dùng MySQL)**: Bảng hàng trăm triệu rows, query theo `service_name + level + time_range`. Prefix index cho cột `message`.

---

## Module 3: Các loại Index nâng cao

### Mục tiêu
Nắm vững các loại index ngoài B+Tree: Fulltext, Spatial, Hash, Functional Index, Invisible Index. Biết khi nào dùng loại nào.

### Khái niệm chính
- **Fulltext Index**: inverted index cho tìm kiếm văn bản. Natural Language Mode vs Boolean Mode. Stopwords, minimum word length, `ft_min_word_len`
- **Hash Index** (Memory engine) và **Adaptive Hash Index** (InnoDB tự quản lý, không tạo được thủ công)
- **Spatial Index** (R-Tree): cho dữ liệu địa lý POINT, POLYGON. Dùng với `ST_Contains`, `ST_Distance_Sphere`
- **Functional Index** (MySQL 8.0+): index trên expression, ví dụ `INDEX((LOWER(email)))`, `INDEX((CAST(json_col->'$.price' AS DECIMAL(10,2))))`
- **Invisible Index**: ẩn index khỏi optimizer mà không xóa — dùng để test xem xóa index có ảnh hưởng gì không trước khi thật sự xóa
- **Descending Index** (MySQL 8.0+): `INDEX(created_at DESC)` — hữu ích cho ORDER BY ... DESC
- **Index trên generated column**: tạo virtual/stored column từ JSON rồi index

### Tài liệu đề xuất
- [MySQL 8.0 — Fulltext Search](https://dev.mysql.com/doc/refman/8.0/en/fulltext-search.html)
- [MySQL 8.0 — Functional Key Parts](https://dev.mysql.com/doc/refman/8.0/en/create-index.html#create-index-functional-key-parts)
- [MySQL 8.0 — Invisible Indexes](https://dev.mysql.com/doc/refman/8.0/en/invisible-indexes.html)
- [Planet MySQL blog](https://planet.mysql.com/) — nhiều bài viết hay về index nâng cao

### Bài tập thực hành

1. **Fulltext search**: Tạo bảng `articles(id, title, body TEXT)` với 50K rows (crawl hoặc generate nội dung). Thêm FULLTEXT INDEX. So sánh: `WHERE body LIKE '%keyword%'` (full table scan) vs `WHERE MATCH(body) AGAINST('keyword')`. Đo thời gian và EXPLAIN.

2. **Boolean mode**: Dùng bảng articles, thử các query: `MATCH(body) AGAINST('+mysql -postgresql' IN BOOLEAN MODE)`, `MATCH(body) AGAINST('"exact phrase"' IN BOOLEAN MODE)`. Hiểu cú pháp +, -, *, "".

3. **Spatial Index**: Tạo bảng `stores(id, name, location POINT NOT NULL SRID 4326)`. Insert 10K cửa hàng với tọa độ random ở Việt Nam. Query: "Tìm 10 cửa hàng gần nhất trong bán kính 5km từ vị trí user" dùng `ST_Distance_Sphere`. So sánh có/không có SPATIAL INDEX.

4. **Functional Index**: Bảng `users` có cột `email`. App luôn query `WHERE LOWER(email) = ?`. Thử EXPLAIN → thấy index trên `email` không dùng được (vì hàm LOWER phá index). Tạo functional index `INDEX((LOWER(email)))` → EXPLAIN lại.

5. **Invisible Index — safe drop strategy**: Bảng `orders` có 5 index. Dùng `ALTER TABLE orders ALTER INDEX idx_xxx INVISIBLE`. Monitor slow query log 1 ngày (hoặc chạy benchmark workload). Nếu không có slow query mới → an toàn xóa index đó.

6. **JSON + Generated Column + Index**: Tạo bảng `products(id, attributes JSON)` với data dạng `{"color": "red", "size": "XL", "brand": "Nike"}`. Tạo generated column `brand VARCHAR(100) AS (JSON_UNQUOTE(attributes->'$.brand')) STORED` rồi index. So sánh performance query theo brand.

### Use case thực tế
- **Tiki/Shopee — tìm kiếm sản phẩm**: Fulltext index cho search bar. Khi nào cần chuyển sang Elasticsearch thay vì MySQL Fulltext?
- **Grab/Be — tìm tài xế gần nhất**: Spatial Index + `ST_Distance_Sphere`. Tại sao thực tế Grab dùng thêm geohash?
- **App e-commerce có product attributes linh hoạt**: JSON column + generated column + index thay vì EAV pattern.

---

## Module 4: EXPLAIN & Execution Plan — Đọc hiểu chiến lược MySQL

### Mục tiêu
Thành thạo đọc EXPLAIN / EXPLAIN ANALYZE, hiểu optimizer chọn index và join strategy như thế nào, từ đó biết chính xác query chậm ở đâu.

### Khái niệm chính
- **EXPLAIN output columns**: id, select_type, table, partitions, type, possible_keys, key, key_len, ref, rows, filtered, Extra
- **Access type (cột `type`)** từ tốt → xấu: `system` > `const` > `eq_ref` > `ref` > `range` > `index` > `ALL`
- **key_len**: cho biết bao nhiêu phần của composite index được dùng (tính bằng byte: INT=4, VARCHAR(n) utf8mb4 = 4n+2, NULL thêm 1)
- **Extra column**: `Using index` (covering), `Using where` (filter sau khi đọc), `Using temporary` (cần temp table), `Using filesort` (cần sort ngoài index), `Using index condition` (Index Condition Pushdown)
- **EXPLAIN ANALYZE** (MySQL 8.0.18+): chạy query thật và cho thời gian thực tế từng bước — quan trọng hơn EXPLAIN thường vì cho biết actual rows vs estimated rows
- **EXPLAIN FORMAT=JSON / FORMAT=TREE**: chi tiết hơn format mặc định
- **Index Condition Pushdown (ICP)**: filter được push xuống storage engine thay vì server layer → giảm rows phải đọc
- **Optimizer hints**: `USE INDEX`, `FORCE INDEX`, `IGNORE INDEX`, `/*+ ... */` syntax

### Tài liệu đề xuất
- [MySQL EXPLAIN Explained](https://dev.mysql.com/doc/refman/8.0/en/explain-output.html) — official docs
- [MySQL EXPLAIN ANALYZE](https://dev.mysql.com/doc/refman/8.0/en/explain.html#explain-analyze)
- [Percona — EXPLAIN demystified](https://www.percona.com/blog/) — search "explain" trên blog Percona
- Tool: [MySQL Visual Explain](https://mysqlserverteam.com/) hoặc dùng MySQL Workbench Visual Explain

### Bài tập thực hành

1. **Đọc EXPLAIN cơ bản**: Chuẩn bị schema `users`, `orders`, `order_items`, `products` (mỗi bảng 100K+ rows). Chạy EXPLAIN cho 10 query khác nhau, ghi lại và giải thích từng cột output. Mục tiêu: nhìn EXPLAIN output phải đọc được ngay.

2. **key_len detective**: Với composite index `(user_id INT, status VARCHAR(20), created_at DATETIME)`:
   - `WHERE user_id = 1` → key_len = 4
   - `WHERE user_id = 1 AND status = 'paid'` → key_len = 4 + 82 = 86
   - Tính key_len cho từng trường hợp, verify bằng EXPLAIN thật

3. **EXPLAIN ANALYZE — actual vs estimated**: Viết query có JOIN 3 bảng. So sánh `rows` trong EXPLAIN vs actual rows trong EXPLAIN ANALYZE. Khi nào estimated sai nhiều? (thường do statistics cũ → chạy `ANALYZE TABLE`)

4. **Phát hiện Using filesort & Using temporary**: Viết query `SELECT * FROM orders WHERE user_id = 1 ORDER BY total_amount` khi index là `(user_id, created_at)`. EXPLAIN sẽ thấy `Using filesort`. Sửa index hoặc sửa query để loại bỏ filesort.

5. **Index Condition Pushdown**: Tạo index `(last_name, first_name)`. Query `WHERE last_name LIKE 'Ngu%' AND first_name LIKE 'V%'`. EXPLAIN sẽ thấy `Using index condition`. Tắt ICP bằng `SET optimizer_switch='index_condition_pushdown=off'` và so sánh.

6. **Optimizer hints thực chiến**: Viết query mà MySQL chọn sai index (ví dụ full table scan khi có index tốt hơn). Dùng `FORCE INDEX(idx_name)` để ép MySQL chọn đúng. Sau đó thử `ANALYZE TABLE` xem MySQL có tự chọn đúng không.

### Use case thực tế
- **Team DBA review slow query**: Khi nhận alert slow query từ production, bước đầu tiên luôn là `EXPLAIN ANALYZE`. Đọc output → xác định bottleneck → đề xuất index hoặc rewrite query.
- **Hệ thống Tiki — query report**: Query dashboard báo cáo doanh thu JOIN 5 bảng, chạy 30s. Dùng EXPLAIN ANALYZE phát hiện nested loop join quét 2M rows ở bước giữa → thêm index → giảm còn 200ms.

---

## Module 5: Query Optimization — Viết query nhanh

### Mục tiêu
Biết cách viết và tối ưu query đúng cách: tránh các anti-pattern phổ biến, hiểu cách optimizer hoạt động, master các kỹ thuật rewrite query.

### Khái niệm chính
- **Sargable queries**: query có thể dùng index. Anti-pattern: `WHERE YEAR(created_at) = 2024` (không dùng được index) → viết lại `WHERE created_at >= '2024-01-01' AND created_at < '2025-01-01'`
- **Avoiding function on indexed column**: `WHERE LOWER(email) = ?`, `WHERE amount + 10 > 100`, `WHERE DATE(created_at) = '2024-01-01'` — tất cả phá index
- **JOIN optimization**: Nested Loop Join (MySQL chủ yếu dùng), Hash Join (MySQL 8.0.18+ cho equi-join không có index), Block Nested Loop (cũ). Thứ tự join ảnh hưởng performance — optimizer quyết định nhưng không phải lúc nào cũng đúng
- **Subquery vs JOIN vs EXISTS**: khi nào dùng gì. MySQL 8.0 đã cải thiện subquery optimization nhiều nhưng vẫn có trường hợp JOIN nhanh hơn
- **LIMIT optimization**: `LIMIT 1000000, 20` rất chậm (phải đọc 1M rows rồi bỏ). Giải pháp: keyset pagination (`WHERE id > last_seen_id LIMIT 20`) hoặc deferred join
- **COUNT(*) optimization**: InnoDB phải scan để đếm (không như MyISAM). Cách giảm tải: cache count, approximate count `SHOW TABLE STATUS`, summary table
- **Batch operations**: `INSERT ... VALUES (...), (...), (...)` nhanh hơn nhiều lần insert từng row. `DELETE` / `UPDATE` lớn → chia thành batch nhỏ để tránh lock lâu
- **SELECT ***: tại sao nên tránh — ngăn covering index, tốn bandwidth, dễ break khi schema thay đổi

### Tài liệu đề xuất
- [Use The Index, Luke — Where clause](https://use-the-index-luke.com/sql/where-clause)
- [Use The Index, Luke — Partial results (pagination)](https://use-the-index-luke.com/sql/partial-results)
- [Percona Blog — Query optimization](https://www.percona.com/blog/category/mysql/)
- Book: "High Performance MySQL" — Chapter 7 (Query Performance Optimization)

### Bài tập thực hành

1. **Fix non-sargable queries**: Cho 10 query xấu, viết lại cho sargable:
   - `WHERE YEAR(created_at) = 2024`
   - `WHERE amount * 1.1 > 1000`
   - `WHERE CONCAT(first_name, ' ', last_name) = 'Nguyen Van A'`
   - `WHERE id + 0 = 100` (trick vô tình phá index)
   - `WHERE JSON_EXTRACT(data, '$.status') = 'active'`
   - So sánh EXPLAIN trước/sau

2. **Pagination showdown**: Bảng `posts` 5M rows. So sánh:
   - `SELECT * FROM posts ORDER BY id LIMIT 4000000, 20` (offset pagination)
   - `SELECT * FROM posts WHERE id > 4000000 ORDER BY id LIMIT 20` (keyset pagination)
   - Deferred join: `SELECT p.* FROM posts p INNER JOIN (SELECT id FROM posts ORDER BY id LIMIT 4000000, 20) AS t ON p.id = t.id`
   - Đo thời gian từng cách, giải thích kết quả

3. **Subquery vs JOIN**: Viết 2 phiên bản cho query "Tìm users có ít nhất 1 order trong tháng này":
   - `WHERE user_id IN (SELECT user_id FROM orders WHERE ...)`
   - `WHERE EXISTS (SELECT 1 FROM orders WHERE ...)`
   - `INNER JOIN (SELECT DISTINCT user_id FROM orders WHERE ...) o ON ...`
   - EXPLAIN ANALYZE cả 3, phân tích sự khác biệt

4. **Batch delete thực chiến**: Bảng `logs` 10M rows, cần xóa rows cũ hơn 90 ngày. So sánh:
   - `DELETE FROM logs WHERE created_at < DATE_SUB(NOW(), INTERVAL 90 DAY)` (1 query lớn — có thể lock bảng lâu)
   - Loop: `DELETE FROM logs WHERE created_at < ... LIMIT 10000` cho đến hết (batch delete)
   - Đo lock time, replication lag (nếu có slave)

5. **COUNT optimization**: Bảng `products` 2M rows. So sánh:
   - `SELECT COUNT(*) FROM products WHERE category_id = 5`
   - `SELECT COUNT(id) FROM products WHERE category_id = 5`
   - `SHOW TABLE STATUS LIKE 'products'` (approximate)
   - Tạo summary table `category_counts(category_id, cnt)` dùng trigger maintain → query summary table

6. **Query rewrite challenge**: Cho query phức tạp với 4 bảng JOIN, subquery, ORDER BY, LIMIT — tối ưu từ >5s xuống <100ms. Ghi lại từng bước tối ưu và lý do.

### Use case thực tế
- **Shopee — trang "Đơn hàng của tôi"**: Pagination qua hàng ngàn đơn → keyset pagination. User hiếm khi lật quá trang 10, nhưng bot/crawler có thể request trang 100000.
- **Game online — leaderboard**: `SELECT * FROM scores ORDER BY score DESC LIMIT 100` cho top 100 nhanh. Nhưng "Bạn đang ở hạng mấy?" cần `SELECT COUNT(*) FROM scores WHERE score > my_score` → cần strategy khác (Redis sorted set hoặc summary table).

---

## Module 6: Schema Design cho hiệu năng cao

### Mục tiêu
Thiết kế schema tối ưu cho performance: chọn đúng data type, normalization vs denormalization, partitioning, và các pattern phổ biến trong hệ thống lớn.

### Khái niệm chính
- **Chọn data type đúng**:
  - INT (4 bytes) vs BIGINT (8 bytes) — dùng nhỏ nhất đủ dùng
  - DATETIME (8 bytes, timezone-unaware) vs TIMESTAMP (4 bytes, UTC, max 2038) — production thường dùng BIGINT epoch ms để tránh timezone hell
  - ENUM vs VARCHAR — ENUM nhanh hơn nhưng thay đổi giá trị cần ALTER TABLE
  - DECIMAL vs FLOAT/DOUBLE — tiền PHẢI dùng DECIMAL hoặc lưu integer (đơn vị nhỏ nhất, ví dụ lưu VND, không lưu triệu VND)
  - UUID làm PK: tại sao tệ cho InnoDB (random insert → page split → fragmentation). Giải pháp: UUID v7 (time-ordered), ULID, hoặc `UUID_TO_BIN(uuid, 1)` swap time-low bits
- **Normalization vs Denormalization**:
  - 3NF cho write-heavy (OLTP): tránh update anomaly
  - Denormalize cho read-heavy: thêm cột redundant để tránh JOIN. Ví dụ: `orders` table lưu thêm `user_name` thay vì phải JOIN `users`
  - Summary table / Materialized view (MySQL không có native materialized view → dùng table + scheduled refresh)
- **Partitioning**:
  - RANGE partition: phổ biến nhất, partition theo thời gian (tháng/năm)
  - LIST, HASH, KEY partition
  - Partition pruning: query có WHERE trên partition key → MySQL chỉ scan partition cần thiết
  - Khi nào dùng partition vs khi nào dùng index là đủ
- **Vertical splitting**: tách cột hay truy cập ra bảng riêng vs cột ít truy cập (ví dụ: `user_profiles` vs `user_settings`)
- **Schema cho soft delete**: `deleted_at` column + index. Vấn đề: mọi query phải thêm `WHERE deleted_at IS NULL`

### Tài liệu đề xuất
- Book: "High Performance MySQL" — Chapter 5 (Schema Optimization)
- [MySQL Partitioning](https://dev.mysql.com/doc/refman/8.0/en/partitioning.html)
- [Percona — UUID performance](https://www.percona.com/blog/) — search "uuid primary key"
- [Shopify Engineering Blog](https://shopify.engineering/) — nhiều bài về schema design ở scale lớn

### Bài tập thực hành

1. **Data type audit**: Review schema hiện tại (hoặc tạo schema mẫu cho e-commerce). Tìm và fix:
   - Cột `status` dùng VARCHAR(255) thay vì ENUM hoặc TINYINT
   - Cột `phone` dùng INT (mất số 0 đầu) thay vì VARCHAR
   - Cột `price` dùng FLOAT thay vì DECIMAL
   - Tính khoảng space tiết kiệm được trên 10M rows

2. **UUID vs Auto Increment benchmark**: Tạo 2 bảng, PK là `BIGINT AUTO_INCREMENT` vs `BINARY(16)` (UUID random). INSERT 2M rows vào mỗi bảng → so sánh thời gian insert, kích thước index, fragmentation (`SHOW TABLE STATUS` → `Data_free`).

3. **Partition thực chiến**: Bảng `events(id, event_type, data JSON, created_at)` partition theo RANGE tháng. Insert 5M rows spread qua 12 tháng. So sánh:
   - `SELECT * FROM events WHERE created_at BETWEEN '2024-06-01' AND '2024-06-30'` có/không có partition
   - EXPLAIN xem partition pruning
   - Thêm partition mới: `ALTER TABLE events ADD PARTITION ...`
   - Drop partition cũ (nhanh hơn DELETE rất nhiều)

4. **Denormalization trade-off**: Thiết kế schema cho "Feed tin tức" (như Facebook):
   - Cách 1 (normalized): `posts` JOIN `users` JOIN `likes_count` subquery
   - Cách 2 (denormalized): `posts` có sẵn `author_name`, `like_count`
   - Benchmark read performance. Viết trigger/application logic để sync data denormalized.

5. **Vertical split**: Bảng `users` có 30 cột (profile info, settings, statistics). Tách thành `users` (core, 5 cột) + `user_profiles` (15 cột) + `user_stats` (10 cột). So sánh query performance cho use case "hiển thị list users" (chỉ cần name, avatar).

6. **Schema migration thực tế**: Dùng `pt-online-schema-change` (Percona Toolkit) hoặc `gh-ost` (GitHub) để ALTER TABLE trên bảng lớn mà không lock. Test trên bảng 5M rows.

### Use case thực tế
- **Lazada/Tiki — bảng orders**: Partition theo tháng. Mỗi tháng ~50M orders. Query báo cáo tháng cũ chỉ scan 1 partition. Drop data quá 2 năm bằng `DROP PARTITION` (instant) thay vì `DELETE` (giờ).
- **VNPay — bảng transactions**: DECIMAL(20,2) cho amount. BIGINT cho timestamp. UUID v7 cho transaction_id (có thể sort theo thời gian).

---

## Module 7: Transaction, Locking & Concurrency

### Mục tiêu
Hiểu sâu về transaction isolation level, các loại lock trong InnoDB, deadlock, và cách xử lý trong production.

### Khái niệm chính
- **ACID**: Atomicity, Consistency, Isolation, Durability — mỗi chữ có ý nghĩa thực tế gì với InnoDB
- **Isolation Levels**:
  - `READ UNCOMMITTED`: dirty read — gần như không ai dùng
  - `READ COMMITTED`: mỗi SELECT đọc snapshot mới nhất — Oracle/PostgreSQL mặc định, phù hợp nhiều use case
  - `REPEATABLE READ`: MySQL mặc định — SELECT trong 1 transaction luôn thấy data tại thời điểm transaction bắt đầu. **Lưu ý**: InnoDB REPEATABLE READ KHÔNG có phantom read nhờ gap lock
  - `SERIALIZABLE`: mọi SELECT thành `SELECT ... LOCK IN SHARE MODE` — chậm nhất
- **Lock types**:
  - **Row lock** (shared / exclusive): `SELECT ... FOR SHARE`, `SELECT ... FOR UPDATE`
  - **Gap lock**: lock khoảng trống giữa 2 giá trị index — ngăn phantom read
  - **Next-key lock** = row lock + gap lock — mặc định của InnoDB ở REPEATABLE READ
  - **Intention lock**: table-level signal cho biết transaction sẽ lock row
  - **Metadata lock (MDL)**: lock khi ALTER TABLE — có thể block tất cả query
- **Deadlock**: 2+ transaction chờ nhau. InnoDB tự detect và rollback transaction nhỏ hơn. Cách giảm: lock theo thứ tự nhất quán, transaction ngắn, retry logic
- **`SELECT ... FOR UPDATE` vs `SELECT ... FOR SHARE`**: khi nào dùng gì
- **Long-running transaction**: tại sao nguy hiểm — giữ undo log, tăng history list length, ảnh hưởng purge thread

### Tài liệu đề xuất
- [MySQL InnoDB Locking](https://dev.mysql.com/doc/refman/8.0/en/innodb-locking.html)
- [MySQL InnoDB Transaction Model](https://dev.mysql.com/doc/refman/8.0/en/innodb-transaction-model.html)
- [Percona — InnoDB locks](https://www.percona.com/blog/) — search "innodb locking"
- Tool: `SHOW ENGINE INNODB STATUS` — section TRANSACTIONS và LATEST DETECTED DEADLOCK

### Bài tập thực hành

1. **Isolation level demo**: Mở 2 terminal MySQL. Set isolation level khác nhau và thực hiện:
   - READ COMMITTED: Session A update row nhưng chưa commit, Session B SELECT → không thấy. A commit → B SELECT lại → thấy ngay
   - REPEATABLE READ: Tương tự nhưng B SELECT sau A commit → vẫn KHÔNG thấy (cho đến khi B commit)
   - Ghi lại observation chi tiết

2. **Gap lock visualization**: Bảng `accounts(id PK, balance)` có rows id = 1, 5, 10. Session A: `SELECT * FROM accounts WHERE id BETWEEN 3 AND 7 FOR UPDATE`. Session B: `INSERT INTO accounts(id, balance) VALUES (4, 100)` → bị block. `INSERT (6, 100)` → cũng bị block. `INSERT (11, 100)` → OK. Giải thích gap lock range.

3. **Tạo deadlock có chủ đích**:
   - Session A: `BEGIN; UPDATE accounts SET balance = 100 WHERE id = 1;`
   - Session B: `BEGIN; UPDATE accounts SET balance = 200 WHERE id = 2;`
   - Session A: `UPDATE accounts SET balance = 300 WHERE id = 2;` → chờ
   - Session B: `UPDATE accounts SET balance = 400 WHERE id = 1;` → DEADLOCK
   - Đọc `SHOW ENGINE INNODB STATUS` phần LATEST DETECTED DEADLOCK
   - Viết retry logic trong application code

4. **Metadata Lock trap**: Session A: `BEGIN; SELECT * FROM users LIMIT 1;` (transaction mở, chưa commit). Session B: `ALTER TABLE users ADD COLUMN test INT;` → bị block bởi MDL. Session C: `SELECT * FROM users WHERE id = 1;` → CŨNG bị block (xếp hàng sau ALTER). Đây là nguyên nhân phổ biến gây downtime production. Giải pháp: `lock_wait_timeout`, `pt-online-schema-change`.

5. **SELECT FOR UPDATE — inventory problem**: Implement "trừ tồn kho" an toàn:
   ```sql
   BEGIN;
   SELECT quantity FROM products WHERE id = 1 FOR UPDATE;
   -- application check: if quantity >= order_qty
   UPDATE products SET quantity = quantity - order_qty WHERE id = 1;
   COMMIT;
   ```
   Chạy concurrent từ 10 connection cùng lúc, verify tồn kho không bao giờ âm. So sánh với cách không dùng FOR UPDATE.

6. **Monitor locks**: Học sử dụng:
   - `SELECT * FROM performance_schema.data_locks`
   - `SELECT * FROM performance_schema.data_lock_waits`
   - `SELECT * FROM information_schema.innodb_trx`
   - `SHOW ENGINE INNODB STATUS`
   - Tạo scenario lock wait, dùng các tool trên để identify blocker

### Use case thực tế
- **Flash sale Shopee/Lazada**: 1000 user đặt mua cùng 1 sản phẩm có 100 cái. `SELECT FOR UPDATE` + check + UPDATE. Hoặc optimistic locking: `UPDATE SET qty = qty - 1 WHERE id = ? AND qty >= 1` (check affected rows).
- **Chuyển tiền ngân hàng**: Transfer từ A sang B phải atomic. Lock theo thứ tự account_id nhỏ trước → lớn sau để tránh deadlock.

---

## Module 8: Slow Query & Performance Monitoring

### Mục tiêu
Biết cách phát hiện, phân tích và fix slow query trong production. Set up monitoring system.

### Khái niệm chính
- **Slow query log**: `long_query_time`, `log_queries_not_using_indexes`, `min_examined_row_limit`
- **Performance Schema**: MySQL built-in monitoring. Key tables:
  - `events_statements_summary_by_digest`: top queries theo total time, calls, rows examined
  - `table_io_waits_summary_by_index_usage`: index nào được dùng, index nào không
  - `file_summary_by_instance`: I/O bottleneck
- **sys schema**: view thân thiện hơn Performance Schema. Key views:
  - `sys.statements_with_runtimes_in_95th_percentile`
  - `sys.schema_unused_indexes`
  - `sys.schema_redundant_indexes`
  - `sys.innodb_lock_waits`
- **pt-query-digest** (Percona Toolkit): phân tích slow query log, nhóm query giống nhau, rank theo total time
- **Key metrics cần monitor**: QPS, TPS, Threads_running, Threads_connected, Innodb_buffer_pool_hit_rate, Innodb_row_lock_waits, Slow_queries, Aborted_connects, Replication lag

### Tài liệu đề xuất
- [MySQL Performance Schema](https://dev.mysql.com/doc/refman/8.0/en/performance-schema.html)
- [MySQL sys Schema](https://dev.mysql.com/doc/refman/8.0/en/sys-schema.html)
- [Percona Toolkit docs](https://docs.percona.com/percona-toolkit/)
- [Percona Monitoring and Management (PMM)](https://www.percona.com/software/database-tools/percona-monitoring-and-management) — free, rất mạnh

### Bài tập thực hành

1. **Enable & analyze slow query log**: Bật slow query log với `long_query_time = 0.5`. Chạy workload (script generate mix queries). Parse log bằng `pt-query-digest` → identify top 5 slowest query patterns.

2. **Performance Schema deep dive**: Chạy workload, sau đó query:
   ```sql
   SELECT DIGEST_TEXT, COUNT_STAR, AVG_TIMER_WAIT/1000000000 as avg_ms,
          SUM_ROWS_EXAMINED, SUM_ROWS_SENT
   FROM performance_schema.events_statements_summary_by_digest
   ORDER BY SUM_TIMER_WAIT DESC LIMIT 10;
   ```
   Tìm query có `SUM_ROWS_EXAMINED >> SUM_ROWS_SENT` (đọc nhiều nhưng trả ít → thiếu index).

3. **Tìm unused & redundant index**:
   ```sql
   SELECT * FROM sys.schema_unused_indexes WHERE object_schema = 'sandbox';
   SELECT * FROM sys.schema_redundant_indexes WHERE table_schema = 'sandbox';
   ```
   Clean up index thừa (dùng invisible index strategy từ Module 3 trước khi xóa).

4. **Real-time monitoring**: Viết script bash/python poll `SHOW GLOBAL STATUS` mỗi 1 giây, tính delta cho: `Queries`, `Threads_running`, `Innodb_row_lock_waits`, `Slow_queries`. Hoặc dùng `mysqladmin extended-status -i1 -r`.

5. **PMM setup**: Cài Percona Monitoring and Management bằng Docker. Connect đến MySQL instance. Explore dashboard: MySQL Overview, Query Analytics. Tạo slow query rồi xem nó xuất hiện trong PMM.

6. **Kill long-running queries**: Viết script tự động kill query chạy quá 60s:
   ```sql
   SELECT id, time, info FROM information_schema.processlist
   WHERE command != 'Sleep' AND time > 60;
   ```
   Trong production, dùng `pt-kill` từ Percona Toolkit.

### Use case thực tế
- **Black Friday — traffic spike 10x**: Threads_running tăng đột biến → nhiều slow query → connection pool đầy → app timeout. Quy trình: check slow query log → EXPLAIN → thêm index hoặc optimize query → deploy hotfix.
- **Startup Việt Nam scaling**: Giai đoạn đầu không ai nghĩ đến monitoring. Đến khi 500K users, database lag → mới setup PMM → phát hiện 1 query dashboard admin chạy full table scan trên bảng 50M rows mỗi 5 phút.

---

## Module 9: Replication & High Availability

### Mục tiêu
Hiểu MySQL replication, setup master-slave, xử lý replication lag, và các giải pháp HA phổ biến.

### Khái niệm chính
- **Replication types**:
  - Statement-Based (SBR): replicate SQL statement — nhẹ nhưng có thể không deterministic (`NOW()`, `RAND()`, `LIMIT` without ORDER BY)
  - Row-Based (RBR): replicate actual row changes — an toàn hơn, MySQL 8.0 mặc định
  - Mixed: tự chọn SBR hoặc RBR tùy query
- **Replication topology**: Master-Slave, Master-Master (nguy hiểm nếu không cẩn thận), Chain replication
- **GTID** (Global Transaction ID): mỗi transaction có unique ID, giúp failover dễ hơn, xác định chính xác slave replicate đến đâu
- **Semi-synchronous replication**: master chờ ít nhất 1 slave acknowledge trước khi commit return client → giảm risk mất data khi master crash
- **Replication lag**: slave chậm hơn master. Nguyên nhân: single-threaded SQL thread (cũ), heavy write, slow query trên slave, network. Giải pháp: parallel replication (MySQL 5.7+), tách read/write, optimize slow query
- **Read/Write splitting**: app gửi write → master, read → slave. Cẩn thận: read-after-write consistency (vừa write xong đọc slave chưa có data)
- **Group Replication & InnoDB Cluster**: MySQL native HA solution, virtual synchronous replication, automatic failover
- **ProxySQL / MySQL Router**: proxy layer cho read/write split, connection pooling, query routing

### Tài liệu đề xuất
- [MySQL Replication](https://dev.mysql.com/doc/refman/8.0/en/replication.html)
- [MySQL InnoDB Cluster](https://dev.mysql.com/doc/mysql-shell/8.0/en/mysql-innodb-cluster.html)
- Dùng file `master/my.cnf` trong repo này làm starting point

### Bài tập thực hành

1. **Setup master-slave bằng Docker Compose**: Tạo docker-compose.yml với 1 master + 2 slaves. Dùng `master/my.cnf` (đã có trong repo, cần tạo thêm `slave/my.cnf` với `server_id` khác, `read_only=1`). Config replication với GTID.

2. **Test replication**: Insert data vào master → verify xuất hiện trên slaves. Dùng `SHOW SLAVE STATUS\G` (hoặc `SHOW REPLICA STATUS\G` MySQL 8.0.22+) — đọc hiểu các field: `Seconds_Behind_Master`, `Slave_IO_Running`, `Slave_SQL_Running`, `Retrieved_Gtid_Set`, `Executed_Gtid_Set`.

3. **Simulate replication lag**: Trên slave, chạy `STOP REPLICA SQL_THREAD`, insert 100K rows vào master, `START REPLICA SQL_THREAD` → watch `Seconds_Behind_Master` giảm dần. Hoặc trên slave chạy `SELECT SLEEP(30)` trong lock → SQL thread bị block.

4. **Read-after-write consistency problem**: Viết app đơn giản: register user (write to master) → redirect đến profile page (read from slave) → user chưa thấy data mình vừa tạo. Giải pháp: force read from master cho một khoảng thời gian sau write.

5. **Semi-sync replication**: Enable semi-sync. So sánh write latency vs async replication. Simulate slave down → master timeout sau `rpl_semi_sync_master_timeout` ms → fallback về async.

6. **Failover**: Kill master container. Promote slave lên làm master mới. Connect app vào master mới. Verify data integrity.

### Use case thực tế
- **Hệ thống e-commerce Việt Nam**: 1 master (write) + 3 slaves (read). Slave 1 cho app read, Slave 2 cho reporting/analytics (query nặng không ảnh hưởng app), Slave 3 cho backup.
- **Replication lag trong flash sale**: Write tăng đột biến → slave lag 30s → user đặt hàng thành công nhưng xem "Đơn hàng" (read slave) không thấy đơn → khiếu nại.

---

## Module 10: InnoDB Tuning & Server Configuration

### Mục tiêu
Biết cách tune MySQL server cho production: Buffer Pool, I/O, connection, và các tham số quan trọng.

### Khái niệm chính
- **innodb_buffer_pool_size**: quan trọng nhất, nên set 70-80% RAM cho dedicated server. Buffer Pool là nơi cache data + index pages
- **innodb_buffer_pool_instances**: chia Buffer Pool thành nhiều phần để giảm contention (thường set 8 cho pool > 1GB)
- **innodb_log_file_size** / **innodb_redo_log_capacity** (MySQL 8.0.30+): redo log lớn hơn → ít checkpoint → write performance tốt hơn, nhưng crash recovery lâu hơn
- **innodb_flush_log_at_trx_commit**:
  - `1` (mặc định): flush mỗi commit — an toàn nhất, chậm nhất
  - `2`: flush mỗi giây — mất max 1s data khi OS crash
  - `0`: flush mỗi giây — mất max 1s data khi MySQL crash
- **innodb_flush_method**: `O_DIRECT` cho Linux — tránh double buffering với OS page cache
- **innodb_io_capacity** / **innodb_io_capacity_max**: nói cho InnoDB biết disk nhanh cỡ nào (HDD: 200, SSD: 2000-5000, NVMe: 10000-20000)
- **max_connections**: default 151 thường quá thấp cho production. Nhưng set quá cao cũng tệ → dùng connection pooling (ProxySQL, app-level pool)
- **thread_pool** (Percona, Enterprise): giới hạn concurrent query execution
- **tmp_table_size / max_heap_table_size**: ảnh hưởng khi nào temp table overflow ra disk

### Tài liệu đề xuất
- [MySQL Server System Variables](https://dev.mysql.com/doc/refman/8.0/en/server-system-variables.html)
- [MySQL InnoDB Startup Options](https://dev.mysql.com/doc/refman/8.0/en/innodb-parameters.html)
- [Percona — InnoDB performance optimization](https://www.percona.com/blog/)
- Tool: [MySQLTuner](https://github.com/major/MySQLTuner-perl) — script tự động suggest tuning

### Bài tập thực hành

1. **Buffer Pool sizing experiment**: Tạo database 2GB. Set `innodb_buffer_pool_size` lần lượt = 256MB, 512MB, 1GB, 2GB. Chạy cùng workload (sysbench OLTP read-write) → đo QPS, latency. Vẽ chart so sánh.

2. **flush_log_at_trx_commit benchmark**: Chạy sysbench write-only 10K transactions:
   - `innodb_flush_log_at_trx_commit = 1` → đo TPS
   - `= 2` → đo TPS
   - `= 0` → đo TPS
   - Thường thấy 2-5x difference. Quyết định dùng giá trị nào cho từng loại hệ thống.

3. **I/O tuning**: Set `innodb_io_capacity = 200` (HDD mode) vs `= 5000` (SSD mode). Chạy heavy write workload → quan sát checkpoint behavior qua `SHOW ENGINE INNODB STATUS` → dirty page ratio.

4. **Connection stress test**: Set `max_connections = 50`. Mở 100 connection cùng lúc → quan sát error "Too many connections". Giải pháp: tăng max_connections (tạm), hoặc setup ProxySQL connection pooling (đúng cách).

5. **MySQLTuner**: Chạy MySQLTuner trên production-like instance. Đọc output, hiểu từng recommendation. Apply các suggestion hợp lý.

6. **Full config review**: Viết `my.cnf` production-ready cho server 32GB RAM, SSD, expected 5000 QPS, 70/30 read/write. Document lý do cho từng setting.

### Use case thực tế
- **Startup ban đầu**: MySQL chạy default config trên server 8GB RAM → `innodb_buffer_pool_size` chỉ 128MB → 90% query đọc từ disk. Chỉ cần set = 5.6GB → performance tăng 5x ngay lập tức.
- **Fintech — `innodb_flush_log_at_trx_commit = 1`**: BẮT BUỘC cho hệ thống tiền. Không bao giờ trade durability cho performance khi liên quan đến tiền.

---

## Module 11: Các vấn đề Production thường gặp

### Mục tiêu
Xử lý được các tình huống thực tế: table bloat, online DDL, connection storm, data migration, backup/restore.

### Khái niệm chính
- **Online DDL**: `ALTER TABLE ... ALGORITHM=INPLACE, LOCK=NONE` — không phải mọi ALTER đều online. Bảng mapping: operation nào support INPLACE, operation nào bắt buộc COPY
- **pt-online-schema-change & gh-ost**: tool ALTER TABLE trên bảng cực lớn production mà không downtime. Nguyên lý: tạo bảng mới, copy data qua trigger (pt-osc) hoặc binlog (gh-ost), rename
- **Table bloat / fragmentation**: sau nhiều DELETE/UPDATE, space không được trả lại OS. `OPTIMIZE TABLE` hoặc `ALTER TABLE ... ENGINE=InnoDB` để rebuild
- **Connection storm**: app restart → tất cả instance mở connection cùng lúc → MySQL quá tải. Giải pháp: connection pooling, exponential backoff, warm-up
- **Query cache** (removed in MySQL 8.0): tại sao bị remove — invalidation overhead cao trên write-heavy system. Thay thế: ProxySQL query cache, application cache (Redis)
- **Backup strategies**: `mysqldump` (logical, chậm cho large DB), `mysqlpump` (parallel mysqldump), `xtrabackup` (Percona, physical backup, nhanh, hot backup), snapshot-based (LVM, EBS)
- **Data migration**: `pt-archiver` cho archiving old data, `pt-table-sync` cho sync data giữa servers

### Tài liệu đề xuất
- [MySQL Online DDL](https://dev.mysql.com/doc/refman/8.0/en/innodb-online-ddl.html)
- [gh-ost documentation](https://github.com/github/gh-ost)
- [Percona XtraBackup](https://docs.percona.com/percona-xtrabackup/8.0/)
- Blog: [GitHub Engineering — gh-ost](https://github.blog/engineering/)

### Bài tập thực hành

1. **Online DDL matrix**: Tạo bảng lớn (5M rows). Thử các ALTER TABLE operation: add column, add index, change column type, drop column. Dùng `ALGORITHM=INPLACE` vs `ALGORITHM=COPY`. Quan sát lock behavior, thời gian, impact.

2. **gh-ost practice**: Cài gh-ost. Thực hiện ALTER TABLE thêm column trên bảng 5M rows. Monitor progress. Test `--postpone-cut-over-flag-file` (control khi nào cutover).

3. **Table bloat**: Insert 2M rows → Delete 1.5M rows → `SELECT DATA_LENGTH, DATA_FREE FROM information_schema.TABLES` → thấy space không giảm. `ALTER TABLE ... ENGINE=InnoDB` → space recovered.

4. **Backup & restore drill**:
   - `mysqldump` full database → restore vào instance khác → đo thời gian
   - `xtrabackup` full + incremental → restore → đo thời gian
   - So sánh cho database 5GB

5. **Connection storm simulation**: Viết script mở 500 connection trong 1 giây. Quan sát MySQL behavior. Setup ProxySQL, limit backend connections = 100, retry queue frontend → smooth out spike.

6. **Archiving old data**: Bảng `orders` 10M rows, 8M rows là quá 1 năm. Dùng `pt-archiver` move data cũ sang `orders_archive`. Verify application vẫn hoạt động bình thường.

### Use case thực tế
- **Tiki — ALTER TABLE bảng 200M rows**: Dùng gh-ost, chạy 8 tiếng, zero downtime. Nếu dùng `ALTER TABLE` trực tiếp → lock bảng hàng giờ → toàn bộ website down.
- **Game online — table bloat**: Bảng `player_actions` insert/delete liên tục. Sau 6 tháng, table size 100GB nhưng data thực chỉ 20GB. `OPTIMIZE TABLE` chạy 4 giờ off-peak.

---

## Module 12: Dự án tổng hợp

### Dự án 1: Hệ thống đặt đồ ăn (kiểu GrabFood/ShopeeFood)

**Yêu cầu**:
- Schema cho: users, restaurants, menu_items, orders, order_items, delivery_tracking, reviews, promotions
- Support 1M users, 50K restaurants, 10M orders/tháng
- Các query chính:
  - Tìm restaurant gần user (spatial index)
  - Tìm kiếm món ăn (fulltext)
  - Lịch sử đơn hàng user (pagination)
  - Dashboard restaurant: doanh thu theo ngày/tuần/tháng
  - Flash sale voucher: 1000 người claim cùng lúc
  - Real-time tracking: update vị trí shipper mỗi 5s

**Deliverables**:
1. Schema DDL hoàn chỉnh với giải thích lý do từng data type, index
2. Tất cả index với giải thích why & when nó được dùng
3. EXPLAIN ANALYZE cho mọi query chính
4. Partition strategy cho bảng orders, delivery_tracking
5. Replication setup: master + 2 slaves (dùng Docker Compose trong repo này)
6. Benchmark script (sysbench custom hoặc Python) simulate load
7. Monitoring setup (PMM hoặc custom dashboard)
8. Document: "Runbook xử lý sự cố" — slow query, replication lag, connection storm, disk full

---

### Dự án 2: Hệ thống bán vé sự kiện (kiểu Ticketbox/Eventbrite)

**Yêu cầu**:
- Schema cho: events, venues, seat_maps, tickets, bookings, payments, users, waitlist
- Thách thức chính: **concurrent booking** — 10K người mua vé cùng 1 sự kiện trong vài phút
- Inventory management: mỗi ghế chỉ bán 1 lần, không được oversell
- Seat selection: user chọn ghế cụ thể, lock tạm 10 phút để thanh toán
- Waitlist khi hết vé
- Reporting: event organizer xem real-time số vé bán, doanh thu

**Deliverables**:
1. Schema DDL + detailed index strategy
2. Locking strategy cho concurrent booking (so sánh pessimistic vs optimistic locking, chọn approach và giải thích)
3. Seat hold mechanism: `SELECT ... FOR UPDATE` + timeout release
4. Inventory count: trigger-based vs application-based vs `UPDATE ... WHERE qty >= 1`
5. Benchmark: 1000 concurrent users mua vé cùng lúc → verify 0% oversell, measure latency P99
6. Query optimization cho reporting dashboard (summary table strategy)
7. Partition + archiving strategy cho events đã qua
8. Full `my.cnf` production config cho server cụ thể (spec do bạn chọn)

---

## Lời khuyên chung

- **Hands-on là vua**: Mỗi concept phải tự tay thực hành trên MySQL thật, không chỉ đọc lý thuyết
- **Đo lường mọi thứ**: Trước/sau optimize luôn đo số cụ thể (query time, rows examined, QPS). Không có số = không có cải thiện
- **Dùng dataset thực tế**: Dữ liệu vài trăm rows không phản ánh gì. Tối thiểu 1M rows để thấy sự khác biệt của index, join strategy
- **Đọc EXPLAIN trước khi ship**: Mọi query mới phải EXPLAIN trước khi deploy production
- **Lộ trình này ước tính 3–4 tháng** nếu học nghiêm túc 1-2 giờ/ngày, kết hợp thực hành ngay trên Docker environment trong repo này
