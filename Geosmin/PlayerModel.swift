import AVFoundation
import CoreMedia
import Foundation
@preconcurrency import GeosminAudio
import MediaPlayer
import UIKit
import UniformTypeIdentifiers

struct QueueItem: Identifiable, Hashable {
    let url: URL
    let sacdTrack: Int?
    let title: String
    let artist: String
    let album: String
    let albumArtist: String
    let composer: String
    let genre: String
    var year: Int? = nil
    var trackNumber: Int? = nil
    var duration: Double = 0
    var sampleRate: Double = 0
    var bits: Int = 0
    var byteCount: Int64 = 0
    var cueStart: Double? = nil
    var cueEnd: Double? = nil
    var cueURL: URL? = nil

    var id: String {
        if let cueURL, let trackNumber {
            return "cue:\(cueURL.path)#\(trackNumber)"
        }
        if let sacdTrack {
            return "sacd:\(url.path)#\(sacdTrack)"
        }
        return url.path
    }

    var format: String {
        switch url.pathExtension.lowercased() {
        case "dsf", "dff": return "DSD"
        case "wv": return "WavPack"
        case "iso": return "SACD"
        case "flac": return "FLAC"
        case "m4a": return "ALAC"
        case "mp3": return "MP3"
        case "wav": return "WAV"
        case "aif", "aiff": return "AIFF"
        default: return url.pathExtension.uppercased()
        }
    }

    var yearName: String {
        guard let year, year > 0 else { return "Unknown Year" }
        return String(year)
    }

    var decadeName: String {
        guard let year, year > 0 else { return "Unknown Decade" }
        return "\((year / 10) * 10)s"
    }

    var artKey: String {
        AlbumArt.key(album: album, artist: albumArtist.isEmpty ? artist : albumArtist, file: url)
    }

    var duplicateKey: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !name.isEmpty else { return id }
        let rounded = Int((max(0, duration) / 2).rounded()) * 2
        return [
            name,
            artist.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            album.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
            yearName == "Unknown Year" ? "" : yearName,
            String(rounded),
        ].joined(separator: "|")
    }

    var qualityScore: Int {
        let ext = url.pathExtension.lowercased()
        let base: Int
        switch ext {
        case "dsf", "dff", "iso": base = 1200
        case "flac", "wav", "aif", "aiff", "wv", "caf", "alac": base = 1000
        case "m4a": base = 700
        case "mp3": base = 400
        default: base = 200
        }
        return base + Int(sampleRate / 1000) + bits + Int(byteCount / 200_000)
    }

    func label(for kind: LibraryGroup.Kind) -> String {
        let value: String
        switch kind {
        case .artist: value = artist
        case .album: value = album
        case .albumArtist: value = albumArtist.isEmpty ? artist : albumArtist
        case .composer: value = composer
        case .genre: value = genre
        case .decade: return decadeName
        case .year: return yearName
        }
        return value.isEmpty ? kind.unknown : value
    }

    func matches(_ rule: SmartRule) -> Bool {
        let wanted = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return false }
        if rule.field == .year {
            guard let year, let number = Int(wanted) else { return false }
            switch rule.op {
            case .isExactly: return year == number
            case .before: return year < number
            case .after: return year > number
            case .contains: return false
            }
        }
        let field: String
        switch rule.field {
        case .title: field = title
        case .artist: field = artist
        case .album: field = album
        case .albumArtist: field = albumArtist.isEmpty ? artist : albumArtist
        case .genre: field = genre
        case .composer: field = composer
        case .format: field = format
        case .year: field = ""
        }
        switch rule.op {
        case .contains: return field.range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        case .isExactly: return field.compare(wanted, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        case .before, .after: return false
        }
    }

    func matchesSearch(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        return [title, artist, album, albumArtist, composer, genre, format, yearName, decadeName].contains {
            $0.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }
}

struct RadioStation: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var url: String
}

struct LibraryGroup: Hashable {
    enum Kind: String, CaseIterable {
        case artist
        case album
        case albumArtist
        case composer
        case genre
        case decade
        case year

        var title: String {
            switch self {
            case .artist: return "Artists"
            case .album: return "Albums"
            case .albumArtist: return "Album Artists"
            case .composer: return "Composers"
            case .genre: return "Genres"
            case .decade: return "Decades"
            case .year: return "Years"
            }
        }

        var icon: String {
            switch self {
            case .artist: return "person.fill"
            case .album: return "opticaldisc.fill"
            case .albumArtist: return "person.2.crop.square.stack.fill"
            case .composer: return "person.wave.2.fill"
            case .genre: return "music.pages.fill"
            case .decade: return "calendar"
            case .year: return "calendar.badge.clock"
            }
        }

        var unknown: String {
            switch self {
            case .artist: return "Unknown Artist"
            case .album: return "Unknown Album"
            case .albumArtist: return "Unknown Album Artist"
            case .composer: return "Unknown Composer"
            case .genre: return "Unknown Genre"
            case .decade: return "Unknown Decade"
            case .year: return "Unknown Year"
            }
        }

        var singular: String {
            switch self {
            case .artist: return "artist"
            case .album: return "album"
            case .albumArtist: return "album artist"
            case .composer: return "composer"
            case .genre: return "genre"
            case .decade: return "decade"
            case .year: return "year"
            }
        }
    }

