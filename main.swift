import Cocoa
import IOBluetooth
import CoreBluetooth
import ServiceManagement
import os.log

// MARK: - 子进程模式：读完经典蓝牙电量直接退出
// 主进程每轮都起一个新子进程来读，避开 IOBluetooth 会话把旧值缓存住的问题
if CommandLine.arguments.contains("--dump") {
    var out: [[String: Any]] = []
    if let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] {
        for d in devices where d.isConnected() {
            let name = d.name ?? ""
            let single = (d.value(forKey: "batteryPercentSingle") as? Int) ?? 0
            let left = (d.value(forKey: "batteryPercentLeft") as? Int) ?? 0
            let right = (d.value(forKey: "batteryPercentRight") as? Int) ?? 0
            let level = single > 0 ? single : max(left, right)
            if !name.isEmpty, level > 0, level <= 100 {
                out.append(["name": name, "level": level])
            }
        }
    }
    if let data = try? JSONSerialization.data(withJSONObject: out),
       let text = String(data: data, encoding: .utf8) {
        print(text)
    } else {
        print("[]")
    }
    exit(0)
}

struct Device {
    var name: String
    var level: Int
    var source: String
}

final class AppDelegate: NSObject, NSApplicationDelegate, CBCentralManagerDelegate, CBPeripheralDelegate {
    var statusItem: NSStatusItem!
    var central: CBCentralManager!
    var timer: Timer?

    var btLevels: [String: Int] = [:]
    var bleLevels: [String: Int] = [:]
    var characteristics: [CBPeripheral: CBCharacteristic] = [:]
    var blePeripherals: [CBPeripheral] = []   // 必须强引用，否则连接请求会被系统取消
    let log = OSLog(subsystem: "local.lisan.dianliang", category: "run")

