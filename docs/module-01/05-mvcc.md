# Bài 5: MVCC (Multi-Version Concurrency Control)

## Mục tiêu

Hiểu cách InnoDB cho phép **nhiều transaction đọc/ghi cùng lúc** mà không block lẫn nhau — "siêu năng lực" của InnoDB so với MyISAM.

---

## Lý thuyết

### MVCC là gì?

InnoDB giữ **nhiều phiên bản (version) của cùng 1 row** cùng lúc. Mỗi transaction nhìn thấy **snapshot riêng** của data tại thời điểm nó bắt đầu.

```
Timeline:
─────────────────────────────────────────────────────────
  T1 (BEGIN)          T2 (BEGIN)
  │                   │
  │ UPDATE row X      │
  │ (X: 100 → 200)   │ SELECT row X → vẫn thấy 100!
  │                   │
  │ COMMIT            │ SELECT row X → vẫn thấy 100!
  │                   │                (REPEATABLE READ)
  │                   │ COMMIT
  │                   │
  │                   │ SELECT row X → thấy 200
─────────────────────────────────────────────────────────
```

### Cơ chế bên trong

```
┌─────────────────────────────────────────────────┐
│              InnoDB Row Structure                │
│                                                  │
│  ┌──────────┬───────────┬───────────┬────────┐  │
│  │   DATA   │ DB_TRX_ID │DB_ROLL_PTR│DB_ROW_ID│ │
│  │(user data)│(transaction│(pointer to│(hidden PK│
│  │          │  that last │ undo log) │if no PK) │
│  │          │  modified) │           │          │
│  └──────────┴───────────┴─────┬─────┴────────┘  │
│                               │                   │
│                    ┌──────────▼──────────┐        │
│                    │     UNDO LOG        │        │
│                    │  (previous version) │        │
│                    │  old_data ──────────┼──► older version
│                    │  old_trx_id         │        │
│                    └─────────────────────┘        │
└─────────────────────────────────────────────────┘
```

**3 hidden columns** mỗi row trong InnoDB:

| Column | Kích thước | Vai trò |
|--------|-----------|---------|
| `DB_TRX_ID` | 6 bytes | ID của transaction cuối cùng sửa row này |
| `DB_ROLL_PTR` | 7 bytes | Con trỏ đến **undo log** (phiên bản cũ) |
| `DB_ROW_ID` | 6 bytes | Row ID tự tăng (chỉ khi bảng không có PK) |

### Read View — cách MVCC quyết định row nào visible

Khi transaction bắt đầu SELECT, InnoDB tạo **Read View** chứa:
- Danh sách các transaction đang chạy (chưa commit)
- Transaction ID nhỏ nhất đang chạy
- Transaction ID tiếp theo sẽ được assign

**Quy tắc visibility:**

```
Row có DB_TRX_ID = T

1. T < min active trx_id  →  Row VISIBLE (transaction đã commit trước khi ta bắt đầu)
2. T đang trong list active →  Row INVISIBLE (transaction chưa commit → đọc undo log)
3. T > max trx_id           →  Row INVISIBLE (transaction bắt đầu sau ta)
```

Nếu row hiện tại invisible → InnoDB theo `DB_ROLL_PTR` vào undo log tìm version cũ hơn, lặp lại cho đến khi tìm được version visible.

### REPEATABLE READ vs READ COMMITTED

| | REPEATABLE READ | READ COMMITTED |
|---|---|---|
| Read View tạo khi nào? | **1 lần** duy nhất (SELECT đầu tiên) | **Mỗi lần** SELECT tạo Read View mới |
| Kết quả | Snapshot cố định suốt transaction | Luôn thấy data mới nhất đã commit |

```
REPEATABLE READ:              READ COMMITTED:
┌────────────┐                ┌────────────┐
│ BEGIN      │                │ BEGIN      │
│ SELECT ──► Read View #1    │ SELECT ──► Read View #1
│ SELECT ──► Read View #1    │ SELECT ──► Read View #2 (mới!)
│ SELECT ──► Read View #1    │ SELECT ──► Read View #3 (mới!)
│ COMMIT     │                │ COMMIT     │
└────────────┘                └────────────┘
```

---

## Thực hành

