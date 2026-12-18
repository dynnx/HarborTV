import SwiftUI
import Observation

/// Loads a person and keeps the filmography controls. Name-only credits (negative ids from Cinemeta) are
/// looked up on TMDB by name first.
@MainActor
@Observable
final class PersonViewModel {
    enum Phase {
        case loading
        case loaded(PersonDetail)
        case needsKey
        case notFound
        case failed(String)
    }

    let personID: Int
    let name: String
    private(set) var phase: Phase = .loading
    private(set) var awards: [AwardTally] = []
    private(set) var knownFor: [PersonFilmCredit] = []
    private(set) var topRated: [PersonFilmCredit] = []
    private(set) var sections: [PersonDetail.FilmSection] = []
    var sort: PersonDetail.FilmographySort = .popularity { didSet { if sort != oldValue { rebuild() } } }
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(personID: Int, name: String) {
        self.personID = personID
        self.name = name
    }

    var person: PersonDetail? { if case .loaded(let person) = phase { return person } else { return nil } }

    func appear() {
        if loadTask == nil {
            loadTask = Task { await load() }
        } else if case .needsKey = phase, MetadataService.hasTMDB {
            // Back from Settings with a key.
            retry()
        }
    }

    func retry() {
        phase = .loading
        loadTask = Task { await load() }
    }

