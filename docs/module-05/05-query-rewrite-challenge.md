# Bài 5: Query Rewrite Challenge

## Mục tiêu

Thực chiến tổng hợp: nhận query chậm, phân tích EXPLAIN ANALYZE từng bước, tìm vấn đề, fix và đo kết quả. Áp dụng tất cả kiến thức từ bài 1-4.

---

## Bối cảnh

Team nhận alert: **query dashboard báo cáo chạy quá chậm**. Nhiệm vụ: phân tích, tìm vấn đề, tối ưu từng bước.

**Schema thực hành:**
- `users`: ~8.7M rows — `(id PK, email, name, created_at)` + `idx_email`
- `orders`: ~2.4M rows — `(id PK, user_id, status, created_at, total_amount)` + `idx_user_status_created`, `idx_total`, `idx_created`
- `products`: 50K rows — `(id PK, name, category_id, price, created_at)` + `idx_category`
- `order_items`: ~500K rows — `(id PK, order_id, product_id, quantity, price)` + `idx_order_id`

---

## Query gốc — "Top 10 khách hàng chi tiêu nhiều nhất trong category 5, năm 2024"

```sql
SELECT
    u.id, u.name, u.email,
    COUNT(DISTINCT o.id) AS total_orders,
    SUM(oi.quantity * oi.price) AS total_spent,
    (SELECT COUNT(*) FROM orders o2 WHERE o2.user_id = u.id) AS lifetime_orders
FROM users u
INNER JOIN orders o ON o.user_id = u.id
INNER JOIN order_items oi ON oi.order_id = o.id
INNER JOIN products p ON p.id = oi.product_id
WHERE YEAR(o.created_at) = 2024
  AND p.category_id = 5
  AND o.status IN ('paid', 'shipped')
GROUP BY u.id, u.name, u.email
ORDER BY total_spent DESC
LIMIT 10;
```

---

## Phân tích EXPLAIN ANALYZE từng bước

### Cách đọc EXPLAIN ANALYZE

```
┌──────────────────────────────────────────────────────┐
│  1. Đọc từ trong ra ngoài, từ dưới lên trên         │
│  2. Thụt sâu nhất = chạy đầu tiên                   │
│  3. Nested loop có 2 nhánh:                          │
│     - Nhánh trái (viết trước) = outer, chạy trước   │
│     - Nhánh phải (viết sau) = inner, chạy cho mỗi row│
│  4. loops = số lần lặp lại                            │
│  5. Dòng cha (Nested loop) = nhãn tổng hợp,         │
│     không phải bước xử lý riêng                      │
└──────────────────────────────────────────────────────┘
```

### EXPLAIN ANALYZE query gốc

```
① -> Sort: total_spent DESC, limit input to 10 row(s)  (actual time=370..370 rows=10)
②     -> Stream results  (actual time=365..369 rows=5699)
③         -> Group aggregate: count(distinct orders.id), sum(tmp_field)  (actual time=365..368 rows=5699)
④             -> Sort: u.id, u.name, u.email  (actual time=365..365 rows=8542)
⑤                 -> Stream results  (actual time=0.636..361 rows=8542)
⑥                     -> Nested loop inner join  (actual time=0.489..103 rows=8542)
⑦                         -> Nested loop inner join  (actual time=0.463..93.5 rows=8542)
⑧                             -> Nested loop inner join  (actual time=0.363..52.1 rows=34346)
⑨                                 -> Covering index lookup on p using idx_category (category_id=5)
                                      (actual time=0.092..0.805 rows=4951 loops=1)
⑩                                 -> Index lookup on oi using idx_product_id (product_id=p.id)
                                      (actual time=0.009..0.01 rows=6.94 loops=4951)
⑪                         -> Filter: ((year(o.created_at) = 2024) and (o.status in ('paid','shipped')))
                              (rows=0.249 loops=34346)
⑫                             -> Single-row index lookup on o using PRIMARY (id=oi.order_id)
                                  (loops=34346)
⑬                     -> Single-row index lookup on u using PRIMARY (id=o.user_id)  (loops=8542)
⑭ -> Select #2 (subquery in projection; dependent)
⑮     -> Aggregate: count(0)  (actual time=0.0296 rows=1 loops=8542)
⑯         -> Covering index lookup on o2 using idx_user_status_created (user_id=u.id)
              (rows=241 loops=8542)
```

### Đọc từng bước (hội thoại phân tích)

#### Bước 1 (dòng ⑨): Xuất phát — tìm products category 5

```
-> Covering index lookup on p using idx_category (category_id=5)
   (actual time=0.092..0.805 rows=4,951 loops=1)
```

> **Q: Dòng này nói gì?**
>
> MySQL bắt đầu từ bảng `products`, dùng index `idx_category` tìm tất cả products có `category_id = 5` → ra **4,951 rows**, mất 0.8ms, chạy **1 lần**.

