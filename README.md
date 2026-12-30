# macbar

macOS 選單列硬體監控工具。Swift + C 直接呼叫 Mach / IOKit / AppleSMC，無第三方依賴，編譯完單一 binary (~180 KB)。

## 功能

- 選單列常駐顯示：`C:14% G:8% R:72% ↓12K`（CPU / GPU / RAM / 下載速度）
- 下拉選單每秒更新（含 `eventTracking` mode，展開時照常刷新）：
  - CPU 使用率、波形、溫度
  - GPU 使用率、波形、VRAM（`ioreg AGXAccelerator`）
  - RAM 使用率、波形、已用/總量
  - Disk 讀寫速率、波形、剩餘空間（`IOBlockStorageDriver`）
  - Fan 轉速（`AppleSMC F0Ac`）與手動檔位切換（Auto / 2000 / 3200 / 4500 RPM）
  - Net 下載/上傳速率、波形（`getifaddrs`）
- Hover 任一列時在該列右側顯示對應的前 5 個行程：
  - CPU：`ps -axo %cpu,comm -r`
  - RAM：`ps -axo rss,comm -m`
  - GPU：`ioreg -r -c AGXDeviceUserClient`
  - Disk：`proc_pid_rusage` 累計 read + write bytes
  - Net：`lsof -i -n -P` 活躍連線數

## 需求

- macOS (Apple Silicon)
- Xcode Command Line Tools (`clang`, `swiftc`)

## 編譯與執行

```bash
make
chmod +x start.sh
./start.sh
```

其他指令：

```bash
./start.sh status
./start.sh restart
./start.sh stop
```

## 風扇控制權限

寫入 SMC key（`F0Md`、`F0Tg`）需要 root。`fanctl` 在第一次手動切換轉速時會透過 `osascript` 要求管理員密碼並將自身設為 `root:wheel` `4755`（setuid），之後切換檔位不再詢問。

如果不想給 setuid，不點風扇子選單即可，讀取轉速和溫度不需要 root。

## 檔案

- `macbar.swift` — 選單列 UI、波形繪製、hover HUD、指標採集
- `smc.c` / `smc.h` — AppleSMC 讀取、各類 top 5 行程查詢
- `fanctl.c` — SMC 風扇模式與目標轉速寫入 CLI（`fanctl auto | set <RPM>`）
- `bridging-header.h` — Swift/C bridging header
- `Makefile` — 編譯規則
- `start.sh` — 背景啟動/停止腳本

## 限制

- GPU 使用率與 SMC sensor keys（`Tp09`, `Tp01`, `Te05`, `F0Md`, `F0Tg`, `F0Ac`）是針對 Apple Silicon 機型測的，不同晶片可能需要調整 key。
- 風扇手動轉速目前是固定檔位（2000 / 3200 / 4500 RPM），範圍 clamp 在 1500–4500。
- Disk / Net 行程排行分別看累計 I/O bytes 和連線數，不是即時 per-process 速率。

## License

MIT
