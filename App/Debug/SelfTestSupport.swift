#if DEBUG
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import ImageIO
import MVLayout
import UniformTypeIdentifiers
import WebKit

/// 全部 App 自检共用的辅助：等待、键鼠事件合成、AX 与 NSView 遍历、子进程拉起与网页面板桥接。
@MainActor
enum SelfTestSupport {
    private static var eventCounter = 1000

    static func nextEventNumber() -> Int {
        eventCounter += 1
        return eventCounter
    }

    /// CoreGraphics 没有公开的 `CGEventSetWindowLocation`：带窗口号的事件从这里取窗口内位置。只在 Debug 构建中使用。
    private static let setWindowLocationFn: (@convention(c) (CGEvent, CGPoint) -> Void)? = {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation").map {
            unsafeBitCast($0, to: (@convention(c) (CGEvent, CGPoint) -> Void).self)
        }
    }()

    static func setWindowLocation(_ event: CGEvent, _ point: CGPoint) {
        setWindowLocationFn?(event, point)
    }

    // MARK: - 等待与延迟

    static func settle(_ ms: Int = 200) async {
        try? await Task.sleep(for: .milliseconds(ms))
    }

    static func waitUntil(
        timeout: Duration,
        interval: Duration = .milliseconds(30),
        condition: () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: interval)
        }
        return condition()
    }

    static func waitUntil(
        timeout: Duration,
        interval: Duration = .milliseconds(30),
        condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: interval)
        }
        return await condition()
    }

    static func waitUntil(
        timeoutMs: Int,
        intervalMs: Int = 30,
        condition: () -> Bool
    ) async -> Bool {
        await waitUntil(timeout: .milliseconds(timeoutMs), interval: .milliseconds(intervalMs), condition: condition)
    }

    @discardableResult
    static func until(
        _ description: String,
        timeout: Duration = .seconds(6),
        interval: Duration = .milliseconds(25),
        log: SelfTestLog,
        condition: () -> Bool
    ) async -> Bool {
        let ok = await waitUntil(timeout: timeout, interval: interval, condition: condition)
        if !ok { log.check(false, "等待超时：\(description)") }
        return ok
    }

    @discardableResult
    static func until(
        _ description: String,
        timeout: Duration = .seconds(6),
        interval: Duration = .milliseconds(25),
        condition: () async -> Bool
    ) async -> Bool {
        let ok = await waitUntil(timeout: timeout, interval: interval, condition: condition)
        if !ok { print("INFO 等待超时：\(description)") }
        return ok
    }

    // MARK: - 键盘事件合成

    static func makeKeyEvent(_ keyCode: Int, flags: NSEvent.ModifierFlags = [], keyDown: Bool) -> NSEvent? {
        var cgFlags = CGEventFlags()
        if flags.contains(.command) { cgFlags.insert(.maskCommand) }
        if flags.contains(.option) { cgFlags.insert(.maskAlternate) }
        if flags.contains(.control) { cgFlags.insert(.maskControl) }
        if flags.contains(.shift) { cgFlags.insert(.maskShift) }
        guard let cgEvent = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(keyCode), keyDown: keyDown) else { return nil }
        cgEvent.flags = cgFlags.union(cgEvent.flags.intersection([.maskSecondaryFn, .maskNumericPad]))
        return NSEvent(cgEvent: cgEvent)
    }

    /// 合成按下与抬起经 `NSApp.sendEvent` 分派；App 未激活时按 NSApplication 顺序分派给 `targetWindow`。
    static func sendKey(
        _ keyCode: Int,
        flags: NSEvent.ModifierFlags = [],
        in targetWindow: NSWindow?,
        sleepMs: Int = 50
    ) async {
        guard let window = NSApp.keyWindow ?? targetWindow else { return }
        for down in [true, false] {
            guard let event = makeKeyEvent(keyCode, flags: flags, keyDown: down) else { continue }
            if NSApp.keyWindow != nil {
                NSApp.sendEvent(event)
            } else if event.type == .keyUp {
                window.sendEvent(event)
            } else if !window.performKeyEquivalent(with: event), NSApp.mainMenu?.performKeyEquivalent(with: event) != true {
                window.sendEvent(event)
            }
        }
        if sleepMs > 0 { try? await Task.sleep(for: .milliseconds(sleepMs)) }
    }

    static func sendKeyDown(_ keyCode: Int, flags: NSEvent.ModifierFlags = [], in window: NSWindow) {
        guard let event = makeKeyEvent(keyCode, flags: flags, keyDown: true) else { return }
        if NSApp.keyWindow === window {
            NSApp.sendEvent(event)
        } else if !window.performKeyEquivalent(with: event) {
            window.sendEvent(event)
        }
    }

    static func sendEscapeKey(in window: NSWindow) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{1B}",
            charactersIgnoringModifiers: "\u{1B}",
            isARepeat: false,
            keyCode: 53
        ) else { return }
        if NSApp.isActive {
            NSApp.sendEvent(event)
        } else {
            window.sendEvent(event)
        }
    }

    static func sendKeyChars(_ keyCode: Int, chars: String, to window: NSWindow) {
        let ts = ProcessInfo.processInfo.systemUptime
        for (type, dt) in [(NSEvent.EventType.keyDown, 0.0), (.keyUp, 0.02)] {
            if let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ts + dt,
                windowNumber: window.windowNumber, context: nil, characters: chars,
                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(keyCode)
            ) {
                NSApp.sendEvent(event)
            }
        }
    }

    /// 逐字发送带文字的真实键盘事件，与手动键入同一路径（窗口 → 第一响应者 → 文字输入）。
    static func typeText(_ text: String, in window: NSWindow) async {
        for character in text {
            let units = Array(String(character).utf16)
            for down in [true, false] {
                guard let cgEvent = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down) else { continue }
                cgEvent.flags = []
                cgEvent.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
                guard let event = NSEvent(cgEvent: cgEvent) else { continue }
                if NSApp.keyWindow != nil { NSApp.sendEvent(event) } else { window.sendEvent(event) }
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        try? await Task.sleep(for: .milliseconds(80))
    }

    // MARK: - 鼠标事件与指针辅助

    static func mouseEvent(
        _ type: NSEvent.EventType,
        at point: NSPoint,
        in window: NSWindow,
        modifiers: NSEvent.ModifierFlags = [],
        eventNumber: Int? = nil,
        clickCount: Int = 1,
        timestamp: TimeInterval? = nil
    ) -> NSEvent {
        let isUp = type == .leftMouseUp || type == .rightMouseUp
        let isMove = type == .mouseMoved
        return NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: modifiers,
            timestamp: timestamp ?? ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: eventNumber ?? nextEventNumber(),
            clickCount: isMove ? 0 : clickCount,
            pressure: (isUp || isMove) ? 0 : 1
        )!
    }

    static func sendMouseClick(
        at point: NSPoint,
        in window: NSWindow,
        modifiers: NSEvent.ModifierFlags = [],
        clickCount: Int = 1
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let number = nextEventNumber()
        let down = mouseEvent(.leftMouseDown, at: point, in: window, modifiers: modifiers, eventNumber: number, clickCount: clickCount, timestamp: now)
        let up = mouseEvent(.leftMouseUp, at: point, in: window, modifiers: modifiers, eventNumber: number, clickCount: clickCount, timestamp: now + 0.02)
        NSApp.sendEvent(down)
        NSApp.sendEvent(up)
    }

    static func sendMouseDrag(
        from start: NSPoint,
        to end: NSPoint,
        in window: NSWindow,
        steps: Int = 4,
        button: NSEvent.EventType = .leftMouseDown
    ) {
        let dragType: NSEvent.EventType = button == .rightMouseDown ? .rightMouseDragged : .leftMouseDragged
        let upType: NSEvent.EventType = button == .rightMouseDown ? .rightMouseUp : .leftMouseUp
        let now = ProcessInfo.processInfo.systemUptime
        let number = nextEventNumber()
        NSApp.sendEvent(mouseEvent(button, at: start, in: window, eventNumber: number, timestamp: now))
        let count = max(1, steps)
        for step in 1...count {
            let t = CGFloat(step) / CGFloat(count)
            let pt = NSPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            NSApp.sendEvent(mouseEvent(dragType, at: pt, in: window, eventNumber: number, timestamp: now + 0.01 * Double(step)))
        }
        NSApp.sendEvent(mouseEvent(upType, at: end, in: window, eventNumber: number, timestamp: now + 0.01 * Double(count + 1)))
    }

    static func warpPointer(toScreen point: NSPoint) {
        let displayHeight = NSScreen.screens.first?.frame.height ?? 0
        CGWarpMouseCursorPosition(CGPoint(x: point.x, y: displayHeight - point.y))
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    static func warpAndMove(window: NSWindow, locationInWindow point: NSPoint) {
        let screenPoint = window.convertPoint(toScreen: point)
        let height = NSScreen.screens.first?.frame.height ?? window.screen?.frame.height ?? 900
        CGWarpMouseCursorPosition(CGPoint(x: screenPoint.x, y: height - screenPoint.y))
        NSApp.sendEvent(mouseEvent(.mouseMoved, at: point, in: window))
    }

    static func windowCenter(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// 真实事件路径点击按钮：前台焦点窗口经应用事件队列由 `NSApp.sendEvent` 分发；非 key 窗口（后台模式或非激活面板）直接进入按钮跟踪循环，不再全局覆盖 `NSButton.acceptsFirstMouse`。
    static func clickButton(_ button: NSButton, in window: NSWindow, log: SelfTestLog? = nil) async {
        TestPresentation.activateIfAllowed()
        if !window.isKeyWindow, window.canBecomeKey { window.makeKeyAndOrderFront(nil) }
        if TestPresentation.activationAllowed, window.canBecomeKey, !window.isKeyWindow {
            _ = await waitUntil(timeout: .seconds(3), interval: .milliseconds(25)) { window.isKeyWindow }
        }
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let point = windowCenter(of: button)
        let number = nextEventNumber()
        let timestamp = ProcessInfo.processInfo.systemUptime
        let down = mouseEvent(.leftMouseDown, at: point, in: window, eventNumber: number, timestamp: timestamp)
        let up = mouseEvent(.leftMouseUp, at: point, in: window, eventNumber: number, timestamp: timestamp + 0.005)
        if NSApp.isActive, window.isKeyWindow {
            var dispatched = false
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
                MainActor.assumeIsolated {
                    if event.window === window, event.eventNumber == number { dispatched = true }
                }
                return event
            }
            defer { if let monitor { NSEvent.removeMonitor(monitor) } }
            NSApp.postEvent(down, atStart: false)
            NSApp.postEvent(up, atStart: false)
            if let log {
                await until("按钮点击事件分发", log: log) { dispatched }
            } else {
                _ = await waitUntil(timeout: .seconds(3), interval: .milliseconds(25)) { dispatched }
            }
        } else {
            NSApp.postEvent(up, atStart: false)
            button.mouseDown(with: down)
            await settle(40)
        }
    }

    // MARK: - NSView 树与菜单辅助

    static func descendants<T: NSView>(of type: T.Type, in root: NSView) -> [T] {
        var result: [T] = []
        if let match = root as? T { result.append(match) }
        for subview in root.subviews { result.append(contentsOf: descendants(of: type, in: subview)) }
        return result
    }

    static func firstDescendant<T: NSView>(of type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let found = firstDescendant(of: type, in: subview) { return found }
        }
        return nil
    }

    static func findView(accessibilityID: String, in root: NSView) -> NSView? {
        if root.accessibilityIdentifier() == accessibilityID { return root }
        for child in root.subviews {
            if let found = findView(accessibilityID: accessibilityID, in: child) { return found }
        }
        return nil
    }

    static func findView(identifier: String, in root: NSView) -> NSView? {
        if root.identifier?.rawValue == identifier { return root }
        for child in root.subviews {
            if let found = findView(identifier: identifier, in: child) { return found }
        }
        return nil
    }

    static func findView<T: NSView>(in root: NSView?, matchingFrameInWindow rect: NSRect) -> T? {
        guard let root else { return nil }
        let center = NSPoint(x: rect.midX, y: rect.midY)
        if let view = root as? T,
           view.convert(view.bounds, to: nil).insetBy(dx: -4, dy: -4).contains(center) {
            return view
        }
        for sub in root.subviews {
            if let found: T = findView(in: sub, matchingFrameInWindow: rect) { return found }
        }
        return nil
    }

    static func collectTexts(in view: NSView, includeButtons: Bool = false, visibleOnly: Bool = false) -> [String] {
        if visibleOnly, view.isHidden { return [] }
        var own: [String] = []
        if let field = view as? NSTextField, !field.stringValue.isEmpty { own.append(field.stringValue) }
        if includeButtons, let button = view as? NSButton, !(view is NSPopUpButton) {
            let title = button.attributedTitle.string.isEmpty ? button.title : button.attributedTitle.string
            if !title.isEmpty { own.append(title) }
        }
        return own + view.subviews.flatMap { collectTexts(in: $0, includeButtons: includeButtons, visibleOnly: visibleOnly) }
    }

    static func triggerMenuItem(_ item: NSMenuItem, openMenu: Bool = false) {
        if openMenu, let menu = item.menu {
            menu.delegate?.menuWillOpen?(menu)
            menu.update()
            let index = menu.index(of: item)
            if index >= 0 {
                menu.performActionForItem(at: index)
                menu.delegate?.menuDidClose?(menu)
                return
            }
            menu.delegate?.menuDidClose?(menu)
        }
        if let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
    }

    static func performMenuPath(_ menu: NSMenu?, _ path: [String], log: SelfTestLog) {
        var current = menu
        for (depth, title) in path.enumerated() {
            let last = depth == path.count - 1
            guard let menu = current,
                  let index = menu.items.firstIndex(where: { $0.title == title && (last || $0.submenu != nil) }) else {
                log.check(false, "菜单里没有“\(title)”：\(current?.items.map(\.title) ?? [])")
                return
            }
            if last {
                menu.update()
                menu.performActionForItem(at: index)
            } else {
                current = menu.items[index].submenu
            }
        }
    }

    // MARK: - AX 与设置页辅助

    static func activeSettingsController() -> SettingsWindowController? {
        NSApp.windows.compactMap { $0.windowController as? SettingsWindowController }.first
    }

    static func axPerform(_ selector: Selector, on object: AnyObject) -> Any? {
        guard let obj = object as? NSObject, obj.responds(to: selector) else { return nil }
        return obj.perform(selector)?.takeUnretainedValue()
    }

    static func findAXElements(in root: AnyObject, identifier: String) -> [AnyObject] {
        var matches: [AnyObject] = []
        var visited = Set<ObjectIdentifier>()
        func walk(_ node: AnyObject) {
            guard visited.insert(ObjectIdentifier(node)).inserted else { return }
            let matched: Bool = {
                if let id = axPerform(#selector(NSAccessibilityProtocol.accessibilityIdentifier), on: node) as? String, id == identifier { return true }
                if let id = (node as? NSAccessibilityElementProtocol)?.accessibilityIdentifier?(), id == identifier { return true }
                if let view = node as? NSView, view.accessibilityIdentifier() == identifier { return true }
                return false
            }()
            if matched { matches.append(node) }
            if let win = node as? NSWindow, let content = win.contentView {
                walk(content)
            }
            if let axChildren = axPerform(#selector(NSAccessibilityProtocol.accessibilityChildren), on: node) as? [AnyObject] {
                for child in axChildren { walk(child) }
            }
            if let view = node as? NSView {
                if let axChildren = view.accessibilityChildren() as? [AnyObject] {
                    for child in axChildren { walk(child) }
                }
                for sub in view.subviews { walk(sub) }
            }
        }
        walk(root)
        return matches
    }

    static func findAXElement(in root: AnyObject, identifier: String) -> AnyObject? {
        findAXElements(in: root, identifier: identifier).first
    }

    static func axFrameInWindow(_ element: AnyObject, window: NSWindow) -> NSRect? {
        if let view = element as? NSView {
            return view.convert(view.bounds, to: nil)
        }
        if let proto = element as? NSAccessibilityProtocol {
            let screenFrame = proto.accessibilityFrame()
            if !screenFrame.isEmpty {
                return window.convertFromScreen(screenFrame)
            }
        }
        if let axEl = element as? NSAccessibilityElementProtocol {
            let screenFrame = axEl.accessibilityFrame()
            if !screenFrame.isEmpty {
                return window.convertFromScreen(screenFrame)
            }
        }
        return nil
    }

    static func axText(identifier: String, in window: NSWindow) -> String {
        let elements = findAXElements(in: window, identifier: identifier)
        guard !elements.isEmpty else { return "" }
        var pieces: [String] = []
        var visited = Set<ObjectIdentifier>()
        for element in elements {
            collectAXText(from: element, visited: &visited, into: &pieces)
        }
        return pieces.joined(separator: " ")
    }

    static func collectAXText(from element: AnyObject, visited: inout Set<ObjectIdentifier>, into out: inout [String]) {
        guard visited.insert(ObjectIdentifier(element)).inserted else { return }
        if let value = axPerform(#selector(NSAccessibilityProtocol.accessibilityValue), on: element) as? String, !value.isEmpty {
            out.append(value)
        }
        if let title = axPerform(#selector(NSAccessibilityProtocol.accessibilityTitle), on: element) as? String, !title.isEmpty {
            out.append(title)
        }
        if let label = axPerform(#selector(NSAccessibilityProtocol.accessibilityLabel), on: element) as? String, !label.isEmpty {
            out.append(label)
        }
        if let children = axPerform(#selector(NSAccessibilityProtocol.accessibilityChildren), on: element) as? [AnyObject] {
            for child in children { collectAXText(from: child, visited: &visited, into: &out) }
        }
        if let view = element as? NSView {
            if let field = view as? NSTextField, !field.stringValue.isEmpty { out.append(field.stringValue) }
            if let textView = view as? NSTextView, !textView.string.isEmpty { out.append(textView.string) }
            for sub in view.subviews { collectAXText(from: sub, visited: &visited, into: &out) }
        }
    }

    static func outerScrollView(in window: NSWindow) -> NSScrollView? {
        guard let root = window.contentView else { return nil }
        return descendants(of: NSScrollView.self, in: root).max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }

    static func scrollOuterToTop(in window: NSWindow) {
        guard let sv = outerScrollView(in: window), let doc = sv.documentView else { return }
        let topY = doc.isFlipped ? 0 : max(0, doc.bounds.height - sv.contentView.bounds.height)
        sv.contentView.scroll(to: NSPoint(x: 0, y: topY))
        sv.reflectScrolledClipView(sv.contentView)
    }

    static func isAXVisibleInScrollView(identifier: String, in window: NSWindow) -> Bool {
        guard let sv = outerScrollView(in: window),
              let el = findAXElement(in: window, identifier: identifier),
              let rectInWindow = axFrameInWindow(el, window: window) else { return false }
        let svRect = sv.convert(sv.bounds, to: nil)
        return svRect.intersects(rectInWindow)
    }

    static func scrollAXIntoView(identifier: String, in window: NSWindow) async {
        guard !identifier.hasPrefix("settings.tab."),
              let sv = outerScrollView(in: window),
              let doc = sv.documentView,
              let el = findAXElement(in: window, identifier: identifier),
              let rectInWindow = axFrameInWindow(el, window: window) else { return }
        let svRectInWindow = sv.convert(sv.bounds, to: nil)
        if svRectInWindow.insetBy(dx: 0, dy: 8).contains(NSPoint(x: rectInWindow.midX, y: rectInWindow.midY)) {
            return
        }
        let rectInDoc = doc.convert(rectInWindow, from: nil)
        doc.scrollToVisible(rectInDoc.insetBy(dx: 0, dy: -24))
        sv.reflectScrolledClipView(sv.contentView)
        await settle(80)
    }

    static func clickAX(identifier: String, in window: NSWindow, scrollIntoView: Bool = true) async -> Bool {
        if scrollIntoView { await scrollAXIntoView(identifier: identifier, in: window) }
        return clickAXSync(identifier: identifier, in: window)
    }

    static func clickAXSync(identifier: String, in window: NSWindow) -> Bool {
        guard let el = findAXElement(in: window, identifier: identifier),
              let rect = axFrameInWindow(el, window: window) else { return false }
        sendMouseClick(at: NSPoint(x: rect.midX, y: rect.midY), in: window)
        return true
    }

    static func typeIntoAXField(identifier: String, text: String, in window: NSWindow) async -> Bool {
        await scrollAXIntoView(identifier: identifier, in: window)
        guard let el = findAXElement(in: window, identifier: identifier),
              let rect = axFrameInWindow(el, window: window) else { return false }
        sendMouseClick(at: NSPoint(x: rect.midX, y: rect.midY), in: window)
        await settle(80)
        guard let editor = window.firstResponder as? NSTextView else { return false }
        editor.insertText(text, replacementRange: NSRange(location: 0, length: editor.string.count))
        return true
    }

    static func countDangerPixels(inAXIdentifier identifier: String, in window: NSWindow) -> Int {
        guard let el = findAXElement(in: window, identifier: identifier),
              let rectInWindow = axFrameInWindow(el, window: window),
              let frameView = window.contentView?.superview else {
            return 0
        }
        frameView.layoutSubtreeIfNeeded()
        frameView.displayIfNeeded()
        guard let image = frameView.renderedImage() else { return 0 }
        let scaleX = CGFloat(image.width) / max(frameView.bounds.width, 1)
        let scaleY = CGFloat(image.height) / max(frameView.bounds.height, 1)
        let rectInFrame = frameView.convert(rectInWindow, from: nil)
        let topY = frameView.isFlipped ? rectInFrame.minY : (frameView.bounds.height - rectInFrame.maxY)
        let crop = CGRect(
            x: max(0, floor(rectInFrame.minX * scaleX)),
            y: max(0, floor(topY * scaleY)),
            width: max(1, ceil(rectInFrame.width * scaleX)),
            height: max(1, ceil(rectInFrame.height * scaleY))
        ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !crop.isEmpty, let subImage = image.cropping(to: crop) else { return 0 }
        let width = subImage.width
        let height = subImage.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(
            data: &rgba, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return 0 }
        ctx.draw(subImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var count = 0
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Double(rgba[i]) / 255.0
            let g = Double(rgba[i + 1]) / 255.0
            let b = Double(rgba[i + 2]) / 255.0
            // Theme.danger（浅色 #A33B2A / 深色 #F09C8B）在中性暖灰底色上显著偏红
            if (r - b) >= 0.14 && (r - g) >= 0.09 { count += 1 }
        }
        return count
    }

    // MARK: - 冷重启子进程

    static func runSubprocess(
        arguments: [String],
        supportDirectory: URL,
        cacheDirectory: URL,
        layoutFile: String,
        passLanguage: Bool = false
    ) async -> (status: Int32, output: String) {
        guard let executable = Bundle.main.executableURL else {
            return (-1, "找不到当前可执行文件路径")
        }
        let process = Process()
        process.executableURL = executable
        var args = arguments + [
            "-\(AppDelegate.supportDirectoryKey)", supportDirectory.path,
            "-\(AppDelegate.cacheDirectoryKey)", cacheDirectory.path,
            "-\(DockCoordinator.layoutFileKey)", layoutFile,
        ]
        if passLanguage, let lang = Bundle.main.preferredLocalizations.first {
            args += ["-AppleLanguages", "(\(lang))"]
        }
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return (-1, "启动子进程失败：\(error)")
        }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                process.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(decoding: data, as: UTF8.self)
                continuation.resume(returning: (process.terminationStatus, output))
            }
        }
    }

    // MARK: - 网页面板辅助

    static func waitForWebPanel(_ id: PanelID, in dock: WindowDock, timeoutMs: Int = 5000) async -> PluginWebPanel? {
        _ = await waitUntil(timeoutMs: timeoutMs, intervalMs: 40) {
            dock.panels[id] is PluginWebPanel
        }
        return dock.panels[id] as? PluginWebPanel
    }

    static func evalAsyncJS(_ panel: PluginWebPanel, _ body: String) async -> String? {
        guard let webView = panel.webView else { return nil }
        do {
            let value = try await webView.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
            if let string = value as? String { return string }
            if let bool = value as? Bool { return bool ? "true" : "false" }
            if let number = value as? NSNumber { return number.stringValue }
            return nil
        } catch {
            return nil
        }
    }
}