    let kind: Kind
    let name: String
}

enum LibraryPage: Hashable {
    case discover
    case tracks
    case radio
    case browse(LibraryGroup.Kind)
    case collection(LibraryGroup)
    case playlists
    case playlist(UUID)
}

final class PlaybackClock: ObservableObject {
    @Published var snapshot = PlaybackSnapshot.empty
}

@MainActor
final class PlayerModel: ObservableObject {
    @Published var queue: [QueueItem] = []
    @Published var index = 0
    /// Live playback position. The library does not observe this, so the hold menu is not rebuilt on every tick.
    let playback = PlaybackClock()
    @Published var snapshot = PlaybackSnapshot.empty {
        didSet { playback.snapshot = snapshot }
    }
    @Published var status = ""
    @Published var alertMessage: String?
    @Published var busy = false
    @Published var stations: [RadioStation] = []
    @Published var radioStation: RadioStation?
    @Published var loadingStations = false
    @Published var output = OutputDevice.unknown
    @Published var capabilities: [CapabilityRow] = []
    @Published var probing = false
    @Published var artwork: [String: UIImage] = [:]
    @Published var playlists: [Playlist] = []
    @Published var hideDuplicates = false

    nonisolated(unsafe) let engine = PlaybackEngine()
    private var orderIDs: [String] = []
    private var radioPlayer: AVPlayer?
    private var commandsInstalled = false
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var didStart = false
    private static let stationKey = "geosmin.stations"
    private static let radioSeedKey = "geosmin.radioSeeded"
    private static let hideDuplicatesKey = "geosmin.hideDuplicates"
    private nonisolated static let starterStationCount = 25
    private nonisolated static let radioDirectory = URL(string: "https://all.api.radio-browser.info/json/stations/topclick/30?hidebroken=true")!

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.stationKey),
           let saved = try? JSONDecoder().decode([RadioStation].self, from: data) {
            stations = saved
        }
        hideDuplicates = UserDefaults.standard.bool(forKey: Self.hideDuplicatesKey)
        playlists = Self.loadPlaylists()
        queue = Self.loadCachedQueue()
    }

    var library: [QueueItem] {
        guard hideDuplicates else { return queue }
        if !cachesValid { rebuildLibraryCaches() }
        return libraryCache
    }

    /// Memoized library/orderedItems views. The view body touches them on
    /// every publish - the 2.5 Hz tick re-renders the whole tree - and each
    /// recomputation is O(n) over the queue (grouping + sort, dictionary
    /// rebuild). Both caches are rebuilt together and invalidated wherever
    /// queue, orderIDs, or hideDuplicates changes.
    private var cachesValid = false
    private var libraryCache: [QueueItem] = []
    private var orderedCache: [QueueItem] = []

    private func rebuildLibraryCaches() {
        cachesValid = true
        var groups: [String: [QueueItem]] = [:]
        for item in queue {
            groups[item.duplicateKey, default: []].append(item)
        }
        var hidden: Set<String> = []
        for items in groups.values where items.count > 1 {
            let ranked = items.sorted { $0.qualityScore > $1.qualityScore }
            for extra in ranked.dropFirst() {
                hidden.insert(extra.id)
            }
        }
        libraryCache = hideDuplicates ? queue.filter { !hidden.contains($0.id) } : queue
        let byID = Dictionary(queue.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ids = orderIDs.isEmpty ? libraryCache.map(\.id) : orderIDs
        orderedCache = ids.compactMap { byID[$0] }
    }

    private func invalidateLibraryCaches() {
        cachesValid = false
    }

    var nowPlaying: QueueItem? {
        let items = orderedItems()
        guard items.indices.contains(index) else { return nil }
        return items[index]
    }

    func orderedItems() -> [QueueItem] {
        if !cachesValid { rebuildLibraryCaches() }
        return orderedCache
    }

    func setHideDuplicates(_ hidden: Bool) {
        hideDuplicates = hidden
        UserDefaults.standard.set(hidden, forKey: Self.hideDuplicatesKey)
        invalidateLibraryCaches()
        syncNextTrack()
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        let session = AVAudioSession.sharedInstance()
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.engine.clearCarrierCache()
                self?.refreshOutput()
                guard let self else { return }
                let device = self.engine.describeOutput()
                // A session tuned for a rate-negotiating route cannot follow
                // the audio to a built-in speaker or Bluetooth output. Stop
                // instead of resampling at the wrong rate; the play button
                // restarts the track on the new route.
                if self.engine.isNegotiatingSession, !device.negotiates {
                    self.engine.stop()
                    self.snapshot = .empty
                    self.status = "Stopped: \(device.name) cannot play the negotiated DAC rate."
                    self.tick()
                }
            }
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor in
                guard let self else { return }
                if let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt {
                    switch AVAudioSession.InterruptionType(rawValue: typeValue) {
                    case .began:
                        self.engine.noteInterruptionBegan()
                    case .ended:
                        var shouldResume = false
                        if let optionsValue = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt {
                            shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsValue).contains(.shouldResume)
                        }
                        self.engine.noteInterruptionEnded(shouldResume: shouldResume)
                        if shouldResume, self.radioStation != nil {
                            self.radioPlayer?.play()
                        }
                    default:
                        break
                    }
                }
                self.tick()
            }
        }
        refreshOutput()
        Task { await reloadFromDisk() }
        Task { await seedRadioIfNeeded() }
    }

    func seedRadioIfNeeded() async {
        guard stations.isEmpty, !UserDefaults.standard.bool(forKey: Self.radioSeedKey) else { return }
        await downloadPopularStations()
    }

    func downloadPopularStations() async {
        guard !loadingStations else { return }
        loadingStations = true
        defer { loadingStations = false }
        let found = await Self.fetchPopularStations(excluding: Set(stations.map(\.url)))
        if !found.isEmpty {
            stations.append(contentsOf: found)
            stations.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            saveStations()
        }
        if !stations.isEmpty {
            UserDefaults.standard.set(true, forKey: Self.radioSeedKey)
        }
    }

    func refreshOutput() {
        let engine = engine
        Task.detached {
            let device = engine.describeOutput()
            await MainActor.run { [weak self] in
                self?.output = device
            }
        }
    }

    func probeCapabilities() {
        probing = true
        capabilities = []
        status = ""
        stopRadio()
        let engine = engine
        Task.detached {
            do {
                let rows = try engine.probeCapabilities()
                await MainActor.run {
                    self.capabilities = rows
                    self.probing = false
                    self.refreshOutput()
                    self.snapshot = .empty
                }
            } catch {
                await MainActor.run {
                    self.probing = false
                    self.status = error.localizedDescription
                }
            }
        }
    }

    func groups(_ kind: LibraryGroup.Kind) -> [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for item in library {
            counts[item.label(for: kind), default: 0] += 1
        }
        return counts
            .map { (name: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if kind == .decade || kind == .year {
                    let left = Int(lhs.name.prefix(4)) ?? Int.max
                    let right = Int(rhs.name.prefix(4)) ?? Int.max
                    if left != right { return left < right }
                }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
    }

    func tracks(in group: LibraryGroup) -> [QueueItem] {
        library.filter { $0.label(for: group.kind) == group.name }
    }

    func playlist(_ id: UUID) -> Playlist? {
        playlists.first { $0.id == id }
    }

    func tracks(in playlist: Playlist) -> [QueueItem] {
        if playlist.isSmart {
            let rules = playlist.rules.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !rules.isEmpty else { return [] }
            return library.filter { item in
                let hits = rules.map { item.matches($0) }
                return playlist.matchAll ? hits.allSatisfy { $0 } : hits.contains(true)
            }
        }
        let byID = Dictionary(queue.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return playlist.trackIDs.compactMap { byID[$0] }
    }

    func save(_ playlist: Playlist) {
        if let index = playlists.firstIndex(where: { $0.id == playlist.id }) {
            playlists[index] = playlist
        } else {
            playlists.append(playlist)
        }
        playlists.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        storePlaylists()
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        storePlaylists()
    }

    func add(_ item: QueueItem, to playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }), !playlists[index].isSmart else { return }
        guard !playlists[index].trackIDs.contains(item.id) else { return }
        playlists[index].trackIDs.append(item.id)
        storePlaylists()
    }

    func remove(_ item: QueueItem, from playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[index].trackIDs.removeAll { $0 == item.id }
        storePlaylists()
    }

    func removalMessage(for item: QueueItem) -> String {
        if item.cueURL != nil {
            return "This deletes the CUE sheet and its tracks. The audio file stays in the library."
        }
        let shares = queue.filter { $0.cueURL == nil && $0.url == item.url }.count
        if item.sacdTrack != nil || shares > 1 {
            return "This deletes the file and every track that comes from it."
        }
        return "This deletes the copied file from the Geosmin library."
    }

    func removeFromLibrary(_ item: QueueItem) {
        let folder = Self.libraryFolder().path
        let target: URL
        let restore: [URL]
        if let cue = item.cueURL {
            target = cue
            restore = Array(Set(queue.filter { $0.cueURL == cue }.map(\.url)))
            queue.removeAll { $0.cueURL == cue }
        } else {
            restore = []
            target = item.url
            queue.removeAll { $0.cueURL == nil && $0.url == item.url }
            let correction = URL(fileURLWithPath: target.path + "c")
            if correction.path.hasPrefix(folder) {
                try? FileManager.default.removeItem(at: correction)
            }
        }
        if target.path.hasPrefix(folder) {
            try? FileManager.default.removeItem(at: target)
        }
        let live = Set(queue.map(\.id))
        for index in playlists.indices {
            playlists[index].trackIDs.removeAll { !live.contains($0) }
        }
        orderIDs.removeAll { !live.contains($0) }
        invalidateLibraryCaches()
        if let playing = nowPlaying, !live.contains(playing.id) {
            engine.stop()
            snapshot = .empty
        } else {
            syncNextTrack()
        }
        storePlaylists()
        guard !restore.isEmpty else { return }
        Task {
            for url in restore where FileManager.default.fileExists(atPath: url.path) {
                let made = await Self.items(for: url)
                let known = Set(queue.map(\.id))
                queue.append(contentsOf: made.filter { $0.cueURL == nil && !known.contains($0.id) })
                invalidateLibraryCaches()
            }
            await loadArtwork(for: queue)
        }
    }

    func artworkImage(for item: QueueItem) -> UIImage? {
        artwork[item.artKey]
    }

    func reloadFromDisk() async {
        if !queue.isEmpty {
            await loadCachedArtwork(for: queue)
        }
        let items = await Self.scanLibrary()
        if items != queue {
            queue = items
            invalidateLibraryCaches()
        }
        await loadArtwork(for: queue)
    }

    private func loadCachedArtwork(for items: [QueueItem]) async {
        let groups = Dictionary(grouping: items, by: \.artKey)
        let needed: [(key: String, album: String, artist: String)] = groups.compactMap { key, group in
            guard artwork[key] == nil, let sample = group.first else { return nil }
            let artist = sample.albumArtist.isEmpty ? sample.artist : sample.albumArtist
            return (key: key, album: sample.album, artist: artist)
        }
        guard !needed.isEmpty else { return }
        let loaded = await Task.detached(priority: .userInitiated) {
            var hits: [String: UIImage] = [:]
            for entry in needed {
                if let data = AlbumArt.cached(key: entry.key, album: entry.album, artist: entry.artist),
                   let image = UIImage(data: data) {
                    hits[entry.key] = image
                }
            }
            return hits
        }.value
        if !loaded.isEmpty {
            for (key, image) in loaded where artwork[key] == nil {
                artwork[key] = image
            }
        }
    }

    private func loadArtwork(for items: [QueueItem]) async {
        await loadCachedArtwork(for: items)
        let groups = Dictionary(grouping: items, by: \.artKey)
        let allowSharedCover = groups.count <= 1
        let missing: [(key: String, files: [URL], album: String, artist: String)] = groups.compactMap { key, group in
            guard artwork[key] == nil, let sample = group.first else { return nil }
            let files = Array(Set(group.map(\.url)))
            let artist = sample.albumArtist.isEmpty ? sample.artist : sample.albumArtist
            return (key: key, files: files, album: sample.album, artist: artist)
        }
        guard !missing.isEmpty else { return }
        // Bounded concurrency: each miss can fan out to a MusicBrainz search
        // plus a CoverArtArchive download, and both services rate-limit -
        // a full library would otherwise fire one request pair per album
        // simultaneously and get throttled wholesale. Four at a time keeps
        // the well-behaved path fast without tripping the limits.
        let concurrency = 4
        await withTaskGroup(of: (String, UIImage?).self) { group in
            var iterator = missing.makeIterator()
            var active = 0
            while true {
                while active < concurrency, let entry = iterator.next() {
                    active += 1
                    group.addTask {
                        guard let data = await AlbumArt.resolve(
                            key: entry.key,
                            files: entry.files,
                            album: entry.album,
                            artist: entry.artist,
                            allowSharedCover: allowSharedCover
                        ), let image = UIImage(data: data) else {
                            return (entry.key, nil)
                        }
                        return (entry.key, image)
                    }
                }
                guard active > 0 else { break }
                let (key, image) = await group.next()!
                active -= 1
                if let image {
                    artwork[key] = image
                }
            }
        }
    }

    func tick() {
        if let station = radioStation {
            let playing = radioPlayer?.timeControlStatus == .playing
            show(PlaybackSnapshot(
                title: station.name,
                formatLine: "Internet Radio",
                detail: "",
                routeLine: station.url,
                isPlaying: playing,
                position: 0,
                duration: 0,
                ended: false
            ))
            return
        }
        if let error = engine.consumePlaybackError() {
            alertMessage = error.message
            if error.stopsPlayback {
                engine.stop()
                show(.empty)
            }
            return
        }
        let transitions = engine.consumeTransitions()
        if transitions > 0 {
            let items = orderedItems()
            if !items.isEmpty {
                index = min(index + transitions, items.count - 1)
            }
            syncNextTrack()
        }
        let next = engine.snapshot()
        let ended = next.ended
        show(next)
        if ended {
            engine.acknowledgeEnd()
            advance()
        }
    }

    private var lastNowPlaying = Date.distantPast

    /// Position updates move the slider only. The library refreshes when the track or play state changes.
    private func show(_ next: PlaybackSnapshot) {
        let previous = playback.snapshot
        playback.snapshot = next
        if !sameFace(previous, next) {
            snapshot = next
        }
        let now = Date()
        if !sameFace(previous, next) || now.timeIntervalSince(lastNowPlaying) >= 1 {
            lastNowPlaying = now
            updateNowPlaying()
        }
    }

    private func sameFace(_ a: PlaybackSnapshot, _ b: PlaybackSnapshot) -> Bool {
        a.title == b.title
            && a.formatLine == b.formatLine
            && a.detail == b.detail
            && a.routeLine == b.routeLine
            && a.isPlaying == b.isPlaying
            && abs(a.duration - b.duration) < 0.05
            && a.ended == b.ended
    }

    func importFiles(_ urls: [URL]) {
        busy = true
        status = "Copying…"
        let existing = queue
        Task {
            var items: [QueueItem] = []
            var notes: [String] = []
            var pickedCover: Data?
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if AlbumArt.isImageFile(url) {
                    if pickedCover == nil { pickedCover = try? Data(contentsOf: url) }
                    continue
                }
                do {
                    if pickedCover == nil { pickedCover = AlbumArt.siblingCover(nextTo: url) }
                    let stored = try Self.store(url)
                    if stored.pathExtension.lowercased() == "cue" {
                        CueLibrary.copySiblings(of: url, into: Self.libraryFolder())
                    }
                    let made = await Self.items(for: stored)
                    if stored.pathExtension.lowercased() == "cue", made.isEmpty {
                        notes.append("\(url.lastPathComponent) needs its audio file in the library")
                    }
                    items.append(contentsOf: made)
                } catch {
                    notes.append(error.localizedDescription)
                }
            }
            let covered = Set((existing + items).compactMap { $0.cueURL == nil ? nil : $0.url.path })
            items.removeAll { $0.cueURL == nil && covered.contains($0.url.path) }
            let kept = existing.filter { $0.cueURL != nil || !covered.contains($0.url.path) }
            if let pickedCover, let first = items.first {
                let artist = first.albumArtist.isEmpty ? first.artist : first.albumArtist
                AlbumArt.remember(pickedCover, album: first.album, artist: artist)
            }
            queue = kept + items
            invalidateLibraryCaches()
            await loadArtwork(for: queue)
            busy = false
            if items.isEmpty && notes.isEmpty {
                status = "Nothing playable in that selection"
            } else {
                status = notes.joined(separator: "\n")
            }
        }
    }

    func play(_ item: QueueItem, in list: [QueueItem]) {
        let ids = list.map(\.id)
        guard let offset = ids.firstIndex(of: item.id) else { return }
        orderIDs = ids
        invalidateLibraryCaches()
        play(at: offset)
    }

    func play(at newIndex: Int) {
        let items = orderedItems()
        guard items.indices.contains(newIndex) else { return }
        stopRadio()
        index = newIndex
        let item = items[newIndex]
        let upcoming = items.indices.contains(newIndex + 1) ? Self.queuedTrack(items[newIndex + 1]) : nil
        status = ""
        alertMessage = nil
        installCommands()
        let engine = engine
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try engine.play(
                    url: item.url,
                    sacdTrack: item.sacdTrack,
                    title: item.title,
                    cueStart: item.cueStart,
                    cueEnd: item.cueEnd,
                    next: upcoming
                )
                DispatchQueue.main.async {
                    self.refreshOutput()
                    self.tick()
                }
            } catch {
                DispatchQueue.main.async { self.alertMessage = error.localizedDescription }
            }
        }
    }

    private func syncNextTrack() {
        guard radioStation == nil else { return }
        let items = orderedItems()
        let upcoming = items.indices.contains(index + 1) ? Self.queuedTrack(items[index + 1]) : nil
        engine.setNext(upcoming)
    }

    private static func queuedTrack(_ item: QueueItem) -> QueuedTrack {
        QueuedTrack(
            url: item.url,
            sacdTrack: item.sacdTrack,
            title: item.title,
            cueStart: item.cueStart,
            cueEnd: item.cueEnd
        )
    }

    func seekDisplayed(to position: Double) {
        engine.seek(to: max(0, position))
    }

    func toggle() {
        if radioStation != nil {
            if snapshot.isPlaying {
                radioPlayer?.pause()
            } else {
                radioPlayer?.play()
            }
            tick()
            return
        }
        if snapshot.isPlaying {
            engine.pause()
        } else if engine.snapshot().duration > 0 && !snapshot.title.isEmpty {
            engine.resume()
        } else {
            play(at: index)
            return
        }
        tick()
    }

    func next() {
        if let station = radioStation, let current = stations.firstIndex(of: station), stations.count > 1 {
            play(station: stations[(current + 1) % stations.count])
            return
        }
        let count = orderedItems().count
        guard count > 0 else { return }
        let nextIndex = index + 1
        if nextIndex < count {
            play(at: nextIndex)
        } else {
            engine.stop()
            tick()
        }
    }

    func previous() {
        if let station = radioStation, let current = stations.firstIndex(of: station), stations.count > 1 {
            play(station: stations[(current - 1 + stations.count) % stations.count])
            return
        }
        if playback.snapshot.position > 3 {
            engine.seek(to: 0)
            tick()
            return
        }
        guard !orderedItems().isEmpty else { return }
        play(at: max(0, index - 1))
    }

    func addStation(name: String, url: String) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = URL(string: trimmedURL), parsed.scheme == "http" || parsed.scheme == "https" else {
            status = "A station needs an http or https address"
            return
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        stations.append(RadioStation(id: UUID(), name: trimmedName.isEmpty ? parsed.host ?? trimmedURL : trimmedName, url: trimmedURL))
        saveStations()
        status = ""
    }

    func deleteStations(at offsets: IndexSet) {
        let removed = offsets.map { stations[$0] }
        stations.remove(atOffsets: offsets)
        if let current = radioStation, removed.contains(current) {
            stopRadio()
            snapshot = .empty
        }
        saveStations()
    }

    func play(station: RadioStation) {
        guard let url = URL(string: station.url) else {
            status = "That station address is not valid"
            return
        }
        engine.stop()
        installCommands()
        // The engine only sets .playback when a file plays. A station played
        // first would otherwise run under the default audio category: muted
        // by the silent switch and dead once the app leaves the foreground,
        // despite the background-audio declaration.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        let player = AVPlayer(url: url)
        radioPlayer = player
        radioStation = station
        player.play()
        status = ""
        tick()
    }

    static let readableTypes: [UTType] = {
        var types: [UTType] = [.item, .data, .audio, .image, .jpeg, .png, .wav, .aiff, .mp3]
        for ext in ["flac", "dsf", "dff", "wv", "iso", "m4a", "caf", "cue"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        if let iso = UTType("public.iso-image") { types.append(iso) }
        return types
    }()

    private func advance() {
        let nextIndex = index + 1
        if nextIndex < orderedItems().count {
            play(at: nextIndex)
        } else {
            engine.stop()
            tick()
        }
    }

    private func installCommands() {
        guard !commandsInstalled else { return }
        commandsInstalled = true
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.toggleIfPaused() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async {
                self?.engine.pause()
                self?.tick()
            }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.toggle() }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.next() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.previous() }
            return .success
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else {
                return .commandFailed
            }
            self?.engine.seek(to: position)
            DispatchQueue.main.async { self?.tick() }
            return .success
        }
    }

    private func toggleIfPaused() {
        if snapshot.isPlaying { return }
        toggle()
    }

    private func updateNowPlaying() {
        let shown = playback.snapshot
        guard !shown.title.isEmpty else {
            // Nothing is loaded (or playback was stopped): drop the stale
            // lock-screen/Control-Center info instead of leaving the finished
            // track there with dead controls.
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        let item = nowPlaying
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: shown.title,
            MPMediaItemPropertyPlaybackDuration: shown.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: shown.position,
            MPNowPlayingInfoPropertyPlaybackRate: shown.isPlaying ? 1.0 : 0.0,
        ]
        if let artist = item?.artist, !artist.isEmpty {
            info[MPMediaItemPropertyArtist] = artist
        }
        if let item, let image = artwork[item.artKey] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    nonisolated private static func libraryFolder() -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Library", isDirectory: true)
    }

    private func stopRadio() {
        radioPlayer?.pause()
        radioPlayer = nil
        radioStation = nil
    }

    private func saveStations() {
        if let data = try? JSONEncoder().encode(stations) {
            UserDefaults.standard.set(data, forKey: Self.stationKey)
        }
    }

    private nonisolated static func fetchPopularStations(excluding known: Set<String>) async -> [RadioStation] {
        var request = URLRequest(url: radioDirectory)
        request.setValue("Geosmin iOS (local.geosmin.ios)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var seen = known
        var stations: [RadioStation] = []
        for entry in rows {
            guard stations.count < starterStationCount else { break }
            guard let station = popularStation(from: entry), seen.insert(station.url).inserted else { continue }
            stations.append(station)
        }
        return stations
    }

    private nonisolated static func popularStation(from entry: [String: Any]) -> RadioStation? {
        let name = (entry["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawURL = (entry["url_resolved"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (entry["url"] as? String ?? "")
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host != "localhost",
              !host.hasSuffix(".local") else { return nil }
        return RadioStation(id: UUID(), name: name, url: url.absoluteString)
    }

    private struct CachedLibrary: Codable {
        let entries: [CachedFile]
    }

    private struct CachedFile: Codable {
        let filename: String
        let size: Int64
        let modified: TimeInterval
        let items: [CachedQueueItem]
    }

    private struct CachedQueueItem: Codable {
        let filename: String
        let sacdTrack: Int?
        let title: String
        let artist: String
        let album: String
        let albumArtist: String
        let composer: String
        let genre: String
        let year: Int?
        let trackNumber: Int?
        let duration: Double
        let sampleRate: Double
        let bits: Int
        let byteCount: Int64
        let cueStart: Double?
        let cueEnd: Double?
        let cueFilename: String?

        init(_ item: QueueItem) {
            filename = item.url.lastPathComponent
            sacdTrack = item.sacdTrack
            title = item.title
            artist = item.artist
            album = item.album
            albumArtist = item.albumArtist
            composer = item.composer
            genre = item.genre
            year = item.year
            trackNumber = item.trackNumber
            duration = item.duration
            sampleRate = item.sampleRate
            bits = item.bits
            byteCount = item.byteCount
            cueStart = item.cueStart
            cueEnd = item.cueEnd
            cueFilename = item.cueURL?.lastPathComponent
        }

        func toQueueItem(in folder: URL) -> QueueItem {
            QueueItem(
                url: folder.appendingPathComponent(filename),
                sacdTrack: sacdTrack,
                title: title,
                artist: artist,
                album: album,
                albumArtist: albumArtist,
                composer: composer,
                genre: genre,
                year: year,
                trackNumber: trackNumber,
                duration: duration,
                sampleRate: sampleRate,
                bits: bits,
                byteCount: byteCount,
                cueStart: cueStart,
                cueEnd: cueEnd,
                cueURL: cueFilename.map { folder.appendingPathComponent($0) }
            )
        }
    }

    nonisolated private static func libraryCacheFile() -> URL {
        libraryFolder().deletingLastPathComponent().appendingPathComponent("library-cache.json")
    }

    nonisolated private static func loadCachedLibrary() -> CachedLibrary? {
        guard let data = try? Data(contentsOf: libraryCacheFile()) else { return nil }
        return try? JSONDecoder().decode(CachedLibrary.self, from: data)
    }

    private static func loadCachedQueue() -> [QueueItem] {
        guard let cached = loadCachedLibrary() else { return [] }
        let folder = libraryFolder()
        return cached.entries.flatMap { entry in
            entry.items.map { $0.toQueueItem(in: folder) }
        }
    }

    nonisolated private static func saveCachedLibrary(_ entries: [CachedFile]) {
        guard let data = try? JSONEncoder().encode(CachedLibrary(entries: entries)) else { return }
        try? data.write(to: libraryCacheFile(), options: .atomic)
    }

    nonisolated private static func fileStamp(_ url: URL) -> (size: Int64, modified: TimeInterval) {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let size = Int64(values?.fileSize ?? 0)
        let modified = values?.contentModificationDate?.timeIntervalSince1970 ?? 0
        return (size, modified)
    }

    nonisolated private static func scanLibrary() async -> [QueueItem] {
        let folder = libraryFolder()
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else {
            return []
        }
        let existing = Dictionary(
            (loadCachedLibrary()?.entries ?? []).map { ($0.filename, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var found: [QueueItem] = []
        var newEntries: [CachedFile] = []
        let sorted = urls
            .filter {
                let ext = $0.pathExtension.lowercased()
                return ext != "wvc" && !AlbumArt.isImageFile($0) && !$0.lastPathComponent.hasPrefix(".")
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        var covered: Set<String> = []
        for url in sorted where url.pathExtension.lowercased() == "cue" {
            let stamp = fileStamp(url)
            let tracks = await items(for: url)
            covered.formUnion(tracks.map(\.url.path))
            found.append(contentsOf: tracks)
            newEntries.append(CachedFile(
                filename: url.lastPathComponent,
                size: stamp.size,
                modified: stamp.modified,
                items: tracks.map(CachedQueueItem.init)
            ))
        }
        for url in sorted where url.pathExtension.lowercased() != "cue" && !covered.contains(url.path) {
            let name = url.lastPathComponent
            let stamp = fileStamp(url)
            let tracks: [QueueItem]
            if let hit = existing[name],
               hit.size == stamp.size,
               abs(hit.modified - stamp.modified) < 1,
               !hit.items.isEmpty {
                tracks = hit.items.map { $0.toQueueItem(in: folder) }
            } else {
                tracks = await items(for: url)
            }
            found.append(contentsOf: tracks)
            newEntries.append(CachedFile(
                filename: name,
                size: stamp.size,
                modified: stamp.modified,
                items: tracks.map(CachedQueueItem.init)
            ))
        }
        saveCachedLibrary(newEntries)
        return found
    }

    nonisolated private static func items(for stored: URL) async -> [QueueItem] {
        if stored.pathExtension.lowercased() == "cue" {
            return await CueLibrary.tracks(in: stored)
        }
        if stored.pathExtension.lowercased() == "iso" {
            guard let disc = SACDCatalog.probe(stored) else { return [] }
            let bytes = (try? FileManager.default.attributesOfItem(atPath: stored.path)[.size] as? NSNumber)?.int64Value ?? 0
            return disc.tracks.map { track in
                let name = track.title.isEmpty ? "Track \(track.number)" : track.title
                let performer = track.performer.isEmpty ? disc.albumArtist : track.performer
                return QueueItem(
                    url: stored,
                    sacdTrack: track.number,
                    title: name,
                    artist: performer,
                    album: disc.albumTitle,
                    albumArtist: disc.albumArtist,
                    composer: "",
                    genre: "",
                    trackNumber: track.number,
                    duration: track.duration,
                    sampleRate: 2_822_400,
                    bits: 1,
                    byteCount: bytes
                )
            }
        }
        let tags = await readTags(stored)
        let fallback = stored.deletingPathExtension().lastPathComponent
        let bytes = (try? FileManager.default.attributesOfItem(atPath: stored.path)[.size] as? NSNumber)?.int64Value ?? 0
        return [QueueItem(
            url: stored,
            sacdTrack: nil,
            title: tags.title.isEmpty ? fallback : tags.title,
            artist: tags.artist,
            album: tags.album,
            albumArtist: tags.albumArtist,
            composer: tags.composer,
            genre: tags.genre,
            year: tags.year,
            trackNumber: tags.trackNumber,
            duration: tags.duration,
            sampleRate: tags.sampleRate,
            bits: tags.bits,
            byteCount: bytes
        )]
    }

    private struct Tags {
        var title = ""
        var artist = ""
        var album = ""
        var albumArtist = ""
        var composer = ""
        var genre = ""
        var year: Int?
        var trackNumber: Int?
        var duration = 0.0
        var sampleRate = 0.0
        var bits = 0
    }

    nonisolated private static func readTags(_ url: URL) async -> Tags {
        let parsed = FileTags.read(url)
        var tags = Tags(
            title: parsed.title,
            artist: parsed.artist,
            album: parsed.album,
            albumArtist: parsed.albumArtist,
            composer: parsed.composer,
            genre: parsed.genre,
            year: parsed.year,
            trackNumber: parsed.trackNumber,
            duration: parsed.duration,
            sampleRate: parsed.sampleRate,
            bits: parsed.bits
        )
        let ext = url.pathExtension.lowercased()
        let needsAsset = ["m4a", "aac", "caf", "alac"].contains(ext) && (tags.title.isEmpty || tags.sampleRate == 0)
        guard needsAsset else { return tags }
        guard let assetTags = await assetTags(url) else { return tags }
        if tags.title.isEmpty { tags.title = assetTags.title }
        if tags.artist.isEmpty { tags.artist = assetTags.artist }
        if tags.album.isEmpty { tags.album = assetTags.album }
        if tags.albumArtist.isEmpty { tags.albumArtist = assetTags.albumArtist }
        if tags.composer.isEmpty { tags.composer = assetTags.composer }
        if tags.genre.isEmpty { tags.genre = assetTags.genre }
        if tags.year == nil { tags.year = assetTags.year }
        if tags.trackNumber == nil { tags.trackNumber = assetTags.trackNumber }
        if tags.duration == 0 { tags.duration = assetTags.duration }
        if tags.sampleRate == 0 { tags.sampleRate = assetTags.sampleRate }
        if tags.bits == 0 { tags.bits = assetTags.bits }
        return tags
    }

    /// AVFoundation's metadata loader never returns for some files. Give up instead of leaving Details spinning.
    nonisolated private static func assetTags(_ url: URL) async -> Tags? {
        await withTaskGroup(of: Tags?.self) { group in
            group.addTask {
                await loadAssetTags(url)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                return nil
            }
            let tags = await group.next() ?? nil
            group.cancelAll()
            return tags
        }
    }

    nonisolated private static func loadAssetTags(_ url: URL) async -> Tags {
        let asset = AVURLAsset(url: url)
        var tags = Tags()
        if let common = try? await asset.load(.commonMetadata) {
            tags.title = await text(common, key: .commonKeyTitle)
            tags.artist = await text(common, key: .commonKeyArtist)
            tags.album = await text(common, key: .commonKeyAlbumName)
            tags.genre = await text(common, key: .commonKeyType)
            tags.year = year(from: await text(common, key: .commonKeyCreationDate))
        }
        if let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 {
            tags.duration = duration.seconds
        }
        if let track = try? await asset.loadTracks(withMediaType: .audio).first,
           let descriptions = try? await track.load(.formatDescriptions),
           let basic = (descriptions.first).flatMap({ CMAudioFormatDescriptionGetStreamBasicDescription($0) })?.pointee {
            tags.sampleRate = basic.mSampleRate
            tags.bits = Int(basic.mBitsPerChannel)
        }
        let albumArtistIDs: Set<AVMetadataIdentifier> = [
            .iTunesMetadataAlbumArtist, .id3MetadataBand,
        ]
        let composerIDs: Set<AVMetadataIdentifier> = [
            .iTunesMetadataComposer, .id3MetadataComposer, .quickTimeMetadataComposer,
        ]
        let yearIDs: Set<AVMetadataIdentifier> = [
            .id3MetadataYear, .id3MetadataDate, .id3MetadataRecordingTime,
            .iTunesMetadataReleaseDate, .quickTimeMetadataYear, .quickTimeMetadataCreationDate,
        ]
        let trackIDs: Set<AVMetadataIdentifier> = [
            .id3MetadataTrackNumber, .iTunesMetadataTrackNumber,
        ]
        if let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                guard let items = try? await asset.loadMetadata(for: format) else { continue }
                for item in items {
                    guard let identifier = item.identifier else { continue }
                    let value = ((try? await item.load(.stringValue)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !value.isEmpty else { continue }
                    if albumArtistIDs.contains(identifier) { tags.albumArtist = value }
                    if composerIDs.contains(identifier) { tags.composer = value }
                    if yearIDs.contains(identifier), let parsed = year(from: value) { tags.year = parsed }
                    if trackIDs.contains(identifier), let number = trackNumber(from: value) { tags.trackNumber = number }
                }
            }
        }
        return tags
    }

    nonisolated private static func year(from text: String) -> Int? {
        guard let match = text.range(of: #"\b(?:19|20)\d{2}\b"#, options: .regularExpression) else { return nil }
        return Int(text[match])
    }

    nonisolated private static func trackNumber(from text: String) -> Int? {
        let digits = text.prefix { $0.isNumber }
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }

    private static func playlistFile() -> URL {
        libraryFolder().deletingLastPathComponent().appendingPathComponent("playlists.json")
    }

    private static func loadPlaylists() -> [Playlist] {
        guard let data = try? Data(contentsOf: playlistFile()),
              let saved = try? JSONDecoder().decode([Playlist].self, from: data) else { return [] }
        return saved.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func storePlaylists() {
        guard let data = try? JSONEncoder().encode(playlists) else { return }
        try? data.write(to: Self.playlistFile(), options: .atomic)
    }

    nonisolated private static func text(_ items: [AVMetadataItem], key: AVMetadataKey) async -> String {
        guard let item = items.first(where: { $0.commonKey == key }) else { return "" }
        return ((try? await item.load(.stringValue)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func store(_ url: URL) throws -> URL {
        let folder = libraryFolder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(url.lastPathComponent)
        if !FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.copyItem(at: url, to: dest)
        }
        let correction = URL(fileURLWithPath: url.path + "c")
        if FileManager.default.fileExists(atPath: correction.path) {
            let correctionDest = URL(fileURLWithPath: dest.path + "c")
            if !FileManager.default.fileExists(atPath: correctionDest.path) {
                try FileManager.default.copyItem(at: correction, to: correctionDest)
            }
        }
        return dest
    }
}
