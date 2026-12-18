import GeosminAudio
import SwiftUI
import UIKit

private struct CoverArt: View {
    let image: UIImage?
    let side: CGFloat
    let corner: CGFloat
    let symbol: String

    var body: some View {
        RoundedRectangle(cornerRadius: corner)
            .fill(Color.white.opacity(0.08))
            .frame(width: side, height: side)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: symbol)
                        .font(side > 80 ? .largeTitle : .body)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner))
    }
}

private struct MarqueeText: View {
    let text: String

    var body: some View {
        GeometryReader { geo in
            MarqueeLine(text: text, box: geo.size.width)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 16)
    }
}

private struct MarqueeLine: View {
    let text: String
    let box: CGFloat
    @State private var textWidth: CGFloat = 0

    var body: some View {
        let travel = max(0, textWidth - box)
        let overflow = travel > 1
        let duration = max(2.8, Double(travel) / 28)
        PhaseAnimator([false, true], trigger: "\(text)|\(overflow)") { atEnd in
            Text(text)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .background {
                    GeometryReader { proxy in
                        Color.clear
                            .onAppear { store(proxy.size.width) }
                            .onChange(of: proxy.size.width) { _, new in store(new) }
                    }
                }
                .offset(x: atEnd && overflow ? -travel : 0)
        } animation: { _ in
            overflow ? .easeInOut(duration: duration).delay(0.8) : .linear(duration: 0)
        }
        .frame(width: max(box, 0), alignment: .leading)
        .clipped()
    }

    private func store(_ width: CGFloat) {
        if abs(width - textWidth) > 0.5 {
            textWidth = width
        }
    }
}

private let libraryBackground = Color(red: 0.11, green: 0.11, blue: 0.12)
private let playerBackground = Color(red: 0.16, green: 0.16, blue: 0.17)
private let menuBackground = Color(red: 0.08, green: 0.08, blue: 0.09)

private enum ActiveSheet: Identifiable {
    case track(QueueItem, playlist: Playlist?)
    case addStation
    case capabilities
    case playlistEditor(Playlist)

    var id: String {
        switch self {
        case .track(let item, let playlist):
            return "track:\(item.id):\(playlist?.id.uuidString ?? "")"
        case .addStation:
            return "addStation"
        case .capabilities:
            return "capabilities"
        case .playlistEditor(let playlist):
            return "editor:\(playlist.id.uuidString)"
        }
    }
}

struct PlayerView: View {
    @StateObject private var model = PlayerModel()
    @State private var showImporter = false
    @State private var menuOpen = false
    @State private var page: LibraryPage = .discover
    @State private var activeSheet: ActiveSheet?
    @State private var queuedSheet: ActiveSheet?
    @State private var stationName = ""
    @State private var stationURL = ""
    @State private var query = ""
    @State private var pendingDelete: QueueItem?
    @State private var pendingAdd: QueueItem?

    var body: some View {
        ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                libraryHeader
                pageContent
                playerBar
            }
            .background(libraryBackground)
            .simultaneousGesture(openMenuGesture)

