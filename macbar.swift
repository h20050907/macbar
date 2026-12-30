import Cocoa
import Darwin
import IOKit

// --- Data Types ---
struct ProcItem {
    let name: String
    let val: String
}

// --- Real-time Hardware Metrics Collector (Pure Native) ---
class HardwareStats {
    private var prevCpuLoads: [processor_cpu_load_info] = []
    private var prevNetRx: UInt64 = 0
    private var prevNetTx: UInt64 = 0
    private var prevTime: TimeInterval = Date().timeIntervalSince1970
    private var prevDiskRead: UInt64 = 0
    private var prevDiskWrite: UInt64 = 0

    init() {
        _ = getNetworkTotals()
        _ = getDiskTotals()
    }

    func getCpu() -> Double {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0

        let res = host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &numCPUs, &cpuInfo, &numCpuInfo)
        guard res == KERN_SUCCESS, let info = cpuInfo else { return 0 }

        var current: [processor_cpu_load_info] = []
        for i in 0..<Int(numCPUs) {
            let offset = i * Int(CPU_STATE_MAX)
            current.append(processor_cpu_load_info(cpu_ticks: (
                UInt32(info[offset + Int(CPU_STATE_USER)]),
                UInt32(info[offset + Int(CPU_STATE_SYSTEM)]),
                UInt32(info[offset + Int(CPU_STATE_IDLE)]),
                UInt32(info[offset + Int(CPU_STATE_NICE)])
            )))
        }
        vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(numCpuInfo) * vm_size_t(MemoryLayout<integer_t>.size))

        if prevCpuLoads.isEmpty {
            prevCpuLoads = current
            return 0
        }

        var uTot: UInt64 = 0
        var sTot: UInt64 = 0
        var idTot: UInt64 = 0
        var nTot: UInt64 = 0

        for i in 0..<current.count {
            let c = current[i].cpu_ticks
            let p = prevCpuLoads[i].cpu_ticks
            uTot += UInt64(c.0 >= p.0 ? c.0 - p.0 : 0)
            sTot += UInt64(c.1 >= p.1 ? c.1 - p.1 : 0)
            idTot += UInt64(c.2 >= p.2 ? c.2 - p.2 : 0)
            nTot += UInt64(c.3 >= p.3 ? c.3 - p.3 : 0)
        }
        prevCpuLoads = current
        let total = uTot + sTot + idTot + nTot
        return total > 0 ? (Double(uTot + sTot + nTot) / Double(total)) * 100.0 : 0
    }

    func getRAM() -> (pct: Double, usedGB: Double, totalGB: Double) {
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let ret = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        if ret == KERN_SUCCESS {
            let pageSize = UInt64(vm_kernel_page_size)
            let used = Double(UInt64(vmStats.active_count + vmStats.wire_count + vmStats.compressor_page_count) * pageSize) / (1024*1024*1024)
            let total = Double(ProcessInfo.processInfo.physicalMemory) / (1024*1024*1024)
            return ((used / total) * 100.0, used, total)
        }
        return (0, 0, 0)
    }

    func getGPU() -> (util: Double, memMB: Double) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        task.arguments = ["-r", "-d", "1", "-w", "0", "-c", "AGXAccelerator"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        try? task.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard let s = String(data: data, encoding: .utf8) else { return (0, 0) }
        var util: Double = 0
        var mem: Double = 0
        if let r = s.range(of: "\"Device Utilization %\"=") {
            let sub = s[r.upperBound...]
            if let end = sub.range(of: "[,}]", options: .regularExpression) {
                util = Double(sub[..<end.lowerBound].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        if let r = s.range(of: "\"In use system memory\"=") {
            let sub = s[r.upperBound...]
            if let end = sub.range(of: "[,}]", options: .regularExpression) {
                let bytes = Double(sub[..<end.lowerBound].trimmingCharacters(in: .whitespaces)) ?? 0
                mem = bytes / (1024 * 1024)
            }
        }
        return (util, mem)
    }

    private func getNetworkTotals() -> (rx: UInt64, tx: UInt64) {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        var rx: UInt64 = 0
        var tx: UInt64 = 0
        if getifaddrs(&ifaddr) == 0 {
            var ptr = ifaddr
            while ptr != nil {
                if let info = ptr?.pointee, (info.ifa_flags & UInt32(IFF_UP)) != 0 {
                    if let data = info.ifa_data {
                        let net = data.assumingMemoryBound(to: if_data.self).pointee
                        rx += UInt64(net.ifi_ibytes)
                        tx += UInt64(net.ifi_obytes)
                    }
                }
                ptr = ptr?.pointee.ifa_next
            }
            freeifaddrs(ifaddr)
        }
        return (rx, tx)
    }

    func getNetworkRates() -> (rxRate: Double, txRate: Double) {
        let now = Date().timeIntervalSince1970
        let dt = max(0.1, now - prevTime)
        let (rx, tx) = getNetworkTotals()

        let rxDelta = rx >= prevNetRx ? rx - prevNetRx : 0
        let txDelta = tx >= prevNetTx ? tx - prevNetTx : 0

        prevNetRx = rx
        prevNetTx = tx
        prevTime = now

        return (Double(rxDelta) / dt, Double(txDelta) / dt)
    }

    private func getDiskTotals() -> (read: UInt64, write: UInt64) {
        var readBytes: UInt64 = 0
        var writeBytes: UInt64 = 0
        var iterator: io_iterator_t = 0
        if IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS {
            var entry = IOIteratorNext(iterator)
            while entry != 0 {
                var props: Unmanaged<CFMutableDictionary>?
                if IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                   let dict = props?.takeRetainedValue() as? [String: Any],
                   let stats = dict["Statistics"] as? [String: Any] {
                    readBytes += (stats["Bytes (Read)"] as? UInt64) ?? 0
                    writeBytes += (stats["Bytes (Write)"] as? UInt64) ?? 0
                }
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            IOObjectRelease(iterator)
        }
        return (readBytes, writeBytes)
    }

    func getDiskRates() -> (readRate: Double, writeRate: Double, freeGB: Double) {
        let (r, w) = getDiskTotals()
        let rDelta = r >= prevDiskRead ? r - prevDiskRead : 0
        let wDelta = w >= prevDiskWrite ? w - prevDiskWrite : 0
        prevDiskRead = r
        prevDiskWrite = w

        var freeGB: Double = 0
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/"),
           let free = attrs[.systemFreeSize] as? NSNumber {
            freeGB = free.doubleValue / (1024*1024*1024)
        }
        return (Double(rDelta), Double(wDelta), freeGB)
    }

    func fetchTopProcesses(mode: Int32) -> [ProcItem] {
        var cItems = [CProcItem](repeating: CProcItem(), count: 5)
        let count = get_top_procs(mode, &cItems)
        var list: [ProcItem] = []
        for i in 0..<Int(count) {
            let n = withUnsafePointer(to: cItems[i].name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 64) { String(cString: $0) }
            }
            let v = withUnsafePointer(to: cItems[i].val) {
                $0.withMemoryRebound(to: CChar.self, capacity: 32) { String(cString: $0) }
            }
            if !n.isEmpty {
                list.append(ProcItem(name: n, val: v))
            }
        }
        return list
    }
}

func formatRateShort(_ b: Double) -> String {
    if b < 1024 { return String(format: "%.0fB", b) }
    if b < 1024 * 1024 { return String(format: "%.0fK", b / 1024) }
    return String(format: "%.1fM", b / (1024 * 1024))
}

// --- Side Hover Panel (Displays Top 5 Active Processes aligned to Row) ---
class TopProcessHUD: NSPanel {
    static let shared = TopProcessHUD()

    private let titleLabel = NSTextField(labelWithString: "")
    private var rowLabels: [(name: NSTextField, val: NSTextField)] = []

    init() {
        let width: CGFloat = 265
        let height: CGFloat = 160
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        self.isOpaque = false
        self.backgroundColor = .clear
        self.level = .popUpMenu
        self.hasShadow = true

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        effect.material = .hudWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 10
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 1
        effect.layer?.borderColor = NSColor(white: 1.0, alpha: 0.15).cgColor

        // Header Title
        titleLabel.frame = NSRect(x: 14, y: height - 28, width: width - 28, height: 18)
        titleLabel.font = NSFont.systemFont(ofSize: 11, weight: .bold)
        titleLabel.textColor = .secondaryLabelColor
        effect.addSubview(titleLabel)

        // 5 Rows
        for i in 0..<5 {
            let y = height - 52 - CGFloat(i * 20)
            let nameF = NSTextField(labelWithString: "")
            nameF.frame = NSRect(x: 14, y: y, width: 165, height: 16)
            nameF.font = NSFont.systemFont(ofSize: 11, weight: .regular)
            nameF.textColor = .labelColor
            nameF.lineBreakMode = .byTruncatingTail

            let valF = NSTextField(labelWithString: "")
            valF.frame = NSRect(x: 180, y: y, width: width - 194, height: 16)
            valF.alignment = .right
            valF.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            valF.textColor = .secondaryLabelColor

            effect.addSubview(nameF)
            effect.addSubview(valF)
            rowLabels.append((name: nameF, val: valF))
        }

        self.contentView = effect
    }

    func show(title: String, items: [ProcItem], targetRowRect: NSRect) {
        titleLabel.stringValue = title

        for i in 0..<5 {
            if i < items.count {
                rowLabels[i].name.stringValue = "\(i + 1). \(items[i].name)"
                rowLabels[i].val.stringValue = items[i].val
                rowLabels[i].name.isHidden = false
                rowLabels[i].val.isHidden = false
            } else {
                rowLabels[i].name.isHidden = true
                rowLabels[i].val.isHidden = true
            }
        }

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let hudW = frame.width
        let hudH = frame.height

        var targetX = targetRowRect.maxX + 6
        if targetX + hudW > screen.maxX {
            targetX = targetRowRect.minX - hudW - 6
        }

        var targetY = targetRowRect.midY - (hudH / 2)
        if targetY < screen.minY { targetY = screen.minY + 4 }
        if targetY + hudH > screen.maxY { targetY = screen.maxY - hudH - 4 }

        setFrame(NSRect(x: targetX, y: targetY, width: hudW, height: hudH), display: true)
        orderFront(nil)
    }

    func hide() {
        orderOut(nil)
    }
}

// --- Waveform Row View (Width: 380, Guaranteed Zero Overlap, Position Aware) ---
class WaveformRowView: NSView {
    let mode: Int32
    var title: String = ""
    var value: String = ""
    var extra: String = ""
    var history: [Double] = Array(repeating: 0, count: 24)
    var strokeColor: NSColor = .systemCyan
    var maxVal: Double = 100
    var hardwareStats: HardwareStats?
    var isHovered: Bool = false

    init(title: String, strokeColor: NSColor, maxVal: Double = 100, mode: Int32, stats: HardwareStats) {
        self.mode = mode
        self.hardwareStats = stats
        super.init(frame: NSRect(x: 0, y: 0, width: 380, height: 28))
        self.title = title
        self.strokeColor = strokeColor
        self.maxVal = maxVal
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(value: String, extra: String, currentVal: Double) {
        self.value = value
        self.extra = extra
        self.history.removeFirst()
        self.history.append(currentVal)
        self.needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas { removeTrackingArea(t) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        needsDisplay = true

        guard let stats = hardwareStats else { return }

        // Compute row's accurate screen position
        var rowScreenRect: NSRect
        if let win = self.window {
            let winBounds = self.convert(self.bounds, to: nil)
            rowScreenRect = win.convertToScreen(winBounds)
        } else {
            let m = NSEvent.mouseLocation
            rowScreenRect = NSRect(x: m.x - 200, y: m.y - 14, width: bounds.width, height: bounds.height)
        }

        let topItems = stats.fetchTopProcesses(mode: mode)
        let hudTitle: String
        switch mode {
        case 0: hudTitle = "最高 CPU 耗用軟體"
        case 1: hudTitle = "最高記憶體 (RAM) 軟體"
        case 2: hudTitle = "正在使用 GPU 軟體"
        case 3: hudTitle = "最高磁碟讀寫 I/O 軟體"
        case 4: hudTitle = "網路連線活躍軟體"
        default: hudTitle = "軟體排行榜"
        }

        TopProcessHUD.shared.show(title: hudTitle, items: topItems, targetRowRect: rowScreenRect)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        needsDisplay = true
        TopProcessHUD.shared.hide()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if isHovered {
            NSColor(white: 1.0, alpha: 0.08).setFill()
            let r = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 4, yRadius: 4)
            r.fill()
        }

        let fontTitle = NSFont.systemFont(ofSize: 11, weight: .bold)
        let fontValue = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let fontExtra = NSFont.systemFont(ofSize: 10, weight: .regular)

        // 1. Title: x = 12 ~ 50
        (title as NSString).draw(at: NSPoint(x: 12, y: 7), withAttributes: [
            .font: fontTitle,
            .foregroundColor: NSColor.secondaryLabelColor
        ])

        // 2. Value: x = 54 ~ 160 (Strictly confined, zero overlap)
        (value as NSString).draw(at: NSPoint(x: 54, y: 7), withAttributes: [
            .font: fontValue,
            .foregroundColor: NSColor.labelColor
        ])

        // 3. Waveform: x = 168 ~ 290
        let chartRect = NSRect(x: 168, y: 5, width: 122, height: 18)
        drawWaveform(in: chartRect)

        // 4. Extra: x = 295 ~ 362
        let extraStr = extra as NSString
        let sz = extraStr.size(withAttributes: [.font: fontExtra])
        extraStr.draw(at: NSPoint(x: 362 - sz.width, y: 7), withAttributes: [
            .font: fontExtra,
            .foregroundColor: NSColor.tertiaryLabelColor
        ])

        // 5. Arrow indicator: x = 368
        ("›" as NSString).draw(at: NSPoint(x: 368, y: 6), withAttributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(white: 1.0, alpha: 0.25)
        ])
    }

    private func drawWaveform(in rect: NSRect) {
        guard history.count > 1 else { return }

        NSColor(white: 0.5, alpha: 0.12).setFill()
        let bgPath = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        bgPath.fill()

        let path = NSBezierPath()
        let step = rect.width / CGFloat(history.count - 1)
        for (i, v) in history.enumerated() {
            let norm = CGFloat(max(0, min(1, v / maxVal)))
            let x = rect.minX + CGFloat(i) * step
            let y = rect.minY + 2 + norm * (rect.height - 4)
            if i == 0 { path.move(to: NSPoint(x: x, y: y)) }
            else { path.line(to: NSPoint(x: x, y: y)) }
        }
        strokeColor.setStroke()
        path.lineWidth = 1.4
        path.stroke()
    }
}

// --- Menu Bar App Controller ---
class MacBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var statusItem: NSStatusItem!
    var stats = HardwareStats()
    var timer: Timer?

    // Custom Views with Real-time Waveforms (Accurate Modes 0~4)
    lazy var cpuRow  = WaveformRowView(title: "CPU", strokeColor: .systemCyan, maxVal: 100, mode: 0, stats: stats)
    lazy var gpuRow  = WaveformRowView(title: "GPU", strokeColor: .systemPurple, maxVal: 100, mode: 2, stats: stats)
    lazy var ramRow  = WaveformRowView(title: "RAM", strokeColor: .systemYellow, maxVal: 100, mode: 1, stats: stats)
    lazy var diskRow = WaveformRowView(title: "DISK", strokeColor: .systemOrange, maxVal: 1024 * 1024 * 20, mode: 3, stats: stats)
    lazy var netRow  = WaveformRowView(title: "NET", strokeColor: .systemGreen, maxVal: 1024 * 1024 * 5, mode: 4, stats: stats)

    var fanItem: NSMenuItem!
    var fanAutoItem: NSMenuItem!
    var fanLowItem: NSMenuItem!
    var fanMedItem: NSMenuItem!
    var fanMaxItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.title = " CPU -- "

        setupMenu()

        // Real-time updates during Menu tracking & default runloop
        let t = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(t, forMode: .common)
        RunLoop.main.add(t, forMode: .eventTracking)
        self.timer = t

        tick()
    }

    func setupMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self

        func addCustomRow(_ view: NSView) {
            let item = NSMenuItem()
            item.view = view
            menu.addItem(item)
        }

        // 1. CPU
        addCustomRow(cpuRow)

        // 2. GPU
        addCustomRow(gpuRow)

        // 3. RAM
        addCustomRow(ramRow)

        // 4. DISK
        addCustomRow(diskRow)

        // 5. FAN (with manual speed control submenu!)
        menu.addItem(NSMenuItem.separator())
        setupFanMenu(in: menu)

        // 6. NET (Moved strictly to bottom)
        menu.addItem(NSMenuItem.separator())
        addCustomRow(netRow)

        // 7. Quit
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "  退出 MacBar", action: #selector(quitApp), keyEquivalent: "q"))

        statusItem.menu = menu
    }

    func setupFanMenu(in parentMenu: NSMenu) {
        fanItem = NSMenuItem(title: "  FAN    -- RPM", action: nil, keyEquivalent: "")

        let fanSub = NSMenu(title: "風扇手動控制")
        let header = NSMenuItem(title: "── 風扇轉速調節 ──", action: nil, keyEquivalent: "")
        header.isEnabled = false
        fanSub.addItem(header)

        fanAutoItem = NSMenuItem(title: "  ✓ 系統智慧溫控 (Auto 預設)", action: #selector(setFanAuto), keyEquivalent: "")
        fanAutoItem.target = self
        fanSub.addItem(fanAutoItem)

        fanLowItem = NSMenuItem(title: "  自訂：靜音低速 (~2000 RPM)", action: #selector(setFanLow), keyEquivalent: "")
        fanLowItem.target = self
        fanSub.addItem(fanLowItem)

        fanMedItem = NSMenuItem(title: "  自訂：均衡散熱 (~3200 RPM)", action: #selector(setFanMed), keyEquivalent: "")
        fanMedItem.target = self
        fanSub.addItem(fanMedItem)

        fanMaxItem = NSMenuItem(title: "  自訂：全速運轉 (4500 RPM)", action: #selector(setFanMax), keyEquivalent: "")
        fanMaxItem.target = self
        fanSub.addItem(fanMaxItem)

        fanItem.submenu = fanSub
        parentMenu.addItem(fanItem)
    }

    func runFanControl(args: [String]) {
        let exeURL = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        let fanctlPath = exeURL.deletingLastPathComponent().appendingPathComponent("fanctl").path

        DispatchQueue.global(qos: .userInitiated).async {
            // First attempt: direct execution (zero password if already setuid)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: fanctlPath)
            proc.arguments = args
            try? proc.run()
            proc.waitUntilExit()

            // If permission denied (code 2), grant permanent setuid root once!
            if proc.terminationStatus == 2 {
                let cmdStr = "chown root:wheel '\(fanctlPath)' && chmod 4755 '\(fanctlPath)' && '\(fanctlPath)' " + args.joined(separator: " ")
                let script = "do shell script \"\(cmdStr)\" with administrator privileges"
                let appleScript = NSAppleScript(source: script)
                var error: NSDictionary?
                appleScript?.executeAndReturnError(&error)
            }
        }
    }

    @objc func setFanAuto() {
        runFanControl(args: ["auto"])
        updateFanChecks(selected: 0)
    }

    @objc func setFanLow() {
        runFanControl(args: ["set", "2000"])
        updateFanChecks(selected: 1)
    }

    @objc func setFanMed() {
        runFanControl(args: ["set", "3200"])
        updateFanChecks(selected: 2)
    }

    @objc func setFanMax() {
        runFanControl(args: ["set", "4500"])
        updateFanChecks(selected: 3)
    }

    func updateFanChecks(selected: Int) {
        fanAutoItem.title = (selected == 0 ? "  ✓ " : "  ") + "系統智慧溫控 (Auto 預設)"
        fanLowItem.title  = (selected == 1 ? "  ✓ " : "  ") + "自訂：靜音低速 (~2000 RPM)"
        fanMedItem.title  = (selected == 2 ? "  ✓ " : "  ") + "自訂：均衡散熱 (~3200 RPM)"
        fanMaxItem.title  = (selected == 3 ? "  ✓ " : "  ") + "自訂：全速運轉 (4500 RPM)"
    }

    func menuDidClose(_ menu: NSMenu) {
        TopProcessHUD.shared.hide()
    }

    func tick() {
        let cpuPct = stats.getCpu()
        let ram = stats.getRAM()
        let gpu = stats.getGPU()
        let net = stats.getNetworkRates()
        let disk = stats.getDiskRates()
        let fanRpm = Double(read_smc_fan_rpm())
        let cpuTemp = Double(read_smc_cpu_temp())

        // 1. ToolBar Title: Real-time CPU, GPU, RAM, Network
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let barText = String(format: " C:%.0f%% G:%.0f%% R:%.0f%% ↓%@ ", cpuPct, gpu.util, ram.pct, formatRateShort(net.rxRate))
        statusItem.button?.attributedTitle = NSAttributedString(string: barText, attributes: [.font: font])

        // 2. Rows Update (Waveforms + Values)
        let tempStr = cpuTemp > 0 ? String(format: "%.1f°C", cpuTemp) : ""
        cpuRow.update(value: String(format: "%.1f%%", cpuPct), extra: tempStr, currentVal: cpuPct)

        let vramStr = String(format: "%.0f MB", gpu.memMB)
        gpuRow.update(value: String(format: "%.1f%%", gpu.util), extra: vramStr, currentVal: gpu.util)

        let ramStr = String(format: "%.1f/%.0fG", ram.usedGB, ram.totalGB)
        ramRow.update(value: String(format: "%.1f%%", ram.pct), extra: ramStr, currentVal: ram.pct)

        let diskStr = String(format: "剩%.0fG", disk.freeGB)
        let diskVal = String(format: "R:%@ W:%@", formatRateShort(disk.readRate), formatRateShort(disk.writeRate))
        diskRow.update(value: diskVal, extra: diskStr, currentVal: max(disk.readRate, disk.writeRate))

        if fanRpm > 0 {
            fanItem.title = String(format: "  FAN    %.0f RPM  (點擊調節轉速)  ›", fanRpm)
        } else {
            fanItem.title = "  FAN    靜音被動散熱"
        }

        let netVal = String(format: "↓%@  ↑%@", formatRateShort(net.rxRate), formatRateShort(net.txRate))
        netRow.update(value: netVal, extra: "", currentVal: net.rxRate)
    }

    @objc func quitApp() {
        timer?.invalidate()
        TopProcessHUD.shared.hide()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = MacBarApp()
app.delegate = delegate
app.run()