`Covering index` = chỉ đọc index, không đọc bảng gốc — vì index `idx_category` đã chứa đủ `category_id` và `id` (PK tự động nằm trong secondary index).

#### Bước 2 (dòng ⑩): Với MỖI product → lookup order_items

```
-> Index lookup on oi using idx_product_id (product_id=p.id)
   (actual time=0.009..0.01 rows=6.94 loops=4,951)
```

> **Q: 2 dòng ⑨ và ⑩ cùng cấp, thì chọn thằng đầu tiên từ trên xuống à?**
>
> Không phải cùng cấp! Chúng nằm trong cùng 1 `Nested loop inner join`:
> - Dòng ⑨ = **nhánh trái** (outer) → chạy trước, `loops=1`
> - Dòng ⑩ = **nhánh phải** (inner) → chạy cho mỗi row, `loops=4,951`

```
for each product in p (category_id=5):     ← 4,951 products
    lookup oi WHERE product_id = p.id       ← ~6.94 items mỗi product
```

Kết quả: 4,951 × 6.94 = **~34,346 rows**.

> **Cách nhận biết outer vs inner**: `loops=1` = outer (chạy trước), `loops=N` = inner (lặp N lần cho mỗi row outer).

> **Q: Xong 2 dòng này thì chạy lên Nested loop cha chứ, sao lại chạy xuống dưới?**
>
> Dòng cha `Nested loop inner join (rows=34,346)` chỉ là **nhãn tổng hợp** — không phải bước xử lý riêng. Khi 2 con chạy xong, cha tự động có kết quả. 34,346 rows này trở thành **outer** cho Nested loop tiếp theo ở cấp trên.

#### Bước 3 (dòng ⑫): Với MỖI match → lookup orders bằng PK

```
-> Single-row index lookup on o using PRIMARY (id=oi.order_id)
   (loops=34,346)
```

> **Q: Tôi chưa hiểu mục đích của dòng này.**
>
> Từ bước trước có 34,346 rows, mỗi row chứa `oi.order_id`. Giờ cần lấy thông tin từ bảng `orders` để kiểm tra điều kiện WHERE. Với MỖI row, lấy `oi.order_id` (ví dụ = 12345), dùng PRIMARY KEY bảng orders tìm row có `id = 12345`.
>
> `Single-row` = luôn trả về đúng 1 row — vì lookup bằng PRIMARY KEY luôn ra đúng 1 row.

#### Bước 4 (dòng ⑪): Filter orders theo year + status

```
-> Filter: ((year(o.created_at) = 2024) and (o.status in ('paid','shipped')))
   (rows=0.249 loops=34,346)
```

Sau khi lấy row từ orders → kiểm tra:
- `YEAR(created_at) = 2024`? ← ⚠️ non-sargable, phải tính YEAR() cho từng row
- `status IN ('paid', 'shipped')`?

Chỉ **24.9%** match (rows=0.249). Kết quả: 34,346 × 0.249 = **~8,542 rows**.

#### Bước 5 (dòng ⑬): Lookup users

```
-> Single-row index lookup on u using PRIMARY (id=o.user_id)
   (loops=8,542)
```

> **Q: Nãy giờ chúng ta đang lookup và lấy hết data của các bảng sau khi join ra đúng không?**
>
> Không phải lấy hết! MySQL chỉ giữ lại **các cột cần thiết** cho query:
> - `products`: id, category_id
> - `order_items`: order_id, product_id, quantity, price
> - `orders`: id, user_id, created_at, status
> - `users`: id, name, email
>
> Tuy nhiên khi PK lookup → đọc **cả row** từ Clustered Index (vì data nằm trong leaf node), rồi chỉ giữ cột cần. Ngoại lệ: `Covering index` = chỉ đọc index, không đọc bảng gốc.

Với MỖI order match (8,542 lần), PK lookup bảng users → lấy `name`, `email`.

#### Bước 6 (dòng ⑤): Stream results

```
-> Stream results  (actual time=0.636..361 rows=8,542)
```

MySQL **gửi từng row** ra ngay khi có, thay vì đợi xử lý hết mới gửi. Giống nhà hàng bưng từng món ra ngay khi nấu xong. Không phải bước xử lý thật sự — chỉ cho biết data đang được truyền lên bước tiếp theo.

#### Bước 7 (dòng ④): Sort cho GROUP BY

```
-> Sort: u.id, u.name, u.email  (actual time=365..365 rows=8,542)
```

Sort 8,542 rows theo `u.id, u.name, u.email` để phục vụ GROUP BY. Data sorted theo cùng key → các rows cùng user nằm cạnh nhau → dễ gom nhóm.

#### Bước 8 (dòng ③): Group aggregate