### Setup

```sql
USE sandbox;

CREATE TABLE mvcc_test (
    id INT PRIMARY KEY,
    name VARCHAR(50),
    balance INT
) ENGINE=InnoDB;

INSERT INTO mvcc_test VALUES
    (1, 'Alice', 1000),
    (2, 'Bob', 2000),
    (3, 'Charlie', 3000);
```

### Thí nghiệm 1: REPEATABLE READ

**Confirm isolation level (cả 2 session):**

```sql
SELECT @@transaction_isolation;
-- Kết quả: REPEATABLE-READ
```

**Bước 1: Mở transaction cả 2 session**

```sql
-- Session A:
BEGIN;
SELECT * FROM mvcc_test WHERE id = 1;

-- Session B:
BEGIN;
SELECT * FROM mvcc_test WHERE id = 1;
```

> **Kết quả:** Cả 2 đều thấy Alice balance = 1000

**Bước 2: Session A update, chưa commit**

```sql
-- Session A:
UPDATE mvcc_test SET balance = 5000 WHERE id = 1;
SELECT * FROM mvcc_test WHERE id = 1;

-- Session B:
SELECT * FROM mvcc_test WHERE id = 1;
```

> **Kết quả:** Session A thấy 5000, Session B thấy 1000
>
> **Giải thích:** Session A thấy data mới vì chính nó sửa. Session B kiểm tra DB_TRX_ID → thuộc transaction A (chưa commit, trong active list) → INVISIBLE → đọc undo log → tìm version cũ balance=1000. **Không có dirty read!**

```
Bên trong InnoDB lúc này:

Row id=1 (current version):
┌────────────────────────────────────────┐
│ Alice │ balance=5000 │ TRX_ID = A     │
│       │              │ ROLL_PTR ──────┼──┐
└────────────────────────────────────────┘  │
                                            │
Undo Log (old version):                    │
┌────────────────────────────────────┐      │
│ Alice │ balance=1000 │ old TRX_ID  │ ◄────┘
└────────────────────────────────────┘
```

**Bước 3: Session A commit, Session B SELECT lại (B chưa commit)**

```sql
-- Session A:
COMMIT;

-- Session B (vẫn trong transaction):
SELECT * FROM mvcc_test WHERE id = 1;
```

> **Kết quả:** Session B vẫn thấy 1000!
>
> **Giải thích:** Read View của B được tạo 1 lần duy nhất lúc BEGIN. Dù A đã commit, Read View cũ vẫn giữ nguyên → snapshot không đổi. Đây chính là lý do tên **REPEATABLE READ**.

**Bước 4: Session B commit rồi SELECT lại**

```sql
-- Session B:
COMMIT;
SELECT * FROM mvcc_test WHERE id = 1;
```

> **Kết quả:** Session B thấy 5000
>
> **Giải thích:** Sau COMMIT, Read View cũ bị hủy. SELECT mới chạy ngoài transaction (auto-commit) → tạo Read View mới → thấy data mới nhất.

---

### Thí nghiệm 2: READ COMMITTED

**Reset data và đổi isolation level (cả 2 session):**

```sql
UPDATE mvcc_test SET balance = 1000 WHERE id = 1;
SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED;
SELECT @@transaction_isolation;
-- Kết quả: READ-COMMITTED
```

**Bước 1: Lặp lại kịch bản — Session A update, chưa commit**

```sql
-- Session A:
BEGIN;
UPDATE mvcc_test SET balance = 9999 WHERE id = 1;
SELECT * FROM mvcc_test WHERE id = 1;

-- Session B:
BEGIN;
SELECT * FROM mvcc_test WHERE id = 1;
```

> **Kết quả:** Session A thấy 9999, Session B thấy 1000
>
> **Giải thích:** Giống REPEATABLE READ — không có dirty read. Cả 2 level đều ngăn dirty read.

**Bước 2: Session A commit, Session B SELECT lại (B chưa commit)**

```sql
-- Session A:
COMMIT;

-- Session B (vẫn trong transaction):
SELECT * FROM mvcc_test WHERE id = 1;
```

> **Kết quả:** Session B thấy 9999!
>
> **Giải thích:** READ COMMITTED tạo **Read View mới mỗi lần SELECT**. Read View mới thấy transaction A đã commit → data visible ngay.

