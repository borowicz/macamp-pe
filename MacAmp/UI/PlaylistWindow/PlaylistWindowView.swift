import UniformTypeIdentifiers
import Cocoa
import Foundation

/// Playlist window view featuring resizable frame (25x29 grid step increments),
/// authentic PLEDIT.BMP skinned frame decoration, track selection, scrollbar,
/// ADD/REM/SEL/MISC/LIST bottom toolbar menus, total running time display, and windowshade mode.
public class PlaylistWindowView: WinampControlView {
    public let playlist: PlaylistModel
    
    // MARK: - Titlebar Buttons
    public private(set) var closeButton: SkinButton!
    public private(set) var shadeButton: SkinButton!
    
    // MARK: - Bottom Toolbar Buttons
    public private(set) var addButton: SkinButton!
    public private(set) var remButton: SkinButton!
    public private(set) var selButton: SkinButton!
    public private(set) var miscButton: SkinButton!
    public private(set) var listButton: SkinButton!
    public internal(set) var activePopupMenu: SkinnedPopupMenuView?
    
    // MARK: - Bottom Right Mini Transport & Scroll Buttons
    public private(set) var plPrevButton: SkinButton!
    public private(set) var plPlayButton: SkinButton!
    public private(set) var plPauseButton: SkinButton!
    public private(set) var plStopButton: SkinButton!
    public private(set) var plNextButton: SkinButton!
    public private(set) var plEjectButton: SkinButton!
    public private(set) var plScrollUpButton: SkinButton!
    public private(set) var plScrollDownButton: SkinButton!
    
    // MARK: - Playback & Scroll State
    public var currentTime: TimeInterval = 0 {
        didSet {
            if Int(oldValue) != Int(currentTime) { invalidateMiniTime() }
        }
    }
    public var status: PlayerStatus = .stopped {
        didSet { if oldValue != status { invalidateMiniTime() } }
    }
    public var isBlinkVisible: Bool = true {
        didSet { if oldValue != isBlinkVisible { invalidateMiniTime() } }
    }
    
    /// The mini time display in the bottom bar is the only part that depends on time/status/blink.
    private func invalidateMiniTime() {
        guard !isShadeMode else {
            needsDisplay = true
            return
        }
        let botY = bounds.height - AppConstants.Playlist.Layout.bottomBarHeight
        let origin = CGPoint(x: bounds.width - AppConstants.Playlist.Layout.miniTimeOffsetFromRight,
                             y: botY + AppConstants.Playlist.Layout.miniTimeYOffsetFromBottom)
        setNeedsDisplay(NSRect(x: origin.x - 1, y: origin.y - 1, width: 34, height: 9))
    }
    var scrollOffset: Int = 0
    var pendingScrollRows: CGFloat = 0
    var prefetchedRows: [Int] = []
    var isDraggingScrollThumb: Bool = false
    var selectionAnchorIndex: Int? = nil
    /// Row the keyboard cursor is on (last clicked or arrowed-to row); drives arrows, Shift+arrows and Enter.
    var cursorIndex: Int? = nil
    var dropInsertionIndex: Int? = nil
    
    public var isShadeMode: Bool = false {
        didSet {
            updateLayoutForShadeMode()
            layoutButtons()
            clampScrollOffset()
            applySkinCursorNames()
            needsDisplay = true
            for sub in subviews {
                sub.needsDisplay = true
            }
        }
    }
    
    func clampScrollOffset() {
        scrollOffset = max(0, min(scrollOffset, max(0, playlist.tracks.count - visibleRowCount())))
    }

    func scroll(to offset: Int) {
        let previous = scrollOffset
        scrollOffset = offset
        clampScrollOffset()
        if scrollOffset != previous { setNeedsDisplay(scrollableRect) }
    }
    
    // Callbacks to PlayerCoordinator
    public var onToggleShade: (() -> Void)?
    public var onClose: (() -> Void)?
    public var onPlayTrack: ((TrackItem) -> Void)?
    public var onAddFiles: (() -> Void)?
    public var onPlay: (() -> Void)?
    public var onPause: (() -> Void)?
    public var onStop: (() -> Void)?
    public var onPrevious: (() -> Void)?
    public var onNext: (() -> Void)?
    public var onEject: (() -> Void)?
    
    public init(playlist: PlaylistModel) {
        self.playlist = playlist
        super.init(frame: NSRect(x: 0, y: 0, width: AppConstants.Window.width, height: AppConstants.Window.height))
        setupControls()
        registerForDraggedTypes([.fileURL])
    }
    
