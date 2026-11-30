import AppKit

struct WorkItem: Sendable {
    let name: String
    var compressionSource: URL? = nil
    var canRetry = true
    let run: @Sendable () throws -> [URL]
}

struct ItemResult: Sendable {
    enum State { case completed, unchanged, failed, cancelled }
    let name: String
    let state: State
    let detail: String
    let outputs: [URL]
}

struct JobResult: Sendable {
    let id = UUID()
    let label: String
    let items: [ItemResult]
    var outputs: [URL] { items.flatMap(\.outputs) }
    var summary: String {
        let counts = Dictionary(grouping: items, by: \.state)
        return [(ItemResult.State.completed, "completed"), (.unchanged, "unchanged"), (.failed, "failed"), (.cancelled, "cancelled")]
            .compactMap { state, label in counts[state].map { "\($0.count) \(label)" } }.joined(separator: ", ")
    }
    var detail: String {
        items.map { "\($0.name) — \($0.detail)" }.joined(separator: "\n")
    }
}

@MainActor
final class MacJobs {
    private var active: Task<JobResult, Never>?
    private(set) var completed: [JobResult] = []
    private var retries: [UUID: [WorkItem]] = [:]
    func canRetry(_ result: JobResult) -> Bool { retries[result.id]?.isEmpty == false && !isBusy }
    func retry(_ result: JobResult, at origin: NSPoint) throws {
        guard let items = retries[result.id], !items.isEmpty else { throw FileProblem("No unfinished items can be retried.") }
        try submit(result.label, items: items, origin: origin)
        retries[result.id] = nil
    }
    var isBusy: Bool { active != nil }
    var progress: ((String, NSPoint) -> Void)?
    var finished: ((JobResult, NSPoint) -> Void)?

    func cancel() { active?.cancel() }

    func submit(_ label: String, items: [WorkItem], origin: NSPoint) throws {
        guard !isBusy else { throw FileProblem("Another job is running. Let it finish or choose Cancel active job.") }
        guard !items.isEmpty, items.count <= 200 else { throw FileProblem("Choose 1–200 inputs.") }
        let job = Task.detached(priority: .userInitiated) {
            var results: [ItemResult] = []
            for (index, item) in items.enumerated() {
                if Task.isCancelled {
                    results += items[index...].map { ItemResult(name: $0.name, state: .cancelled, detail: "Cancelled before starting", outputs: []) }
                    break
                }
                await MainActor.run { self.progress?("\(label) · \(index + 1) of \(items.count)", origin) }
                do {
                    let before = item.compressionSource.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
                    let outputs = try autoreleasepool { try item.run() }
                    let unchanged = outputs.isEmpty && item.compressionSource != nil
                    var detail = unchanged ? "No smaller copy" : outputs.isEmpty ? "Completed" : outputs.map(\.lastPathComponent).joined(separator: ", ")
                    if let before, let output = outputs.first,
                       let after = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                        detail += " · \(before) → \(after) bytes"
                    }
                    results.append(ItemResult(name: item.name, state: unchanged ? .unchanged : .completed,
                                              detail: detail, outputs: outputs))
                } catch let incomplete as MoveIncomplete {
                    results.append(ItemResult(name: item.name, state: .failed, detail: incomplete.localizedDescription, outputs: [incomplete.output]))
                } catch {
                    let cancelled = error is CancellationError
                    results.append(ItemResult(name: item.name, state: cancelled ? .cancelled : .failed,
                                              detail: cancelled ? "Cancelled" : error.localizedDescription, outputs: []))
                }
            }
            return JobResult(label: label, items: results)
        }
        active = job
        Task {
            let result = await job.value
            active = nil
            completed.insert(result, at: 0)
            completed = Array(completed.prefix(50))
            // A published partial Move needs inspection, not a second transfer.
            retries[result.id] = zip(items, result.items).compactMap { item, outcome in
                item.canRetry && (outcome.state == .failed || outcome.state == .cancelled) && outcome.outputs.isEmpty ? item : nil
            }
            let retained = Set(completed.map(\.id))
            retries = retries.filter { retained.contains($0.key) }
            finished?(result, origin)
        }
    }
}

@MainActor
final class Feedback: NSObject {
    private var transient: NSPanel?
    private var important: NSPanel?
    private var importantMessages: [String] = []

    func show(_ message: String, at origin: NSPoint, button: String? = nil, persistent: Bool = false,
              action: (() -> Void)? = nil) {
        transient?.orderOut(nil)
        if persistent {
            if important?.isVisible != true { importantMessages.removeAll() }
            importantMessages.append(message)
            importantMessages = Array(importantMessages.suffix(50))
            important?.orderOut(nil)
        }
        let text = persistent ? importantMessages.joined(separator: "\n") : message
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .preferredFont(forTextStyle: .body, options: [:])
        label.maximumNumberOfLines = 6
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = text
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 350, height: 72),
                            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Tabrilo"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        if persistent {
            let history = NSTextView()
            history.isEditable = false
            history.isRichText = false
            history.drawsBackground = false
            history.font = label.font
            history.string = text
            history.setAccessibilityLabel("Job feedback")
            let scroll = NSScrollView()
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            scroll.drawsBackground = false
            scroll.documentView = history
            stack.addArrangedSubview(scroll)
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            scroll.heightAnchor.constraint(equalToConstant: importantMessages.count > 1 ? 85 : 46).isActive = true
            history.scrollToEndOfDocument(nil)
        } else {
            stack.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        if let button, let action { stack.addArrangedSubview(CommandButton(button, action: action)) }
        guard let content = panel.contentView else { return }
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 8)
        ])
        content.layoutSubtreeIfNeeded()
        panel.setContentSize(NSSize(width: 350, height: stack.fittingSize.height + 16))
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(origin) }) ?? NSScreen.main {
            let area = screen.visibleFrame
            let offset = !persistent && important?.isVisible == true ? (important?.frame.height ?? 0) + 8 : 0
            panel.setFrameTopLeftPoint(NSPoint(x: area.maxX - panel.frame.width - 10, y: area.maxY - 10 - offset))
        }
        if persistent { important = panel } else { transient = panel }
        panel.orderFrontRegardless()
        NSAccessibility.post(element: panel, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}
