import Cocoa
import Foundation
import AVFoundation
import CoreMedia
import Network
import UniformTypeIdentifiers
import SwiftUI
import CGoom
@testable import MacAmp

func interfaceTests() {
    testGroup("Minibrowser URL boundary") {
        assertEqual(BrowserController.address(from: "https://example.com")?.absoluteString, "https://example.com", "HTTPS address accepted")
        assertEqual(BrowserController.address(from: "example.com")?.absoluteString, "https://example.com", "Bare host defaults to HTTPS")
        assertTrue(BrowserController.address(from: "file:///etc/passwd") == nil, "Local file URLs are not accepted")
        assertTrue(BrowserController.address(from: "javascript:alert(1)") == nil, "Non-web schemes are not accepted")
    }

    // 8. ClutterBar (O, A, I, D, V) Controls Tests
    testGroup("ClutterBar 100% (O, A, I, D, V) Controls") {
        typealias Layout = AppConstants.MainWindow.Layout

        // 1. Verify layout geometry
        assertEqual(Layout.clutterBarBg, NSRect(x: 10, y: 22, width: 8, height: 43), "clutterBarBg rect")
        assertEqual(Layout.clutterOptionsButton, NSRect(x: 10, y: 25, width: 8, height: 8), "clutterOptionsButton rect")
        assertEqual(Layout.clutterAlwaysOnTopButton, NSRect(x: 10, y: 33, width: 8, height: 7), "clutterAlwaysOnTopButton rect")
        assertEqual(Layout.clutterFileInfoButton, NSRect(x: 10, y: 40, width: 8, height: 7), "clutterFileInfoButton rect")
        assertEqual(Layout.clutterDoubleSizeButton, NSRect(x: 10, y: 47, width: 8, height: 8), "clutterDoubleSizeButton rect")
        assertEqual(Layout.clutterVisualizerButton, NSRect(x: 10, y: 55, width: 8, height: 7), "clutterVisualizerButton rect")

        // 2. Verify MainWindowView subviews & initial states
        let mainView = MainWindowView()
        assertTrue(mainView.clutterOptionsButton != nil, "clutterOptionsButton exists")
        assertTrue(mainView.alwaysOnTopButton != nil, "alwaysOnTopButton exists")
        assertTrue(mainView.clutterFileInfoButton != nil, "clutterFileInfoButton exists")
        assertTrue(mainView.doubleSizeButton != nil, "doubleSizeButton exists")
        assertTrue(mainView.clutterVisualizerButton != nil, "clutterVisualizerButton exists")

        // Normal mode: all 5 are visible
        assertTrue(!mainView.clutterOptionsButton.isHidden, "Options visible in normal mode")
        assertTrue(!mainView.alwaysOnTopButton.isHidden, "AlwaysOnTop visible in normal mode")
        assertTrue(!mainView.clutterFileInfoButton.isHidden, "FileInfo visible in normal mode")
        assertTrue(!mainView.doubleSizeButton.isHidden, "DoubleSize visible in normal mode")
        assertTrue(!mainView.clutterVisualizerButton.isHidden, "Visualizer button visible in normal mode")

        // Shade mode: all 5 must be hidden
        mainView.isShadeMode = true
        assertTrue(mainView.clutterOptionsButton.isHidden, "Options hidden in shade mode")
        assertTrue(mainView.alwaysOnTopButton.isHidden, "AlwaysOnTop hidden in shade mode")
        assertTrue(mainView.clutterFileInfoButton.isHidden, "FileInfo hidden in shade mode")
        assertTrue(mainView.doubleSizeButton.isHidden, "DoubleSize hidden in shade mode")
        assertTrue(mainView.clutterVisualizerButton.isHidden, "Visualizer button hidden in shade mode")

        // 3. Test Visualizer Mode Cycling
        mainView.visualizer.mode = .spectrum
        assertEqual(mainView.visualizer.mode.next, .oscilloscope, "Spectrum -> Oscilloscope")
        assertEqual(VisualizerMode.oscilloscope.next, .off, "Oscilloscope -> Off")
        assertEqual(VisualizerMode.off.next, .spectrum, "Off -> Spectrum")
    }

    testGroup("TrueType Title Fits the LCD") {
        let state = PersistenceManager.shared.state
        defer {
            PersistenceManager.shared.state.marqueeFontMode = state.marqueeFontMode
            PersistenceManager.shared.state.desktopFontSize = state.desktopFontSize
            PersistenceManager.shared.state.desktopFontFamily = state.desktopFontFamily
        }
        PersistenceManager.shared.state.marqueeFontMode = .bitmap
        assertEqual(MarqueeView.preferredFrame.height, 6, "Bitmap font keeps the 6 px TEXT.BMP row")
        PersistenceManager.shared.state.marqueeFontMode = .desktop
        assertEqual(MarqueeView.preferredFrame, NSRect(x: 112, y: 24, width: 152, height: 12), "TrueType uses the whole LCD box")
        PersistenceManager.shared.state.desktopFontFamily = "Helvetica"
        let marquee = MarqueeView()
        marquee.fontSettingsChanged()
        for size in [8.0, 10.0, 14.0] {
            PersistenceManager.shared.state.desktopFontSize = size
            let font = marquee.trueTypeFont()
            assertTrue(font.ascender - font.descender <= marquee.bounds.height - 1, "\(Int(size)) pt: whole letters fit (glyph box \(font.ascender - font.descender) in \(marquee.bounds.height))")
        }
        PersistenceManager.shared.state.desktopFontSize = 8
        assertEqual(marquee.trueTypeFont().pointSize, 8, "A size that fits is not shrunk")
        marquee.scrollOffset = 30
        marquee.fontSettingsChanged()
        assertEqual(marquee.scrollOffset, 0, "A font change redraws the title from its beginning")
    }

    testGroup("Marquee Loops With *** Separator") {
        let mode = PersistenceManager.shared.state.marqueeFontMode
        defer { PersistenceManager.shared.state.marqueeFontMode = mode }
        PersistenceManager.shared.state.marqueeFontMode = .bitmap
        let marquee = MarqueeView()
        marquee.fontSettingsChanged()
        marquee.text = "1. DJ Mike Llama - Llama Whippin' Intro (0:05)"
        assertEqual(marquee.loopText, "1. DJ Mike Llama - Llama Whippin' Intro (0:05)  ***  ", "One round is the title and the Winamp separator")
        assertEqual(marquee.loopWidth(), CGFloat(marquee.loopText.count) * AppConstants.Font.charWidth, "The next copy trails by the title plus separator")
        marquee.scrollOffset = 40
        marquee.isScrollingActive = false
        assertEqual(marquee.scrollOffset, 40, "A hidden window keeps the scroll position")
    }

    testGroup("Status Bar Menu Title") {
        let font = [NSAttributedString.Key.font: NSFont.menuFont(ofSize: 0)]
        let long = "▶ Шок видео! Гитара с одной наклейкой! Эксклюзив (нет) 2016 год [cdJzZETdxYY]"
        let cut = StatusBarManager.truncated(long, toWidth: 300)
        assertTrue(cut.hasSuffix("…") && cut.hasPrefix("▶ Шок видео!"), "Long title is cut at the end (\(cut))")
        assertTrue((cut as NSString).size(withAttributes: font).width <= 300, "Cut title fits the width")
        assertEqual(StatusBarManager.truncated("▶ Кино - Кукушка", toWidth: 300), "▶ Кино - Кукушка", "Short title unchanged")
        let clock = Date()
        let huge = StatusBarManager.truncated(String(repeating: "Кукушка ", count: 20_000), toWidth: StatusBarManager.dockTitleWidth)
        assertTrue(huge.hasSuffix("…") && (huge as NSString).size(withAttributes: font).width <= StatusBarManager.dockTitleWidth
                   && Date().timeIntervalSince(clock) < 1, "A 160 000-character tag is cut at once (\(Date().timeIntervalSince(clock)) s)")

        // In the menu bar menu a long title scrolls instead; a short one stands still and keeps the menu narrow
        let title = MenuTitleView()
        title.show(prefix: "▶ ", name: "Шок видео! Гитара с одной наклейкой! Эксклюзив (нет) 2016 год [cdJzZETdxYY]")
        assertTrue(title.scrolls, "Long title scrolls")
        assertEqual(title.frame.width, 300 + 2 * MenuTitleView.inset, "And takes the fixed width")
        title.offset = 40
        title.show(prefix: "❚❚ ", name: "Шок видео! Гитара с одной наклейкой! Эксклюзив (нет) 2016 год [cdJzZETdxYY]")
        assertEqual(title.offset, 40, "Pausing does not restart the scroll")
        title.show(prefix: "▶ ", name: "Кино - Кукушка")
        assertTrue(!title.scrolls && title.offset == 0 && title.frame.width < 200, "Short title stands still (\(title.frame.width))")
    }

    testGroup("ID3v1 '?' Placeholders") {
        var meta = AudioFileMetadata(url: URL(fileURLWithPath: "/tmp/Дилер.mp3"))
        meta.id3v2.title = "Дилер"
        meta.id3v2.album = "Не в фокусе"
        meta.id3v2.trackNumber = "1/10"
        meta.id3v1.hasTag = true
        meta.id3v1.title = "?????"           // what that file's v1 tag holds
        meta.id3v1.album = "?? ? ??????"
        meta.id3v1.artist = "Dolphin"
        meta.id3v1.year = "1997"
        meta.copyFromID3v1()
        assertEqual(meta.id3v2.title, "Дилер", "'?????' doesn't overwrite the real title")
        assertEqual(meta.id3v2.album, "Не в фокусе", "'?? ? ??????' doesn't overwrite the real album")
        assertEqual(meta.id3v2.artist, "Dolphin", "Real v1 text is still copied")
        assertEqual(meta.id3v2.year, "1997", "Year copied")
        assertEqual(meta.id3v2.trackNumber, "1/10", "Track 0 in v1 keeps the v2 track")
    }

    testGroup("Winamp 2.95 Menus and Shortcuts") {
        let c = PlayerCoordinator.shared
        if c.mainView == nil { c.start() }
        func titles(_ menu: NSMenu) -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }
        func sub(_ menu: NSMenu, _ title: String) -> NSMenu { menu.items.first { $0.title == title }!.submenu! }
        @MainActor func key(_ chars: String, _ mods: NSEvent.ModifierFlags, keyCode: UInt16 = 0) -> Bool {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil,
                                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)!
            return c.handleKeyDown(event)
        }

        // Order and names as in docs/UI-screens/menu*.png
        let menu = c.buildWinampMenu()
        assertEqual(titles(menu), ["MacAmp...", "-", "Play", "View file info", "Bookmarks", "-", "Main Window", "Playlist Editor", "Equalizer",
                                   "Library", "Minibrowser", "Video", "-", "Options", "Playback", "Visualization", "Skins", "-", "Exit"], "Main menu order")
        assertEqual(Array(titles(sub(menu, "Play")).prefix(4)), ["File...", "Location...", "Directory...", "-"], "Play menu")
        assertTrue(titles(sub(menu, "Play")).contains("Bookmark"), "Play ▸ Bookmark")
        assertEqual(titles(sub(menu, "Options")), ["Preferences...", "Skins", "-", "Time elapsed (⌃T toggles)", "Time remaining (⌃T toggles)", "-",
                                                   "Always On Top", "Double Size", "EasyMove", "-", "Repeat", "Shuffle", "-", "Audio Output"],
                    "Options menu (Audio Output = MacAmp addition at the end)")
        assertEqual(titles(sub(menu, "Playback")), ["Previous", "Play", "Pause", "Stop", "Next", "-", "Stop w/ fadeout", "Stop after current",
                                                    "Back 5 seconds", "Fwd 5 seconds", "Start of list", "10 tracks back", "10 tracks fwd", "-",
                                                    "Jump to time", "Jump to file"], "Playback menu")
        assertEqual(titles(sub(menu, "Visualization")), ["Visualization options...", "-", "Start/Stop plug-in", "Configure plug-in...", "Select plug-in..."], "Visualization menu")
        let skins = titles(sub(menu, "Skins"))
        assertEqual(Array(skins.prefix(3)), ["Skin Browser...", "-", "<Base Skin>"], "Skins menu starts like 2.95")
        assertTrue(skins.contains("<< Get more skins! >>"), "Get more skins")
        let mainWindowItem = menu.items.first { $0.title == "Main Window" }!
        assertEqual(mainWindowItem.keyEquivalent, "w", "Main Window shows ⌥W")
        assertEqual(mainWindowItem.keyEquivalentModifierMask, [.option], "Main Window shows ⌥W")

        // Shortcuts shown in the menu work with the menu closed
        let mode = c.mainView.timeDisplay.mode
        assertTrue(key("t", [.control]), "⌃T handled")
        assertTrue(c.mainView.timeDisplay.mode != mode, "⌃T toggles elapsed / remaining")
        _ = key("t", [.control])
        let easy = PersistenceManager.shared.state.easyMove
        assertTrue(key("e", [.control]) && PersistenceManager.shared.state.easyMove != easy, "⌃E toggles EasyMove")
        _ = key("e", [.control])
        let eqOn = c.mainView.eqToggle.isOn
        assertTrue(key("g", [.option]) && c.mainView.eqToggle.isOn != eqOn, "⌥G toggles the equalizer")
        _ = key("g", [.option])
        assertTrue(key("w", [.option]) && c.mainWindow.isVisible == false, "⌥W hides the main window")
        assertTrue(key("w", [.option]) && c.mainWindow.isVisible, "⌥W shows it again")

        // ⌃A: every window but the playlist editor; ⌃⌥A: the playlist editor alone
        let onTop = (c.persistence.state.isAlwaysOnTop, c.persistence.state.playlistAlwaysOnTopStorage)
        defer {
            c.persistence.state.playlistAlwaysOnTopStorage = onTop.1
            c.setAlwaysOnTop(onTop.0)
        }
        c.setAlwaysOnTop(false)
        c.persistence.state.playlistAlwaysOnTopStorage = false
        assertTrue(key("a", [.control, .option]) && c.plWindow.level == .floating && c.mainWindow.level == .normal,
                   "⌃⌥A puts only the playlist editor on top")
        assertTrue(key("a", [.control]) && c.mainWindow.level == .floating && c.eqWindow.level == .floating,
                   "⌃A puts the other windows on top")
        assertTrue(key("a", [.control]) && c.mainWindow.level == .normal && c.plWindow.level == .floating,
                   "and leaves the playlist editor's own setting alone")

        // Start of list, 10 tracks back / fwd (clamped at the ends)
        let wav = try makeTestWAV(named: "menu-jump.wav", seconds: 3.0)
        let saved = c.playlist.tracks
        defer { c.audioEngine.stop(); c.playlist.clear(); c.playlist.add(tracks: saved) }
        c.playlist.clear()
        c.playlist.add(tracks: (0..<15).map { TrackItem(url: wav, title: "t\($0)", duration: 3) })
        c.playlist.currentIndex = 3
        c.handleTenTracksForward()
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 13 }, timeout: 3), "10 tracks fwd: 3 -> 13")
        c.handleTenTracksForward()
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 14 }, timeout: 3), "10 tracks fwd stops at the last track")
        c.handleTenTracksBack()
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 4 }, timeout: 3), "10 tracks back: 14 -> 4")
        assertTrue(key("z", [.control]), "⌃Z handled")
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 0 }, timeout: 3), "⌃Z: start of list")

        // Winamp: every transport action scrolls the playlist back to the playing track, wherever the user scrolled
        c.playlist.add(tracks: (15..<300).map { TrackItem(url: wav, title: "t\($0)", duration: 3) })
        let list = c.plView!
        c.handleNext()
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 1 && c.audioEngine.status == .playing }, timeout: 3), "Next plays track 1")
        for (name, action) in [("Next", c.handleNext), ("Pause", c.handlePause), ("Stop", c.handleStop), ("Play", c.handlePlay)] {
            list.scrollToTrack(299, centered: false)
            assertTrue(!list.isTrackVisible(c.playlist.currentIndex ?? 0), "\(name): scrolled away from the playing track")
            action()
            assertTrue(spinRunLoop(until: { list.isTrackVisible(c.playlist.currentIndex ?? -1) }, timeout: 3),
                       "\(name) brings the playing track back into view")
        }
        // On screen the list stays put; past its edge it jumps a screen, the track centered (rows as the window is tall)
        assertTrue(spinRunLoop(until: { c.audioEngine.status == .playing }, timeout: 3), "Play has loaded its track")
        list.scrollToTrack(150, centered: true)
        let firstRow = list.firstVisibleTrackIndex
        c.playlist.currentIndex = firstRow + 1
        c.handleNext()
        assertTrue(spinRunLoop(until: { PersistenceManager.shared.state.lastPlayedTrackIndex == firstRow + 2 }, timeout: 3),
                   "Next steps one track and loads it")
        assertEqual(list.firstVisibleTrackIndex, firstRow, "A track still on screen does not scroll the list")
        let rows = (0..<300).filter { list.isTrackVisible($0) }.count
        c.playlist.currentIndex = firstRow + rows - 1
        c.handleNext()
        let centered = firstRow + rows - rows / 2
        assertTrue(spinRunLoop(until: { list.firstVisibleTrackIndex == centered }, timeout: 3),
                   "Past the last row the next screen shows it in the middle (first row \(list.firstVisibleTrackIndex), expected \(centered))")

        // Playlist item menu (docs/UI-screens/playlist item menu.png)
        let pl = c.plView!
        let rowPoint = pl.convert(NSPoint(x: 40, y: AppConstants.Playlist.Layout.topBarHeight + 4), to: nil)
        let click = NSEvent.mouseEvent(with: .rightMouseDown, location: rowPoint, modifierFlags: [], timestamp: 0,
                                       windowNumber: pl.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let itemMenu = pl.menu(for: click)!
        assertEqual(titles(itemMenu), ["Play item(s)", "-", "Remove item(s)", "Crop files", "-", "File info", "Playlist entry", "Bookmark item(s)"],
                    "Playlist item menu order")
        assertEqual(PlayerCoordinator.mountedAudioCDs().filter { !FileManager.default.fileExists(atPath: $0.appendingPathComponent(".TOC.plist").path) }, [],
                    "Only volumes with a CD table of contents count as audio CDs")
    }

    testGroup("Track Info: Winamp 2.95 Single Screen") {
        // "?" placeholders that broken taggers leave in ID3v1 instead of Cyrillic
        assertTrue(ID3v1Tag.isPlaceholder("?????") && ID3v1Tag.isPlaceholder("?? ? ??????"), "'?' runs are placeholders")
        assertTrue(!ID3v1Tag.isPlaceholder("Dolphin") && !ID3v1Tag.isPlaceholder("") && !ID3v1Tag.isPlaceholder("Why? Because"), "Real text is not")

        // Frame count like Winamp's "56kbit, 205 frames"
        var tech = AudioTechnicalInfo()
        tech.duration = 5.0; tech.sampleRate = 22050; tech.samplesPerFrame = 576 // MPEG 2.0 layer 3
        assertEqual(tech.frameCount, 191, "Frames = length x rate / samples per frame")
        tech.samplesPerFrame = 0
        assertEqual(tech.frameCount, 0, "No MPEG header: no frame count")

        // MP3 shows ID3v1 + MPEG info; other formats only the tag group, and the box fits its content
        var mp3 = AudioFileMetadata(url: URL(fileURLWithPath: "/tmp/x.mp3"))
        mp3.techInfo.isMPEG = true
        let flac = AudioFileMetadata(url: URL(fileURLWithPath: "/tmp/x.flac"))
        func fitting(_ meta: AudioFileMetadata) -> NSSize {
            let host = NSHostingView(rootView: TrackInfoView(viewModel: TrackInfoViewModel(metadata: meta)))
            return host.fittingSize
        }
        let mp3Size = fitting(mp3), flacSize = fitting(flac)
        assertTrue(mp3Size.width >= 600 && mp3Size.height > 380 && mp3Size.height < 520, "MP3 box is compact like 2.95 (\(mp3Size))")
        assertTrue(flacSize.height <= mp3Size.height, "Non-MP3 box has no ID3v1 group (\(flacSize))")
        var deep = AudioFileMetadata(url: URL(fileURLWithPath: "/Volumes/share/" + String(repeating: "long folder name/", count: 20) + "x.mp3"))
        deep.techInfo.isMPEG = true
        assertEqual(fitting(deep), mp3Size, "A long path does not widen the box")

        // A genre picked from the list replaces the text even while the genre field has the keyboard focus
        let genreModel = TrackInfoViewModel(metadata: mp3)
        let genreHost = NSHostingView(rootView: TrackInfoView(viewModel: genreModel))
        let genreWindow = NSWindow(contentRect: NSRect(origin: .zero, size: genreHost.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        genreWindow.contentView = genreHost
        genreHost.layoutSubtreeIfNeeded()
        func textFields(in view: NSView) -> [NSTextField] { view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? textFields(in: $0) } }
        genreModel.metadata.id3v2.hasTag = true
        genreModel.metadata.id3v2.genre = "Punk"
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        if let field = textFields(in: genreHost).first(where: { $0.stringValue == "Punk" }) {
            genreWindow.makeFirstResponder(field)
            assertTrue(field.currentEditor() != nil, "Genre field is being edited")
            genreModel.metadata.id3v2.genre = "Rock"
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            assertEqual(field.stringValue, "Rock", "Picked genre shown in the focused field")
        } else {
            assertTrue(false, "Genre field found")
        }

        // A status line ("Copied ID3v2 fields to ID3v1") makes the fixed-size box taller instead of squeezing it
        let statusModel = TrackInfoViewModel(metadata: mp3)
        let statusWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
        statusWindow.installScaledDialog(TrackInfoView(viewModel: statusModel, onHeightChange: { statusWindow.refitScaledDialog() }))
        let plainHeight = statusWindow.frame.height, top = statusWindow.frame.maxY
        statusModel.copyToID3v1()
        assertTrue(spinRunLoop(until: { statusWindow.frame.height > plainHeight + 8 }, timeout: 1), "Box grows for the status line (\(statusWindow.frame.height) vs \(plainHeight))")
        assertEqual(statusWindow.frame.maxY, top, "The box grows downwards")
        statusModel.statusMessage = nil
        assertTrue(spinRunLoop(until: { statusWindow.frame.height == plainHeight }, timeout: 1), "And shrinks back without it")

        // ⌘C in Russian – PC: "c" under ⌘ but a Cyrillic plain character, which the Edit menu never matched
        func key(_ characters: String, plain: String, keyCode: UInt16) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
                             characters: characters, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: keyCode)!
        }
        let editMenu = NSMenu()
        let copyItem = editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        final class Hit: NSObject { var count = 0; @objc func copy(_ sender: Any?) { count += 1 } }
        let hit = Hit()
        copyItem.target = hit
        let cyrillic = key("c", plain: "с", keyCode: 8)
        assertTrue(!editMenu.performKeyEquivalent(with: cyrillic), "Plain AppKit misses ⌘C with a Cyrillic layout")
        if let latin = MainMenuManager.latinKeyEquivalent(for: cyrillic) {
            assertTrue(editMenu.performKeyEquivalent(with: latin) && hit.count == 1, "The Latin retry reaches Copy")
        } else {
            assertTrue(false, "Cyrillic ⌘C gets a Latin retry")
        }
        assertTrue(MainMenuManager.latinKeyEquivalent(for: key("c", plain: "c", keyCode: 8)) == nil, "A Latin layout is left alone")

        // The ID3v2 genre arrow shows no text, but its list must still name every genre (was a list of blank rows)
        var genre = "Rock"
        let arrow = Win32ComboBox(selection: Binding(get: { genre }, set: { genre = $0 }),
                                  options: ID3Genre.allGenres.map { (value: $0, title: $0) }, label: "")
        let list = arrow.buildMenu()
        assertEqual(list.items.count, ID3Genre.allGenres.count, "Every genre listed")
        assertTrue(list.items.allSatisfy { !$0.title.isEmpty }, "No blank rows in the genre list")
        assertEqual(list.items.first { $0.state == .on }?.title, "Rock", "Current genre checked")
    }

    testGroup("Preferences Tree as in Winamp 2.95") {
        assertEqual(PrefTreeItem.topLevel.map(\.title), ["Setup", "Options", "Plug-ins", "Skins", "Bookmarks"], "Top-level nodes, each a page")
        assertEqual(PrefTreeItem.setup.children.map(\.title), ["File types", "Agent"], "Setup children")
        assertEqual(PrefTreeItem.options.children.map(\.title), ["Display", "Visualization", "Shuffle", "Video", "Library", "CD Ripping"], "Options children, as in 2.95")
        assertEqual(PrefTreeItem.plugins.children.map(\.title), ["Input", "Output", "Visualization", "DSP/Effect", "General Purpose"], "Plug-ins children")
        // Every page renders
        let vm = PreferencesViewModel()
        for item in PrefTreeItem.allCases {
            vm.selectedTreeItem = item
            let host = NSHostingView(rootView: PreferencesView(viewModel: vm))
            host.frame = NSRect(x: 0, y: 0, width: 560, height: 440)
            host.layoutSubtreeIfNeeded()
            assertTrue(host.fittingSize.width > 0, "\(item.title) page renders")
        }

        // Display page fits without scrolling in both bitmap and desktop title font modes, so "Interface scale" is never cut off
        let savedFontMode = PersistenceManager.shared.state.marqueeFontMode
        defer { PersistenceManager.shared.state.marqueeFontMode = savedFontMode }
        for mode in [MarqueeFontMode.bitmap, .desktop] {
            PersistenceManager.shared.state.marqueeFontMode = mode
            let prefsController = PreferencesWindowController(initialTreeItem: .display)
            if let contentView = prefsController.window?.contentView {
                assertEqual(contentView.appearance?.name, .aqua, "Win32 dialogs stay in light (.aqua) appearance even in macOS Dark Mode")
                contentView.layoutSubtreeIfNeeded()
                func findScrollViews(_ v: NSView) -> [NSScrollView] { (v as? NSScrollView).map { [$0] } ?? v.subviews.flatMap(findScrollViews) }
                if let rightScroll = findScrollViews(contentView).last, let doc = rightScroll.documentView {
                    assertTrue(doc.frame.height <= rightScroll.frame.height + 1,
                               "Display page in \(mode) mode (\(doc.frame.height) pt) fits in Preferences (\(rightScroll.frame.height) pt) without scrolling")
                }
            }
        }

        // Options ▸ Convert %20 / underscore (titles that are file names)
        let state = PersistenceManager.shared.state
        defer { PersistenceManager.shared.state.convertPercent20 = state.convertPercent20; PersistenceManager.shared.state.convertUnderscore = state.convertUnderscore }
        PersistenceManager.shared.state.convertPercent20 = true
        PersistenceManager.shared.state.convertUnderscore = true
        assertEqual(TrackItem.displayName(artist: "", title: "My_Song%20Live"), "My Song Live", "File-name titles get spaces")
        assertEqual(TrackItem.displayName(artist: "AC_DC", title: "Back_In"), "AC_DC - Back_In", "Tagged titles are left alone")
        PersistenceManager.shared.state.convertUnderscore = false
        assertEqual(TrackItem.displayName(artist: "", title: "My_Song%20Live"), "My_Song Live", "Underscore conversion can be turned off")
    }

    testGroup("Winamp 2.95 Hotkeys: Playlist, Equalizer, Keypad") {
        let c = PlayerCoordinator.shared
        if c.mainView == nil { c.start() }
        let saved = c.playlist.tracks
        defer { c.audioEngine.stop(); c.playlist.clear(); c.playlist.add(tracks: saved) }
        @MainActor func names() -> [String] { c.playlist.tracks.map(\.title) }
        c.playlist.clear()
        c.playlist.add(tracks: ["c", "a", "e", "b", "d"].map { TrackItem(url: URL(fileURLWithPath: "/tmp/\($0).mp3"), title: $0) })

        // ⌥↑ / ⌥↓ move the selection with the current track
        c.playlist.selectedIndices = [1, 2]
        c.playlist.currentIndex = 2
        let pl = c.plView!
        assertTrue(pl.handlePlaylistKey(keyCode: AppConstants.KeyCodes.upArrow, characters: "", flags: [.option]), "⌥↑ handled")
        assertEqual(names(), ["a", "e", "c", "b", "d"], "⌥↑ moves the selected block up")
        assertEqual(c.playlist.selectedIndices, [0, 1], "Selection follows")
        assertEqual(c.playlist.currentTrack?.title, "e", "Current track follows")
        _ = pl.handlePlaylistKey(keyCode: AppConstants.KeyCodes.upArrow, characters: "", flags: [.option])
        assertEqual(names(), ["a", "e", "c", "b", "d"], "Already at the top: nothing moves")
        _ = pl.handlePlaylistKey(keyCode: AppConstants.KeyCodes.downArrow, characters: "", flags: [.option])
        assertEqual(names(), ["c", "a", "e", "b", "d"], "⌥↓ moves it back down")

        // Sorting and order keys
        assertTrue(pl.handlePlaylistKey(keyCode: AppConstants.KeyCodes.digit1, characters: "!", flags: [.control, .shift]), "⌃⇧1 handled")
        assertEqual(names(), ["a", "b", "c", "d", "e"], "⌃⇧1 sorts by title")
        _ = pl.handlePlaylistKey(keyCode: 15, characters: "r", flags: [.control])
        assertEqual(names(), ["e", "d", "c", "b", "a"], "⌃R reverses")
        c.playlist.selectedIndices = [0]
        _ = pl.handlePlaylistKey(keyCode: 34, characters: "i", flags: [.control])
        assertEqual(c.playlist.selectedIndices, [1, 2, 3, 4], "⌃I inverts the selection")

        // Equalizer keys
        let eq = c.eqView!
        let band = eq.bandSliders[0].value, lowBand = eq.bandSliders[9].value, preamp = eq.preampSlider.value
        assertTrue(eq.handleEqualizerKey(characters: "1", keyCode: 18, flags: []), "1 handled in the equalizer")
        assertEqual(eq.bandSliders[0].value, min(12, band + 1), "1 raises the 60 Hz band")
        _ = eq.handleEqualizerKey(characters: "p", keyCode: 35, flags: [])
        assertEqual(eq.bandSliders[9].value, max(-12, lowBand - 1), "P lowers the 16 kHz band")
        _ = eq.handleEqualizerKey(characters: "`", keyCode: 50, flags: [])
        assertEqual(eq.preampSlider.value, min(12, preamp + 1), "` raises the preamp")
        _ = eq.handleEqualizerKey(characters: "\t", keyCode: AppConstants.KeyCodes.tab, flags: [])
        assertEqual(eq.preampSlider.value, preamp, "Tab lowers it again")
        let eqOn = eq.onToggle.isOn
        _ = eq.handleEqualizerKey(characters: "n", keyCode: 45, flags: [])
        assertTrue(eq.onToggle.isOn != eqOn, "N toggles the equalizer")
        _ = eq.handleEqualizerKey(characters: "n", keyCode: 45, flags: [])  // back on
        // Put the curve back as it was
        for (slider, value) in [(eq.bandSliders[0], band), (eq.bandSliders[9], lowBand)] {
            slider.value = value
            slider.onValueChanged?(value)
        }
        assertTrue(!eq.handleEqualizerKey(characters: "x", keyCode: 7, flags: []), "Other keys fall through to playback (X = Play)")

        // Keypad
        let wav = try makeTestWAV(named: "keypad.wav", seconds: 3.0)
        c.playlist.clear()
        c.playlist.add(tracks: (0..<12).map { TrackItem(url: wav, title: "k\($0)", duration: 3) })
        c.playlist.currentIndex = 0
        assertTrue(c.handleWinampGlobalKey(keyCode: AppConstants.KeyCodes.keypad3, flags: [.numericPad]), "Num 3 handled")
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 10 }, timeout: 3), "Num 3: ten tracks forward")
        assertTrue(c.handleWinampGlobalKey(keyCode: AppConstants.KeyCodes.keypad6, flags: [.numericPad]), "Num 6 handled")
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 11 }, timeout: 3), "Num 6: next track")
        assertTrue(!c.handleWinampGlobalKey(keyCode: 0, flags: []), "Plain A isn't a global key")
    }

    testGroup("Winamp 2.95 Main Window Controls and Small Options") {
        let c = PlayerCoordinator.shared
        if c.mainView == nil { c.start() }
        func items(_ view: WinampControlView) -> [String] {
            (view.contextMenuProvider?().items ?? []).map { $0.attributedTitle?.string ?? $0.title }
        }
        // Right-click menus of the transport buttons, as in 2.95 (strings from winamp.exe)
        assertEqual(items(c.mainView.prevButton), ["Previous\t(Click)", "Start of list\t(⌃Click)", "Rewind 5 seconds\t(⇧Click)"], "Previous button menu")
        assertEqual(items(c.mainView.stopButton), ["Stop\t(Click)", "Stop w/ fadeout\t(⇧Click)", "Stop after current\t(⌃Click)"], "Stop button menu")
        assertEqual(items(c.mainView.nextButton), ["Next\t(Click)", "Fastforward 5 seconds\t(⇧Click)", "End of list\t(⌃Click)"], "Next button menu")
        assertEqual(items(c.mainView.ejectButton), ["Open file...\t(Click)", "Open directory...\t(⇧Click)", "Open location...\t(⌃Click)"], "Eject button menu")
        assertEqual(items(c.mainView.timeDisplay), ["Time elapsed\t(⌃T toggles)", "Time remaining\t(⌃T toggles)"], "Time display menu")
        assertEqual(items(c.mainView.marquee).last, "Autoscroll songname", "Song title menu ends with Autoscroll songname")

        // Tooltips and title dimming switches
        let state = PersistenceManager.shared.state
        defer {
            PersistenceManager.shared.state.mainWindowTooltips = state.mainWindowTooltips
            PersistenceManager.shared.state.dimTitlebars = state.dimTitlebars
            c.applyMainWindowTooltips()
        }
        PersistenceManager.shared.state.mainWindowTooltips = true
        c.applyMainWindowTooltips()
        assertEqual(c.mainView.prevButton.toolTip, "Previous", "Tooltip on")
        PersistenceManager.shared.state.mainWindowTooltips = false
        c.applyMainWindowTooltips()
        assertTrue(c.mainView.prevButton.toolTip == nil, "Tooltips off")
        PersistenceManager.shared.state.dimTitlebars = false
        assertTrue(c.mainView.drawsActiveTitleBar, "No dimming: title bar always drawn active")

        // Shuffle morph rate: same tracks every pass; slow keeps most of the order, fast reshuffles
        let ids = (0..<50).map { _ in UUID() }
        let fast = PlaylistModel.morphedOrder(ids, rate: 1)
        assertEqual(Set(fast), Set(ids), "Fast pass has every track once")
        let slow = PlaylistModel.morphedOrder(ids, rate: 0)
        assertEqual(Set(slow), Set(ids), "Slow pass has every track once")
        let unchanged = zip(slow, ids).filter { $0 == $1 }.count
        assertTrue(unchanged >= 48, "Slow morph: a slight variation (\(unchanged)/50 in place)")

        // End of list (⌃-click Next)
        let wav = try makeTestWAV(named: "endlist.wav", seconds: 3.0)
        let saved = c.playlist.tracks
        defer { c.audioEngine.stop(); c.playlist.clear(); c.playlist.add(tracks: saved) }
        c.playlist.clear()
        c.playlist.add(tracks: (0..<5).map { TrackItem(url: wav, title: "e\($0)", duration: 3) })
        c.playlist.currentIndex = 0
        c.handleEndOfList()
        assertTrue(spinRunLoop(until: { c.playlist.currentIndex == 4 }, timeout: 3), "End of list plays the last track")
    }

    testGroup("Preferences ▸ Skins (2.95 page)") {
        assertTrue(SkinManager.skinDescription(of: nil).contains("base skin"), "Base skin described")
        // A skin archive with its author's readme and a config .txt
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/skins-\(UUID().uuidString)", isDirectory: true)
        let src = dir.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        try "Cool Skin v1.0 by Someone".write(to: src.appendingPathComponent("README.TXT"), atomically: true, encoding: .utf8)
        try "[Text]\nNormal=#00FF00".write(to: src.appendingPathComponent("pledit.txt"), atomically: true, encoding: .utf8)
        let skin = dir.appendingPathComponent("Cool.wsz")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = src
        zip.arguments = ["-q", skin.path, "README.TXT", "pledit.txt"]
        try zip.run(); zip.waitUntilExit()
        assertEqual(SkinManager.skinDescription(of: skin), "Cool Skin v1.0 by Someone", "Description is the skin's readme, not its config")
        // "Set skins directory...": the list comes from that folder
        let previous = PersistenceManager.shared.state.skinsDirectoryPath
        PersistenceManager.shared.state.skinsDirectoryPath = dir.path
        assertEqual(SkinManager.shared.installedSkins().map(\.lastPathComponent), ["Cool.wsz"], "Skins listed from the chosen folder")
        PersistenceManager.shared.state.skinsDirectoryPath = previous
    }

    testGroup("Mouse wheel over the main window: volume (2.95)") {
        let c = PlayerCoordinator.shared
        if c.mainView == nil { c.start() }
        let before = c.audioEngine.volume
        let balanceBefore = c.audioEngine.balance
        let muteBefore = c.preMuteVolume
        defer {
            c.setVolume(before, showFeedback: false)
            c.setBalance(balanceBefore, showFeedback: false)
            c.preMuteVolume = muteBefore
        }
        @MainActor func checkVolume(_ expected: Double) {
            for actual in [c.audioEngine.volume, c.mainView.volumeSlider.value,
                           c.eqView.eqShadeVolumeSlider.value, c.persistence.state.volume] {
                assertTrue(abs(actual - expected) < 0.000001, "Engine, both windows and saved volume agree")
            }
        }
        c.audioEngine.setVolume(0.5)
        // A mouse wheel turned `lines` (a slow notch: a fraction of a line); not a synthetic NSEvent, which reads the live mouse
        @MainActor func wheel(_ lines: Double) { c.mainView.wheel(away: lines, precise: false, began: false, seeking: false) }
        let notch = MainWindowView.volumePerNotch
        assertTrue(abs(notch - 8.0 / 255) < 1e-9, "A notch: Volume up twice, 4 of 255 each (winamp.exe)")
        c.increaseVolume()
        assertTrue(abs(c.audioEngine.volume - (0.5 + 4.0 / 255)) < 0.001, "↑ / keypad 8 / hotkey: 4 of 255, as Winamp's Volume up")
        c.audioEngine.setVolume(0.5)
        wheel(1); wheel(1)
        assertTrue(abs(c.audioEngine.volume - (0.5 + 2 * notch)) < 0.001, "Two notches away: two notches louder (\(c.audioEngine.volume))")
        assertTrue(abs(c.mainView.volumeSlider.value - c.audioEngine.volume) < 0.001, "The volume slider follows")
        checkVolume(0.5 + 2 * notch)
        wheel(-0.1)
        assertTrue(abs(c.audioEngine.volume - (0.5 + notch)) < 0.001, "A slow notch back: a notch at once, not after ten (\(c.audioEngine.volume))")
        wheel(3)
        assertTrue(abs(c.audioEngine.volume - (0.5 + 4 * notch)) < 0.001, "A fast turn (3 lines): three notches, as Winamp speeds up (\(c.audioEngine.volume))")
        c.eqView.eqShadeVolumeSlider.onValueChanged?(0.38)
        checkVolume(0.38)
        c.toggleMute()
        checkVolume(0)
        c.toggleMute()
        checkVolume(0.38)
        c.mainView.volumeSlider.onValueChanged?(0.62)
        checkVolume(0.62)
        c.eqView.eqShadeBalanceSlider.onValueChanged?(-0.25)
        assertEqual(c.audioEngine.balance, -0.25)
        assertEqual(c.mainView.balanceSlider.value, -0.25)
        assertEqual(c.persistence.state.balance, -0.25)
    }

    testGroup("Preferences scroll bars: shown only while scrolling, with a mouse too") {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ScrollView { Text("long").frame(height: 500).overlayScrollers() }.frame(width: 120, height: 100))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        _ = spinRunLoop(until: { false }, timeout: 0.3)
        func scrollViews(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? [] + view.subviews.flatMap(scrollViews) }
        let scroll = window.contentView.flatMap { scrollViews($0).first }
        assertEqual(scroll?.scrollerStyle, .overlay, "Overlay bars, as with a trackpad")
        scroll?.scrollerStyle = .legacy // what macOS sets when a mouse is connected
        NotificationCenter.default.post(name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        _ = spinRunLoop(until: { scroll?.scrollerStyle == .overlay }, timeout: 1)
        assertEqual(scroll?.scrollerStyle, .overlay, "Back to overlay bars after macOS switches the style")
    }

    testGroup("Skin windows redraw at a new screen scale (HD lines don't ripple)") {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 275, height: 116), styleMask: [.borderless], backing: .buffered, defer: false)
        let view = WinampControlView(frame: NSRect(x: 0, y: 0, width: 275, height: 116))
        window.contentView = view
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.display()
        assertEqual(view.layerContentsRedrawPolicy, .duringViewResize, "A new size is drawn, not the old picture stretched")
        view.layer?.contentsScale = 1 // drawn before the window reached a Retina screen
        view.viewDidChangeBackingProperties()
        assertTrue(view.layer?.needsDisplay() == true, "Drawn again at the new scale")
        assertEqual(view.layer?.contentsScale, window.backingScaleFactor, "At the screen's scale")
    }

    testGroup("Tiled skin bars: the last tile is cut, not squeezed") {
        // A 4 × 1 tile of four colours drawn over 6 px: the 2 px left over show its first two columns
        let colors: [UInt32] = [0xFF0000FF, 0xFF00FF00, 0xFFFF0000, 0xFFFFFFFF] // R, G, B, W (RGBA little-endian)
        var tilePixels = colors
        let space = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let tile = tilePixels.withUnsafeMutableBytes {
            CGContext(data: $0.baseAddress, width: 4, height: 1, bitsPerComponent: 8, bytesPerRow: 16, space: space, bitmapInfo: info)!.makeImage()!
        }
        var out = [UInt32](repeating: 0, count: 6)
        out.withUnsafeMutableBytes {
            let ctx = CGContext(data: $0.baseAddress, width: 6, height: 1, bitsPerComponent: 8, bytesPerRow: 24, space: space, bitmapInfo: info)!
            ctx.interpolationQuality = .none
            ctx.drawTiledHorizontal(image: tile, from: 0, to: 6, y: 0, width: 4, height: 1)
        }
        assertEqual(Array(out[4...5]), Array(colors[0...1]), "Left over: the tile's first columns")
        var column = [UInt32](repeating: 0, count: 6)
        let tall = tilePixels.withUnsafeMutableBytes { // the same colours as a 1 × 4 tile, top to bottom
            CGContext(data: $0.baseAddress, width: 1, height: 4, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: info)!.makeImage()!
        }
        column.withUnsafeMutableBytes {
            let ctx = CGContext(data: $0.baseAddress, width: 1, height: 6, bitsPerComponent: 8, bytesPerRow: 4, space: space, bitmapInfo: info)!
            ctx.interpolationQuality = .none
            ctx.translateBy(x: 0, y: 6); ctx.scaleBy(x: 1, y: -1) // flipped, as the skin views are
            ctx.drawTiledVertical(image: tall, x: 0, from: 0, to: 6, width: 1, height: 4)
        }
        assertEqual(Array(column[4...5]), Array(colors[0...1]), "Down the side too: the tile's top rows")

        // An HD sprite drawn smaller than its pixels is averaged (nearest pixel rippled at 150%); a classic one drawn
        // larger keeps its sharp pixels
        @MainActor func draw(_ pixels: [UInt32], into width: Int) -> [UInt32] {
            var src = pixels
            let image = src.withUnsafeMutableBytes {
                CGContext(data: $0.baseAddress, width: pixels.count, height: 1, bitsPerComponent: 8, bytesPerRow: 4 * pixels.count,
                          space: space, bitmapInfo: info)!.makeImage()!
            }
            var out = [UInt32](repeating: 0, count: width)
            out.withUnsafeMutableBytes {
                let ctx = CGContext(data: $0.baseAddress, width: width, height: 1, bitsPerComponent: 8, bytesPerRow: 4 * width, space: space, bitmapInfo: info)!
                ctx.interpolationQuality = .none
                ctx.drawSkinImage(image, in: CGRect(x: 0, y: 0, width: width, height: 1))
            }
            return out
        }
        let black: UInt32 = 0xFF000000, white: UInt32 = 0xFFFFFFFF
        let shrunk = draw([black, white, black, white], into: 2)
        assertTrue(shrunk.allSatisfy { $0 != black && $0 != white }, "4 px into 2: averaged to grey, not every other pixel")
        assertEqual(draw([colors[0], colors[1]], into: 4), [colors[0], colors[0], colors[1], colors[1]], "Classic 1× sprite: sharp pixels")
    }

    testGroup("DSP Configure: Reset effects keeps the plug-in on") {
        let vm = PreferencesViewModel()
        let saved = vm.isDspEnabled
        defer { vm.resetDSP(); vm.isDspEnabled = saved }
        vm.isDspEnabled = true
        vm.dspPitchSemitones = 3
        vm.dspReverbMix = 40
        vm.resetDSP()
        assertTrue(vm.dspPitchSemitones == 0 && vm.dspReverbMix == 0 && vm.dspPlaybackRate == 1, "Effects back to neutral")
        assertTrue(vm.isDspEnabled && PersistenceManager.shared.state.isDspEnabled, "The plug-in stays selected (not switched to (none))")
    }

    testGroup("Preferences ▸ Plug-ins: Configure / About wait like Win32 dialogs") {
        PreferencesWindow.show(treeItem: .output)
        defer { PreferencesWindow.sharedController?.close() }
        guard let prefs = PreferencesWindow.sharedController?.window as? PreferencesWindow else { assertTrue(false, "Preferences opened"); return }
        let view = PreferencesView(viewModel: PreferencesViewModel(), onClose: nil)
        prefs.showPluginDialog(title: "About", Text("one"))
        let first = prefs.pluginDialog
        prefs.showPluginDialog(title: "Configure", view)
        let second = prefs.pluginDialog
        assertTrue(first?.isVisible == false && second?.isVisible == true, "One plug-in window at a time")
        assertTrue(prefs.childWindows?.contains { $0 === second } == true, "It moves and hides with Preferences")
        assertTrue(second.map { $0.frame.minX >= prefs.frame.maxX || prefs.frame.contains(NSPoint(x: $0.frame.midX, y: $0.frame.midY)) } ?? false,
                   "Beside Preferences, or over it")
        // A click on Preferences doesn't reach it while the plug-in window is open
        final class Probe: NSView {
            var clicked = false
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true } // the window needn't be key in a test
            override func mouseDown(with event: NSEvent) { clicked = true }
        }
        let probe = Probe(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        prefs.contentView?.addSubview(probe)
        let click = { NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0,
                                         windowNumber: prefs.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)! }
        prefs.sendEvent(click())
        assertTrue(!probe.clicked && second?.isVisible == true, "Preferences waits for the plug-in window")
        second?.close()
        assertTrue(prefs.pluginDialog == nil && prefs.childWindows?.isEmpty != false, "Closed: Preferences works again")
        prefs.sendEvent(click())
        assertTrue(probe.clicked, "Clicks reach Preferences again")
        probe.removeFromSuperview()

        // A list row takes the first click though Preferences isn't the active window (a tap gesture lost it)
        if PlayerCoordinator.shared.mainView == nil { PlayerCoordinator.shared.start() }
        let diskWriter = PersistenceManager.shared.state.diskWriterEnabled
        defer { PersistenceManager.shared.state.diskWriterEnabled = diskWriter }
        @MainActor func clickRow(_ row: Int) {
            let y = prefs.contentView!.frame.height - (41 + 15 * CGFloat(row)) // the list's first row is 41 pt down
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                prefs.sendEvent(NSEvent.mouseEvent(with: type, location: NSPoint(x: 250, y: y), modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: prefs.windowNumber,
                                                   context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            _ = spinRunLoop(until: { false }, timeout: 0.3)
        }
        prefs.orderFront(nil)
        _ = spinRunLoop(until: { false }, timeout: 0.8) // drawn, so SwiftUI has its buttons in place
        assertTrue(!prefs.isKeyWindow, "Preferences inactive, as after a click on the player")
        clickRow(1)
        assertTrue(PersistenceManager.shared.state.diskWriterEnabled, "First click on Disk Writer selects it")
        clickRow(0)
        assertTrue(!PersistenceManager.shared.state.diskWriterEnabled, "And Core Audio back")
    }

    testGroup("Preferences ▸ Skins follows the skins folder while open") {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/skins-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let previous = PersistenceManager.shared.state.skinsDirectoryPath
        PersistenceManager.shared.state.skinsDirectoryPath = dir.path
        defer { PersistenceManager.shared.state.skinsDirectoryPath = previous; try? FileManager.default.removeItem(at: dir) }
        let vm = PreferencesViewModel()
        assertTrue(vm.installedSkins.isEmpty, "Empty folder, no skins")
        let skin = dir.appendingPathComponent("Fresh.wsz")
        try Data("PK".utf8).write(to: skin) // a skin dropped in, downloaded or copied in Finder
        assertTrue(spinRunLoop(until: { vm.installedSkins.map(\.lastPathComponent) == ["Fresh.wsz"] }, timeout: 2), "A new skin is listed at once")
        try FileManager.default.removeItem(at: skin) // deleted from the menu or in Finder
        assertTrue(spinRunLoop(until: { vm.installedSkins.isEmpty }, timeout: 2), "A deleted skin leaves the list at once")
    }

    testGroup("About: Keyboard shortcuts tab") {
        let all = AboutShortcuts.sections.flatMap(\.rows)
        assertEqual(AboutShortcuts.sections.count, 7, "2.95 sections plus Library and Video")
        for keys in ["⌥L", "⌥T", "⌥V", "⌃Tab", "F1", "⌥3"] { assertTrue(all.contains { $0.keys == keys || $0.keys.hasPrefix(keys + " ") }, "\(keys) listed") }
        assertTrue(!all.contains { $0.keys.contains("Ctrl") || $0.keys.contains("Alt+") }, "Mac notation only")
    }

    testGroup("MacAmp page links, CD Ripping AAC bitrate") {
        assertEqual(AppConstants.App.pluginsPage.absoluteString, "https://alexrel.com/macamp#plugins", "Get plug-ins goes to the MacAmp page")

        // CD Ripping ▸ AAC bitrate: a lower bitrate gives a smaller file
        let wav = try makeTestWAV(named: "aac-src.wav", seconds: 3.0)
        let folder = wav.deletingLastPathComponent().appendingPathComponent("aac-quality", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        @MainActor func size(_ kbps: Int) -> Int {
            let out = awaitValue { try? await DiskWriter.write(TrackItem(url: wav, title: "Q"), to: folder, name: "q\(kbps)", format: .aac, aacKbps: kbps) }
            return (out.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }) ?? 0
        }
        let low = size(128), high = size(320)
        assertTrue(low > 0 && high > low, "AAC 320 kbps file bigger than 128 kbps (\(high) > \(low))")
        assertEqual(PersistenceManager.shared.state.cdRipAACKbps, 256, "AAC default stays 256 kbps")
    }

    testGroup("Options and Display leftovers of 2.95: sort on load, Clutterbar, playlist font size") {
        let state = PersistenceManager.shared.state
        defer { PersistenceManager.shared.state = state }
        let wav = try makeTestWAV(named: "aac-src.wav", seconds: 3.0)
        let folder = wav.deletingLastPathComponent().appendingPathComponent("sort-on-load", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // Display ▸ Playlist font size: rows follow it, within limits
        assertEqual(AppConstants.Playlist.trackRowHeight, 13, "2.95 default 10 → 13 px rows")
        PersistenceManager.shared.state.playlistFontSize = 12
        assertEqual(AppConstants.Playlist.trackRowHeight, 15, "Font 12 → 15 px rows")
        PersistenceManager.shared.state.playlistFontSize = 100
        assertEqual(PersistenceManager.shared.state.playlistFontSize, 24, "Font size capped")
        PersistenceManager.shared.state.playlistFontSize = 10

        // Display ▸ Always show Clutterbar off: the buttons appear only under the mouse
        let main = MainWindowView()
        assertTrue(main.clutterbarShown && !main.doubleSizeButton.isHidden, "Shown by default, as in 2.95")
        PersistenceManager.shared.state.alwaysShowClutterbar = false
        main.updateClutterbar()
        assertTrue(!main.clutterbarShown && main.doubleSizeButton.isHidden && main.clutterOptionsButton.isHidden, "Hidden away from the mouse")
        assertTrue(SkinManager.shared.image(for: SpriteCatalog.clutterBarHidden) != nil, "Empty strip from TITLEBAR.BMP")
        PersistenceManager.shared.state.alwaysShowClutterbar = true
        main.updateClutterbar()
        assertTrue(!main.doubleSizeButton.isHidden, "Shown again")

        // Double-clicking the song title marquee opens File Info (Winamp 2.95, #12)
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 275, height: 116), styleMask: .borderless, backing: .buffered, defer: true)
        main.frame = NSRect(x: 0, y: 0, width: 275, height: 116)
        host.contentView = main
        var openedTrackInfo = 0
        main.onTrackInfo = { openedTrackInfo += 1 }
        let marqueePt = main.convert(NSPoint(x: 150, y: 30), to: nil)
        if let dbl = NSEvent.mouseEvent(with: .leftMouseDown, location: marqueePt, modifierFlags: [], timestamp: 0,
                                        windowNumber: host.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1) {
            main.mouseDown(with: dbl)
        }
        assertEqual(openedTrackInfo, 1, "Double-click on song title marquee opens File Info")

        // Options ▸ Sort files on load
        let b = folder.appendingPathComponent("b.wav"), a = folder.appendingPathComponent("a10.wav"), c = folder.appendingPathComponent("a9.wav")
        for f in [b, a, c] { try? FileManager.default.copyItem(at: wav, to: f) }
        @MainActor func loaded() -> [String] { awaitValue { await PlayerCoordinator.shared.collectTracks(fromPaths: [b, a, c].map(\.path)) }.map(\.url.lastPathComponent) }
        assertEqual(loaded(), ["b.wav", "a10.wav", "a9.wav"], "Off: the order given")
        PersistenceManager.shared.state.sortFilesOnLoad = true
        assertEqual(loaded(), ["a9.wav", "a10.wav", "b.wav"], "On: by name, numbers as numbers")
    }

    testGroup("Options: Equalizer doublesize linked, Single-click playlist buttons; Display: Show MacAmp in") {
        let state = PersistenceManager.shared.state
        defer { PersistenceManager.shared.state = state }

        // Equalizer doublesize linked off: the EQ stays 275x116 under a doubled main window, still docked
        assertTrue(!WindowID.equalizer.keepsOwnSize, "Linked by default, as in 2.95")
        let wlm = WindowLayoutManager.shared
        wlm.setScale(1)
        let main = NSWindow(contentRect: NSRect(x: 100, y: 300, width: 275, height: 116), styleMask: .borderless, backing: .buffered, defer: false)
        let eq = NSWindow(contentRect: NSRect(x: 100, y: 184, width: 275, height: 116), styleMask: .borderless, backing: .buffered, defer: false)
        wlm.register(window: main, for: .main)
        wlm.register(window: eq, for: .equalizer)
        main.orderFront(nil); eq.orderFront(nil)
        wlm.updateAdjacencies()
        PersistenceManager.shared.state.eqDoubleSizeLinked = false
        wlm.setScale(2)
        assertEqual(main.frame.size, NSSize(width: 550, height: 232), "Main doubled")
        assertEqual(eq.frame.size, NSSize(width: 275, height: 116), "EQ stays at 1x")
        assertTrue(abs(eq.frame.maxY - main.frame.minY) <= 1 && abs(eq.frame.minX - main.frame.minX) <= 1, "EQ still docked under the main window")
        wlm.setScale(1)
        PersistenceManager.shared.state.eqDoubleSizeLinked = true
        wlm.setScale(2)
        assertEqual(eq.frame.size, NSSize(width: 550, height: 232), "Linked: EQ doubles with the main window")
        wlm.setScale(1)
        main.orderOut(nil); eq.orderOut(nil)

        // Playlist button menus: press, drag to an item, release runs it; release on the button keeps the menu open
        var ran: [String] = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        let button = NSView(frame: NSRect(x: 0, y: 0, width: 25, height: 18))
        window.contentView?.addSubview(button)
        func popup() -> SkinnedPopupMenuView {
            let p = SkinnedPopupMenuView(bar: SpriteCatalog.plAddMenuBar, items: ["URL", "DIR", "FILE"].map { name in
                SkinnedMenuItem(normal: SpriteCatalog.plAddUrl, selected: SpriteCatalog.plAddUrlSelected) { ran.append(name) } })
            p.frame = NSRect(x: 0, y: 30, width: 25, height: 54)
            window.contentView?.addSubview(p)
            return p
        }
        func event(_ type: NSEvent.EventType, _ view: NSView, _ point: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let menu = popup()
        let dir = NSPoint(x: 10, y: 27) // the middle row, flipped or not
        menu.track(event(.leftMouseDragged, menu, dir), from: button)
        assertEqual(menu.hoveredIndex, 1, "Dragging over an item lights it")
        menu.track(event(.leftMouseUp, menu, dir), from: button)
        assertTrue(ran == ["DIR"] && menu.superview == nil, "Release on the item runs it and closes the menu")
        let kept = popup()
        kept.track(event(.leftMouseUp, button, NSPoint(x: 5, y: 5)), from: button)
        assertTrue(kept.superview != nil && ran.count == 1, "Release on the button: menu stays open for a click")
        kept.track(event(.leftMouseUp, button, NSPoint(x: 90, y: 5)), from: button)
        assertTrue(kept.superview == nil && ran.count == 1, "Release elsewhere closes it, nothing runs")
        assertEqual(kept.itemIndex(at: NSPoint(x: 10, y: -1)), nil, "Just above the menu isn't the first item")

        let pl = PlaylistWindowView(playlist: PlaylistModel())
        assertTrue(pl.addButton.dragAfterPress != nil && pl.listButton.dragAfterPress != nil, "2.95: menus open on press")
        PersistenceManager.shared.state.playlistSingleClickButtons = true
        pl.applyMenuButtonMode()
        assertTrue(pl.addButton.dragAfterPress == nil && pl.listButton.dragAfterPress == nil, "Old-school: click to open, click to pick")

        // Show MacAmp in: Dock and menu bar by default (what MacAmp did before the option)
        assertTrue(state.showDockIcon && PersistenceManager.shared.state.showMenuBarIcon, "Dock and menu bar by default")
    }

    testGroup("Scaled dialogs: text redrawn sharp, pictures left alone") {
        // 0.9.2 asked every layer to redraw at the enlarged resolution: the About banner (an Image) and the Preferences
        // tree's branches (a Canvas) cannot, and went blank
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        let picture = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
        window.installScaledDialog(VStack {
            Image(nsImage: picture).resizable().frame(width: 80, height: 40)
            Text("Scroll the song title").font(.system(size: 11))
        }.frame(width: 300))
        window.updateDialogScale(2)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        window.display()
        _ = spinRunLoop(until: { false }, timeout: 0.3)
        window.contentView?.subviews.first?.needsLayout = true // a later layout pass: a tab switch, a resize
        window.contentView?.layoutSubtreeIfNeeded()
        var layers: [CALayer] = []
        func collect(_ layer: CALayer) { layers.append(layer); layer.sublayers?.forEach(collect) }
        window.contentView?.layer.map(collect)
        let drawn = layers.filter { $0.contents != nil }
        let text = drawn.filter { String(describing: type(of: $0)) == "CGDrawingLayer" }
        assertTrue(!text.isEmpty, "SwiftUI still draws text in a CGDrawingLayer (the name the sharpening relies on)")
        assertTrue(text.allSatisfy { $0.contentsScale == window.backingScaleFactor * 2 }, "Text is drawn for 200%: \(text.map(\.contentsScale))")
        assertTrue(drawn.count > text.count, "The picture still has its contents after a layout pass (\(drawn.count) drawn layers, \(text.count) text)")
    }

    testGroup("About: the banner animation of Winamp 2.95") {
        // The square-root table as it is in winamp.exe at 0x447678
        let original = "0010161b2023272a2d30323537393b3d4041434547494b4c4e505153545657595a5b5d5e60616263656667686a6b6c6d6e707172737475767778797a7b7c7d7e80808182838485868788898a8b8c8d8e8f9090919293949596969798999a9b9b9c9d9e9fa0a0a1a2a3a3a4a5a6a7a7a8a9aaaaabacadadaeafb0b0b1b2b2b3b4b5b5b6b7b7b8b9b9babbbbbcbdbdbebfc0c0c1c1c2c3c3c4c5c5c6c7c7c8c9c9cacbcbcccccdcececfd0d0d1d1d2d3d3d4d4d5d6d6d7d7d8d9d9dadadbdbdcdddddededfe0e0e1e1e2e2e3e3e4e5e5e6e6e7e7e8e8e9eaeaebebececededeeeeeff0f0f1f1f2f2f3f3f4f4f5f5f6f6f7f7f8f8f9f9fafafbfbfcfcfdfdfefeff"
        let bytes = stride(from: 0, to: original.count, by: 2).map { i -> Int in
            let start = original.index(original.startIndex, offsetBy: i)
            return Int(original[start..<original.index(start, offsetBy: 2)], radix: 16)!
        }
        assertEqual(AboutBannerWarp.rootTable, bytes, "The computed table is the original's, byte for byte")
        assertEqual([AboutBannerWarp.root(0x100), AboutBannerWarp.root(10_000), AboutBannerWarp.root(40_000), AboutBannerWarp.root(70_000)], [16, 99, 199, 262],
                    "Integer roots as Winamp takes them")
        // The original's area is 452 x 289 px (dialog 120, 301 x 178 dialog units); MacAmp's is 392 x 218 points, at 2 px a point
        assertEqual([AboutBannerWarp.width, AboutBannerWarp.height], [784, 436], "The banner area")
        assertEqual([AboutBannerWarp.stepX, AboutBannerWarp.stepY], [90, 88], "Fixed-point steps for that area")
        assertEqual([0, 16, 32, 48, 63].map { AboutBannerWarp.strength(phase: $0) }, [0, 384, 768, 384, 24], "Strength rises to the middle of the cycle and falls")

        // Every pixel carries its own position, so a frame shows where each one was taken from
        let width = AboutBannerWarp.width, height = AboutBannerWarp.height
        let sourceWidth = AboutBannerWarp.sourceWidth, sourceHeight = AboutBannerWarp.sourceHeight
        var warp = AboutBannerWarp(topDown: (0..<(sourceWidth * sourceHeight)).map { UInt32(($0 / sourceWidth) << 16 | ($0 % sourceWidth)) + 1 })
        warp.step()
        let firstFrame = warp.topDown
        assertEqual((0..<height).filter { firstFrame[$0 * width] != 0 }.count, height / 2, "A frame draws every other line")
        assertEqual((0..<4).map { firstFrame[$0 * width] != 0 }, [false, false, true, true], "...of two rows each, as thick as the original's")
        warp.step()
        let atRest = warp.topDown
        assertEqual((0..<height).filter { atRest[$0 * width] == 0 }, [], "Two frames fill the picture")
        func origin(_ picture: [UInt32], _ x: Int, _ y: Int) -> (x: Int, y: Int) { let v = Int(picture[y * width + x] - 1); return (v & 0xFFFF, v >> 16) }
        let centre = origin(atRest, width / 2, height / 2)
        assertTrue(abs(centre.x - sourceWidth / 2) <= 2 && abs(centre.y - sourceHeight / 2) <= 2, "At rest the logo's centre is in the centre (\(centre))")
        // At rest the lens shrinks the logo a little: it all shows, with black left over above and below
        assertEqual([origin(atRest, width / 2, 2).y, origin(atRest, width / 2, height - 3).y], [0, sourceHeight - 1], "At rest the whole height of the logo shows")
        // ...and no row or column of it is dropped, which would show as stripes on a still picture
        let columns = Set((0..<width).map { origin(atRest, $0, height / 2).x }), rows = Set((0..<height).map { origin(atRest, width / 2, $0).y })
        assertEqual(columns, Set(0..<sourceWidth), "At rest every column of the logo is drawn")
        assertEqual(rows, Set(0..<sourceHeight), "...and every row")

        // 41 frames of rest, then the 63 moving frames of the cycle, back to rest
        var phases: [Int] = []
        for _ in 0..<(AboutBannerWarp.restFrames + AboutBannerWarp.cycleFrames + 2) { phases.append(warp.phase); warp.step() }
        assertEqual(phases.firstIndex(of: 1), AboutBannerWarp.restFrames - 1, "The warp starts after the rest (two frames were spent above)")
        assertEqual(phases.max(), AboutBannerWarp.cycleFrames - 1, "The cycle runs to its last frame")
        assertEqual(phases.last, 0, "...and comes back to rest")
    }

    testGroup("Album Art plug-in (General Purpose)") {
        assertTrue(!AppState().albumArtEnabled, "Off by default, like any extra plug-in")
        // Folder images: Winamp-era names, any case, folder.jpg before cover.png
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macamp-tests/albumart", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let png = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
        let wav = try makeTestWAV(named: "albumart.wav", seconds: 0.2)
        let track = dir.appendingPathComponent("01 Song.wav")
        try FileManager.default.copyItem(at: wav, to: track)
        assertTrue(awaitValue { await AlbumArt.imageData(for: track) } == nil, "No picture anywhere: none (the window shows 'No album art')")
        try png.write(to: dir.appendingPathComponent("Cover.PNG"))
        assertEqual(awaitValue { await AlbumArt.imageData(for: track) }, png as Data?, "cover.png found whatever its case")
        let folder = png + Data([0]) // a different file
        try folder.write(to: dir.appendingPathComponent("folder.jpg"))
        assertEqual(awaitValue { await AlbumArt.imageData(for: track) }, folder as Data?, "folder.jpg comes before cover.png")
        assertTrue(awaitValue { await AlbumArt.imageData(for: URL(string: "http://radio.example/stream")!) } == nil, "Radio has no cover")
        assertEqual(awaitValue { await AlbumArt.imageData(for: track.withPlaybackRange(start: 1, end: 2)) }, folder as Data?, "A CUE track looks beside its album file")

        // The window: shown only while the plug-in is on, switched off with it
        let coordinator = PlayerCoordinator.shared
        let state = PersistenceManager.shared.state
        defer { PersistenceManager.shared.state.albumArtEnabled = state.albumArtEnabled; PersistenceManager.shared.state.isAlbumArtVisible = state.isAlbumArtVisible }
        coordinator.setAlbumArtEnabled(false)
        coordinator.showAlbumArtWindow()
        assertTrue(coordinator.albumArtWindow?.isVisible != true, "Plug-in off: no window")
        coordinator.setAlbumArtEnabled(true)
        coordinator.showAlbumArtWindow()
        assertTrue(coordinator.albumArtWindow?.isVisible == true && PersistenceManager.shared.state.isAlbumArtVisible, "Plug-in on: the window opens and is remembered")
        assertTrue(coordinator.albumArtWindow?.contentView is GenWindowFrameView, "In the GEN frame, like the Library and the Studio")
        // Minimizing the player takes it into the Dock too, and brings it back
        coordinator.hideAuxWindowsForMinimize()
        assertTrue(coordinator.albumArtWindow?.isVisible != true && coordinator.isOpen(coordinator.albumArtWindow), "Minimized with the player, still counted as open")
        coordinator.restoreAuxWindowsAfterMinimize()
        assertTrue(coordinator.albumArtWindow?.isVisible == true && coordinator.hiddenByMinimize.isEmpty, "Back with the player")
        coordinator.setAlbumArtEnabled(false)
        assertTrue(coordinator.albumArtWindow?.isVisible != true && !PersistenceManager.shared.state.albumArtEnabled, "Switching the plug-in off closes it")
    }
}
