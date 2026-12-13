import CarPlay
import Observation
import SwiftUI
import UIKit

/// The scene CarPlay opens on the car's screen: it lasts while the iPhone is connected.
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var car: CarPlayInterface?

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        car = CarPlayInterface(controller: interfaceController, model: .phone)
    }

    func templateApplicationScene(_ templateApplicationScene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        car?.disconnect()
        car = nil
    }
}

/// Unify in the car: Home and the Library in tabs, a list's songs a tap away, and the system's Now
/// Playing screen with Up Next, shuffle and repeat. The lists follow the model as it changes (an
/// account signed in on the iPhone, a song played), and the song playing is marked wherever it is
/// listed.
@MainActor
final class CarPlayInterface: NSObject, CPNowPlayingTemplateObserver {
    private let controller: CPInterfaceController
    private let model: AppModel
    private let player = Player.shared
    private let home = CPListTemplate(title: "Home", sections: [])
    private let library = CPListTemplate(title: "Library", sections: [])
    private var shown: (home: [CarPlaySection], library: [CarPlaySection])?
    private var connected = true
    /// Covers drawn for the car, by the addresses they are made from.
    private var covers: [[URL]: UIImage] = [:]

    init(controller: CPInterfaceController, model: AppModel) {
        self.controller = controller
        self.model = model
        super.init()
        // Opened from the car with the iPhone locked, the app has no window to start it.
        Task { await model.start() }
        home.tabTitle = "Home"
        home.tabImage = UIImage(systemName: "house.fill")
        home.emptyViewTitleVariants = ["Nothing Here Yet"]
        home.emptyViewSubtitleVariants = ["Play something or sign in on your iPhone, and your music shows here."]
        library.tabTitle = "Library"
        library.tabImage = UIImage(systemName: "square.stack.fill")
        library.emptyViewTitleVariants = ["No Playlists Yet"]
        library.emptyViewSubtitleVariants = ["Sign in or add songs on your iPhone, and your playlists show here."]
        controller.setRootTemplate(CPTabBarTemplate(templates: [home, library]), animated: false, completion: nil)
        setUpNowPlaying()
        follow { $0.reloadLists() }
        follow { $0.markPlaying() }
    }

    func disconnect() {
        connected = false
        CPNowPlayingTemplate.shared.remove(self)
    }

