# macbar

[繁體中文](#繁體中文) | [English](#english)

## 繁體中文

macOS 選單列硬體監控工具。Swift + C 直接呼叫 Mach / IOKit / AppleSMC，無第三方依賴，編譯完單一 binary (~180 KB)。

### 功能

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

### 需求

- macOS (Apple Silicon)
- Xcode Command Line Tools (`clang`, `swiftc`)

### 編譯與執行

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

### 風扇控制權限

寫入 SMC key（`F0Md`、`F0Tg`）需要 root。`fanctl` 在第一次手動切換轉速時會透過 `osascript` 要求管理員密碼並將自身設為 `root:wheel` `4755`（setuid），之後切換檔位不再詢問。

如果不想給 setuid，不點風扇子選單即可，讀取轉速和溫度不需要 root。

### 檔案

- `macbar.swift` — 選單列 UI、波形繪製、hover HUD、指標採集
- `smc.c` / `smc.h` — AppleSMC 讀取、各類 top 5 行程查詢
- `fanctl.c` — SMC 風扇模式與目標轉速寫入 CLI（`fanctl auto | set <RPM>`）
- `bridging-header.h` — Swift/C bridging header
- `Makefile` — 編譯規則
- `start.sh` — 背景啟動/停止腳本

### 限制

- GPU 使用率與 SMC sensor keys（`Tp09`, `Tp01`, `Te05`, `F0Md`, `F0Tg`, `F0Ac`）是針對 Apple Silicon 機型測的，不同晶片可能需要調整 key。
- 風扇手動轉速目前是固定檔位（2000 / 3200 / 4500 RPM），範圍 clamp 在 1500–4500。
- Disk / Net 行程排行分別看累計 I/O bytes 和連線數，不是即時 per-process 速率。

### 授權條款

MIT

---

## English

Lightweight macOS menu bar hardware monitor written in Swift + C. Calls Mach / IOKit / AppleSMC directly with zero third-party dependencies, compiling down to a single ~180 KB binary.

### Features

- Always-visible menu bar summary: `C:14% G:8% R:72% ↓12K` (CPU / GPU / RAM / download speed)
- Dropdown menu refreshed every second (including in `eventTracking` mode, so metrics stay live while the menu is open):
  - CPU usage, sparkline, temperature
  - GPU usage, sparkline, VRAM (`ioreg AGXAccelerator`)
  - RAM usage, sparkline, used/total
  - Disk read/write throughput, sparkline, free space (`IOBlockStorageDriver`)
  - Fan RPM (`AppleSMC F0Ac`) with manual presets (Auto / 2000 / 3200 / 4500 RPM)
  - Network download/upload rate, sparkline (`getifaddrs`)
- Hovering over any row shows the top 5 processes to the right:
  - CPU: `ps -axo %cpu,comm -r`
  - RAM: `ps -axo rss,comm -m`
  - GPU: `ioreg -r -c AGXDeviceUserClient`
  - Disk: cumulative read + write bytes via `proc_pid_rusage`
  - Net: active connections via `lsof -i -n -P`

### Requirements

- macOS (Apple Silicon)
- Xcode Command Line Tools (`clang`, `swiftc`)

### Build & Run

```bash
make
chmod +x start.sh
./start.sh
```

Other commands:

```bash
./start.sh status
./start.sh restart
./start.sh stop
```

### Fan Control Permissions

Writing SMC keys (`F0Md`, `F0Tg`) requires root privileges. On the first manual fan speed change, `fanctl` prompts for an administrator password via `osascript` and sets itself to `root:wheel` `4755` (setuid), so subsequent changes require no prompt.

If you prefer not to grant setuid, simply avoid the fan submenu—reading fan RPM and temperatures does not require root.

### Files

- `macbar.swift` — Menu bar UI, sparkline rendering, hover HUD, metric collection
- `smc.c` / `smc.h` — AppleSMC reading and top-5 process queries
- `fanctl.c` — CLI for writing SMC fan mode and target RPM (`fanctl auto | set <RPM>`)
- `bridging-header.h` — Swift/C bridging header
- `Makefile` — Build rules
- `start.sh` — Background start/stop helper script

### Limitations

- GPU utilization and SMC sensor keys (`Tp09`, `Tp01`, `Te05`, `F0Md`, `F0Tg`, `F0Ac`) were tested on Apple Silicon Macs; different chips may require adjusting keys.
- Manual fan speeds currently use fixed presets (2000 / 3200 / 4500 RPM), clamped to 1500–4500 RPM.
- Disk / Net process rankings track cumulative I/O bytes and active connection counts rather than real-time per-process throughput.

### License

MIT