    private func load() async {
        guard MetadataService.hasTMDB else {
            phase = .needsKey
            return
        }
        var id = personID
        if id <= 0 {
            guard let found = await PersonDetail.findID(name: name) else {
                phase = .notFound
                return
            }
            id = found
        }
        do {
            let person = try await MetadataService.person(id: id)
            phase = .loaded(person)
            rebuild()
            awards = await person.awards()
        } catch MetadataError.missingTMDBKey {
            phase = .needsKey
        } catch MetadataError.notFound {
            phase = .notFound
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func rebuild() {
        guard let person else { return }
        knownFor = person.knownFor.map(Self.withRatedArt)
        topRated = person.topRated.map(Self.withRatedArt)
        sections = person.sections(sort: sort).map { section in
            PersonDetail.FilmSection(id: section.id, credits: section.credits.map(Self.withRatedArt))
        }
    }

    private static func withRatedArt(_ credit: PersonFilmCredit) -> PersonFilmCredit {
        var copy = credit
        copy.item.poster = ArtworkService.poster(for: credit.item)
        return copy
    }
}

/// A person's page: portrait, facts, biography, what they are known for and their filmography.
/// Owner of `Destinations.person`.
struct PersonView: View {
    @State private var model: PersonViewModel
    @State private var sheet: DetailSheet?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    @FocusState private var focus: Field?

    private enum Field: Hashable { case biography, sort(PersonDetail.FilmographySort) }
    private static let longBiography = 420

    init(personID: Int, name: String) {
        _model = State(initialValue: PersonViewModel(personID: personID, name: name))
    }

    var body: some View {
        Group {
            switch model.phase {
            case .loading:
                if Studio.on { studioLoading } else { LoadingView(caption: model.name) }
            case .needsKey:
                StatusView(symbol: "key.fill", title: model.name,
                           message: "Filmographies come from TMDB. Add a TMDB key in Settings to fill this page.",
                           actionTitle: "Open Settings") { navigate(.settings("keys")) }
            case .notFound:
                StatusView(symbol: "person.fill.questionmark", title: model.name, message: "TMDB has no page for this person.")
            case .failed(let message):
                StatusView(symbol: "exclamationmark.triangle", title: "Couldn't load \(model.name)", message: message, actionTitle: "Try again") {
                    model.retry()
                }
            case .loaded(let person):
                page(person)
            }
        }
        .task { model.appear() }
        .fullScreenCover(item: $sheet) { sheet in
            Group {
                if case .text(let title, let subtitle, let body) = sheet {
                    DetailTextSheet(title: title, subtitle: subtitle, text: body)
                }
            }
            .environment(\.theme, theme)
            .presentationBackground(.clear)
        }
    }

    private var studioLoading: some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            HStack(alignment: .top, spacing: 56) {
                StudioSkeleton().frame(width: 300, height: 450)
                VStack(alignment: .leading, spacing: 24) {
                    Text(model.name).font(.studioTitle(Studio.heroSize)).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                    StudioSkeleton(radius: 6).frame(width: 420, height: 24)
                    StudioSkeleton(radius: 6).frame(width: 980, height: 24).padding(.top, 20)
                    StudioSkeleton(radius: 6).frame(width: 900, height: 24)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Metrics.gutter)
            StudioRowSkeleton(title: "Known for", showsTitles: true)
        }
        .padding(.top, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }

    private func page(_ person: PersonDetail) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.rowSpacing) {
                header(person)
                if !model.knownFor.isEmpty { creditRow("Known for", model.knownFor) }
                if !model.topRated.isEmpty { creditRow("Top rated", model.topRated) }
                if model.sections.isEmpty {
                    StatusView(symbol: "film.stack", title: "No filmography on record")
                } else {
                    sortChips
                    ForEach(model.sections) { section in
                        creditRow(Studio.on ? section.id.title : "\(section.id.title) · \(section.credits.count)", section.credits,
                                  subtitle: Studio.on ? "\(section.credits.count)" : nil)
                    }
                }
            }
            .padding(.top, 40)
            .padding(.bottom, 90)
        }
        .defaultFocus($focus, person.biography.count > Self.longBiography ? .biography : .sort(model.sort))
    }

    // MARK: Header

    private func facts(_ person: PersonDetail) -> [DetailFactRow] {
        var out: [DetailFactRow] = []
        if let birthday = person.birthday {
            let age = person.deathday == nil ? person.age.map { " (age \($0))" } ?? "" : ""
            out.append(DetailFactRow(label: "Born", value: DetailFormat.date(birthday) + age))
        }
        if let deathday = person.deathday {
            out.append(DetailFactRow(label: "Died", value: DetailFormat.date(deathday) + (person.age.map { " (aged \($0))" } ?? "")))
        }
        if let place = person.placeOfBirth { out.append(DetailFactRow(label: "From", value: place)) }
        let credits = Set((person.cast + person.crew).map { "\($0.item.type.rawValue):\($0.item.tmdbID ?? 0)" }).count
        if credits > 0 { out.append(DetailFactRow(label: "Credits", value: "\(credits) titles")) }
        return out
    }

    private func header(_ person: PersonDetail) -> some View {
        HStack(alignment: .top, spacing: 56) {
            RemoteImage(url: person.photo, maxPixel: 900) { ArtPlaceholder(symbol: "person.fill") }
                .frame(width: 300, height: 450)
                .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous).strokeBorder(Studio.on ? .clear : theme.edgeSoft, lineWidth: 1))
            VStack(alignment: .leading, spacing: 18) {
                if !Studio.on, !person.knownForDepartment.isEmpty {
                    Text(person.knownForDepartment.uppercased()).font(.harborTiny).tracking(2.5).foregroundStyle(theme.accent)
                }
                Text(person.name).font(.harborHero).foregroundStyle(theme.ink).lineLimit(2).minimumScaleFactor(0.5)
                if Studio.on, !person.knownForDepartment.isEmpty {
                    Text(person.knownForDepartment).font(.studio(Studio.labelSize)).foregroundStyle(theme.inkMuted)
                }
                let facts = facts(person)
                if !facts.isEmpty {
                    HStack(alignment: .top, spacing: 48) {
                        ForEach(facts) { LabeledFact(label: $0.label, value: $0.value).frame(maxWidth: 380, alignment: .leading) }
                    }
                }
                if !model.awards.isEmpty {
                    HStack(spacing: 22) { ForEach(model.awards.prefix(4)) { TitleDetailLaurel(tally: $0) } }
                }
                if person.biography.isEmpty {
                    Text("No biography on record.").font(.harborBody).foregroundStyle(Studio.on ? theme.inkMuted : theme.inkSubtle)
                } else {
                    Text(person.biography).font(.harborBody).foregroundStyle(Studio.on ? theme.ink.opacity(0.74) : theme.inkMuted).lineLimit(5).lineSpacing(4)
                    if person.biography.count > Self.longBiography {
                        Button {
                            sheet = .text(title: person.name, subtitle: person.knownForDepartment.nilIfEmpty, body: person.biography)
                        } label: { Label("Read more", systemImage: "text.alignleft") }
                        .buttonStyle(HarborButtonStyle(.secondary))
                        .focused($focus, equals: .biography)
                    }
                }
            }
            .frame(maxWidth: 1240, alignment: .leading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    // MARK: Filmography

    private var sortChips: some View {
        HStack(spacing: 14) {
            Text("Filmography").font(.harborRowTitle).foregroundStyle(theme.ink).padding(.trailing, 14)
            ForEach(PersonDetail.FilmographySort.allCases, id: \.self) { option in
                Chip(title: Self.title(option), selected: model.sort == option) { model.sort = option }
                    .focused($focus, equals: .sort(option))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Metrics.gutter)
        .focusSection()
    }

    private static func title(_ sort: PersonDetail.FilmographySort) -> String {
        switch sort {
        case .popularity: return "Popular"
        case .rating: return "Top rated"
        case .newest: return "Newest"
        }
    }

    private func creditRow(_ title: String, _ credits: [PersonFilmCredit], subtitle: String? = nil) -> some View {
        CardRow(title: title, subtitle: subtitle, items: credits, id: \.id) { credit in
            if Studio.on {
                StudioPosterCard(title: credit.item.title, detail: Self.caption(credit), image: credit.item.poster) { navigate(.detail(credit.item)) }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    PosterCard(item: credit.item, showsTitle: true) { navigate(.detail(credit.item)) }
                    Text(Self.caption(credit)).font(.harborTiny).foregroundStyle(theme.inkSubtle).lineLimit(1)
                        .frame(width: Metrics.posterSize.width, alignment: .leading)
                }
            }
        }
    }

    /// "2019 · Tony Stark" / "2021 · Director · 8 episodes"
    private static func caption(_ credit: PersonFilmCredit) -> String {
        var parts: [String] = []
        if let year = credit.item.year { parts.append(String(year)) }
        if let role = credit.roleText { parts.append(role) }
        if let episodes = credit.episodeCount, episodes > 1 { parts.append("\(episodes) episodes") }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }
}
