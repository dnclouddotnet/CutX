# CutX

Cắt và di chuyển file trong Finder bằng **⌘X** rồi **⌘V**, như trên Windows.

CutX là bản viết lại của [cmdX](https://github.com/YONN2222/cmdX) (tác giả Yonn, giấy phép MIT). App được biên dịch và ký ngay trên máy của bạn, có sẵn nút sửa quyền Trợ năng khi bị kẹt. App không dùng mạng.

## Cài đặt

Cần macOS 13 trở lên và Command Line Tools của Apple (bộ cài sẽ nhắc nếu thiếu).

1. Nếu đang dùng cmdX, hãy thoát và gỡ nó trước.
2. Tải `install-cutx.sh`, rồi chạy trong Terminal:

   ```sh
   bash ~/Downloads/install-cutx.sh
   ```

3. Bật **CutX** trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật → Trợ năng.

Biểu tượng tam giác trên thanh menu đổi thành cái kéo là dùng được.

## Vẫn báo thiếu quyền?

Bấm biểu tượng CutX → **Đã bật mà vẫn báo thiếu? Sửa quyền**. App sẽ xoá quyền cũ của riêng nó, mở lại và xin quyền mới.

## Gỡ cài đặt

Tắt **Mở cùng máy** trong menu, chọn **Thoát CutX**, rồi xoá CutX khỏi Applications.

## Phát triển

- `CutX.m`: toàn bộ mã nguồn app
- `install.template.sh`: khung của bộ cài
- `build.py`: ghép hai file trên thành `install-cutx.sh`

```sh
python3 build.py
clang -x c -w test/logic.c -o /tmp/cutx-test && /tmp/cutx-test
```

## Giấy phép

[MIT](LICENSE)