```
-> Group aggregate: count(distinct orders.id), sum(tmp_field)
   (actual time=365..368 rows=5,699)
```

> **Q: Query đâu có GROUP BY orders.id, sao lại count(distinct orders.id)?**
>
> Đây là `COUNT(DISTINCT o.id)` trong SELECT — đếm số orders không trùng **trong mỗi group**. GROUP BY theo `u.id, u.name, u.email` (nhóm theo user), rồi trong mỗi nhóm tính `COUNT(DISTINCT o.id)`.

8,542 rows → group theo user → **5,699 groups** (unique users). Với mỗi group tính:
- `count(distinct orders.id)` = số orders
- `sum(tmp_field)` = tổng chi tiêu (`SUM(oi.quantity * oi.price)`)

#### Bước 9 (dòng ①): Sort + Limit

```
-> Sort: total_spent DESC, limit input to 10 row(s)  (actual time=370..370 rows=10)
```

5,699 rows → sort theo `total_spent` giảm dần → lấy **10 rows đầu** → kết quả cuối!

#### Bước 10 (dòng ⑭⑮⑯): Scalar subquery

```
-> Select #2 (subquery in projection; dependent)
    -> Aggregate: count(0)  (actual time=0.0296 rows=1 loops=8,542)
        -> Covering index lookup on o2 using idx_user_status_created (user_id=u.id)
           (rows=241 loops=8,542)
```

Tương ứng với: `(SELECT COUNT(*) FROM orders o2 WHERE o2.user_id = u.id) AS lifetime_orders`

> **Q: Sử dụng index để lấy data nhưng bị lặp 8,542 lần?**
>
> Đúng! `dependent` = **correlated subquery** — phụ thuộc vào `u.id` từ outer query → chạy lại cho mỗi row.

`dependent` = **correlated subquery** — phụ thuộc vào `u.id` từ outer query → chạy lại cho **mỗi row**.

```
Với MỖI row trước GROUP BY (8,542 lần):
    → Lookup index idx_user_status_created tìm user_id = u.id
    → Mỗi user trung bình có 241 orders → đếm
    → Mỗi lần mất 0.0296ms
    → Tổng: 0.0296 × 8,542 = ~253ms
```

Chỉ để lấy 1 con số phụ "lifetime_orders" mà tốn thêm ~253ms.

### Flow tổng thể query gốc

```
products idx_category=5 (4,951)
    │
    │ × 4,951 lần index lookup order_items
    ▼
34,346 rows
    │
    │ × 34,346 lần PK lookup orders
    │ filter YEAR() + status → 24.9% match
    ▼
8,542 rows
    │
    │ × 8,542 lần PK lookup users
    ▼
8,542 rows + scalar subquery × 8,542 lần (~253ms)
    │
    │ Sort + GROUP BY → 5,699 groups
    │ Sort DESC + LIMIT 10
    ▼
10 rows — 370ms tổng
```

---

## Tìm 5 vấn đề trong query

```
┌──────────────────────────────────────────────────────────────┐
│  Vấn đề 1 (Bài 1 - Sargable):                              │
│  YEAR(o.created_at) = 2024 → hàm bọc cột → phá index       │
│                                                               │
│  Vấn đề 2 (Bài 2 - Subquery):                               │
│  Scalar subquery lifetime_orders chạy 8,542 lần (~253ms)    │
│  Chỉ để lấy 1 con số phụ                                    │
│                                                               │
│  Vấn đề 3 (Bài 4 - Index):                                  │
│  order_items thiếu index trên product_id                     │
│  (nếu không có → full table scan 346K rows)                  │
│                                                               │
│  Vấn đề 4 (Bài 3 - COUNT):                                  │
│  lifetime_orders nên lấy từ summary table / Redis cache      │
│  không nên tính trong query báo cáo                          │
│                                                               │
│  Vấn đề 5 (Bài 2 - Derived table):                          │
│  Có thể filter orders trước trong subquery rồi mới JOIN     │
│  → giảm rows tham gia JOIN                                   │
└──────────────────────────────────────────────────────────────┘
```

---

## Fix từng bước

### Fix 1+2+3: Sargable + bỏ scalar subquery + thêm index

```sql
-- Thêm index
ALTER TABLE order_items ADD INDEX idx_product_id(product_id);

-- Query đã fix
SELECT
    u.id, u.name, u.email,
    COUNT(DISTINCT o.id) AS total_orders,
    SUM(oi.quantity * oi.price) AS total_spent
FROM users u
INNER JOIN orders o ON o.user_id = u.id
INNER JOIN order_items oi ON oi.order_id = o.id
INNER JOIN products p ON p.id = oi.product_id
WHERE o.created_at >= '2024-01-01' AND o.created_at < '2025-01-01'
  AND p.category_id = 5
  AND o.status IN ('paid', 'shipped')
GROUP BY u.id, u.name, u.email
ORDER BY total_spent DESC
LIMIT 10;
```

