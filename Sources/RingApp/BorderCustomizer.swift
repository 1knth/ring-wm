import AppKit
import RingLang
import RingModel

final class BorderCustomizer: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    struct Snapshot {
        var loaded: LoadedConfig
        var containerBorders: [ConID: (BorderStyle, Int)]
    }

    private let onApply: (
        _ updated: BorderCustomization,
        _ previous: BorderCustomization,
        _ loaded: LoadedConfig,
        _ restoreBorders: [ConID: (BorderStyle, Int)]?
    ) -> Void
    private let onWrite: (_ path: String, _ text: String) -> Bool

    private var panel: CustomizerPanel?
    private var baselineLoaded = LoadedConfig(path: "", text: "", config: Config(), errors: [], warnings: [])
    private var baseline = BorderCustomization.defaults
    private var current = BorderCustomization.defaults
    private var savedContainerBorders: [ConID: (BorderStyle, Int)] = [:]
    private var lastTiledWidth = 2
    private var lastFloatingWidth = 2
    private var saveTimer: Timer?
    private var pendingWrite: (path: String, text: String)?
    private var isSyncingControls = false

    private let previewView = BorderPreviewView()
    private let styleControl = NSSegmentedControl(labels: ["None", "Pixel", "Normal"], trackingMode: .selectOne, target: nil, action: nil)
    private let widthSlider = NSSlider(value: 2, minValue: 1, maxValue: 12, target: nil, action: nil)
    private let widthValueLabel = NSTextField(labelWithString: "2 pt")
    private let radiusSlider = NSSlider(value: 0, minValue: 0, maxValue: 32, target: nil, action: nil)
    private let radiusValueLabel = NSTextField(labelWithString: "0 pt")
    private let floatingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let floatingWidthStepper = NSStepper()
    private let floatingWidthLabel = NSTextField(labelWithString: "2 pt")

    private let focusedWell = NSColorWell(style: .expanded)
    private let unfocusedWell = NSColorWell(style: .expanded)
    private let inactiveWell = NSColorWell(style: .expanded)
    private let indicatorWell = NSColorWell(style: .expanded)
    private let focusedHexField = NSTextField()
    private let unfocusedHexField = NSTextField()
    private let inactiveHexField = NSTextField()
    private let indicatorHexField = NSTextField()

    private let smartBordersPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let edgeBordersPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "")
    private let revertButton = NSButton(title: "Revert", target: nil, action: nil)
    private let resetButton = NSButton(title: "Reset", target: nil, action: nil)

    init(
        onApply: @escaping (
            _ updated: BorderCustomization,
            _ previous: BorderCustomization,
            _ loaded: LoadedConfig,
            _ restoreBorders: [ConID: (BorderStyle, Int)]?
        ) -> Void,
        onWrite: @escaping (_ path: String, _ text: String) -> Bool
    ) {
        self.onApply = onApply
        self.onWrite = onWrite
        super.init()
    }

    func present(snapshot: Snapshot, anchor: NSView?) {
        let panel = ensurePanel()
        if !panel.isVisible {
            loadSession(snapshot)
            position(panel, relativeTo: anchor)
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    func configReloaded(_ loaded: LoadedConfig, containerBorders: [ConID: (BorderStyle, Int)]) {
        guard panel?.isVisible == true else { return }
        cancelPendingSave()
        loadSession(Snapshot(loaded: loaded, containerBorders: containerBorders))
    }

    func flushAndClose() {
        flushPendingSave()
        deactivateColorWells()
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        deactivateColorWells()
        flushPendingSave()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard !isSyncingControls, let field = notification.object as? NSTextField else { return }
        applyHexInput(from: field)
    }

    private func deactivateColorWells() {
        for well in [focusedWell, unfocusedWell, inactiveWell, indicatorWell] {
            well.deactivate()
        }
    }

    private func loadSession(_ snapshot: Snapshot) {
        baselineLoaded = snapshot.loaded
        baseline = BorderCustomization(config: snapshot.loaded.config)
        current = baseline
        savedContainerBorders = snapshot.containerBorders
        lastTiledWidth = max(1, baseline.defaultBorder.width > 0 ? baseline.defaultBorder.width : 2)
        lastFloatingWidth = max(1, baseline.defaultFloatingBorder.width > 0 ? baseline.defaultFloatingBorder.width : 2)
        syncControls()
        statusLabel.stringValue = baselineLoaded.path.isEmpty ? "Live preview only" : "Saved to config"
    }

    private func ensurePanel() -> CustomizerPanel {
        if let panel { return panel }
        NSColorPanel.shared.showsAlpha = true
        NSColorPanel.shared.isContinuous = true

        let created = CustomizerPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 100),
            styleMask: [.titled, .closable, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.title = "Borders"
        created.titlebarAppearsTransparent = true
        created.isFloatingPanel = true
        created.hidesOnDeactivate = false
        created.isReleasedWhenClosed = false
        created.isMovableByWindowBackground = true
        created.level = .floating
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        created.delegate = self

        let backdrop = NSVisualEffectView()
        backdrop.material = .popover
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        backdrop.translatesAutoresizingMaskIntoConstraints = false

        let root = buildContent()
        backdrop.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 32),
            root.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: 16),
            root.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -16),
            root.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -14),
            root.widthAnchor.constraint(equalToConstant: 288),
        ])

        created.contentView = backdrop
        backdrop.layoutSubtreeIfNeeded()
        created.setContentSize(NSSize(width: 320, height: backdrop.fittingSize.height))
        panel = created
        return created
    }

    private func buildContent() -> NSStackView {
        configureControls()

        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.heightAnchor.constraint(equalToConstant: 78).isActive = true

        let widthRow = sliderRow(slider: widthSlider, readout: widthValueLabel)
        let radiusRow = sliderRow(slider: radiusSlider, readout: radiusValueLabel)

        let floatingRow = NSStackView(views: [floatingPopup, floatingWidthLabel, floatingWidthStepper])
        floatingRow.orientation = .horizontal
        floatingRow.distribution = .fill
        floatingRow.alignment = .centerY
        floatingRow.spacing = 6
        floatingPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let colorsHeading = NSTextField(labelWithString: "Colors")
        colorsHeading.font = .systemFont(ofSize: 11, weight: .semibold)
        colorsHeading.textColor = .secondaryLabelColor

        let colorRows = NSStackView(views: [
            colorsHeading,
            colorRow("Focused", well: focusedWell, hex: focusedHexField),
            colorRow("Unfocused", well: unfocusedWell, hex: unfocusedHexField),
            colorRow("Inactive", well: inactiveWell, hex: inactiveHexField),
            colorRow("Split Edge", well: indicatorWell, hex: indicatorHexField),
        ])
        colorRows.orientation = .vertical
        colorRows.alignment = .leading
        colorRows.spacing = 8
        for view in colorRows.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: colorRows.widthAnchor).isActive = true
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = NSStackView(views: [statusLabel, spacer, revertButton, resetButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 6

        let stack = NSStackView(views: [
            previewView,
            labeledRow("Style", styleControl),
            labeledRow("Width", widthRow),
            labeledRow("Radius", radiusRow),
            labeledRow("Floating", floatingRow),
            separator(),
            colorRows,
            separator(),
            labeledRow("Single Window", smartBordersPopup),
            labeledRow("Screen Edges", edgeBordersPopup),
            separator(),
            footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func configureControls() {
        styleControl.segmentStyle = .rounded
        styleControl.controlSize = .small
        styleControl.segmentDistribution = .fillEqually
        styleControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        styleControl.target = self
        styleControl.action = #selector(styleChanged)

        widthSlider.controlSize = .small
        widthSlider.isContinuous = true
        widthSlider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        widthSlider.target = self
        widthSlider.action = #selector(widthChanged)

        radiusSlider.controlSize = .small
        radiusSlider.isContinuous = true
        radiusSlider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        radiusSlider.target = self
        radiusSlider.action = #selector(radiusChanged)

        for label in [widthValueLabel, radiusValueLabel, floatingWidthLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.alignment = .right
        }
        widthValueLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        radiusValueLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
        floatingWidthLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true

        floatingPopup.controlSize = .small
        floatingPopup.addItems(withTitles: ["Match Tiled", "None", "Pixel", "Normal"])
        floatingPopup.target = self
        floatingPopup.action = #selector(floatingStyleChanged)

        floatingWidthStepper.controlSize = .small
        floatingWidthStepper.minValue = 0
        floatingWidthStepper.maxValue = 12
        floatingWidthStepper.increment = 1
        floatingWidthStepper.valueWraps = false
        floatingWidthStepper.target = self
        floatingWidthStepper.action = #selector(floatingWidthChanged)

        for (well, action) in [
            (focusedWell, #selector(focusedColorChanged)),
            (unfocusedWell, #selector(unfocusedColorChanged)),
            (inactiveWell, #selector(inactiveColorChanged)),
            (indicatorWell, #selector(indicatorColorChanged)),
        ] {
            well.supportsAlpha = true
            well.controlSize = .small
            well.target = self
            well.action = action
        }

        for field in [focusedHexField, unfocusedHexField, inactiveHexField, indicatorHexField] {
            field.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            field.controlSize = .small
            field.bezelStyle = .roundedBezel
            field.alignment = .left
            field.placeholderString = "#rrggbb"
            field.maximumNumberOfLines = 1
            field.usesSingleLineMode = true
            field.lineBreakMode = .byTruncatingTail
            field.delegate = self
            field.target = self
            field.action = #selector(hexFieldSubmitted(_:))
        }

        smartBordersPopup.controlSize = .small
        smartBordersPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        smartBordersPopup.addItems(withTitles: ["Show Border", "Hide Border", "Hide Without Gaps"])
        smartBordersPopup.target = self
        smartBordersPopup.action = #selector(smartBordersChanged)

        edgeBordersPopup.controlSize = .small
        edgeBordersPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        edgeBordersPopup.addItems(withTitles: ["Show All", "Hide Vertical", "Hide Horizontal", "Hide Both"])
        edgeBordersPopup.target = self
        edgeBordersPopup.action = #selector(edgeBordersChanged)

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        for (button, action) in [(revertButton, #selector(revertClicked)), (resetButton, #selector(resetClicked))] {
            button.bezelStyle = .push
            button.controlSize = .small
            button.target = self
            button.action = action
        }
    }

    private func labeledRow(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.widthAnchor.constraint(equalToConstant: 90).isActive = true
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func sliderRow(slider: NSSlider, readout: NSTextField) -> NSStackView {
        let row = NSStackView(views: [slider, readout])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 6
        return row
    }

    private func colorRow(_ title: String, well: NSColorWell, hex: NSTextField) -> NSStackView {
        well.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: 66),
            well.heightAnchor.constraint(equalToConstant: 22),
        ])
        hex.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [well, hex])
        controls.orientation = .horizontal
        controls.distribution = .fill
        controls.alignment = .centerY
        controls.spacing = 8
        return labeledRow(title, controls)
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func position(_ panel: NSPanel, relativeTo anchor: NSView?) {
        let anchorRect: NSRect
        if let anchor, let anchorWindow = anchor.window {
            anchorRect = anchorWindow.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        } else {
            let screen = NSScreen.main ?? NSScreen.screens.first
            let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
            anchorRect = NSRect(x: visible.maxX - 40, y: visible.maxY, width: 1, height: 1)
        }
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: anchorRect.midX, y: anchorRect.midY)) }
            ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = panel.frame.size
        let margin: CGFloat = 8
        let x = min(max(anchorRect.midX - size.width / 2, visible.minX + margin), visible.maxX - size.width - margin)
        let y = max(visible.minY + margin, min(anchorRect.minY - size.height - 6, visible.maxY - size.height - margin))
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    private func syncControls() {
        isSyncingControls = true
        defer { isSyncingControls = false }

        switch current.defaultBorder.style {
        case .none: styleControl.selectedSegment = 0
        case .pixel: styleControl.selectedSegment = 1
        case .normal: styleControl.selectedSegment = 2
        }

        let hasWidth = current.defaultBorder.style != .none
        let maxWidth = max(12, current.defaultBorder.width)
        widthSlider.minValue = current.defaultBorder.style == .normal ? 0 : 1
        widthSlider.maxValue = Double(maxWidth)
        widthSlider.isEnabled = hasWidth
        if hasWidth {
            widthSlider.doubleValue = Double(min(max(current.defaultBorder.width, Int(widthSlider.minValue)), maxWidth))
            widthValueLabel.stringValue = "\(current.defaultBorder.width) pt"
        } else {
            widthSlider.doubleValue = Double(min(max(lastTiledWidth, 1), maxWidth))
            widthValueLabel.stringValue = "—"
        }

        let maxRadius = max(32, current.cornerRadius)
        radiusSlider.maxValue = Double(maxRadius)
        radiusSlider.doubleValue = Double(min(max(current.cornerRadius, 0), maxRadius))
        radiusValueLabel.stringValue = "\(current.cornerRadius) pt"

        let matchesTiled = current.defaultFloatingBorder == current.defaultBorder
        if matchesTiled {
            floatingPopup.selectItem(at: 0)
        } else {
            switch current.defaultFloatingBorder.style {
            case .none: floatingPopup.selectItem(at: 1)
            case .pixel: floatingPopup.selectItem(at: 2)
            case .normal: floatingPopup.selectItem(at: 3)
            }
        }
        let showFloatingWidth = !matchesTiled && current.defaultFloatingBorder.style != .none
        floatingWidthLabel.isHidden = !showFloatingWidth
        floatingWidthStepper.isHidden = !showFloatingWidth
        if showFloatingWidth {
            floatingWidthStepper.minValue = current.defaultFloatingBorder.style == .normal ? 0 : 1
            floatingWidthStepper.doubleValue = Double(min(max(current.defaultFloatingBorder.width, Int(floatingWidthStepper.minValue)), 12))
            floatingWidthLabel.stringValue = "\(current.defaultFloatingBorder.width) pt"
        }

        focusedWell.color = current.focused.childBorder.nsColor
        unfocusedWell.color = current.unfocused.childBorder.nsColor
        inactiveWell.color = current.focusedInactive.childBorder.nsColor
        indicatorWell.color = current.focused.indicator.nsColor
        focusedHexField.stringValue = current.focused.childBorder.description
        unfocusedHexField.stringValue = current.unfocused.childBorder.description
        inactiveHexField.stringValue = current.focusedInactive.childBorder.description
        indicatorHexField.stringValue = current.focused.indicator.description

        let effectiveSmart: TreeSettings.SmartBorders
        if current.smartBorders != .off {
            effectiveSmart = current.smartBorders
        } else if current.hideEdgeBorders == .smart {
            effectiveSmart = .on
        } else if current.hideEdgeBorders == .smartNoGaps {
            effectiveSmart = .noGaps
        } else {
            effectiveSmart = .off
        }
        switch effectiveSmart {
        case .off: smartBordersPopup.selectItem(at: 0)
        case .on: smartBordersPopup.selectItem(at: 1)
        case .noGaps: smartBordersPopup.selectItem(at: 2)
        }

        switch current.hideEdgeBorders {
        case .none, .smart, .smartNoGaps: edgeBordersPopup.selectItem(at: 0)
        case .vertical: edgeBordersPopup.selectItem(at: 1)
        case .horizontal: edgeBordersPopup.selectItem(at: 2)
        case .both: edgeBordersPopup.selectItem(at: 3)
        }

        previewView.customization = current
        revertButton.isEnabled = current != baseline
        resetButton.isEnabled = current != BorderCustomization.defaults
    }

    private func applyChange(
        _ next: BorderCustomization,
        immediateWrite: Bool = false,
        restoreBorders: [ConID: (BorderStyle, Int)]? = nil
    ) {
        guard next != current || restoreBorders != nil else { return }
        let previous = current
        current = next
        if current.defaultBorder.style != .none, current.defaultBorder.width > 0 {
            lastTiledWidth = current.defaultBorder.width
        }
        if current.defaultFloatingBorder.style != .none, current.defaultFloatingBorder.width > 0 {
            lastFloatingWidth = current.defaultFloatingBorder.width
        }
        syncControls()

        let patchedText = BorderConfigPatcher.patch(baselineLoaded.text, from: baseline, to: current)
        var updatedLoaded = baselineLoaded
        updatedLoaded.text = patchedText
        updatedLoaded.config = current.applied(to: baselineLoaded.config)
        onApply(current, previous, updatedLoaded, restoreBorders)

        guard !baselineLoaded.path.isEmpty else {
            statusLabel.stringValue = "Live preview only"
            return
        }
        pendingWrite = (baselineLoaded.path, patchedText)
        if immediateWrite {
            flushPendingSave()
        } else {
            scheduleSave()
        }
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        statusLabel.stringValue = "Saving…"
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            self?.flushPendingSave()
        }
    }

    private func cancelPendingSave() {
        saveTimer?.invalidate()
        saveTimer = nil
        pendingWrite = nil
    }

    private func flushPendingSave() {
        saveTimer?.invalidate()
        saveTimer = nil
        guard let write = pendingWrite else { return }
        pendingWrite = nil
        let saved = onWrite(write.path, write.text)
        statusLabel.stringValue = saved ? "Saved to config" : "Could not save config"
    }

    private func applyHexInput(from field: NSTextField) {
        let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.hasPrefix("#") ? trimmed : "#" + trimmed
        guard let parsed = RingLang.Color(hex: candidate) else {
            syncControls()
            return
        }
        var next = current
        if field === focusedHexField {
            next.focused.childBorder = parsed
        } else if field === unfocusedHexField {
            next.unfocused.childBorder = parsed
            next.unfocused.indicator = parsed
        } else if field === inactiveHexField {
            next.focusedInactive.childBorder = parsed
            next.focusedInactive.indicator = parsed
        } else if field === indicatorHexField {
            next.focused.indicator = parsed
        } else {
            return
        }
        applyChange(next)
    }

    @objc private func hexFieldSubmitted(_ sender: NSTextField) {
        guard !isSyncingControls else { return }
        applyHexInput(from: sender)
    }

    @objc private func styleChanged() {
        guard !isSyncingControls else { return }
        var next = current
        let floatingMatched = current.defaultFloatingBorder == current.defaultBorder
        switch styleControl.selectedSegment {
        case 0:
            next.defaultBorder = BorderSetting(style: .none, width: 0)
        case 1:
            let width = current.defaultBorder.width > 0 ? current.defaultBorder.width : lastTiledWidth
            next.defaultBorder = BorderSetting(style: .pixel, width: max(1, width))
        default:
            let width = current.defaultBorder.style == .none ? lastTiledWidth : current.defaultBorder.width
            next.defaultBorder = BorderSetting(style: .normal, width: max(0, width))
        }
        if floatingMatched { next.defaultFloatingBorder = next.defaultBorder }
        applyChange(next)
    }

    @objc private func widthChanged() {
        guard !isSyncingControls, current.defaultBorder.style != .none else { return }
        let width = Int(widthSlider.doubleValue.rounded())
        guard width != current.defaultBorder.width else { return }
        var next = current
        let floatingMatched = current.defaultFloatingBorder == current.defaultBorder
        next.defaultBorder.width = width
        if floatingMatched { next.defaultFloatingBorder = next.defaultBorder }
        applyChange(next)
    }

    @objc private func radiusChanged() {
        guard !isSyncingControls else { return }
        let radius = Int(radiusSlider.doubleValue.rounded())
        guard radius != current.cornerRadius else { return }
        var next = current
        next.cornerRadius = radius
        applyChange(next)
    }

    @objc private func floatingStyleChanged() {
        guard !isSyncingControls else { return }
        var next = current
        switch floatingPopup.indexOfSelectedItem {
        case 0:
            next.defaultFloatingBorder = next.defaultBorder
        case 1:
            next.defaultFloatingBorder = BorderSetting(style: .none, width: 0)
        case 2:
            let width = current.defaultFloatingBorder.width > 0 ? current.defaultFloatingBorder.width : lastFloatingWidth
            next.defaultFloatingBorder = BorderSetting(style: .pixel, width: max(1, width))
        default:
            let width = current.defaultFloatingBorder.style == .none ? lastFloatingWidth : current.defaultFloatingBorder.width
            next.defaultFloatingBorder = BorderSetting(style: .normal, width: max(0, width))
        }
        applyChange(next)
    }

    @objc private func floatingWidthChanged() {
        guard !isSyncingControls, current.defaultFloatingBorder.style != .none else { return }
        var next = current
        next.defaultFloatingBorder.width = Int(floatingWidthStepper.doubleValue.rounded())
        applyChange(next)
    }

    @objc private func focusedColorChanged() {
        guard !isSyncingControls else { return }
        var next = current
        next.focused.childBorder = ringColor(focusedWell.color)
        applyChange(next)
    }

    @objc private func unfocusedColorChanged() {
        guard !isSyncingControls else { return }
        let color = ringColor(unfocusedWell.color)
        var next = current
        next.unfocused.childBorder = color
        next.unfocused.indicator = color
        applyChange(next)
    }

    @objc private func inactiveColorChanged() {
        guard !isSyncingControls else { return }
        let color = ringColor(inactiveWell.color)
        var next = current
        next.focusedInactive.childBorder = color
        next.focusedInactive.indicator = color
        applyChange(next)
    }

    @objc private func indicatorColorChanged() {
        guard !isSyncingControls else { return }
        var next = current
        next.focused.indicator = ringColor(indicatorWell.color)
        applyChange(next)
    }

    @objc private func smartBordersChanged() {
        guard !isSyncingControls else { return }
        var next = current
        switch smartBordersPopup.indexOfSelectedItem {
        case 1: next.smartBorders = .on
        case 2: next.smartBorders = .noGaps
        default: next.smartBorders = .off
        }
        if next.hideEdgeBorders == .smart || next.hideEdgeBorders == .smartNoGaps {
            next.hideEdgeBorders = .none
        }
        applyChange(next)
    }

    @objc private func edgeBordersChanged() {
        guard !isSyncingControls else { return }
        var next = current
        switch edgeBordersPopup.indexOfSelectedItem {
        case 1: next.hideEdgeBorders = .vertical
        case 2: next.hideEdgeBorders = .horizontal
        case 3: next.hideEdgeBorders = .both
        default: next.hideEdgeBorders = .none
        }
        applyChange(next)
    }

    @objc private func revertClicked() {
        applyChange(baseline, immediateWrite: true, restoreBorders: savedContainerBorders)
    }

    @objc private func resetClicked() {
        applyChange(BorderCustomization.defaults, immediateWrite: true)
    }

    private func ringColor(_ color: NSColor) -> RingLang.Color {
        let converted = color.usingColorSpace(.sRGB) ?? color
        return RingLang.Color(
            red: UInt8((min(max(converted.redComponent, 0), 1) * 255).rounded()),
            green: UInt8((min(max(converted.greenComponent, 0), 1) * 255).rounded()),
            blue: UInt8((min(max(converted.blueComponent, 0), 1) * 255).rounded()),
            alpha: UInt8((min(max(converted.alphaComponent, 0), 1) * 255).rounded())
        )
    }
}

private extension RingLang.Color {
    var nsColor: NSColor {
        NSColor(
            srgbRed: CGFloat(red) / 255,
            green: CGFloat(green) / 255,
            blue: CGFloat(blue) / 255,
            alpha: CGFloat(alpha) / 255
        )
    }

    var cgColor: CGColor {
        CGColor(
            srgbRed: CGFloat(red) / 255,
            green: CGFloat(green) / 255,
            blue: CGFloat(blue) / 255,
            alpha: CGFloat(alpha) / 255
        )
    }
}

private final class CustomizerPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command, let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "w":
                close()
                return true
            case "c":
                if NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) { return true }
            case "v":
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) { return true }
            case "x":
                if NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil) { return true }
            case "a":
                if NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) { return true }
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