**So sánh cùng kịch bản:**

```
REPEATABLE READ:                    READ COMMITTED:
─────────────────                   ─────────────────
A: BEGIN                            A: BEGIN
B: BEGIN                            B: BEGIN
A: UPDATE balance=9999              A: UPDATE balance=9999
A: COMMIT                           A: COMMIT
B: SELECT → 1000 (snapshot cũ)     B: SELECT → 9999 (thấy ngay!)
B: COMMIT                           B: COMMIT
```

**Cleanup (cả 2 session):**

```sql
COMMIT;
SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ;
```

---

## Q&A

### Q1: Session giống như mỗi query từ Backend đến MySQL phải không?

**A:** Không hẳn. **Session = Connection**, không phải query.

```
Backend App (Node.js, Java...)
│
│  Connection Pool (ví dụ: 10 connections)
│  ┌──────┐ ┌──────┐ ┌──────┐ ┌──────┐
│  │Conn 1│ │Conn 2│ │Conn 3│ │Conn 4│
│  └──┬───┘ └──┬───┘ └──┬───┘ └──┬───┘
│     │        │        │        │
      ▼        ▼        ▼        ▼
┌─────────────────────────────────────────┐
│              MySQL Server                │
│  Thread 1  Thread 2  Thread 3  Thread 4  │
│ (Session) (Session) (Session) (Session)  │
└─────────────────────────────────────────┘
```

**1 Connection = 1 Session = 1 Thread trong MySQL**

Trong app backend có 2 kiểu sử dụng:

**Auto-commit (~90% queries):** Mỗi query tự động BEGIN + COMMIT. MVCC ít ảnh hưởng.

```javascript
await db.query("SELECT * FROM users WHERE id = 1");  // auto BEGIN + COMMIT
```

**Explicit transaction:** Khi cần nhiều queries atomic. MVCC quan trọng ở đây.

```javascript
const conn = await pool.getConnection();
await conn.beginTransaction();  // BEGIN ← Read View tạo ở đây
const [rows] = await conn.query("SELECT balance FROM accounts WHERE id = 1 FOR UPDATE");
await conn.query("UPDATE accounts SET balance = balance - 500 WHERE id = 1");
await conn.query("UPDATE accounts SET balance = balance + 500 WHERE id = 2");
await conn.commit();  // COMMIT ← Read View kết thúc
conn.release();
```

### Q2: Isolation Level ảnh hưởng ở cấp session phải không?

**A:** Đúng! Isolation level hoạt động ở **cấp session (connection)**.

Có 3 cấp độ set:

```sql
-- 1. GLOBAL (toàn server, mọi connection MỚI)
SET GLOBAL transaction_isolation = 'READ-COMMITTED';

-- 2. SESSION (1 connection hiện tại, mọi transaction tiếp theo)
SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED;

-- 3. NEXT TRANSACTION ONLY (chỉ transaction kế tiếp)
SET TRANSACTION ISOLATION LEVEL READ COMMITTED;
```

Mỗi connection có isolation level riêng, không ảnh hưởng lẫn nhau:

```
MySQL Server (GLOBAL = REPEATABLE READ)
│
├── Connection 1 (Session = REPEATABLE READ)  ← dùng default
├── Connection 2 (Session = READ COMMITTED)   ← app tự set
├── Connection 3 (Session = REPEATABLE READ)  ← dùng default
└── Connection 4 (Session = READ COMMITTED)   ← app tự set
```

**Lưu ý production:** Nếu dùng connection pool, khi `release()` connection về pool rồi người khác lấy ra — isolation level có thể giữ setting cũ nếu dùng `SET SESSION`. Nên dùng `SET TRANSACTION` (chỉ ảnh hưởng transaction kế tiếp) để an toàn hơn.

---

## Khi nào dùng isolation level nào?

| Isolation Level | Dùng khi | Ví dụ thực tế |
|---|---|---|
| **REPEATABLE READ** (MySQL default) | Cần data nhất quán trong suốt transaction | Báo cáo tài chính, transfer tiền |
| **READ COMMITTED** (Oracle/PostgreSQL default) | Cần thấy data mới nhất, chấp nhận thay đổi giữa chừng | Feed Shopee, listing sản phẩm, dashboard real-time |