**Kết quả: 370ms → 119ms (3x nhanh hơn)**

Thay đổi:
- `YEAR(created_at) = 2024` → `created_at >= '2024-01-01' AND < '2025-01-01'` (sargable)
- Bỏ scalar subquery `lifetime_orders` (tiết kiệm ~253ms)
- Thêm `idx_product_id` → optimizer dùng index thay vì full scan

### Fix 4: Derived table — filter orders trước

```sql
SELECT
    u.id, u.name, u.email,
    COUNT(DISTINCT o.id) AS total_orders,
    SUM(oi.quantity * oi.price) AS total_spent
FROM (
    SELECT id, user_id
    FROM orders
    WHERE created_at >= '2024-01-01' AND created_at < '2025-01-01'
      AND status IN ('paid', 'shipped')
) o
INNER JOIN order_items oi ON oi.order_id = o.id
INNER JOIN products p ON p.id = oi.product_id AND p.category_id = 5
INNER JOIN users u ON u.id = o.user_id
GROUP BY u.id, u.name, u.email
ORDER BY total_spent DESC
LIMIT 10;
```

**Kết quả: 119ms → 92ms**

Derived table chỉ SELECT `id, user_id` từ orders → MySQL biết chỉ cần 2 cột → ít data qua mỗi bước.

---

## Kết quả tổng hợp

| Bước | Thay đổi | Thời gian | Cải thiện |
|---|---|---|---|
| **Ban đầu** | Query gốc (5 vấn đề) | **370ms** | — |
| **Fix 1** | YEAR() → range sargable | — | — |
| **Fix 2** | Bỏ scalar subquery | — | — |
| **Fix 3** | Thêm idx_product_id | **119ms** | **3x** |
| **Fix 4** | Derived table filter trước | **92ms** | **4x** |

---

## Q&A trong quá trình học

### Q1: "Trong EXPLAIN ANALYZE, 2 dòng cùng nằm trong Nested loop thì dòng nào chạy trước?"

Dòng viết trước (nằm trên) chạy trước = outer table. Cách nhận biết chắc chắn: nhìn `loops`:
- `loops=1` → outer (chạy 1 lần, chạy trước)
- `loops=N` → inner (lặp N lần cho mỗi row outer)

### Q2: "Dòng cha Nested loop inner join có phải bước xử lý riêng không?"

Không! Dòng cha chỉ là **nhãn tổng hợp** kết quả 2 nhánh con. Khi 2 con chạy xong, cha tự động có kết quả. Không có bước xử lý riêng.

### Q3: "Stream results là gì?"

MySQL gửi từng row kết quả ra ngay khi có, thay vì đợi hết mới gửi. Không phải bước xử lý thật sự — chỉ cho biết data đang được truyền lên bước tiếp theo.

### Q4: "Khi lookup, SQL lấy hết data của bảng hay chỉ cột cần?"

MySQL chỉ giữ lại **các cột cần thiết** cho query. Tuy nhiên khi PK lookup → đọc cả row từ Clustered Index (vì data nằm trong leaf node), rồi chỉ giữ cột cần. Ngoại lệ: `Covering index` = chỉ đọc index, không đọc bảng gốc.

### Q5: "Group aggregate: count(distinct orders.id) — query đâu có GROUP BY orders.id?"

Đây là `COUNT(DISTINCT o.id)` trong SELECT — đếm số orders không trùng **trong mỗi group**. GROUP BY theo `u.id, u.name, u.email` (nhóm theo user), rồi trong mỗi nhóm tính `COUNT(DISTINCT o.id)`.

---

## Tổng kết

### Quy trình tối ưu query thực chiến

```
1. Chạy EXPLAIN ANALYZE → đọc plan từ trong ra ngoài
2. Tìm vấn đề:
   - Non-sargable? (hàm bọc cột)
   - Scalar subquery chạy N lần?
   - Full table scan? (thiếu index)
   - JOIN tạo bảng phình to?
3. Fix từng vấn đề, đo lại sau mỗi fix
4. So sánh trước/sau bằng EXPLAIN ANALYZE
```

### Checklist review query trước khi deploy

```
┌──────────────────────────────────────────────────────────────┐
│  □ WHERE clause có sargable không? (không bọc cột trong hàm)│
│  □ Scalar subquery có cần thiết? (cân nhắc JOIN/cache)      │
│  □ Có đủ index cho JOIN và WHERE?                            │
│  □ JOIN có tạo bảng phình to không? (GROUP BY trước JOIN?)  │
│  □ SELECT có lấy thừa cột? (tránh SELECT *)                 │
│  □ EXPLAIN ANALYZE: actual rows ≈ estimated rows?            │
└──────────────────────────────────────────────────────────────┘
```