private final class BorderPreviewView: NSView {
    var customization = BorderCustomization.defaults {
        didSet {
            if customization != oldValue { needsDisplay = true }
        }
    }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let canvas = bounds.insetBy(dx: 0.5, dy: 0.5)
        let canvasPath = CGPath(roundedRect: canvas, cornerWidth: 9, cornerHeight: 9, transform: nil)

        context.saveGState()
        context.addPath(canvasPath)
        context.clip()

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let topColor = isDark
            ? NSColor(srgbRed: 0.14, green: 0.16, blue: 0.21, alpha: 1).cgColor
            : NSColor(srgbRed: 0.87, green: 0.90, blue: 0.94, alpha: 1).cgColor
        let bottomColor = isDark
            ? NSColor(srgbRed: 0.10, green: 0.12, blue: 0.16, alpha: 1).cgColor
            : NSColor(srgbRed: 0.80, green: 0.84, blue: 0.90, alpha: 1).cgColor
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [topColor, bottomColor] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(
                gradient,
                start: CGPoint(x: bounds.midX, y: 0),
                end: CGPoint(x: bounds.midX, y: bounds.height),
                options: []
            )
        }

        let inset: CGFloat = 10
        let gap: CGFloat = 8
        let tileWidth = (bounds.width - inset * 2 - gap) / 2
        let tileHeight = bounds.height - inset * 2
        let leftRect = CGRect(x: inset, y: inset, width: tileWidth, height: tileHeight)
        let rightRect = CGRect(x: inset + tileWidth + gap, y: inset, width: tileWidth, height: tileHeight)

        drawWindow(
            in: context,
            rect: leftRect,
            title: "Focused",
            colors: customization.focused,
            indicatorRight: true,
            outerLeft: true,
            outerRight: false,
            isDark: isDark
        )
        drawWindow(
            in: context,
            rect: rightRect,
            title: "Unfocused",
            colors: customization.unfocused,
            indicatorRight: false,
            outerLeft: false,
            outerRight: true,
            isDark: isDark
        )
        context.restoreGState()

        context.setStrokeColor(NSColor.separatorColor.withAlphaComponent(0.55).cgColor)
        context.setLineWidth(1)
        context.addPath(canvasPath)
        context.strokePath()
    }

    private func drawWindow(
        in context: CGContext,
        rect: CGRect,
        title: String,
        colors: ColorClass,
        indicatorRight: Bool,
        outerLeft: Bool,
        outerRight: Bool,
        isDark: Bool
    ) {
        let style = customization.defaultBorder.style
        let baseWidth = style == .none ? 0 : min(CGFloat(max(0, customization.defaultBorder.width)), 8)
        let hideEdges = customization.hideEdgeBorders
        let hideHorizontal = hideEdges == .horizontal || hideEdges == .both
        let hideVertical = hideEdges == .vertical || hideEdges == .both

        let topWidth = (style == .normal || hideHorizontal) ? 0 : baseWidth
        let bottomWidth = hideHorizontal ? 0 : baseWidth
        let leftWidth = (hideVertical && outerLeft) ? 0 : baseWidth
        let rightWidth = (hideVertical && outerRight) ? 0 : baseWidth

        let innerRadius = min(CGFloat(max(0, customization.cornerRadius)) * 0.5, min(rect.width, rect.height) * 0.34)
        let outerRadius = baseWidth > 0 ? min(innerRadius + baseWidth * 0.65, min(rect.width, rect.height) * 0.45) : innerRadius
        let outerPath = CGPath(roundedRect: rect, cornerWidth: outerRadius, cornerHeight: outerRadius, transform: nil)

        if baseWidth > 0 {
            context.saveGState()
            context.addPath(outerPath)
            context.clip()
            context.setFillColor(colors.childBorder.cgColor)
            context.fill(rect)
            if indicatorRight, rightWidth > 0, colors.indicator != colors.childBorder {
                context.setFillColor(colors.indicator.cgColor)
                context.fill(CGRect(x: rect.maxX - rightWidth, y: rect.minY, width: rightWidth, height: rect.height))
            }
            context.restoreGState()
        }

        let innerRect = CGRect(
            x: rect.minX + leftWidth,
            y: rect.minY + topWidth,
            width: max(4, rect.width - leftWidth - rightWidth),
            height: max(4, rect.height - topWidth - bottomWidth)
        )
        let innerPath = CGPath(
            roundedRect: innerRect,
            cornerWidth: min(innerRadius, min(innerRect.width, innerRect.height) * 0.45),
            cornerHeight: min(innerRadius, min(innerRect.width, innerRect.height) * 0.45),
            transform: nil
        )

        context.saveGState()
        context.addPath(innerPath)
        context.clip()

        let fill = isDark
            ? NSColor(srgbRed: 0.21, green: 0.22, blue: 0.25, alpha: 1).cgColor
            : NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1).cgColor
        context.setFillColor(fill)
        context.fill(innerRect)

        if style == .normal {
            let titleRect = CGRect(x: innerRect.minX, y: innerRect.minY, width: innerRect.width, height: 14)
            context.setFillColor(colors.background.cgColor)
            context.fill(titleRect)
            context.setStrokeColor(colors.border.cgColor)
            context.setLineWidth(1)
            context.stroke(titleRect.insetBy(dx: 0.5, dy: 0.5))
            drawText(title, in: titleRect.insetBy(dx: 5, dy: 1), color: colors.text.nsColor, size: 8.5, weight: .medium)

            let barColor = (isDark ? NSColor.white : NSColor.black).withAlphaComponent(0.10).cgColor
            context.setFillColor(barColor)
            let lineY = titleRect.maxY + 8
            context.fill(CGRect(x: innerRect.minX + 8, y: lineY, width: max(0, innerRect.width * 0.58), height: 4))
            context.fill(CGRect(x: innerRect.minX + 8, y: lineY + 8, width: max(0, innerRect.width * 0.40), height: 4))
        } else {
            let dotColors: [NSColor] = [
                NSColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: indicatorRight ? 0.9 : 0.35),
                NSColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: indicatorRight ? 0.9 : 0.35),
                NSColor(srgbRed: 0.16, green: 0.79, blue: 0.25, alpha: indicatorRight ? 0.9 : 0.35),
            ]
            for (index, dotColor) in dotColors.enumerated() {
                context.setFillColor(dotColor.cgColor)
                context.fillEllipse(in: CGRect(x: innerRect.minX + 7 + CGFloat(index) * 8, y: innerRect.minY + 6, width: 5, height: 5))
            }
            let bodyTop = innerRect.minY + 14
            let labelRect = CGRect(
                x: innerRect.minX + 6,
                y: bodyTop + (innerRect.maxY - bodyTop - 12) / 2,
                width: innerRect.width - 12,
                height: 12
            )
            let labelColor = indicatorRight ? NSColor.labelColor : NSColor.secondaryLabelColor
            drawText(title, in: labelRect, color: labelColor, size: 9.5, weight: indicatorRight ? .medium : .regular, centered: true)
        }
        context.restoreGState()
    }

    private func drawText(_ text: String, in rect: CGRect, color: NSColor, size: CGFloat, weight: NSFont.Weight, centered: Bool = false) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = centered ? .center : .left
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: text, attributes: attributes).draw(in: rect)
    }
}
