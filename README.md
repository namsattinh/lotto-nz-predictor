# Lotto NZ Predictor (server + web + APK)

Tác giả: **Johnny_Vu** · v1.4 · Địa chỉ: https://nst-nasdaq-scanner.duckdns.org/lotto

```
server/    FastAPI + SQLite: tải kết quả, dự đoán, chấm điểm (chạy trên Oracle VM)
  app.py         API + bộ lập lịch (20 phút kiểm tra kết quả mới một lần)
  scraper.py     đọc kết quả từ lotteryextreme.com
  predictor.py   tạo 2 dãy số + chấm giải (Hạng 1–7)
  static/        website (app Android hiển thị chính trang này)
  seed_results.csv  1.141 kỳ (2016 → 05/12/2026) để khởi tạo nhanh
deploy/install.sh   cài lên VM (systemd, mở cổng)
android/            app Android (WebView, Java, không thư viện ngoài)
```

## Quy trình tự động
1. Server tải các kỳ mới trong tháng này và tháng trước, 20 phút một lần.
2. Khi có kỳ mới, server chấm dự đoán đã lưu của kỳ đó: số trúng/6, % đúng, Bonus, Powerball, hạng giải.
3. Server tạo 2 dãy số cho kỳ kế tiếp và **khóa lại**: không sửa sau khi có kết quả.
4. Web/app hiển thị: dự đoán kỳ tới, kết quả mới nhất, lịch sử *Dự đoán – Kết quả – % đúng*, tỷ lệ đúng cộng dồn so với mức chọn bừa (15%).

Lần chạy đầu, server tạo thêm 100 dự đoán "kiểm thử" cho 100 kỳ cũ, mỗi kỳ chỉ dùng dữ liệu trước nó. Nhờ vậy có số liệu so sánh ngay.

## Cài lên Oracle VM (cùng VM với các dự án khác)
```bash
scp -r lotto-app <user>@<VM>:~
ssh <user>@<VM>
sudo bash ~/lotto-app/deploy/install.sh          # server nghe 127.0.0.1:8010
```
Thêm cấu hình reverse proxy, để app chạy tại `https://nst-nasdaq-scanner.duckdns.org/lotto`:
- **nginx:** chép nội dung `deploy/nginx-lotto.conf` vào khối `server { }` HTTPS của tên miền, rồi chạy `sudo nginx -t && sudo systemctl reload nginx`
- **Caddy:** chép nội dung `deploy/Caddyfile-lotto` vào khối tên miền trong `/etc/caddy/Caddyfile`, rồi chạy `sudo systemctl reload caddy`

Nếu cổng 8010 đã có dịch vụ khác dùng: chạy `install.sh 8020`, rồi sửa cổng trong cấu hình proxy.

Lệnh hữu ích:
- Xem log: `sudo journalctl -u lotto-nz -f`
- Khởi động lại: `sudo systemctl restart lotto-nz`
- Cập nhật ngay: đặt `Environment=LOTTO_ADMIN_TOKEN=bimat` trong `/etc/systemd/system/lotto-nz.service`, rồi chạy `curl -X POST "http://127.0.0.1:8010/api/refresh?token=bimat"`

API: `/api/summary`, `/api/history?limit=60`, `/api/draws?limit=50`

## App Android (`LottoNZ-v1.4.apk`)
- Địa chỉ server có sẵn trong app: `https://nst-nasdaq-scanner.duckdns.org/lotto`
- Nút ⚙ ở góc dưới mở menu: Tải lại · Ngôn ngữ (Tiếng Việt / English) · Giới thiệu · Đổi địa chỉ server (nút "Mặc định" để quay về địa chỉ có sẵn).
- Giao diện, dòng chữ chạy và About nằm trên trang web của server. Sửa web thì app tự cập nhật theo, không cần build lại APK.
- Build lại: `cd android && gradle assembleRelease` (cần JDK 17 + Android SDK 34, đặt `sdk.dir` trong `local.properties`).
- Khóa ký: `android/keystore/lotto-release.keystore`. Giữ file này để các bản sau cài đè được lên bản cũ. Mật khẩu `android`, chỉ dùng cho cài trực tiếp, không đưa lên Google Play.

## Lưu ý trung thực
- Mỗi kỳ quay là ngẫu nhiên và độc lập. Không bộ số nào có xác suất trúng cao hơn bộ khác.
- Dãy 1 tổng hợp 5 phương pháp: tần suất, số nóng, Markov, số lâu chưa ra, hồi quy logistic.
- Dãy 2 chọn ngẫu nhiên các số ít người chọn, nên nếu trúng thì ít phải chia giải.
- App hiển thị tỷ lệ đúng **thật** của cả hai dãy, để bạn tự thấy chúng có hơn mức chọn bừa 15% hay không.