/// 全部 App 自检共用的夹具生成辅助（PNG、测试书、ZIP、最小 MP4）。
enum SelfTestFixtures {
    static func writePNG(
        to url: URL,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!,
        alpha: CGImageAlphaInfo = .premultipliedLast,
        draw: (CGContext) -> Void
    ) throws {
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: alpha.rawValue
        ) else { throw CocoaError(.fileWriteUnknown) }
        draw(ctx)
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    static func writeSolidPNG(
        to url: URL,
        width: Int = 200,
        height: Int = 160,
        color: NSColor,
        alpha: CGImageAlphaInfo = .premultipliedLast
    ) throws {
        try writePNG(to: url, width: width, height: height, alpha: alpha) { ctx in
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    static func writeSolidPNG(
        to url: URL,
        width: Int = 200,
        height: Int = 160,
        hue: CGFloat,
        saturation: CGFloat = 0.55,
        brightness: CGFloat = 0.85,
        alpha: CGImageAlphaInfo = .noneSkipLast
    ) throws {
        try writeSolidPNG(
            to: url,
            width: width,
            height: height,
            color: NSColor(hue: hue, saturation: saturation, brightness: brightness, alpha: 1),
            alpha: alpha
        )
    }

    @discardableResult
    static func makeBook(
        at directory: URL,
        count: Int,
        width: Int = 400,
        height: Int = 600,
        nameFormat: String = "p%03d.png",
        saturation: CGFloat = 0.5,
        brightness: CGFloat = 0.88,
        hue: ((Int) -> CGFloat)? = nil
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0..<count {
            let h = hue?(index) ?? (CGFloat(index) / CGFloat(max(count, 1)))
            let url = directory.appending(path: String(format: nameFormat, index + 1))
            try writeSolidPNG(to: url, width: width, height: height, hue: h, saturation: saturation, brightness: brightness, alpha: .premultipliedLast)
        }
        return directory
    }

    @discardableResult
    static func makeZip(
        from directory: URL,
        to destination: URL,
        useDitto: Bool = true,
        stripMetadata: Bool = false,
        storeOnly: Bool = false
    ) throws -> URL {
        try? FileManager.default.removeItem(at: destination)
        let proc = Process()
        if useDitto && !storeOnly {
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            var args = ["-c", "-k"]
            if stripMetadata { args += ["--norsrc", "--noextattr", "--noacl"] }
            args += [directory.path, destination.path]
            proc.arguments = args
        } else {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .map(\.lastPathComponent)
                .sorted()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            proc.currentDirectoryURL = directory
            proc.arguments = (storeOnly ? ["-0", "-q"] : ["-q"]) + [destination.path] + files
        }
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
        return destination
    }

    /// 生成最小 H.264 MP4 夹具。
    static func writeMinimalMP4(
        to url: URL,
        width: Int = 320,
        height: Int = 240,
        frames: Int = 6,
        timescale: CMTimeScale = 3,
        durationSeconds: Int64 = 2
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        let receiver = writer.inputPixelBufferReceiver(
            for: input,
            pixelBufferAttributes: CVPixelBufferCreationAttributes(
                pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA),
                size: CVImageSize(width: width, height: height)
            )
        )
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        for index in 0..<frames {
            guard let pool = receiver.pixelBufferPool else { throw CocoaError(.fileWriteUnknown) }
            var buffer = try pool.makeMutablePixelBuffer()
            buffer.accessUnsafeMutableRawPlaneBytes { planes in
                for plane in planes {
                    plane.bytes.initializeMemory(as: UInt8.self, repeating: UInt8(60 + min(index * 25, 180)))
                }
            }
            try await receiver.append(CVReadOnlyPixelBuffer(buffer), with: CMTime(value: Int64(index), timescale: timescale))
        }
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(value: durationSeconds, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
    }
}
#endif
