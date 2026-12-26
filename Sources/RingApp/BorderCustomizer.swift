import AppKit
import RingLang
import RingModel

final class BorderCustomizer: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    struct Snapshot {
        var loaded: LoadedConfig
        var containerBorders: [ConID: (BorderStyle, Int)]
    }

    private struct ColorPreset {
        let name: String
        let focused: RingLang.Color
        let unfocused: RingLang.Color
    }

    private static let presets: [ColorPreset] = [
        ColorPreset(
            name: "Teal",
            focused: RingLang.Color(red: 0x00, green: 0x8c, blue: 0xb4),
            unfocused: RingLang.Color(red: 0x44, green: 0x44, blue: 0x44)
        ),
        ColorPreset(
            name: "Blue",
            focused: RingLang.Color(red: 0x0a, green: 0x84, blue: 0xff),
            unfocused: RingLang.Color(red: 0x3a, green: 0x3a, blue: 0x3c)
        ),
        ColorPreset(
            name: "White",
            focused: RingLang.Color(red: 0xff, green: 0xff, blue: 0xff),
            unfocused: RingLang.Color(red: 0x48, green: 0x48, blue: 0x4a)
        ),
        ColorPreset(
            name: "Amber",
            focused: RingLang.Color(red: 0xff, green: 0x9f, blue: 0x0a),
            unfocused: RingLang.Color(red: 0x3a, green: 0x3a, blue: 0x3c)
        ),
        ColorPreset(
            name: "Mint",
            focused: RingLang.Color(red: 0x30, green: 0xd1, blue: 0x58),
            unfocused: RingLang.Color(red: 0x3a, green: 0x3a, blue: 0x3c)
        ),
    ]

    private let onApply: (
        _ updated: BorderCustomization,
        _ previous: BorderCustomization,
        _ loaded: LoadedConfig,
        _ restoreBorders: [ConID: (BorderStyle, Int)]?
    ) -> Void
    private let onWrite: (_ path: String, _ text: String) -> Bool
    private let showsPanel: Bool
    private(set) var isPresented = false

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

    private let enableSwitch = NSSwitch()
    private let previewView = BorderPreviewView()
    private let tabControl = NSSegmentedControl(labels: ["Basic", "Advanced"], trackingMode: .selectOne, target: nil, action: nil)
    private let tabContainer = NSView()
    private let basicCard = InsetCardView()
    private let advancedCard = InsetCardView()

    private let thicknessControl = NSSegmentedControl(labels: ["1 pt", "2 pt", "3 pt", "4 pt"], trackingMode: .selectOne, target: nil, action: nil)
    private let thicknessReadout = NSTextField(labelWithString: "")
    private let thicknessStepper = NSStepper()
    private var presetButtons: [PresetSwatchButton] = []

    private let floatingPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let floatingWidthStepper = NSStepper()
    private let floatingWidthLabel = NSTextField(labelWithString: "2 pt")

    private let focusedWell = NSColorWell(style: .minimal)
    private let unfocusedWell = NSColorWell(style: .minimal)
    private let inactiveWell = NSColorWell(style: .minimal)
    private let indicatorWell = NSColorWell(style: .minimal)
    private let focusedHexField = NSTextField()
    private let unfocusedHexField = NSTextField()
    private let inactiveHexField = NSTextField()
    private let indicatorHexField = NSTextField()

    private let smartBordersPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let edgeBordersPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "")
    private let undoButton = NSButton(title: "Undo", target: nil, action: nil)
    private let resetButton = NSButton(title: "Reset", target: nil, action: nil)
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)

    init(
        onApply: @escaping (
            _ updated: BorderCustomization,
            _ previous: BorderCustomization,
            _ loaded: LoadedConfig,
            _ restoreBorders: [ConID: (BorderStyle, Int)]?
        ) -> Void,
        onWrite: @escaping (_ path: String, _ text: String) -> Bool,
        showsPanel: Bool = true
    ) {
        self.onApply = onApply
        self.onWrite = onWrite
        self.showsPanel = showsPanel
        super.init()
    }

    func present(snapshot: Snapshot, anchor: NSView?) {
        let panel = ensurePanel()
        let visible = showsPanel ? panel.isVisible : isPresented
        if !visible {
            selectTab(0)
            loadSession(snapshot)
            position(panel, relativeTo: anchor)
        }
        isPresented = true
        if showsPanel {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
        panel.makeFirstResponder(nil)
    }

    func configReloaded(_ loaded: LoadedConfig, containerBorders: [ConID: (BorderStyle, Int)]) {
        guard let panel else { return }
        let visible = showsPanel ? panel.isVisible : isPresented
        guard visible else { return }
        cancelPendingSave()
        loadSession(Snapshot(loaded: loaded, containerBorders: containerBorders))
    }

    @objc func flushAndClose() {
        isPresented = false
        panel?.makeFirstResponder(nil)
        flushPendingSave()
        deactivateColorWells()
        panel?.close()
    }

    func windowWillClose(_ notification: Notification) {
        isPresented = false
        panel?.makeFirstResponder(nil)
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

    private var savedStatusText: String {
        guard !baselineLoaded.path.isEmpty else { return "Live preview only" }
        let filename = URL(fileURLWithPath: baselineLoaded.path).lastPathComponent
        return filename.isEmpty ? "Saved to config" : "Saved to \(filename)"
    }

    private func loadSession(_ snapshot: Snapshot) {
        baselineLoaded = snapshot.loaded
        baseline = BorderCustomization(config: snapshot.loaded.config)
        current = baseline
        savedContainerBorders = snapshot.containerBorders
        lastTiledWidth = max(1, baseline.defaultBorder.width > 0 ? baseline.defaultBorder.width : 2)
        lastFloatingWidth = max(1, baseline.defaultFloatingBorder.width > 0 ? baseline.defaultFloatingBorder.width : 2)
        syncControls()
        statusLabel.stringValue = savedStatusText
    }

    func ensurePanel() -> NSPanel {
        if let panel { return panel }
        if showsPanel {
            NSColorPanel.shared.showsAlpha = true
            NSColorPanel.shared.isContinuous = true
        }

        let panelWidth: CGFloat = 368
        let horizontalPadding: CGFloat = 16
        let contentWidth = panelWidth - horizontalPadding * 2

        let created = CustomizerPanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: 100),
            styleMask: [.titled, .closable, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: !showsPanel
        )
        created.title = "Window Borders"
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
            root.topAnchor.constraint(equalTo: backdrop.topAnchor, constant: 34),
            root.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor, constant: horizontalPadding),
            root.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor, constant: -horizontalPadding),
            root.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor, constant: -14),
            root.widthAnchor.constraint(equalToConstant: contentWidth),
        ])

        created.contentView = backdrop
        backdrop.layoutSubtreeIfNeeded()

        let tabHeight = ceil(max(basicCard.fittingSize.height, advancedCard.fittingSize.height))
        tabContainer.heightAnchor.constraint(equalToConstant: tabHeight).isActive = true
        selectTab(0)
        syncControls()

        backdrop.layoutSubtreeIfNeeded()
        created.setContentSize(NSSize(width: panelWidth, height: ceil(backdrop.fittingSize.height)))
        created.layoutIfNeeded()
        panel = created
        return created
    }

    private func buildContent() -> NSStackView {
        configureControls()

        let titleLabel = NSTextField(labelWithString: "Enable Borders")
        titleLabel.font = .systemFont(ofSize: 13, weight: .bold)
        titleLabel.textColor = .labelColor

        let badge = ExperimentalBadgeView()
        let headerSpacer = NSView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let headerRow = NSStackView(views: [titleLabel, badge, headerSpacer, enableSwitch])
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 8

        previewView.translatesAutoresizingMaskIntoConstraints = false
        previewView.heightAnchor.constraint(equalToConstant: 82).isActive = true

        let thicknessControls = NSStackView(views: [thicknessControl, thicknessReadout, thicknessStepper])
        thicknessControls.orientation = .horizontal
        thicknessControls.distribution = .fill
        thicknessControls.alignment = .centerY
        thicknessControls.spacing = 6

        let presetsStack = NSStackView(views: presetButtons)
        presetsStack.orientation = .horizontal
        presetsStack.alignment = .centerY
        presetsStack.spacing = 8
        let presetsSpacer = NSView()
        presetsSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let presetsRow = NSStackView(views: [presetsStack, presetsSpacer])
        presetsRow.orientation = .horizontal
        presetsRow.alignment = .centerY
        presetsRow.spacing = 0

        populateCard(basicCard, rows: [
            labeledRow("Thickness", thicknessControls),
            labeledRow("Accent presets", presetsRow),
            colorRow("Focused", well: focusedWell, hex: focusedHexField),
            colorRow("Unfocused", well: unfocusedWell, hex: unfocusedHexField),
        ])

        let floatingRow = NSStackView(views: [floatingPopup, floatingWidthLabel, floatingWidthStepper])
        floatingRow.orientation = .horizontal
        floatingRow.distribution = .fill
        floatingRow.alignment = .centerY
        floatingRow.spacing = 6

        populateCard(advancedCard, rows: [
            labeledRow("Floating windows", floatingRow),
            labeledRow("Single window", smartBordersPopup),
            labeledRow("Screen edges", edgeBordersPopup),
            colorRow("Inactive split", well: inactiveWell, hex: inactiveHexField),
            colorRow("Next split edge", well: indicatorWell, hex: indicatorHexField),
        ])

        tabContainer.translatesAutoresizingMaskIntoConstraints = false
        basicCard.translatesAutoresizingMaskIntoConstraints = false
        advancedCard.translatesAutoresizingMaskIntoConstraints = false
        tabContainer.addSubview(basicCard)
        tabContainer.addSubview(advancedCard)
        NSLayoutConstraint.activate([
            basicCard.topAnchor.constraint(equalTo: tabContainer.topAnchor),
            basicCard.leadingAnchor.constraint(equalTo: tabContainer.leadingAnchor),
            basicCard.trailingAnchor.constraint(equalTo: tabContainer.trailingAnchor),
            basicCard.bottomAnchor.constraint(lessThanOrEqualTo: tabContainer.bottomAnchor),

            advancedCard.topAnchor.constraint(equalTo: tabContainer.topAnchor),
            advancedCard.leadingAnchor.constraint(equalTo: tabContainer.leadingAnchor),
            advancedCard.trailingAnchor.constraint(equalTo: tabContainer.trailingAnchor),
            advancedCard.bottomAnchor.constraint(lessThanOrEqualTo: tabContainer.bottomAnchor),
        ])

        let footerSpacer = NSView()
        footerSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = NSStackView(views: [statusLabel, footerSpacer, undoButton, resetButton, doneButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 6

        let stack = NSStackView(views: [
            headerRow,
            previewView,
            tabControl,
            tabContainer,
            footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return stack
    }

    private func populateCard(_ card: InsetCardView, rows: [NSView]) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false

        for (index, row) in rows.enumerated() {
            if index > 0 {
                let divider = CardDividerView()
                stack.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            let wrapper = NSView()
            wrapper.translatesAutoresizingMaskIntoConstraints = false
            row.translatesAutoresizingMaskIntoConstraints = false
            wrapper.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: wrapper.topAnchor, constant: 7),
                row.bottomAnchor.constraint(equalTo: wrapper.bottomAnchor, constant: -7),
                row.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 12),
                row.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor, constant: -12),
                wrapper.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            ])
            stack.addArrangedSubview(wrapper)
            wrapper.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ])
    }

    private func configureControls() {
        enableSwitch.controlSize = .small
        enableSwitch.target = self
        enableSwitch.action = #selector(enableSwitchChanged)

        tabControl.segmentStyle = .rounded
        tabControl.controlSize = .regular
        tabControl.segmentDistribution = .fillEqually
        tabControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tabControl.target = self
        tabControl.action = #selector(tabChanged)

        thicknessControl.segmentStyle = .rounded
        thicknessControl.controlSize = .small
        thicknessControl.segmentDistribution = .fillEqually
        thicknessControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        thicknessControl.target = self
        thicknessControl.action = #selector(thicknessSegmentChanged)

        for label in [thicknessReadout, floatingWidthLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.alignment = .right
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        thicknessReadout.widthAnchor.constraint(equalToConstant: 32).isActive = true
        floatingWidthLabel.widthAnchor.constraint(equalToConstant: 32).isActive = true

        for (stepper, action) in [
            (thicknessStepper, #selector(thicknessStepperChanged)),
            (floatingWidthStepper, #selector(floatingWidthChanged)),
        ] {
            stepper.controlSize = .small
            stepper.minValue = 1
            stepper.maxValue = 12
            stepper.increment = 1
            stepper.valueWraps = false
            stepper.target = self
            stepper.action = action
        }

        presetButtons = Self.presets.enumerated().map { index, preset in
            let button = PresetSwatchButton(swatchColor: preset.focused.nsColor)
            button.tag = index
            button.toolTip = preset.name
            button.setAccessibilityLabel(preset.name)
            button.target = self
            button.action = #selector(presetClicked(_:))
            return button
        }

        floatingPopup.controlSize = .small
        floatingPopup.setContentHuggingPriority(.defaultLow, for: .horizontal)
        floatingPopup.addItems(withTitles: ["Match Tiled", "Off", "Custom Width"])
        floatingPopup.target = self
        floatingPopup.action = #selector(floatingStyleChanged)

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
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        for (button, action) in [
            (undoButton, #selector(undoClicked)),
            (resetButton, #selector(resetClicked)),
            (doneButton, #selector(flushAndClose)),
        ] {
            button.bezelStyle = .push
            button.controlSize = .small
            button.target = self
            button.action = action
        }
        doneButton.bezelColor = .controlAccentColor
    }

    private func labeledRow(_ title: String, _ control: NSView) -> NSStackView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.widthAnchor.constraint(equalToConstant: 104).isActive = true
        control.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let row = NSStackView(views: [label, control])
        row.orientation = .horizontal
        row.distribution = .fill
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private func colorRow(_ title: String, well: NSColorWell, hex: NSTextField) -> NSStackView {
        well.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: 48),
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

    private func selectTab(_ index: Int) {
        tabControl.selectedSegment = index
        let showAdvanced = index == 1
        basicCard.isHidden = showAdvanced
        advancedCard.isHidden = !showAdvanced
        (showAdvanced ? advancedCard : basicCard).needsLayout = true
        tabContainer.needsLayout = true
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

    private var isBordersEnabled: Bool {
        current.defaultBorder.style != .none || current.defaultFloatingBorder.style != .none
    }

    private func syncControls() {
        isSyncingControls = true
        defer { isSyncingControls = false }

        let isEnabled = isBordersEnabled
        enableSwitch.state = isEnabled ? .on : .off

        let displayedWidth = current.defaultBorder.style != .none ? max(1, current.defaultBorder.width) : lastTiledWidth
        if (1...4).contains(displayedWidth) {
            thicknessControl.selectedSegment = displayedWidth - 1
            thicknessReadout.isHidden = true
        } else {
            thicknessControl.selectedSegment = -1
            thicknessReadout.stringValue = "\(displayedWidth) pt"
            thicknessReadout.isHidden = false
        }
        let maxTiledWidth = max(12, displayedWidth)
        thicknessStepper.maxValue = Double(maxTiledWidth)
        thicknessStepper.doubleValue = Double(displayedWidth)

        for (index, button) in presetButtons.enumerated() {
            button.state = current.focused.childBorder == Self.presets[index].focused ? .on : .off
            button.isEnabled = isEnabled
            button.needsDisplay = true
        }

        let matchesTiled = current.defaultFloatingBorder == current.defaultBorder
        if matchesTiled {
            floatingPopup.selectItem(at: 0)
        } else {
            switch current.defaultFloatingBorder.style {
            case .none: floatingPopup.selectItem(at: 1)
            case .pixel, .normal: floatingPopup.selectItem(at: 2)
            }
        }
        let showFloatingWidth = !matchesTiled && current.defaultFloatingBorder.style != .none
        floatingWidthLabel.isHidden = !showFloatingWidth
        floatingWidthStepper.isHidden = !showFloatingWidth
        if showFloatingWidth {
            let maxFloatingWidth = max(12, current.defaultFloatingBorder.width)
            floatingWidthStepper.maxValue = Double(maxFloatingWidth)
            floatingWidthStepper.doubleValue = Double(min(max(current.defaultFloatingBorder.width, 1), maxFloatingWidth))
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

        let cardAlpha: CGFloat = isEnabled ? 1 : 0.45
        basicCard.alphaValue = cardAlpha
        advancedCard.alphaValue = cardAlpha
        for control: NSControl in [
            thicknessControl,
            thicknessStepper,
            focusedWell,
            unfocusedWell,
            focusedHexField,
            unfocusedHexField,
            floatingPopup,
            floatingWidthStepper,
            smartBordersPopup,
            edgeBordersPopup,
            inactiveWell,
            indicatorWell,
            inactiveHexField,
            indicatorHexField,
        ] {
            control.isEnabled = isEnabled
        }

        previewView.customization = current
        undoButton.isEnabled = current != baseline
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

        let patchedText = BorderConfigPatcher.patch(baselineLoaded.text, path: baselineLoaded.path, from: baseline, to: current)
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
        statusLabel.stringValue = saved ? savedStatusText : "Could not save"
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
        if next == current {
            syncControls()
        } else {
            applyChange(next)
        }
    }

    private func setTiledWidth(_ width: Int) {
        guard width != current.defaultBorder.width || current.defaultBorder.style == .none else { return }
        var next = current
        let floatingMatched = current.defaultFloatingBorder == current.defaultBorder
        if next.defaultBorder.style == .none { next.defaultBorder.style = .pixel }
        next.defaultBorder.width = width
        if floatingMatched { next.defaultFloatingBorder = next.defaultBorder }
        applyChange(next)
    }

    @objc private func enableSwitchChanged() {
        guard !isSyncingControls else { return }
        var next = current
        if enableSwitch.state == .on {
            let width = current.defaultBorder.width > 0 ? current.defaultBorder.width : lastTiledWidth
            next.defaultBorder = BorderSetting(style: .pixel, width: max(1, width))
            if current.defaultFloatingBorder == current.defaultBorder {
                next.defaultFloatingBorder = next.defaultBorder
            }
        } else {
            deactivateColorWells()
            next.defaultBorder = BorderSetting(style: .none, width: 0)
            next.defaultFloatingBorder = BorderSetting(style: .none, width: 0)
        }
        applyChange(next)
    }

    @objc private func tabChanged() {
        selectTab(tabControl.selectedSegment)
    }

    @objc private func thicknessSegmentChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
        let selected = thicknessControl.selectedSegment
        guard (0..<4).contains(selected) else { return }
        setTiledWidth(selected + 1)
    }

    @objc private func thicknessStepperChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
        setTiledWidth(max(1, Int(thicknessStepper.doubleValue.rounded())))
    }

    @objc private func presetClicked(_ sender: NSButton) {
        guard !isSyncingControls,
              isBordersEnabled,
              Self.presets.indices.contains(sender.tag)
        else { return }
        let preset = Self.presets[sender.tag]
        var next = current
        next.focused.childBorder = preset.focused
        next.unfocused.childBorder = preset.unfocused
        next.unfocused.indicator = preset.unfocused
        applyChange(next)
    }

    @objc private func hexFieldSubmitted(_ sender: NSTextField) {
        guard !isSyncingControls else { return }
        applyHexInput(from: sender)
    }

    @objc private func floatingStyleChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
        var next = current
        switch floatingPopup.indexOfSelectedItem {
        case 0:
            next.defaultFloatingBorder = next.defaultBorder
        case 1:
            next.defaultFloatingBorder = BorderSetting(style: .none, width: 0)
        default:
            let width = current.defaultFloatingBorder.width > 0 ? current.defaultFloatingBorder.width : lastFloatingWidth
            next.defaultFloatingBorder = BorderSetting(style: .pixel, width: max(1, width))
        }
        applyChange(next)
    }

    @objc private func floatingWidthChanged() {
        guard !isSyncingControls,
              current.defaultFloatingBorder.style != .none
        else { return }
        var next = current
        next.defaultFloatingBorder.width = max(1, Int(floatingWidthStepper.doubleValue.rounded()))
        applyChange(next)
    }

    @objc private func focusedColorChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
        var next = current
        next.focused.childBorder = ringColor(focusedWell.color)
        applyChange(next)
    }

    @objc private func unfocusedColorChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
        let color = ringColor(unfocusedWell.color)
        var next = current
        next.unfocused.childBorder = color
        next.unfocused.indicator = color
        applyChange(next)
    }

    @objc private func inactiveColorChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
        let color = ringColor(inactiveWell.color)
        var next = current
        next.focusedInactive.childBorder = color
        next.focusedInactive.indicator = color
        applyChange(next)
    }

    @objc private func indicatorColorChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
        var next = current
        next.focused.indicator = ringColor(indicatorWell.color)
        applyChange(next)
    }

    @objc private func smartBordersChanged() {
        guard !isSyncingControls, isBordersEnabled else { return }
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
        guard !isSyncingControls, isBordersEnabled else { return }
        var next = current
        switch edgeBordersPopup.indexOfSelectedItem {
        case 1: next.hideEdgeBorders = .vertical
        case 2: next.hideEdgeBorders = .horizontal
        case 3: next.hideEdgeBorders = .both
        default: next.hideEdgeBorders = .none
        }
        applyChange(next)
    }

    @objc private func undoClicked() {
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

private final class ExperimentalBadgeView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        let label = NSTextField(labelWithString: "Experimental")
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = .systemYellow
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 7),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    override func updateLayer() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.16).cgColor
            layer.borderColor = NSColor.systemYellow.withAlphaComponent(0.4).cgColor
            layer.borderWidth = 1
        }
    }
}

