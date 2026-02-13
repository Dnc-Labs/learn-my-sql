# Module 1: MySQL Storage Engine & Kiến trúc bên trong — Mindmap

## Mermaid Mindmap

```mermaid
mindmap
  root((Module 1: MySQL Storage Engine & Kiến trúc bên trong))
    **1. Storage Engine Architecture**
      Pluggable Storage Engine
        MySQL tách SQL Layer và Storage Layer
        Mỗi TABLE có thể chọn engine riêng
        Khác Oracle/PostgreSQL: engine gắn chặt built-in
      InnoDB — Default & Production
        Row-level Lock
        Transaction ACID
        Crash Recovery tự động
        MVCC — đọc không block ghi
        File: .ibd — tablespace per table
      MyISAM — Legacy
        Table-level Lock
        Không có Transaction
        Crash → Corrupt → REPAIR TABLE
        3 files: .frm / .MYD / .MYI
        Chỉ còn dùng cho system tables cũ
    **2. Buffer Pool**
      Vai trò
        Cache data pages + index pages trong RAM
        Giảm disk I/O — đọc từ RAM nhanh hơn 1000x
      Cấu trúc
        Pages 16KB — đơn vị nhỏ nhất
        LRU List — quản lý page cũ/mới
        Dirty Pages — page đã sửa chưa flush
        Free List — page trống sẵn sàng
      Config quan trọng
        innodb_buffer_pool_size: 70-80% RAM
        innodb_buffer_pool_instances: 8 cho pool lớn
        innodb_buffer_pool_dump_at_shutdown: warm up
      Monitoring
        SHOW ENGINE INNODB STATUS
        Buffer Pool Hit Rate > 99%
        Innodb_buffer_pool_reads — miss count
    **3. Row Format**
      DYNAMIC — Default MySQL 8.0
        Cột dài lưu overflow page
        Chỉ giữ 20-byte pointer trong page chính
        Tốt cho VARCHAR/TEXT/BLOB lớn
      COMPACT — Default cũ
        Giữ 768 bytes đầu trong page chính
        Phần còn lại overflow
        Tốn space page chính hơn DYNAMIC
      COMPRESSED
        Nén data + index
        Tiết kiệm disk nhưng tốn CPU
        Dùng cho bảng archive ít truy cập
      REDUNDANT — Cổ nhất, không dùng
      Ảnh hưởng
        Số rows fit trong 1 page 16KB
        Nhiều rows/page → ít I/O → nhanh hơn
        Row quá lớn → overflow → thêm random I/O
    **4. MVCC — Multi-Version Concurrency Control**
      Nguyên lý
        Giữ nhiều version của cùng 1 row
        Mỗi transaction thấy snapshot riêng
        Đọc KHÔNG block ghi, ghi KHÔNG block đọc
      Hidden Columns mỗi row
        DB_TRX_ID — 6 bytes — transaction sửa cuối
        DB_ROLL_PTR — 7 bytes — pointer đến undo log
        DB_ROW_ID — 6 bytes — hidden PK nếu không có PK
      Read View
        Quyết định row nào visible với transaction
        Chứa danh sách active transactions
        REPEATABLE READ: tạo 1 lần duy nhất
        READ COMMITTED: tạo mới mỗi lần SELECT
      Undo Log
        Lưu version cũ của row
        Chain: row → undo → older undo → ...
        Purge thread dọn khi không còn transaction cần
        Long transaction → undo log phình to!
      Isolation Levels
        REPEATABLE READ — MySQL default
          Snapshot cố định suốt transaction
          Không có dirty read, non-repeatable read
          InnoDB: không có phantom read nhờ gap lock
        READ COMMITTED — Oracle/PG default
          Mỗi SELECT thấy data mới nhất đã commit
          Không có dirty read
          Có non-repeatable read
        Scope: GLOBAL / SESSION / NEXT TRANSACTION
    **5. WAL & Crash Recovery**
      Write-Ahead Logging — WAL
        Ghi redo log TRƯỚC khi báo COMMIT
        Redo log flush xuống disk bắt buộc
        Data page flush sau — khi nào rảnh
      Redo Log
        Ghi lại mọi thay đổi physical
        Dùng để REDO committed transactions sau crash
        innodb_flush_log_at_trx_commit
          =1: flush mỗi commit — an toàn nhất
          =2: flush mỗi giây — mất max 1s khi OS crash
          =0: flush mỗi giây — mất max 1s khi MySQL crash
      Undo Log
        Ghi lại data cũ trước khi sửa
        Dùng để UNDO uncommitted transactions sau crash
        Cũng phục vụ MVCC read
      Doublewrite Buffer
        Chống partial page write — torn page
        Ghi page vào doublewrite area trước
        Rồi mới ghi vào .ibd file
        Crash giữa chừng → copy từ doublewrite
      Crash Recovery Flow
        1 — Đọc redo log
        2 — Apply redo — khôi phục committed data
        3 — Đọc undo log
        4 — Rollback uncommitted transactions
        5 — Database nhất quán — sẵn sàng serve
      So sánh InnoDB vs MyISAM
        InnoDB: tự động recover, vài giây
        MyISAM: corrupt, REPAIR TABLE, có thể mất data
    **6. Production Best Practices**
      Luôn dùng InnoDB
      Buffer Pool sizing 70-80% RAM
      Transaction ngắn nhất có thể
      innodb_flush_log_at_trx_commit=1 cho fintech
      Monitor Buffer Pool hit rate
      Không mở transaction rồi gọi external API
```