            if menuOpen {
                Color.black.opacity(0.45)
                    .ignoresSafeArea()
                    .onTapGesture { menuOpen = false }
                menu
                    .transition(.move(edge: .leading))
                    .simultaneousGesture(closeMenuGesture)
            }
        }
        .animation(.easeOut(duration: 0.2), value: menuOpen)
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: PlayerModel.readableTypes,
            allowsMultipleSelection: true
        ) { result in
            if case .success(let urls) = result {
                model.importFiles(urls)
            } else if case .failure(let error) = result {
                model.status = error.localizedDescription
            }
        }
        .sheet(item: $activeSheet, onDismiss: {
            if let next = queuedSheet {
                queuedSheet = nil
                activeSheet = next
            } else {
                pendingAdd = nil
            }
        }) { sheet in
            switch sheet {
            case .track(let item, let playlist):
                TrackDetailSheet(
                    item: item,
                    playlist: playlist,
                    playlists: model.playlists.filter { !$0.isSmart },
                    removalMessage: model.removalMessage(for: item),
                    onAddToPlaylist: { playlistID in
                        model.add(item, to: playlistID)
                    },
                    onNewPlaylist: {
                        pendingAdd = item
                        queuedSheet = .playlistEditor(Playlist(name: ""))
                        activeSheet = nil
                    },
                    onRemoveFromPlaylist: {
                        if let playlist {
                            model.remove(item, from: playlist.id)
                        }
                        activeSheet = nil
                    },
                    onRemoveFromLibrary: {
                        model.removeFromLibrary(item)
                        activeSheet = nil
                    }
                )
            case .addStation:
                addStationSheet
            case .capabilities:
                capabilitiesSheet
            case .playlistEditor(let draft):
                PlaylistEditor(playlist: draft) { saved in
                    let added = pendingAdd
                    model.save(saved)
                    if let added, !saved.isSmart {
                        model.add(added, to: saved.id)
                    }
                    pendingAdd = nil
                    page = .playlist(saved.id)
                    activeSheet = nil
                }
            }
        }
        .alert(
            model.alertMessage ?? "",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        }
        .confirmationDialog(
            "Remove from the library?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let pendingDelete { model.removeFromLibrary(pendingDelete) }
                pendingDelete = nil
            }
            Button("Cancel", role: .cancel) { pendingDelete = nil }
        } message: {
            Text(pendingDelete.map { model.removalMessage(for: $0) } ?? "")
        }
        .onOpenURL { model.importFiles([$0]) }
        .task { model.start() }
        // Lifetime-bound polling instead of an inline
        // Timer.publish(...).autoconnect(): the struct re-initializes on
        // every re-render, and each pass constructed - and autoconnect()
        // started - a fresh 2.5 Hz timer whose teardown was left to Combine
        // deallocation. The loop exits on cancellation when the view leaves.
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 400_000_000) }
                catch { return }
                model.tick()
            }
        }
    }

    private var libraryHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Button {
                    menuOpen = true
                } label: {
                    Image(systemName: "line.3.horizontal")
                        .font(.title2)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showsBack {
                    Button {
                        page = parentPage
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.title3.weight(.semibold))
                            .frame(width: 36, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Text(pageTitle)
                    .font(.largeTitle.bold())
                    .lineLimit(1)
                Spacer(minLength: 8)
                headerAction
            }
            Text(pageSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            if !model.status.isEmpty {
                Text(model.status)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(libraryBackground)
    }

    @ViewBuilder
    private var pageContent: some View {
        switch page {
        case .discover:
            discoverPage
        case .tracks:
            trackPage(matching(model.library), empty: "Library is empty")
        case .radio:
            radioPage
        case .browse(let kind):
            browsePage(kind)
        case .collection(let group):
            trackPage(matching(model.tracks(in: group)), empty: "No tracks")
        case .playlists:
            playlistsPage
        case .playlist(let id):
            if let playlist = model.playlist(id) {
                trackPage(matching(model.tracks(in: playlist)), empty: "No tracks", playlist: playlist)
            } else {
                emptyLibrary(message: "This playlist is gone.")
            }
        }
    }

    private var discoverPage: some View {
        let albums = model.groups(.album).filter { group in
            group.name != LibraryGroup.Kind.album.unknown && groupMatches(group.name, kind: .album)
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !albums.isEmpty {
                    Text("Albums")
                        .font(.title3.bold())
                        .padding(.horizontal, 20)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(albums, id: \.name) { album in
                                Button {
                                    page = .collection(LibraryGroup(kind: .album, name: album.name))
                                } label: {
                                    VStack(alignment: .leading, spacing: 8) {
                                        CoverArt(
                                            image: model.tracks(in: LibraryGroup(kind: .album, name: album.name)).first.flatMap { model.artworkImage(for: $0) },
                                            side: 140,
                                            corner: 8,
                                            symbol: "opticaldisc.fill"
                                        )
                                        Text(album.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                            .frame(width: 140, alignment: .leading)
                                        Text("\(album.count) tracks")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 20)
                    }
                }
                if model.library.isEmpty {
                    emptyLibrary(message: "Tap Import and choose a file. Tracks stay in this list.")
                        .frame(minHeight: 320)
                } else {
                    Text("Tracks")
                        .font(.title3.bold())
                        .padding(.horizontal, 20)
                    trackStack(matching(model.library))
                }
            }
            .padding(.vertical, 8)
        }
    }

    private func browsePage(_ kind: LibraryGroup.Kind) -> some View {
        let groups = model.groups(kind).filter { groupMatches($0.name, kind: kind) }
        return Group {
            if groups.isEmpty {
                emptyLibrary(message: "Nothing here yet.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(groups, id: \.name) { group in
                            Button {
                                page = .collection(LibraryGroup(kind: kind, name: group.name))
                            } label: {
                                HStack(spacing: 12) {
                                    if kind == .album, let sample = model.tracks(in: LibraryGroup(kind: .album, name: group.name)).first {
                                        CoverArt(image: model.artworkImage(for: sample), side: 44, corner: 6, symbol: kind.icon)
                                    } else {
                                        Image(systemName: kind.icon)
                                            .frame(width: 28)
                                            .foregroundStyle(.secondary)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(group.name)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text("\(group.count) tracks")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var radioPage: some View {
        Group {
            if model.stations.isEmpty {
                VStack(spacing: 16) {
                    Spacer()
                    if model.loadingStations {
                        ProgressView()
                        Text("Fetching popular stations…")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 48))
                            .foregroundStyle(.secondary)
                        Text("No stations yet")
                            .font(.title2.bold())
                        Text("Add a station of your own, or start with some popular ones.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                        Button("Download Popular Stations") {
                            Task { await model.downloadPopularStations() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.stations.filter { station in
                        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !text.isEmpty else { return true }
                        return station.name.localizedStandardContains(text) || station.url.localizedStandardContains(text)
                    }) { station in
                        Button {
                            model.play(station: station)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(station.name)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(station.url)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if model.radioStation == station && model.snapshot.isPlaying {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(libraryBackground)
                    }
                    .onDelete(perform: model.deleteStations)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func trackPage(_ items: [QueueItem], empty: String, playlist: Playlist? = nil) -> some View {
        Group {
            if items.isEmpty {
                emptyLibrary(message: emptyMessage(empty, playlist: playlist))
            } else {
                List {
                    ForEach(items) { item in
                        trackRow(item, in: items, playlist: playlist)
                            .swipeActions(edge: .trailing) {
                                if let playlist, !playlist.isSmart {
                                    Button("Remove") { model.remove(item, from: playlist.id) }
                                        .tint(.orange)
                                }
                                Button("Delete") { pendingDelete = item }
                                    .tint(.red)
                            }
                            .listRowBackground(item.id == currentTrackID ? Color.white.opacity(0.06) : libraryBackground)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func trackStack(_ items: [QueueItem]) -> some View {
        LazyVStack(spacing: 0) {
            ForEach(items) { item in
                trackRow(item, in: items, playlist: nil)
                    .padding(.horizontal, 20)
                    .background(item.id == currentTrackID ? Color.white.opacity(0.06) : Color.clear)
            }
        }
    }

    private func trackRow(_ item: QueueItem, in items: [QueueItem], playlist: Playlist?) -> some View {
        HStack(spacing: 8) {
            Button {
                model.play(item, in: items)
            } label: {
                HStack(spacing: 12) {
                    CoverArt(image: model.artworkImage(for: item), side: 44, corner: 6, symbol: "music.note")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title)
                            .font(.body)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(trackSubtitle(item))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(item.format)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.white.opacity(0.08), in: Capsule())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                activeSheet = .track(item, playlist: playlist)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Details and track options")
        }
    }

    private var playlistsPage: some View {
        Group {
            let rows = model.playlists.filter { playlist in
                let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty || playlist.name.localizedStandardContains(text)
            }
            if rows.isEmpty {
                emptyLibrary(message: model.playlists.isEmpty ? "Create a playlist, or a smart playlist that fills itself from the library." : "No matches")
            } else {
                List {
                    ForEach(rows) { playlist in
                        Button {
                            page = .playlist(playlist.id)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: playlist.isSmart ? "wand.and.stars" : "music.note.list")
                                    .frame(width: 28)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(playlist.name)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(playlist.isSmart ? "Smart playlist" : "\(model.tracks(in: playlist).count) tracks")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(libraryBackground)
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { rows[$0].id }
                        if case .playlist(let current) = page, ids.contains(current) {
                            page = .playlists
                        }
                        ids.forEach { model.deletePlaylist($0) }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var menu: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                Text("Geosmin")
                    .font(.title2.bold())
                    .padding(.horizontal, 20)
                    .padding(.top, 20)
                    .padding(.bottom, 12)
                menuButton("Discover", icon: "sparkles", page: .discover, count: model.library.count)
                menuButton("Tracks", icon: "music.note", page: .tracks, count: model.library.count)
                menuButton("Internet Radio", icon: "dot.radiowaves.left.and.right", page: .radio, count: model.stations.count)
                menuButton("Playlists", icon: "music.note.list", page: .playlists, count: model.playlists.count)
                ForEach(model.playlists) { playlist in
                    menuButton(
                        playlist.name,
                        icon: playlist.isSmart ? "wand.and.stars" : "list.bullet",
                        page: .playlist(playlist.id),
                        count: model.tracks(in: playlist).count
                    )
                }
                Divider()
                    .padding(.vertical, 8)
                    .padding(.horizontal, 20)
                ForEach(LibraryGroup.Kind.allCases, id: \.self) { kind in
                    menuButton(kind.title, icon: kind.icon, page: .browse(kind), count: model.groups(kind).count)
                }
                Toggle(isOn: Binding(
                    get: { model.hideDuplicates },
                    set: { model.setHideDuplicates($0) }
                )) {
                    Text("Hide duplicate songs")
                        .font(.subheadline)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity)
        .background(menuBackground)
    }

    private func menuButton(_ title: String, icon: String, page destination: LibraryPage, count: Int) -> some View {
        Button {
            page = destination
            menuOpen = false
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .frame(width: 24)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(count)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.white.opacity(menuSelected(destination) ? 0.08 : 0.001),
                in: RoundedRectangle(cornerRadius: 8)
            )
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private var capabilitiesSheet: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Output", value: model.output.name)
                    LabeledContent("Connection", value: model.output.kind)
                }
                Section {
                    if model.probing && model.capabilities.isEmpty {
                        HStack {
                            ProgressView()
                            Text("Checking sample rates…")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(model.capabilities) { row in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: row.opened ? "checkmark.circle.fill" : "xmark.circle")
                                .foregroundStyle(row.opened ? Color.green : Color.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.label)
                                Text(row.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } header: {
                    Text("Rates this DAC opened")
                }
            }
            .navigationTitle("DAC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { activeSheet = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Again") { model.probeCapabilities() }
                        .disabled(model.probing)
                }
            }
            .onAppear { model.probeCapabilities() }
        }
    }

    private var addStationSheet: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $stationName)
                TextField("Stream URL", text: $stationURL)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
            }
            .navigationTitle("Add Station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { activeSheet = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        model.addStation(name: stationName, url: stationURL)
                        stationName = ""
                        stationURL = ""
                        activeSheet = nil
                    }
                    .disabled(stationURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
    }

    private var playerBar: some View {
        PlayerBar(
            playback: model.playback,
            artwork: currentArt,
            radio: model.radioStation != nil,
            output: model.output,
            onSeek: { model.seekDisplayed(to: $0) },
            onPrevious: model.previous,
            onToggle: model.toggle,
            onNext: model.next,
            onCapabilities: { activeSheet = .capabilities }
        )
    }

    private func clock(_ time: Double) -> String {
        guard time.isFinite, time > 0 else { return "0:00" }
        let seconds = Int(time.rounded())
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private func emptyLibrary(message: String) -> some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "music.note.list")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(pageTitle)
                .font(.title2.bold())
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var pageTitle: String {
        switch page {
        case .discover: return "Discover"
        case .tracks: return "Tracks"
        case .radio: return "Internet Radio"
        case .browse(let kind): return kind.title
        case .collection(let group): return group.name
        case .playlists: return "Playlists"
        case .playlist(let id): return model.playlist(id)?.name ?? "Playlist"
        }
    }

    private var showsBack: Bool {
        if case .collection = page { return true }
        if case .playlist = page { return true }
        return false
    }

    private var parentPage: LibraryPage {
        if case .collection(let group) = page {
            return .browse(group.kind)
        }
        if case .playlist = page {
            return .playlists
        }
        return .discover
    }

    @ViewBuilder
    private var headerAction: some View {
        if page == .radio {
            Button("Add") { activeSheet = .addStation }
                .buttonStyle(.borderedProminent)
        } else if page == .playlists {
            Button("New") { activeSheet = .playlistEditor(Playlist(name: "")) }
                .buttonStyle(.borderedProminent)
        } else if case .playlist(let id) = page, let playlist = model.playlist(id) {
            Button("Edit") { activeSheet = .playlistEditor(playlist) }
                .buttonStyle(.borderedProminent)
        } else {
            Button("Import") { showImporter = true }
                .buttonStyle(.borderedProminent)
                .disabled(model.busy)
        }
    }

    private var pageSubtitle: String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        switch page {
        case .discover, .tracks:
            if model.library.isEmpty { return "No music" }
            if text.isEmpty { return "\(model.library.count) tracks" }
            return "\(matching(model.library).count) matches"
        case .radio:
            return model.stations.isEmpty ? "No stations" : "\(model.stations.count) stations"
        case .browse(let kind):
            let count = model.groups(kind).filter { groupMatches($0.name, kind: kind) }.count
            return "\(count) \(kind.singular)\(count == 1 ? "" : "s")"
        case .collection(let group):
            let count = matching(model.tracks(in: group)).count
            return "\(count) tracks"
        case .playlists:
            return model.playlists.isEmpty ? "No playlists" : "\(model.playlists.count) playlists"
        case .playlist(let id):
            guard let playlist = model.playlist(id) else { return "" }
            return playlist.isSmart ? "Smart playlist" : "\(model.tracks(in: playlist).count) tracks"
        }
    }

    private var currentArt: UIImage? {
        guard model.radioStation == nil, let item = model.nowPlaying, !model.snapshot.title.isEmpty else { return nil }
        return model.artworkImage(for: item)
    }

    private var currentTrackID: String? {
        guard model.radioStation == nil, let item = model.nowPlaying, !model.snapshot.title.isEmpty else { return nil }
        return item.id
    }

    private func matching(_ items: [QueueItem]) -> [QueueItem] {
        items.filter { $0.matchesSearch(query) }
    }

    private func groupMatches(_ name: String, kind: LibraryGroup.Kind) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        if name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil { return true }
        return model.tracks(in: LibraryGroup(kind: kind, name: name)).contains { $0.matchesSearch(text) }
    }

    private func emptyMessage(_ empty: String, playlist: Playlist?) -> String {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return "No matches" }
        if let playlist {
            return playlist.isSmart
                ? "No tracks match this smart playlist."
                : "Tap ••• on a track to add it to a playlist."
        }
        return empty == "Library is empty" ? "Tap Import and choose a file. Tracks stay in this list." : empty
    }

    private func trackSubtitle(_ item: QueueItem) -> String {
        let bits = [item.artist, item.album].filter { !$0.isEmpty }
        if bits.isEmpty { return item.format }
        return bits.joined(separator: " · ")
    }

    private func menuSelected(_ destination: LibraryPage) -> Bool {
        switch (page, destination) {
        case (.collection(let group), .browse(let kind)):
            return group.kind == kind
        default:
            return page == destination
        }
    }

    private var openMenuGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                if !menuOpen,
                   value.startLocation.x < 36,
                   value.translation.width > 50,
                   abs(value.translation.height) < 60 {
                    menuOpen = true
                }
            }
    }

    private var closeMenuGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onEnded { value in
                if value.translation.width < -50 {
                    menuOpen = false
                }
            }
    }
}

private struct TrackDetailSheet: View {
    let item: QueueItem
    let playlist: Playlist?
    let playlists: [Playlist]
    let removalMessage: String
    var onAddToPlaylist: (UUID) -> Void
    var onNewPlaylist: () -> Void
    var onRemoveFromPlaylist: () -> Void
    var onRemoveFromLibrary: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            List {
                Section("Details") {
                    ForEach(rows, id: \.label) { row in
                        LabeledContent(row.label, value: row.value)
                    }
                }
                Section("Actions") {
                    NavigationLink("Add to Playlist") {
                        List {
                            ForEach(playlists) { target in
                                Button {
                                    onAddToPlaylist(target.id)
                                    dismiss()
                                } label: {
                                    Text(target.name)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            Button {
                                onNewPlaylist()
                            } label: {
                                Text("New Playlist")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                        }
                        .navigationTitle("Add to Playlist")
                        .navigationBarTitleDisplayMode(.inline)
                    }
                    if let playlist, !playlist.isSmart {
                        Button("Remove from Playlist", role: .destructive) {
                            onRemoveFromPlaylist()
                        }
                    }
                    Button("Remove from Library", role: .destructive) {
                        confirmDelete = true
                    }
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Remove from the library?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Remove", role: .destructive) { onRemoveFromLibrary() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(removalMessage)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var rows: [(label: String, value: String)] {
        var rows: [(String, String)] = [
            ("Title", item.title),
            ("Artist", item.artist),
            ("Album", item.album),
            ("Album Artist", item.albumArtist),
            ("Composer", item.composer),
            ("Genre", item.genre),
        ]
        if let year = item.year, year > 0 { rows.append(("Year", String(year))) }
        if let number = item.trackNumber { rows.append(("Track", String(number))) }
        rows.append(("Format", item.format))
        if item.duration > 0 { rows.append(("Duration", clock(item.duration))) }
        if item.sampleRate >= 1_000_000 {
            rows.append(("Sample Rate", String(format: "%.4f MHz", item.sampleRate / 1_000_000)))
        } else if item.sampleRate > 0 {
            rows.append(("Sample Rate", String(format: "%.1f kHz", item.sampleRate / 1000)))
        }
        if item.bits > 0 { rows.append(("Bits", "\(item.bits)-bit")) }
        rows.append(("File", item.url.lastPathComponent))
        if let cue = item.cueURL {
            rows.append(("CUE Sheet", cue.lastPathComponent))
        }
        return rows.filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { (label: $0.0, value: $0.1) }
    }

    private func clock(_ time: Double) -> String {
        let seconds = Int(time.rounded())
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct PlayerBar: View {
    @ObservedObject var playback: PlaybackClock
    let artwork: UIImage?
    let radio: Bool
    let output: OutputDevice
    let onSeek: (Double) -> Void
    let onPrevious: () -> Void
    let onToggle: () -> Void
    let onNext: () -> Void
    let onCapabilities: () -> Void

    /// Thumb position while dragging. Two problems it solves: the 0.4 s tick
    /// keeps re-rendering the bar with the engine's (lagging) position, which
    /// yanked the thumb back mid-drag; and the slider's continuous value
    /// changes fired a full engine seek per touch event. The drag now moves
    /// local state only, and one seek goes out on release.
    @State private var scrubPosition: Double?
    @State private var isScrubbing = false

    var body: some View {
        let shown = playback.snapshot
        let displayPosition = scrubPosition ?? shown.position
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                CoverArt(
                    image: artwork,
                    side: 52,
                    corner: 8,
                    symbol: radio ? "dot.radiowaves.left.and.right" : "waveform"
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text(shown.title.isEmpty ? "Not playing" : shown.title)
                        .font(.headline)
                        .lineLimit(1)
                    Text(shown.formatLine.isEmpty ? "Choose a track" : shown.formatLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !shown.routeLine.isEmpty {
                        MarqueeText(text: shown.routeLine)
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                Image(systemName: output.negotiates ? "cable.connector" : "speaker.wave.2.fill")
                    .foregroundStyle(output.negotiates ? Color.accentColor : Color.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(output.name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(output.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !output.routeWarning.isEmpty {
                        Text(output.routeWarning)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if output.negotiates {
                    Button("Capabilities", action: onCapabilities)
                        .font(.subheadline.weight(.semibold))
                }
            }
            HStack {
                Text(clock(displayPosition))
                Slider(
                    value: Binding(
                        get: { displayPosition },
                        set: { newValue in
                            if isScrubbing {
                                scrubPosition = newValue
                            } else {
                                // VoiceOver / accessibility adjustments never
                                // enter the editing lifecycle; commit those
                                // straight away.
                                onSeek(newValue)
                            }
                        }
                    ),
                    in: 0...max(shown.duration, 1),
                    onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing, let target = scrubPosition {
                            scrubPosition = nil
                            onSeek(target)
                        }
                    }
                )
                .disabled(shown.duration <= 0)
                Text(clock(shown.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            HStack(spacing: 36) {
                Button(action: onPrevious) {
                    Image(systemName: "backward.fill")
                }
                Button(action: onToggle) {
                    Image(systemName: shown.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                }
                Button(action: onNext) {
                    Image(systemName: "forward.fill")
                }
            }
            .font(.title3)
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .background(playerBackground)
    }

    private func clock(_ time: Double) -> String {
        guard time.isFinite, time > 0 else { return "0:00" }
        let seconds = Int(time.rounded())
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

private struct PlaylistEditor: View {
    @State var playlist: Playlist
    var onSave: (Playlist) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $playlist.name)
                Toggle("Smart playlist", isOn: $playlist.isSmart)
                if playlist.isSmart {
                    Toggle("Match all rules", isOn: $playlist.matchAll)
                    ForEach($playlist.rules) { $rule in
                        VStack(alignment: .leading, spacing: 8) {
                            Picker("Field", selection: $rule.field) {
                                ForEach(SmartField.allCases) { field in
                                    Text(field.title).tag(field)
                                }
                            }
                            Picker("Match", selection: $rule.op) {
                                ForEach(SmartOp.options(for: rule.field)) { op in
                                    Text(op.title).tag(op)
                                }
                            }
                            TextField(rule.field.isYear ? "Year" : "Text", text: $rule.value)
                                .textInputAutocapitalization(.never)
                                .keyboardType(rule.field.isYear ? .numberPad : .default)
                        }
                    }
                    .onDelete { playlist.rules.remove(atOffsets: $0) }
                    Button("Add Rule") { playlist.rules.append(SmartRule()) }
                } else {
                    Text("Tap ••• on a track to add it to a playlist.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle(playlist.isSmart ? "Smart Playlist" : "Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(playlist)
                        dismiss()
                    }
                    .disabled(playlist.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onChange(of: playlist.isSmart) { _, smart in
                if smart, playlist.rules.isEmpty {
                    playlist.rules = [SmartRule()]
                }
            }
            .onChange(of: playlist.rules.map(\.field)) { _, _ in
                for index in playlist.rules.indices {
                    let options = SmartOp.options(for: playlist.rules[index].field)
                    if !options.contains(playlist.rules[index].op) {
                        playlist.rules[index].op = options[0]
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