private final class InsetCardView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func updateLayer() {
        guard let layer else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer.cornerRadius = 8
        layer.borderWidth = 1
        if isDark {
            layer.backgroundColor = NSColor.white.withAlphaComponent(0.045).cgColor
            layer.borderColor = NSColor.white.withAlphaComponent(0.10).cgColor
        } else {
            layer.backgroundColor = NSColor.white.withAlphaComponent(0.6).cgColor
            layer.borderColor = NSColor.black.withAlphaComponent(0.10).cgColor
        }
    }
}

private final class CardDividerView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 1).isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func updateLayer() {
        guard let layer else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        }
    }
}

private final class PresetSwatchButton: NSButton {
    let swatchColor: NSColor

    init(swatchColor: NSColor) {
        self.swatchColor = swatchColor
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        setButtonType(.momentaryPushIn)
        isBordered = false
        title = ""
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 24),
            heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let swatchRect = bounds.insetBy(dx: 4, dy: 4)

        context.saveGState()
        context.setFillColor(swatchColor.cgColor)
        context.fillEllipse(in: swatchRect)

        context.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.24).cgColor)
        context.setLineWidth(1)
        context.strokeEllipse(in: swatchRect.insetBy(dx: 0.5, dy: 0.5))

        if state == .on {
            context.setStrokeColor(NSColor.controlAccentColor.cgColor)
            context.setLineWidth(2)
            context.strokeEllipse(in: bounds.insetBy(dx: 1.5, dy: 1.5))
        }
        context.restoreGState()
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

        let topColor = NSColor(srgbRed: 0.14, green: 0.16, blue: 0.21, alpha: 1).cgColor
        let bottomColor = NSColor(srgbRed: 0.10, green: 0.12, blue: 0.16, alpha: 1).cgColor
        if let gradient = CGGradient(
            colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [topColor, bottomColor] as CFArray,
            locations: [0, 1]
        ) {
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
            outerRight: false
        )
        drawWindow(
            in: context,
            rect: rightRect,
            title: "Unfocused",
            colors: customization.unfocused,
            indicatorRight: false,
            outerLeft: false,
            outerRight: true
        )

        if customization.defaultBorder.style == .none && customization.defaultFloatingBorder.style == .none {
            context.setFillColor(NSColor.black.withAlphaComponent(0.42).cgColor)
            context.fill(bounds)

            let pillWidth: CGFloat = 112
            let pillHeight: CGFloat = 22
            let pillRect = CGRect(
                x: (bounds.width - pillWidth) / 2,
                y: (bounds.height - pillHeight) / 2,
                width: pillWidth,
                height: pillHeight
            )
            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillHeight / 2, cornerHeight: pillHeight / 2, transform: nil)
            context.setFillColor(NSColor(srgbRed: 0.10, green: 0.11, blue: 0.14, alpha: 0.85).cgColor)
            context.addPath(pillPath)
            context.fillPath()
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
            context.setLineWidth(1)
            context.addPath(pillPath)
            context.strokePath()

            let labelRect = CGRect(x: pillRect.minX, y: pillRect.minY + 4, width: pillRect.width, height: 14)
            drawText("Borders are off", in: labelRect, color: NSColor.white.withAlphaComponent(0.9), size: 11, weight: .medium)
        }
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
        outerRight: Bool
    ) {
        let style = customization.defaultBorder.style
        let baseWidth = style == .none ? 0 : min(CGFloat(max(0, customization.defaultBorder.width)), 8)
        let hideEdges = customization.hideEdgeBorders
        let hideHorizontal = hideEdges == .horizontal || hideEdges == .both
        let hideVertical = hideEdges == .vertical || hideEdges == .both

        let topWidth = hideHorizontal ? 0 : baseWidth
        let bottomWidth = hideHorizontal ? 0 : baseWidth
        let leftWidth = (hideVertical && outerLeft) ? 0 : baseWidth
        let rightWidth = (hideVertical && outerRight) ? 0 : baseWidth

        let innerRadius: CGFloat = 6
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

        context.setFillColor(NSColor(srgbRed: 0.21, green: 0.22, blue: 0.25, alpha: 1).cgColor)
        context.fill(innerRect)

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
        let labelColor = NSColor.white.withAlphaComponent(indicatorRight ? 0.9 : 0.55)
        drawText(title, in: labelRect, color: labelColor, size: 9.5, weight: indicatorRight ? .medium : .regular)
        context.restoreGState()
    }

    private func drawText(_ text: String, in rect: CGRect, color: NSColor, size: CGFloat, weight: NSFont.Weight) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        NSAttributedString(string: text, attributes: attributes).draw(in: rect)
    }
}