    func applicationDidFinishLaunching(_ note: Notification) {
        os_log("didFinishLaunching", log: log, type: .default)
        // 延迟到 runloop 起来后再建菜单栏项，避免早期布局为 0
        DispatchQueue.main.async {
            self.setupStatusItem()
            self.central = CBCentralManager(delegate: self, queue: .main)
            self.refreshAll()
            // BLE 轻量轮询：5 秒，鼠标开合能很快反映出来
            let tb = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                self.refreshBLE()
                self.updateUI()
            }
            RunLoop.main.add(tb, forMode: .common)
            // 经典蓝牙走子进程，开销大，保持 20 秒
            let tc = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
                self.refreshClassic()
            }
            RunLoop.main.add(tc, forMode: .common)
            self.timer = tb
            self.updateUI()
        }
    }

    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "…"
        statusItem.isVisible = true
        if let win = statusItem.button?.window {
            os_log("statusItem created frame=%@", log: log, type: .default, NSStringFromRect(win.frame))
        } else {
            os_log("statusItem created but window nil", log: log, type: .default)
        }
    }

    // MARK: 经典蓝牙（耳机）—— 每轮起一个子进程读，保证拿到的是最新值
    let btQueue = DispatchQueue(label: "local.lisan.batterybar.classic", qos: .utility)

    /// 带超时的管道读取：子进程卡在蓝牙栈上时，不能让后台队列永久阻塞
    func readWithTimeout(_ fd: Int32, timeoutMs: Int32) -> Data {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        while Date() < deadline {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let r = poll(&pfd, 1, 100)
            if r > 0 {
                let n = read(fd, &buf, buf.count)
                if n <= 0 { break }
                out.append(buf, count: n)
            } else if r < 0 {
                break
            }
        }
        return out
    }

    func refreshClassic() {
        guard let exePath = Bundle.main.executablePath else { return }
        btQueue.async {
            // posix_spawn 直连系统调用，比 Foundation 的 Process 少一层封装
            var fds: [Int32] = [-1, -1]
            guard pipe(&fds) == 0 else { return }

            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            posix_spawn_file_actions_adddup2(&actions, fds[1], STDOUT_FILENO)
            posix_spawn_file_actions_addclose(&actions, fds[0])
            posix_spawn_file_actions_addclose(&actions, fds[1])

            var pid: pid_t = 0
            let a0 = strdup(exePath)
            let a1 = strdup("--dump")
            var argv: [UnsafeMutablePointer<CChar>?] = [a0, a1, nil]
            let spawnResult = posix_spawn(&pid, exePath, &actions, nil, &argv, environ)
            posix_spawn_file_actions_destroy(&actions)
            free(a0); free(a1)
            close(fds[1])
            guard spawnResult == 0 else {
                close(fds[0])
                return
            }

            let data = self.readWithTimeout(fds[0], timeoutMs: 3000)
            close(fds[0])
            var status: Int32 = 0
            // 子进程还没退就强制收掉，避免僵尸进程
            if waitpid(pid, &status, WNOHANG) == 0 {
                kill(pid, SIGKILL)
                waitpid(pid, &status, 0)
            }
            var found: [String: Int] = [:]
            if let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                for item in arr {
                    if let n = item["name"] as? String, let l = item["level"] as? Int {
                        found[n] = l
                    }
                }
            }
            DispatchQueue.main.async {
                self.btLevels = found
                self.updateUI()
                self.rebuildMenu()
            }
        }
    }

    // MARK: BLE（鼠标）
    func refreshBLE() {
        guard central != nil, central.state == .poweredOn else { return }
        let connected = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: "180F")])
        blePeripherals = connected
        // 对账：这一轮没返回的设备就是断开了，把旧读数清掉
        let aliveNames = Set(connected.compactMap { $0.name })
        let stale = bleLevels.keys.filter { !aliveNames.contains($0) }
        for key in stale {
            bleLevels.removeValue(forKey: key)
        }
        for p in connected {
            p.delegate = self
            if let ch = characteristics[p], p.state == .connected {
                p.readValue(for: ch)
            } else {
                // 无论当前状态，先走一次 connect：已连接时会立即回调 didConnect，
                // 这样服务发现流程一定能被触发（直接 discoverServices 有时没有回调）
                central.connect(p)
            }
        }
    }

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        os_log("central state=%d", log: log, type: .default, c.state.rawValue)
        if c.state == .poweredOn { refreshBLE() }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        os_log("didConnect %{public}@", log: log, type: .default, peripheral.name ?? "?")
        peripheral.discoverServices([CBUUID(string: "180F")])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        os_log("didFailToConnect %{public}@", log: log, type: .default, peripheral.name ?? "?")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let name = peripheral.name ?? ""
        os_log("ble 断开 %{public}@", log: log, type: .default, name)
        characteristics.removeValue(forKey: peripheral)
        blePeripherals.removeAll { $0 === peripheral }
        if !name.isEmpty { bleLevels.removeValue(forKey: name) }
        updateUI()
        rebuildMenu()
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        os_log("services %{public}@ count=%d", log: log, type: .default, p.name ?? "?", (p.services ?? []).count)
        for s in p.services ?? [] where s.uuid.uuidString == "180F" {
            p.discoverCharacteristics([CBUUID(string: "2A19")], for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        os_log("chars for %{public}@ count=%d", log: log, type: .default, p.name ?? "?", (service.characteristics ?? []).count)
        for ch in service.characteristics ?? [] where ch.uuid.uuidString == "2A19" {
            characteristics[p] = ch
            p.readValue(for: ch)
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        guard let data = ch.value, let first = data.first else { return }
        let name = p.name ?? "未知设备"
        let level = Int(first)
        // 0xFF 表示未知，超过 100 的都是坏数据，一律不收
        if level <= 100 {
            bleLevels[name] = level
            updateUI()
            rebuildMenu()
        }
    }

    // MARK: 合成
    func refreshAll() {
        refreshClassic()
        refreshBLE()
        updateUI()
        rebuildMenu()
    }

    func allDevices() -> [Device] {
        var out: [Device] = []
        var seen = Set<String>()
        for (name, lvl) in btLevels.sorted(by: { $0.key < $1.key }) {
            out.append(Device(name: name, level: lvl, source: "经典蓝牙"))
            seen.insert(name)
        }
        for (name, lvl) in bleLevels.sorted(by: { $0.key < $1.key }) where !seen.contains(name) {
            out.append(Device(name: name, level: lvl, source: "BLE"))
        }
        return out
    }

    func updateUI() {
        guard statusItem != nil else { return }
        let devices = allDevices()
        if devices.isEmpty {
            statusItem.button?.title = "无设备"
        } else {
            statusItem.button?.title = devices.map { d -> String in
                let icon = d.source == "BLE" ? "🖱" : "🎧"
                return "\(icon)\(d.level)%"
            }.joined(separator: " ")
        }
    }

    var lastMenuSig = ""

    func rebuildMenu() {
        let devices = allDevices()
        // 设备、电量或登录项状态变了才重建菜单，省掉每轮的 AppKit 开销
        var sig = devices.map { "\($0.name):\($0.level)" }.joined(separator: ",")
        sig += "|login:\(launchAtLoginEnabled)"
        if sig == lastMenuSig { return }
        lastMenuSig = sig
        let menu = NSMenu()
        if devices.isEmpty {
            menu.addItem(NSMenuItem(title: "没有读到带电量上报的设备", action: nil, keyEquivalent: ""))
        } else {
            for d in devices {
                let item = NSMenuItem(title: "\(d.name)　\(d.level)%（\(d.source)）", action: nil, keyEquivalent: "")
                item.isEnabled = false
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let r = NSMenuItem(title: "立即刷新", action: #selector(manualRefresh), keyEquivalent: "r")
        r.target = self
        menu.addItem(r)

        let loginItem = NSMenuItem(title: "开机启动", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        loginItem.target = self
        loginItem.state = launchAtLoginEnabled ? .on : .off
        menu.addItem(loginItem)

        menu.addItem(.separator())
        let q = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        q.target = self
        menu.addItem(q)
        statusItem.menu = menu
    }

    @objc func manualRefresh() { refreshAll() }
    @objc func quit() { NSApplication.shared.terminate(nil) }

    var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @objc func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let wantOn = sender.state != .on
        do {
            if wantOn {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            os_log("登录项操作失败 %{public}@", log: log, type: .error, error.localizedDescription)
        }
        sender.state = launchAtLoginEnabled ? .on : .off
        lastMenuSig = ""
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