    /// Overridable for tests; defaults to PlayerCoordinator.handleFilesDroppedInPlaylist.
    public var onFilesDropped: (([URL], Int) -> Void)?
    
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    private func setupControls() {
        // 1. TitleBar buttons (Close at right - 11, Shade at right - 20)
        // Background plTopRight already draws the unpressed icons; SkinButton only draws when pressed.
        closeButton = SkinButton(normal: nil, pressed: SpriteCatalog.plClosePressed) { [weak self] in
            self?.onClose?()
        }
        addSubview(closeButton)
        
        shadeButton = SkinButton(normal: nil, pressed: SpriteCatalog.plShadePressed) { [weak self] in
            self?.onToggleShade?()
        }
        addSubview(shadeButton)
        
        // 2. Bottom Toolbar Buttons
        // plBottomLeft and plBottomRight background already draw [+ ADD], [- REM], [SEL], [MISC], [LIST OPTS].
        // SkinButtons are transparent click targets showing their authentic pressed sprite on mouseDown.
        addButton = SkinButton(normal: nil, pressed: SpriteCatalog.plAddPressed) { [weak self] in
            self?.showAddMenu()
        }
        addSubview(addButton)
        
        remButton = SkinButton(normal: nil, pressed: SpriteCatalog.plRemovePressed) { [weak self] in
            self?.showRemMenu()
        }
        addSubview(remButton)
        
        selButton = SkinButton(normal: nil, pressed: SpriteCatalog.plSelectPressed) { [weak self] in
            self?.showSelMenu()
        }
        addSubview(selButton)
        
        miscButton = SkinButton(normal: nil, pressed: SpriteCatalog.plMiscPressed) { [weak self] in
            self?.showMiscMenu()
        }
        addSubview(miscButton)
        
        listButton = SkinButton(normal: nil, pressed: SpriteCatalog.plListPressed) { [weak self] in
            self?.showListMenu()
        }
        addSubview(listButton)
        applyMenuButtonMode()
        
        // 3. Mini Transport Buttons in Bottom Bar
        plPrevButton = SkinButton { [weak self] in self?.onPrevious?() }
        plPrevButton.isShadeButton = true
        addSubview(plPrevButton)
        
        plPlayButton = SkinButton { [weak self] in self?.onPlay?() }
        plPlayButton.isShadeButton = true
        addSubview(plPlayButton)
        
        plPauseButton = SkinButton { [weak self] in self?.onPause?() }
        plPauseButton.isShadeButton = true
        addSubview(plPauseButton)
        
        plStopButton = SkinButton { [weak self] in self?.onStop?() }
        plStopButton.isShadeButton = true
        addSubview(plStopButton)
        
        plNextButton = SkinButton { [weak self] in self?.onNext?() }
        plNextButton.isShadeButton = true
        addSubview(plNextButton)
        
        plEjectButton = SkinButton { [weak self] in self?.onEject?() }
        plEjectButton.isShadeButton = true
        addSubview(plEjectButton)
        
        // 4. Scroll Buttons in Bottom Right
        plScrollUpButton = SkinButton { [weak self] in self?.scrollByPages(-1) }
        plScrollUpButton.isShadeButton = true
        addSubview(plScrollUpButton)
        
        plScrollDownButton = SkinButton { [weak self] in self?.scrollByPages(1) }
        plScrollDownButton.isShadeButton = true
        addSubview(plScrollDownButton)
        
        layoutButtons()
    }
    
