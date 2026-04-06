# CLAUDE.md

## Overview

Dự án học MySQL chuyên sâu — tập trung Index & Tối ưu Database, dành cho lập trình viên có kinh nghiệm. Học theo lộ trình 12 module trong `ROADMAP.md`.

## Tiến độ

- Module 1: InnoDB Fundamentals — **DONE**
- Module 2: B-Tree Index — **DONE**
- Module 3: Advanced Index Types — **DONE**
- Module 4: EXPLAIN & Execution Plan — **DONE**
- Module 5: Query Optimization — **DONE**
- Module 6: Schema Design — **Đang học** (1/6 bài)
- Module 7–12: Chưa bắt đầu

## Project Structure

```
├── ROADMAP.md              # Lộ trình học 12 module
├── docker-compose.yml      # Lab environment
├── master/my.cnf           # MySQL master config
├── slave/my.cnf            # MySQL slave config
├── scripts/                # Helper scripts
└── docs/
    ├── module-01/          # InnoDB Fundamentals
    │   ├── 00-mindmap.md   # Tổng kết module (mỗi module đều có)
    │   ├── 01-setup.md
    │   └── ...
    ├── module-02/          # B-Tree Index (8 bài)
    ├── module-03/          # Advanced Index Types (5 bài + mindmap)
    └── module-04/          # EXPLAIN & Execution Plan (đang học)
```

## Lab Environment

- **Docker Compose**: 1 master + 2 slaves (GTID replication, ROW-based binlog)
- **Database thực hành**: `sandbox`
- **Connect**: `docker exec -it mysql-master mysql -uroot -proot123 sandbox`
- Ports: master=3306, slave1=3307, slave2=3308

## Rules & Conventions

### Ngôn ngữ
- Giao tiếp và viết bài học bằng **tiếng Việt**
- Thuật ngữ kỹ thuật giữ **tiếng Anh gốc** (B+Tree, Buffer Pool, MVCC, Covering Index, Clustered Index...)
- Không dịch thuật ngữ kỹ thuật sang tiếng Việt

### Cấu trúc bài học
- Mỗi module nằm trong `docs/module-XX/`
- Mỗi bài đánh số: `01-ten-bai.md`, `02-ten-bai.md`...
- Mỗi module có `00-mindmap.md` tổng kết toàn bộ module khi hoàn thành
- Theo đúng thứ tự trong `ROADMAP.md`

### Format bài học
Mỗi bài viết theo cấu trúc:
1. **Mục tiêu** — 1-2 câu nói rõ học xong biết gì
2. **Lý thuyết** — giải thích concept, kèm minh họa trực quan
3. **Thực hành** — SQL queries chạy được ngay trên Docker lab
4. **Kết luận / Tổng kết**

### Phong cách giảng dạy
- **Dạy tương tác từng bước** — KHÔNG dump cả bài docs ra một lần. Giải thích concept → cho chạy SQL → hỏi đáp → rồi mới sang bước tiếp. Sau khi học xong toàn bộ bài, mới tổng hợp lại thành file `.md` trong `docs/`
- **Hands-on first** — chạy SQL trên Docker thật, không chỉ đọc lý thuyết
- Dùng **ASCII diagrams** và **boxes** (`┌─┐│└─┘`) minh họa cấu trúc dữ liệu, flow
- Dùng **bảng so sánh** (markdown table) để highlight sự khác biệt
- Dùng **tương tự đời thực** giải thích concept trừu tượng (ví dụ: từ điển = B+Tree, kho hàng = Nested Loop)
- Kèm **use cases thực tế Việt Nam** (Shopee, Tiki, Grab, MoMo, VNPay, ZaloPay...)
- Dataset thực hành tối thiểu **100K-1M rows** để thấy rõ sự khác biệt

### Mindmap / Tổng kết module
- Kết thúc module tạo `00-mindmap.md` gồm:
  - Mermaid mindmap hoặc ASCII tree tổng quan
  - Markdown tree chi tiết với mối liên hệ giữa các concept
  - Bảng so sánh tổng hợp
  - Bảng so sánh cross-database (MySQL vs PostgreSQL vs Oracle) nếu phù hợp
  - Bảng use cases theo công ty thực tế

### Git Conventions
- Commit message tiếng Việt, format: `feat: module X - bài Y (mô tả ngắn)`
- Ví dụ: `feat: module 4 - bài 3 (EXPLAIN với JOIN, Nested Loop, eq_ref)`
- Co-author: `Co-Authored-By: Claude Opus 4.6 <noreply@anthropic.com>`
