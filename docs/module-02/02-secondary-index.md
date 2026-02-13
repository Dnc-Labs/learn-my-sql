# Bài 2: Secondary Index & Bookmark Lookup

## Mục tiêu

Hiểu cách Secondary Index hoạt động, Bookmark Lookup là gì, và Covering Index giúp tránh Bookmark Lookup như thế nào.

---

## Lý thuyết

### Secondary Index — cây B+Tree riêng

Clustered Index sắp xếp theo PK. Khi cần tìm theo cột khác (email, name...) → tạo **Secondary Index** = thêm 1 cây B+Tree riêng.

```
Clustered Index (PK):              Secondary Index (email):
Leaf chứa TOÀN BỘ row             Leaf chứa email + PK value

┌────────────────────┐             ┌──────────────────────┐
│ PK=1 │ email │name │             │ email=aaa@.. │ PK=50 │
│ PK=2 │ email │name │             │ email=abc@.. │ PK=3  │
│ PK=3 │ email │name │             │ email=bbb@.. │ PK=99 │
│ ...  │ ...   │...  │             │ ...          │ ...   │
└────────────────────┘             └──────────────────────┘
```

### Bookmark Lookup — 2 bước để lấy đầy đủ data

```
Query: SELECT * FROM users WHERE email = 'abc@test.com'

Bước 1: Tìm trong Secondary Index → email='abc@..' → PK=3
Bước 2: Quay lại Clustered Index → PK=3 → lấy TOÀN BỘ row
         ↑
         Đây gọi là BOOKMARK LOOKUP (hay "back to table")
```

Bookmark Lookup = random I/O → tốn kém. Nhưng vẫn nhanh hơn Full Table Scan rất nhiều.

### Covering Index — tránh Bookmark Lookup

```
Query: SELECT email FROM users WHERE email = 'abc@test.com'
                ↑
                Chỉ cần cột email — đã có sẵn trong Secondary Index!

→ KHÔNG cần quay lại Clustered Index
→ Gọi là "Covering Index"
→ EXPLAIN sẽ thấy Extra: "Using index"
```

---

## Thực hành

### Bước 1: Thêm Secondary Index trên email

```sql
ALTER TABLE users ADD INDEX idx_email (email);
-- Bảng 7.8M rows → mất ~30 giây
```

Verify:

```sql
SHOW INDEX FROM users WHERE Key_name = 'idx_email';
```

> **Kết quả:** Index type = BTREE, Cardinality = 7,641,160

### Bước 2: So sánh trước vs sau khi có index

```sql
SELECT * FROM users WHERE email = 'user500000@test.com';
EXPLAIN SELECT * FROM users WHERE email = 'user500000@test.com';
```

> **Kết quả:**

```
┌─────────────────────┬──────────────┬───────────────┐
│ WHERE email = '...' │ KHÔNG index  │ CÓ idx_email  │
├─────────────────────┼──────────────┼───────────────┤
│ Thời gian           │ 1.190 sec    │ 0.0051 sec    │
│ type                │ ALL          │ ref           │
│ key                 │ NULL         │ idx_email     │
│ rows                │ 7,713,725    │ 2             │
│ Extra               │ Using where  │ NULL          │
├─────────────────────┼──────────────┼───────────────┤
│ Nhanh hơn           │              │ ~230x!        │
└─────────────────────┴──────────────┴───────────────┘
```

Từ scan **7.8 triệu rows** xuống còn **2 rows**. Từ 1.2 giây xuống 0.005 giây!

`type = ref` nghĩa là dùng non-unique index tìm theo giá trị cụ thể. `rows = 2` vì data doubling tạo ra 2 rows có email giống nhau.

### Bước 3: Covering Index — Using index

```sql
-- Query A: SELECT * → cần Bookmark Lookup
EXPLAIN SELECT * FROM users WHERE email = 'user500000@test.com';

-- Query B: SELECT email → Covering Index, không cần Bookmark Lookup
EXPLAIN SELECT email FROM users WHERE email = 'user500000@test.com';
```

> **Kết quả:**

```
┌──────────────────────┬───────────────┬──────────────────┐
│                      │ SELECT *      │ SELECT email     │
├──────────────────────┼───────────────┼──────────────────┤
│ type                 │ ref           │ ref              │
│ key                  │ idx_email     │ idx_email        │
│ rows                 │ 2             │ 2                │
│ Extra                │ NULL          │ Using index ⭐   │
└──────────────────────┴───────────────┴──────────────────┘
```

**Giải thích:**

```
SELECT * FROM users WHERE email = '...'

  idx_email (Secondary Index)         Clustered Index (PK)
  ┌────────────────────┐              ┌─────────────────────┐
  │ email='user500000' │──── PK=500000 ──►│ id=500000          │
  │                    │   Bookmark   │ email='user500000'  │
  └────────────────────┘   Lookup     │ name='User 500000'  │
                          (extra I/O) │ created_at=...      │
                                      └─────────────────────┘
  Bước 1: tìm email ✅                 Bước 2: lấy toàn bộ cột ✅


SELECT email FROM users WHERE email = '...'

  idx_email (Secondary Index)
  ┌────────────────────┐
  │ email='user500000' │ → Đã có email rồi! XONG! ✅
  │                    │
  └────────────────────┘
  Không cần quay lại Clustered Index
  → "Using index" = COVERING INDEX
```

---

## Kết luận

1. **Secondary Index** = cây B+Tree riêng, leaf chứa (indexed columns + PK value)
2. **Bookmark Lookup** = sau khi tìm trong Secondary Index, phải quay lại Clustered Index lấy đầy đủ cột → thêm random I/O
3. **Covering Index** = tất cả cột cần SELECT đã nằm trong index → không cần Bookmark Lookup → `Extra: Using index`
4. Thêm index trên email: từ 1.2s xuống 0.005s = **230x nhanh hơn**

---

## Production Notes

1. **Tránh SELECT *** trong production — nó ngăn Covering Index hoạt động. Chỉ SELECT cột cần thiết.

    ```sql
    -- ❌ Anti-pattern
    SELECT * FROM users WHERE email = '...'
    → Bookmark Lookup, lấy 10 cột nhưng chỉ hiển thị 2 cột

    -- ✅ Best practice
    SELECT email, name FROM users WHERE email = '...'
    → Nếu có index (email, name) → Covering Index → siêu nhanh
    ```

2. **Secondary Index leaf luôn chứa PK value.** Nên PK càng nhỏ (INT 4 bytes) → mọi Secondary Index càng nhỏ → fit trong Buffer Pool tốt hơn. PK là BIGINT (8 bytes) hay UUID (16 bytes) → mọi index phình to.

3. **Mỗi index thêm = thêm chi phí write.** Mỗi INSERT/UPDATE/DELETE phải cập nhật tất cả index. Bảng có 5 index → INSERT chậm hơn bảng không có index. Cân nhắc trade-off read vs write.

4. **Index trên cột có cardinality thấp** (ví dụ: `status` chỉ có 3 giá trị) thường không hiệu quả — MySQL có thể bỏ qua index và chọn Full Table Scan vì không đủ selective. Sẽ học chi tiết ở Bài 4 (Selectivity).