    public override func layout() {
        super.layout()
        layoutButtons()
    }
    
    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutButtons()
        needsDisplay = true
    }
    
    public override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        layoutButtons()
    }
    
    public func scrollByPages(_ direction: Int) {
        scroll(to: scrollOffset + 4 * direction)
    }
    
    /// Positions titlebar and toolbar buttons relative to current dynamic window dimensions
    private func layoutButtons() {
        if let cur = activePopupMenu {
            cur.close()
            activePopupMenu = nil
        }
        
        typealias Layout = AppConstants.Playlist.Layout
        
        closeButton.frame = NSRect(
            x: bounds.width - Layout.closeButtonOffsetFromRight,
            y: Layout.topButtonY,
            width: Layout.topButtonSize,
            height: Layout.topButtonSize
        )
        shadeButton.frame = NSRect(
            x: bounds.width - Layout.shadeButtonOffsetFromRight,
            y: Layout.topButtonY,
            width: Layout.topButtonSize,
            height: Layout.topButtonSize
        )
        
        let bottomY = bounds.height - Layout.bottomBarHeight
        let btnY = bottomY + Layout.buttonYOffsetFromBottom
        let btnW = Layout.buttonWidth
        let btnH = Layout.buttonHeight
        
        addButton.frame = NSRect(x: Layout.addX, y: btnY, width: btnW, height: btnH)
        remButton.frame = NSRect(x: Layout.remX, y: btnY, width: btnW, height: btnH)
        selButton.frame = NSRect(x: Layout.selX, y: btnY, width: btnW, height: btnH)
        miscButton.frame = NSRect(x: Layout.miscX, y: btnY, width: btnW, height: btnH)
        listButton.frame = NSRect(x: bounds.width - Layout.listXOffsetFromRight, y: btnY, width: btnW, height: btnH)
        
        // Mini transport action buttons (botY + 22)
        let actionY = bottomY + Layout.actionButtonsYOffsetFromBottom
        let aW = Layout.actionButtonWidth
        let aH = Layout.actionButtonHeight
        plPrevButton?.frame = NSRect(x: bounds.width - Layout.actionPrevXOffsetFromRight, y: actionY, width: aW, height: aH)
        plPlayButton?.frame = NSRect(x: bounds.width - Layout.actionPlayXOffsetFromRight, y: actionY, width: aW, height: aH)
        plPauseButton?.frame = NSRect(x: bounds.width - Layout.actionPauseXOffsetFromRight, y: actionY, width: aW, height: aH)
        plStopButton?.frame = NSRect(x: bounds.width - Layout.actionStopXOffsetFromRight, y: actionY, width: aW, height: aH)
        plNextButton?.frame = NSRect(x: bounds.width - Layout.actionNextXOffsetFromRight, y: actionY, width: aW, height: aH)
        plEjectButton?.frame = NSRect(x: bounds.width - Layout.actionEjectXOffsetFromRight, y: actionY, width: aW, height: aH)
        
        // Scroll buttons
        let sW = Layout.scrollButtonWidth
        let sH = Layout.scrollButtonHeight
        let sX = bounds.width - Layout.scrollButtonOffsetFromRight
        plScrollUpButton?.frame = NSRect(x: sX, y: bottomY + Layout.scrollUpYOffsetFromBottom, width: sW, height: sH)
        plScrollDownButton?.frame = NSRect(x: sX, y: bottomY + Layout.scrollDownYOffsetFromBottom, width: sW, height: sH)
    }
    
    private func updateLayoutForShadeMode() {
        if let cur = activePopupMenu {
            cur.close()
            activePopupMenu = nil
        }
        
        let isFull = !isShadeMode
        addButton.isHidden = !isFull
        remButton.isHidden = !isFull
        selButton.isHidden = !isFull
        miscButton.isHidden = !isFull
        listButton.isHidden = !isFull
        plPrevButton?.isHidden = !isFull
        plPlayButton?.isHidden = !isFull
        plPauseButton?.isHidden = !isFull
        plStopButton?.isHidden = !isFull
        plNextButton?.isHidden = !isFull
        plEjectButton?.isHidden = !isFull
        plScrollUpButton?.isHidden = !isFull
        plScrollDownButton?.isHidden = !isFull
        
        shadeButton.normalSlice = nil
        shadeButton.pressedSlice = isShadeMode ? SpriteCatalog.plExpandPressed : SpriteCatalog.plShadePressed
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applySkinCursorNames()
    }

    /// Non-overlapping zones: title bar, list, scrollbar, bottom bar, resize grip
    public override func skinCursorZones() -> [(rect: NSRect, name: String)] {
        let grip = resizeGripRect
        if isShadeMode {
            return [(NSRect(x: 0, y: 0, width: grip.minX, height: bounds.height), "PWSNORM"), (grip, "PWSSIZE")]
        }
        let topH = AppConstants.Playlist.Layout.topBarHeight
        let botH = AppConstants.Playlist.Layout.bottomBarHeight
        let scroll = scrollTrackRect
        let bottomY = bounds.height - botH
        return [
            (NSRect(x: 0, y: 0, width: bounds.width, height: topH), "PTBAR"),
            (NSRect(x: 0, y: topH, width: scroll.minX, height: scroll.height), "PNORMAL"),
            (scroll, "PVSCROLL"),
            (NSRect(x: 0, y: bottomY, width: grip.minX, height: botH), "PNORMAL"),
            (NSRect(x: grip.minX, y: bottomY, width: grip.width, height: max(0, grip.minY - bottomY)), "PNORMAL"),
            (grip, "PSIZE")
        ]
    }
}