---

## Markdown Tree — Chi tiết với mối liên hệ

```
Module 1: MySQL Storage Engine & Kiến trúc bên trong
│
├── 1. STORAGE ENGINE ARCHITECTURE
│   │
│   ├── Pluggable Storage Engine (đặc trưng MySQL)
│   │   ├── SQL Layer (Parser, Optimizer) ← chung cho mọi engine
│   │   ├── Storage Layer ← thay đổi được per-table
│   │   └── Khác Oracle/PostgreSQL: engine gắn chặt, không tách được
│   │
│   ├── InnoDB (default, production) ─────────────────────────┐
│   │   ├── Row-level Lock → concurrent writes tốt            │
│   │   ├── Transaction ACID → data integrity                  │
│   │   ├── MVCC → đọc không block ghi ──► [Mục 4]           │
│   │   ├── Crash Recovery → tự động ──► [Mục 5]             │
│   │   ├── Buffer Pool → cache in RAM ──► [Mục 2]           │
│   │   └── File: .ibd (data + index trong 1 file)            │
│   │                                                          │
│   └── MyISAM (legacy, KHÔNG dùng production) ───────────────┘
│       ├── Table-level Lock → block toàn bộ khi write
│       ├── KHÔNG có Transaction
│       ├── KHÔNG có MVCC
│       ├── KHÔNG có Crash Recovery → corrupt khi crash ──► [Mục 5]
│       └── 3 files riêng biệt: .frm / .MYD / .MYI
│           └── ⚠ Crash giữa chừng → .MYD và .MYI không đồng bộ
│
├── 2. BUFFER POOL
│   │
│   ├── Vai trò: Cache data pages + index pages trong RAM
│   │   └── RAM access ~100ns vs Disk access ~10ms (100,000x nhanh hơn)
│   │
│   ├── Cấu trúc bên trong
│   │   ├── Page 16KB ← đơn vị nhỏ nhất InnoDB đọc/ghi
│   │   ├── LRU List ← quản lý thứ tự page (mới dùng → đầu list)
│   │   ├── Dirty Pages ← page đã sửa trong RAM, chưa flush xuống disk
│   │   │   └── → Liên quan Crash Recovery: dirty page chưa flush = cần redo log
│   │   └── Free List ← page trống, sẵn sàng chứa data mới
│   │
│   ├── Config
│   │   ├── innodb_buffer_pool_size = 70-80% RAM (dedicated server)
│   │   │   └── Quan trọng nhất! Default 128MB quá nhỏ
│   │   ├── innodb_buffer_pool_instances = 8 (giảm contention)
│   │   └── innodb_buffer_pool_dump_at_shutdown → warm up khi restart
│   │
│   └── Monitoring
│       ├── SHOW ENGINE INNODB STATUS → phần BUFFER POOL AND MEMORY
│       ├── Hit Rate > 99% = tốt, < 95% = cần tăng pool size
│       └── → Nếu hit rate thấp → tăng innodb_buffer_pool_size
│
├── 3. ROW FORMAT
│   │
│   ├── DYNAMIC (default MySQL 8.0) ← khuyên dùng
│   │   ├── Cột dài (VARCHAR/TEXT/BLOB) → chỉ giữ 20-byte pointer
│   │   ├── Data thật ở overflow page
│   │   └── → Page chính chứa được nhiều rows hơn → ít I/O
│   │
│   ├── COMPACT (default cũ)
│   │   ├── Giữ 768 bytes đầu trong page chính
│   │   └── → Tốn space hơn DYNAMIC khi có cột dài
│   │
│   ├── COMPRESSED
│   │   ├── Nén data + index → tiết kiệm disk
│   │   ├── Tốn CPU để nén/giải nén
│   │   └── → Chỉ dùng cho bảng archive, ít truy cập
│   │
│   └── Ảnh hưởng performance
│       ├── Rows per page ← càng nhiều càng tốt
│       │   └── → Ít page = ít I/O = ít Buffer Pool space
│       └── Overflow pages = random I/O = chậm
│           └── → Thiết kế schema: tránh row quá lớn
│
├── 4. MVCC (Multi-Version Concurrency Control)
│   │
│   ├── Nguyên lý: nhiều version cùng 1 row tồn tại đồng thời
│   │   ├── Transaction A sửa row → version mới
│   │   ├── Transaction B đọc row → thấy version cũ (từ undo log)
│   │   └── → Đọc KHÔNG block ghi, ghi KHÔNG block đọc
│   │
│   ├── Hidden Columns (mỗi row InnoDB)
│   │   ├── DB_TRX_ID (6 bytes) ← transaction ID sửa cuối cùng
│   │   ├── DB_ROLL_PTR (7 bytes) ← pointer đến undo log (version cũ)
│   │   └── DB_ROW_ID (6 bytes) ← hidden PK nếu bảng không có PK
│   │
│   ├── Read View ← quyết định visibility
│   │   ├── Chứa: list active transactions + min/max trx_id
│   │   ├── Rule: trx đã commit trước khi tạo Read View → VISIBLE
│   │   ├── Rule: trx đang active hoặc bắt đầu sau → INVISIBLE
│   │   └── INVISIBLE → theo DB_ROLL_PTR → undo log → tìm version cũ
│   │
│   ├── Isolation Level ← ảnh hưởng Read View
│   │   │
│   │   ├── REPEATABLE READ (MySQL default)
│   │   │   ├── Read View tạo 1 LẦN (SELECT đầu tiên trong transaction)
│   │   │   ├── Mọi SELECT sau đều thấy cùng snapshot
│   │   │   ├── → Dùng cho: tính toán tài chính, transfer tiền
│   │   │   └── InnoDB đặc biệt: không phantom read nhờ gap lock
│   │   │
│   │   └── READ COMMITTED (Oracle/PostgreSQL default)
│   │       ├── Read View tạo MỚI mỗi lần SELECT
│   │       ├── Luôn thấy data mới nhất đã commit
│   │       ├── → Dùng cho: dashboard, feed, listing sản phẩm
│   │       └── ⚠ Team chuyển Oracle→MySQL: default khác → bug "data cũ"
│   │
│   ├── Isolation Level Scope
│   │   ├── GLOBAL → mọi connection mới
│   │   ├── SESSION → 1 connection hiện tại
│   │   └── NEXT TRANSACTION → chỉ transaction kế tiếp (an toàn nhất với pool)
│   │
│   └── ⚠ Long-running Transaction
│       ├── Giữ undo log không cho purge
│       ├── History list length tăng → query chậm
│       └── → RULE: Transaction ngắn nhất có thể!
│           └── → KHÔNG gọi external API trong transaction
│
├── 5. WAL & CRASH RECOVERY
│   │
│   ├── Write-Ahead Logging (WAL) ← nguyên tắc cốt lõi
│   │   ├── LUÔN ghi redo log TRƯỚC khi báo COMMIT thành công
│   │   ├── Data page flush SAU (background, khi rảnh)
│   │   └── → Dù crash, redo log trên disk → có thể recover
│   │
│   ├── Redo Log ← REDO committed transactions
│   │   ├── Ghi mọi thay đổi physical (page X, offset Y, value Z)
│   │   ├── Sequential write → rất nhanh (kể cả HDD)
│   │   └── innodb_flush_log_at_trx_commit
│   │       ├── = 1 → flush mỗi commit (an toàn nhất) ← FINTECH BẮT BUỘC
│   │       ├── = 2 → flush mỗi giây (mất max 1s khi OS crash)
│   │       └── = 0 → flush mỗi giây (mất max 1s khi MySQL crash)
│   │
│   ├── Undo Log ← UNDO uncommitted transactions
│   │   ├── Lưu data CŨ trước khi sửa
│   │   ├── Crash → rollback transaction chưa commit
│   │   └── → Cũng phục vụ MVCC ──► [Mục 4]
│   │
│   ├── Doublewrite Buffer ← chống partial page write
│   │   ├── Ghi page vào doublewrite area TRƯỚC
│   │   ├── Rồi mới ghi vào .ibd file
│   │   └── Crash giữa ghi .ibd → copy page hoàn chỉnh từ doublewrite
│   │
│   ├── Crash Recovery Flow
│   │   ├── 1. MySQL restart → đọc redo log
│   │   ├── 2. Apply redo → khôi phục committed data (chưa kịp flush)
│   │   ├── 3. Đọc undo log
│   │   ├── 4. Rollback uncommitted transactions
│   │   └── 5. Database nhất quán → sẵn sàng serve (vài giây)
│   │
│   └── InnoDB vs MyISAM khi crash
│       ├── InnoDB: tự recover, 1377 rows OK, CHECK TABLE = OK
│       └── MyISAM: 4461 rows CORRUPT, data/index không khớp
│           └── REPAIR TABLE: lock bảng, mất hàng giờ, có thể mất data
│
└── 6. MỐI LIÊN HỆ GIỮA CÁC CONCEPT
    │
    ├── Buffer Pool ←→ Crash Recovery
    │   └── Dirty pages chưa flush → redo log bảo vệ
    │
    ├── MVCC ←→ Undo Log ←→ Crash Recovery
    │   └── Undo log phục vụ cả MVCC read VÀ crash rollback
    │
    ├── Row Format ←→ Buffer Pool
    │   └── Row nhỏ → nhiều rows/page → Buffer Pool hiệu quả hơn
    │
    ├── Isolation Level ←→ MVCC ←→ Undo Log
    │   └── Level khác → Read View khác → undo log giữ lâu/ngắn khác
    │
    └── WAL ←→ Buffer Pool ←→ Disk
        └── WAL cho phép trì hoãn flush dirty pages → write performance tốt
```

---

## Các concept áp dụng chung cho mọi RDBMS

```
Concept học ở InnoDB    │  PostgreSQL          │  Oracle
────────────────────────┼──────────────────────┼──────────────────
Redo Log (WAL)          │  WAL                 │  Redo Log
Undo Log                │  Tuple versioning    │  Undo Segments
Buffer Pool             │  Shared Buffers      │  SGA Buffer Cache
MVCC                    │  ✅ (giữ version      │  ✅ (dùng undo
                        │     trong cùng table) │     segments)
B+Tree Index            │  ✅                   │  ✅
Crash Recovery          │  ✅                   │  ✅
Row-level Lock          │  ✅                   │  ✅
```

→ Kiến thức Module 1 áp dụng được cho **mọi relational database**, chỉ khác implementation detail.