**Production pattern phổ biến:**
- Server default: `REPEATABLE READ` cho phần lớn queries
- Set `READ COMMITTED` riêng cho connection chạy report/dashboard — tránh giữ undo log lâu

---

## Production Notes

1. **Transaction nên ngắn nhất có thể.** Transaction mở lâu → InnoDB phải giữ undo log cho mọi version cũ → tốn memory, ảnh hưởng performance. Lỗi phổ biến: mở transaction → gọi API bên thứ 3 chờ 5s → mới commit.

2. **Nhiều team Vietnam chuyển từ Oracle/PostgreSQL sang MySQL** không biết default isolation level khác nhau (Oracle/PG = READ COMMITTED, MySQL = REPEATABLE READ) → bug "data cũ" khó debug.

3. **REPEATABLE READ của InnoDB đặc biệt**: không có phantom read nhờ gap lock — khác với standard SQL definition.

---

## Câu hỏi suy ngẫm

### Q1: Trong hệ thống flash sale Shopee, user vừa đặt hàng thành công (write to master) rồi mở trang "Đơn hàng của tôi" (read from slave). Nếu slave lag 2 giây, user không thấy đơn hàng mình vừa đặt. Đây có phải vấn đề của MVCC không? Hay vấn đề khác?

**A:** Đây **KHÔNG phải vấn đề MVCC**. Đây là vấn đề **Replication Lag**.

```
User đặt hàng              User xem "Đơn hàng"
     │                            │
     ▼                            ▼
┌─────────┐                ┌───────────┐
│  MASTER  │ ──── lag 2s ──►│   SLAVE   │
│  (write) │                │   (read)  │
│ ✅ đã có │                │ ❌ chưa có │
└─────────┘                └───────────┘
```

- MVCC là cơ chế **trong 1 MySQL instance** — giữa các transaction trên cùng server
- Replication lag là vấn đề **giữa 2 server** — data từ master chưa kịp copy sang slave

**Giải pháp thực tế:**
- **Force read from master** sau khi write (trong 3-5 giây)
- **Session sticky**: sau write, đánh dấu session → route read về master tạm thời
- **Causal read**: kiểm tra GTID, chỉ read slave khi slave đã apply đến GTID đó

---

### Q2: Nếu 1 transaction chạy report mất 30 phút ở isolation `REPEATABLE READ`, trong 30 phút đó có hàng triệu rows bị UPDATE/DELETE. Chuyện gì xảy ra với undo log? Tại sao DBA ghét long-running transaction?

**A:** Undo log sẽ **phình to khổng lồ!**

```
Transaction report bắt đầu (REPEATABLE READ)
│
│  Read View snapshot tại T0
│
│  Trong 30 phút tiếp theo:
│  ├── 1 triệu rows bị UPDATE → mỗi row tạo undo log entry
│  ├── 500K rows bị DELETE → mỗi row tạo undo log entry
│  │
│  │  InnoDB KHÔNG THỂ dọn (purge) các undo log này!
│  │  Vì transaction report vẫn cần đọc version cũ
│  │
│  ▼
│  Undo log: 1.5 triệu entries giữ trong memory/disk
│  History list length tăng liên tục
│
Transaction report kết thúc → undo log mới được purge
```

**Hậu quả:**

| Vấn đề | Giải thích |
|--------|-----------|
| **Tốn disk/memory** | Undo log không được purge, phình to liên tục |
| **Query khác chậm lại** | Đọc 1 row phải traverse qua chuỗi undo log dài để tìm đúng version |
| **Purge lag** | Sau khi transaction kết thúc, purge thread phải dọn hàng triệu entries |

**Đây là lý do DBA ghét long-running transaction!**

**Giải pháp production:**
- Chạy report trên **slave riêng** (không ảnh hưởng master)
- Dùng `READ COMMITTED` cho report (Read View tạo mới mỗi lần, undo log cũ được purge sớm hơn)
- Chia report thành nhiều query nhỏ thay vì 1 transaction lớn
- Monitor `SHOW ENGINE INNODB STATUS` → xem **History list length**