    /// Runs [update] now and again each time something it read changes, while the car is connected.
    private func follow(_ update: @escaping @MainActor (CarPlayInterface) -> Void) {
        withObservationTracking {
            update(self)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.connected else { return }
                self.follow(update)
            }
        }
    }

    // MARK: Home and Library

    private func reloadLists() {
        let now = (home: model.carPlayHome(), library: model.carPlayLibrary())
        if shown?.home != now.home { home.updateSections(listSections(now.home)) }
        if shown?.library != now.library { library.updateSections(listSections(now.library)) }
        shown = now
    }

    private func listSections(_ sections: [CarPlaySection]) -> [CPListSection] {
        let fitting = CarPlaySection.limited(sections, to: CPListTemplate.maximumItemCount,
                                             sections: CPListTemplate.maximumSectionCount)
        return fitting.map { section in
            CPListSection(items: section.rows.map { listItem($0, playing: section.tracks) }, header: section.title, sectionIndexTitle: nil)
        }
    }

    private func listItem(_ row: CarPlayRow, playing tracks: [Music]) -> CPListItem {
        switch row {
        case .page(let page, let detail):
            let item = CPListItem(text: model.title(of: page), detailText: detail.isEmpty ? nil : detail,
                                  image: placeholder, accessoryImage: nil, accessoryType: .disclosureIndicator)
            item.handler = { [weak self] _, done in
                MainActor.assumeIsolated {
                    guard let self else { return done() }
                    self.open(page, done: done)
                }
            }
            showCover(of: page, on: item)
            return item
        case .track(let music):
            let item = trackItem(music)
            item.handler = { [weak self] _, done in
                MainActor.assumeIsolated {
                    self?.play(tracks, startAt: tracks.firstIndex(of: music) ?? 0, context: nil)
                    done()
                }
            }
            return item
        }
    }

    /// A song: its cover, title and artists, marked while it plays.
    private func trackItem(_ music: Music) -> CPListItem {
        let item = CPListItem(text: music.title, detailText: music.subtitle.isEmpty ? nil : music.subtitle, image: placeholder)
        item.userInfo = music.id
        item.playingIndicatorLocation = .trailing
        item.isPlaying = player.current?.id == music.id
        showCover(music.imageURL.map { [$0] } ?? [], on: item)
        return item
    }

    // MARK: A list's songs

    /// Reads the list (the row's spinner turns meanwhile), then shows its songs.
    private func open(_ page: SidebarItem, done: @escaping () -> Void) {
        Task {
            let template: CPListTemplate
            do {
                let tracks = try await model.trackList(for: page).ordered(model.order(for: page))
                template = songs(of: page, tracks)
            } catch {
                template = CPListTemplate(title: model.title(of: page), sections: [])
                template.emptyViewTitleVariants = ["Couldn’t Load This List"]
                template.emptyViewSubtitleVariants = [error.localizedDescription]
            }
            done()
            guard connected else { return }
            controller.pushTemplate(template, animated: true, completion: nil)
        }
    }

    /// Shuffle, then the songs; each plays the whole list from there, also the songs past what the
    /// car can list.
    private func songs(of page: SidebarItem, _ tracks: [Music]) -> CPListTemplate {
        let context = model.context(for: page)
        let template = CPListTemplate(title: model.title(of: page), sections: [])
        template.emptyViewTitleVariants = ["No Songs"]
        guard !tracks.isEmpty else { return template }
        let shuffle = CPListItem(text: "Shuffle", detailText: formatSongCount(tracks.count),
                                 image: UIImage(systemName: "shuffle")?.withTintColor(.label, renderingMode: .alwaysOriginal))
        shuffle.handler = { [weak self] _, done in
            MainActor.assumeIsolated {
                self?.play(tracks, startAt: 0, context: context, shuffled: true)
                done()
            }
        }
        let shown = tracks.prefix(max(CPListTemplate.maximumItemCount - 1, 1))
        let rows = shown.enumerated().map { index, music in
            let item = trackItem(music)
            item.handler = { [weak self] _, done in
                MainActor.assumeIsolated {
                    self?.play(tracks, startAt: index, context: context)
                    done()
                }
            }
            return item
        }
        template.updateSections([CPListSection(items: [shuffle]), CPListSection(items: rows)])
        return template
    }

    private func play(_ tracks: [Music], startAt index: Int, context: Music?, shuffled: Bool = false) {
        guard !tracks.isEmpty else { return }
        player.play(tracks, startAt: index, context: context, shuffled: shuffled)
        showNowPlaying()
    }

    // MARK: Now Playing

    private func setUpNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        template.add(self)
        template.isUpNextButtonEnabled = true
        template.upNextTitle = "Up Next"
        template.updateNowPlayingButtons([
            CPNowPlayingShuffleButton { _ in MainActor.assumeIsolated { Player.shared.toggleShuffle() } },
            CPNowPlayingRepeatButton { _ in MainActor.assumeIsolated { Player.shared.cycleRepeat() } },
        ])
    }

    private func showNowPlaying() {
        let template = CPNowPlayingTemplate.shared
        guard connected, controller.topTemplate !== template else { return }
        if controller.templates.contains(where: { $0 === template }) {
            controller.pop(to: template, animated: true, completion: nil)
        } else {
            controller.pushTemplate(template, animated: true, completion: nil)
        }
    }

    /// The songs after the one playing; a tap plays from there.
    nonisolated func nowPlayingTemplateUpNextButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            let template = CPListTemplate(title: "Up Next", sections: [])
            template.emptyViewTitleVariants = ["Nothing Up Next"]
            if let current = player.index {
                let next = Array(player.queue.indices.dropFirst(current + 1).prefix(CPListTemplate.maximumItemCount))
                let rows = next.map { position in
                    let item = trackItem(player.queue[position])
                    item.handler = { [weak self] _, done in
                        MainActor.assumeIsolated {
                            guard let self else { return done() }
                            self.player.jump(to: position)
                            done()
                            if self.controller.topTemplate === template { self.controller.popTemplate(animated: true, completion: nil) }
                        }
                    }
                    return item
                }
                template.updateSections([CPListSection(items: rows)])
            }
            controller.pushTemplate(template, animated: true, completion: nil)
        }
    }

    /// The list the song plays from.
    nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_ nowPlayingTemplate: CPNowPlayingTemplate) {
        MainActor.assumeIsolated {
            guard let context = player.context else { return }
            open(model.page(for: context)) {}
        }
    }

    /// Marks the song playing in every list shown, and offers the list it plays from.
    private func markPlaying() {
        let id = player.current?.id
        CPNowPlayingTemplate.shared.isAlbumArtistButtonEnabled = player.current != nil && player.context != nil
        for case let list as CPListTemplate in [home, library] + controller.templates {
            for section in list.sections {
                for case let item as CPListItem in section.items where item.userInfo is String {
                    let playing = item.userInfo as? String == id
                    if item.isPlaying != playing { item.isPlaying = playing }
                }
            }
        }
    }

    // MARK: Covers

    private var placeholder: UIImage { Self.tile(symbol: "music.note", colors: [Color(white: 0.35), Color(white: 0.2)]) }

    private func showCover(of page: SidebarItem, on item: CPListItem) {
        switch page {
        case .spotifyLiked: item.setImage(Self.tile(symbol: "heart.fill", colors: [.purple, .blue]))
        case .soundCloudLikes: item.setImage(Self.tile(symbol: "heart.fill", colors: [.orange, .red]))
        case .localFolder(let id): item.setImage(Self.render(SymbolTile.localFolder(id, size: Self.side)))
        case .playlist(let playlist): showCover(model.cover(for: playlist), on: item)
        default: break
        }
    }

    /// Sets the picture at [urls] on [item] once it is read: one cover, or four in a grid.
    private func showCover(_ urls: [URL], on item: CPListItem) {
        guard !urls.isEmpty else { return }
        let parts = urls.count >= 4 ? Array(urls.prefix(4)) : [urls[0]]
        if let known = covers[parts] { return item.setImage(known) }
        Task { [weak self, weak item] in
            let store = ArtworkStore.shared
            guard let image = parts.count == 4 ? await store.composite(parts) : await store.image(parts[0]),
                  let self, let item else { return }
            let scaled = Self.scaled(image)
            self.covers[parts] = scaled
            item.setImage(scaled)
        }
    }

    /// The side of a row's picture, in points.
    private static var side: CGFloat { max(CPListItem.maximumImageSize.width, 44) }

    private static func scaled(_ image: UIImage) -> UIImage {
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size).image { _ in
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: side * 0.12).addClip()
            let scale = max(size.width / image.size.width, size.height / image.size.height)
            let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(in: CGRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2,
                                  width: drawn.width, height: drawn.height))
        }
    }

    private static func tile(symbol: String, colors: [Color]) -> UIImage {
        render(SymbolTile(symbol: symbol, colors: colors, size: side))
    }

    private static func render(_ view: some View) -> UIImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        return renderer.uiImage ?? UIImage()
    }
}
