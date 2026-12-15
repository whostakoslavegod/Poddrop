import SwiftUI

struct AlbumReview: Identifiable {
    let id = UUID()
    let albums: [SplitAlbum]
}

/// Choosing an album to inspect and including it in the write are separate actions.
struct AlbumReviewView: View {
    @ObservedObject var model: PodModel
    let review: AlbumReview
    @Environment(\.dismiss) private var dismiss
    @State private var term = ""
    @State private var focused: UInt32?
    @State private var selected = Set<UInt32>()
    @State private var confirming = false
    private var filtered: [SplitAlbum] {
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines)
        return review.albums.filter { q.isEmpty || $0.artist.localizedStandardContains(q) || $0.title.localizedStandardContains(q) }
    }
    private var chosen: [SplitAlbum] { filtered.filter { selected.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(tr("Дубли альбомов в Cover Flow", "Duplicate Albums in Cover Flow")).font(.title2.bold())
                    Text(tr("Для всех треков альбома останется один исполнитель. Гости будут указаны в названиях песен.", "Poddrop groups each album under one artist and moves guest credits to the track titles."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 22).padding(.vertical, 17)
            Divider()
            if review.albums.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle").font(.system(size: 36)).foregroundStyle(.secondary)
                    Text(tr("Подходящих альбомов нет", "No Albums to Group")).font(.title3.bold())
                    Text(tr("Poddrop пропускает сборники и альбомы, для которых не удалось определить основного исполнителя.", "Poddrop skips compilations and albums where it can’t identify the main artist."))
                        .frame(maxWidth: 350).multilineTextAlignment(.center).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    left.frame(width: 285)
                    Divider()
                    if let album = filtered.first(where: { $0.id == focused }) ?? filtered.first {
                        details(album).id(album.id)
                    } else {
                        Text(tr("Совпадений нет", "No Results")).frame(maxWidth: .infinity, maxHeight: .infinity).foregroundStyle(.secondary)
                    }
                }
            }
            Divider()
            HStack(spacing: 12) {
                if !review.albums.isEmpty {
                    let count = chosen.reduce(0) { $0 + $1.changes.count }
                    Text(tr("Выбрано \(chosen.count) · \(songCount(count))", "\(chosen.count) selected · \(songCount(count))")).monospacedDigit()
                    if !selected.isEmpty { Button(tr("Снять выделение", "Deselect All")) { selected.removeAll() }.buttonStyle(.link) }
                }
                Spacer()
                Button(review.albums.isEmpty ? tr("Готово", "Done") : tr("Закрыть", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                if !review.albums.isEmpty {
                    Button(tr("Объединить…", "Group…")) { confirming = true }
                        .buttonStyle(.borderedProminent).disabled(chosen.isEmpty || !model.canEdit)
                }
            }.padding(.horizontal, 20).frame(height: 55)
        }
        .frame(width: 730, height: 465)
        .onChange(of: term) { selected.removeAll(); focused = nil }
        .alert(tr("Объединить выбранные альбомы?", "Group tracks by album artist?"), isPresented: $confirming) {
            Button(tr("Отмена", "Cancel"), role: .cancel) {}
            Button(tr("Объединить", "Group")) {
                let batch = chosen
                model.grouping = nil
                model.perform(.group(batch))
            }
        } message: {
            Text(tr("Альбомов – \(chosen.count). Изменятся только подписи и сортировка в медиатеке iPod. Треки не удаляются, аудиофайлы и обложки сохраняются. Отмена – ⌘Z.", "Albums selected – \(chosen.count). Poddrop will update artist credits, track titles, and sort order in your iPod library. Audio files and artwork stay intact. Press ⌘Z to undo."))
        }
    }

    private var left: some View {
        VStack(spacing: 8) {
            TextField(tr("Альбом или исполнитель", "Album or artist"), text: $term)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.top, 12)
            HStack {
                let safe = filtered.filter { !$0.needsReview }
                Button(tr("Выбрать без спорных (\(safe.count))", "Select Clear Matches (\(safe.count))")) {
                    selected = Set(safe.map(\.id))
                }.buttonStyle(.link).disabled(safe.isEmpty)
                Spacer()
                Text("\(filtered.count)").foregroundStyle(.secondary)
            }.padding(.horizontal, 14)
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(filtered) { album in
                        row(album, active: album.id == (focused ?? filtered.first?.id))
                    }
                }.padding(.horizontal, 7).padding(.bottom, 8)
            }
        }
    }

    private func row(_ album: SplitAlbum, active: Bool) -> some View {
        HStack(spacing: 7) {
            Button {
                focused = album.id
                if !selected.insert(album.id).inserted { selected.remove(album.id) }
            } label: {
                Image(systemName: selected.contains(album.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17)).foregroundStyle(selected.contains(album.id) ? Color.accentColor : .secondary)
                    .frame(width: 23, height: 40).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(selected.contains(album.id)
                    ? tr("Снять выделение с «\(album.title)»", "Deselect “\(album.title)”")
                    : tr("Выбрать «\(album.title)»", "Select “\(album.title)”"))
                .accessibilityAddTraits(selected.contains(album.id) ? .isSelected : [])
            Button { focused = album.id } label: {
                HStack(spacing: 5) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(album.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        Text(album.artist).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if album.needsReview {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(tr("Проверьте исполнителей вручную", "Review the artist credits"))
                    }
                    Text("\(album.variants) → 1").font(.callout).monospacedDigit().foregroundStyle(.secondary)
                        .help(tr("Варианты поля «Исполнитель» до и после", "Number of artist credits before and after grouping"))
                }.frame(height: 47).contentShape(Rectangle())
            }.buttonStyle(.plain).help(album.title + " · " + album.artist)
        }.padding(.horizontal, 7)
            .background(active ? Color.accentColor.opacity(0.13) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
    }

    private func details(_ album: SplitAlbum) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(album.title).font(.title3.bold()).lineLimit(2)
            Text(album.artist + " · " + songCount(album.tracks.count)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 4)
            if album.needsReview {
                Label(tr("Проверьте вручную. Состав исполнителей неоднозначен.", "Review the artist credits. The main artist is unclear."), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            Text(tr("Изменения на iPod", "Changes on iPod")).font(.headline).padding(.vertical, 11)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(album.changes) { change in
                        VStack(alignment: .leading, spacing: 4) {
                            let albumOnly = change.track.artist == album.artist && change.title == change.track.title
                            Text(albumOnly ? change.title : change.track.artist + " · " + change.track.title).foregroundStyle(.secondary)
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "arrow.turn.down.right").foregroundStyle(Color.accentColor)
                                Text(albumOnly ? tr("Исполнитель альбома – \(album.artist)", "Album artist – \(album.artist)")
                                               : album.artist + " · " + change.title).fontWeight(.medium)
                            }
                        }.fixedSize(horizontal: false, vertical: true).padding(.vertical, 10)
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(tr("Изменится только база iPod. Файлы на Mac останутся прежними.", "Changes apply only to your iPod library. Files on your Mac stay the same."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 10)
        }.padding(17).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .textBackgroundColor))
    }
}
