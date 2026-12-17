import Foundation
import MinpodKit
import SQLite3

/// Work only on the staged, unsigned copy of iTunes Library.itlp. The installer
/// signs the final Locations bytes and commits this whole directory with the CDB.
/// Existing schemas, post-processing triggers, play statistics, playlist metadata
/// and unknown data stay on disk. No SQL is loaded from SysInfoExtended.
enum NanoSQLite {
    static func validate(directory: URL, db: ITunesDB) throws {
        let connection = try Store(directory, edit:false)
        try connection.verify(db)
    }

    static func update(directory: URL, original: ITunesDB, edited: ITunesDB) throws {
        try edit(directory, original, edited)
        // Require independent re-opening, including SQLite integrity checks.
        try validate(directory:directory, db:edited)
    }

    private static func edit(_ folder: URL, _ before: ITunesDB, _ after: ITunesDB) throws {
        let store = try Store(folder, edit:true)
        try store.run("BEGIN IMMEDIATE")
        do {
            try store.verify(before)
            try store.apply(before, after)
            try store.verify(after)
            try store.run("COMMIT")
        } catch {
            try? store.run("ROLLBACK")
            throw error
        }
    }

    fileprivate static var invalid: PodError {
        PodError(tr("Базы nano не соответствуют медиатеке или их формат не поддерживается. Запись остановлена.",
                    "The nano databases don’t match the library or use an unsupported format. Changes stopped."))
    }
}

private enum Field: ExpressibleByIntegerLiteral {
    case integer(Int64), text(String)
    init(integerLiteral value: Int64) { self = .integer(value) }
    static func number<T:BinaryInteger>(_ n:T) -> Field { .integer(Int64(truncatingIfNeeded:n)) }
}

private typealias Values = [String:Field]
private let transfer = unsafeBitCast(-1, to:sqlite3_destructor_type.self)

private func string(_ row:OpaquePointer, _ col:Int32 = 0) -> String {
    guard let bytes = sqlite3_column_text(row,col) else { return "" }
    return String(cString:bytes)
}

/// SQLite identifiers in this file are constant names from the known schemas.
/// Never use names or expressions provided by a track or device as SQL.
private final class Store {
    static let files = [("main","Library"),("loc","Locations"),("dyn","Dynamic"),("extra","Extras"),("gen","Genius")]
    let db: OpaquePointer
    var fields = [String:Set<String>]()
    var statements = [String:OpaquePointer]()
    var invalid: PodError { NanoSQLite.invalid }

    init(_ folder:URL, edit:Bool) throws {
        let fm = FileManager.default
        guard folder.isFileURL,
              try fm.attributesOfItem(atPath:folder.path)[.type] as? FileAttributeType == .typeDirectory else { throw NanoSQLite.invalid }
        var paths = [String]()
        for (_,file) in Self.files {
            let path = folder.appendingPathComponent(file+".itdb").path
            let attrs = try fm.attributesOfItem(atPath:path)
            guard attrs[.type] as? FileAttributeType == .typeRegular, (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
                  let length = (attrs[.size] as? NSNumber)?.intValue, (512...536_870_912).contains(length),
                  ["-wal","-shm","-journal"].allSatisfy({ (try? fm.attributesOfItem(atPath:path+$0)) == nil }) else {
                throw NanoSQLite.invalid
            }
            paths.append(path)
        }
        var handle:OpaquePointer?
        let flags = (edit ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY) | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(paths[0],&handle,flags,nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw NanoSQLite.invalid
        }
        db = handle
        sqlite3_limit(db,SQLITE_LIMIT_LENGTH,32*1024*1024)
        sqlite3_limit(db,SQLITE_LIMIT_TRIGGER_DEPTH,8)
        try registerSortFunctions()
        for (pair,path) in zip(Self.files,paths).dropFirst() {
            try run("ATTACH DATABASE ? AS \(pair.0)",[.text(path)])
        }
        try run("PRAGMA temp_store=MEMORY")
        try run("PRAGMA trusted_schema=OFF")
        if !edit { try run("PRAGMA query_only=ON") }
        sqlite3_set_authorizer(db, { _,op,first,second,_,source in
            switch op {
            case SQLITE_SELECT, SQLITE_READ, SQLITE_TRANSACTION, SQLITE_PRAGMA, SQLITE_RECURSIVE: return SQLITE_OK
            case SQLITE_INSERT, SQLITE_UPDATE, SQLITE_DELETE:
                if source != nil, let first {
                    let table = String(cString:first).lowercased()
                    if !table.hasPrefix("ext_") && !(table == "item" && op == SQLITE_UPDATE) { return SQLITE_DENY }
                }
                return SQLITE_OK
            case SQLITE_FUNCTION:
                guard let second else { return SQLITE_DENY }
                let name = String(cString:second).lowercased()
                return ["load_extension","readfile","writefile","fts3_tokenizer","eval"].contains(name) ? SQLITE_DENY : SQLITE_OK
            default: return SQLITE_DENY
            }
        },nil)
        for (schema,_) in Self.files {
            try run("SELECT name,sql FROM \(schema).sqlite_master WHERE type='table'") { row in
                guard !string(row,1).uppercased().contains("VIRTUAL TABLE") else { throw self.invalid }
                self.fields[(schema == "main" ? "" : schema+".")+string(row)] = []
            }
        }
        let required = [
            "item":"pid media_kind title artist album artist_pid album_pid genre_id",
            "db_info":"primary_container_pid", "container":"pid", "item_to_container":"item_pid container_pid physical_order",
            "album":"pid name artist_pid", "artist":"pid name", "genre_map":"id genre",
            "location_kind_map":"id kind", "avformat_info":"item_pid sub_id audio_format",
            "loc.base_location":"id path", "loc.location":"item_pid sub_id base_location_id location extension kind_id file_size",
            "dyn.item_stats":"item_pid play_count_user user_rating", "dyn.container_ui":"container_pid",
            "extra.chapter":"item_pid", "gen.genius_metadata":"genius_id"
        ]
        for table in Array(required.keys) + ["track_artist","track_size_calc","item_to_artist","item_to_album"] {
            guard fields[table] != nil else {
                if required[table] != nil { throw invalid }
                continue
            }
            let parts = table.split(separator:".")
            let schema = parts.count == 2 ? String(parts[0]) : "main"
            var columns = Set<String>()
            try run("PRAGMA \(schema).table_info(\(parts.last!))") { columns.insert(string($0,1)) }
            fields[table] = columns
            for field in (required[table] ?? "").split(separator:" ") where !columns.contains(String(field)) {
                throw invalid
            }
        }
        guard has("item","track_artist_pid") == (fields["track_artist"] != nil) else { throw invalid }
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close(db)
    }

    func has(_ table:String,_ column:String) -> Bool { fields[table]?.contains(column) == true }

    func run(_ sql:String, _ args:[Field] = [], _ inspect:((OpaquePointer) throws -> Void)? = nil) throws {
        var stmt = statements[sql]
        if stmt == nil {
            guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK else { throw invalid }
            statements[sql] = stmt
        }
        guard let stmt else { throw invalid }
        defer { sqlite3_reset(stmt); sqlite3_clear_bindings(stmt) }
        guard sqlite3_bind_parameter_count(stmt) == args.count else { throw invalid }
        for (index,arg) in args.enumerated() {
            let slot = Int32(index+1)
            let result:Int32
            switch arg {
            case .integer(let value): result = sqlite3_bind_int64(stmt,slot,value)
            case .text(let value):
                guard !value.utf8.contains(0) else { throw invalid }
                result = sqlite3_bind_text(stmt,slot,value,-1,transfer)
            }
            guard result == SQLITE_OK else { throw invalid }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: try inspect?(stmt)
            case SQLITE_DONE: return
            default: throw invalid
            }
        }
    }

    func unique(_ sql:String, _ args:[Field] = []) throws -> Int64? {
        var value:Int64?
        try run(sql,args) { row in
            guard value == nil, sqlite3_column_type(row,0) == SQLITE_INTEGER else { throw self.invalid }
            value = sqlite3_column_int64(row,0)
        }
        return value
    }

    func insert(_ table:String, _ values:Values) throws {
        let keys = values.keys.filter { has(table,$0) }.sorted()
        let names = keys.joined(separator:",")
        let slots = Array(repeating:"?",count:keys.count).joined(separator:",")
        try run("INSERT INTO \(table)(\(names)) VALUES(\(slots))",keys.compactMap { values[$0] })
    }

    func update(_ table:String, _ pid:Int64, _ values:Values, key:String = "pid") throws {
        let keys = values.keys.filter { has(table,$0) }.sorted()
        if keys.isEmpty { return }
        let assignments = keys.map { $0+"=?" }.joined(separator:",")
        try run("UPDATE \(table) SET \(assignments) WHERE \(key)=?",keys.compactMap { values[$0] }+[.integer(pid)])
    }
}


private extension Store {
    func master() throws -> Int64 {
        guard let id = try unique("SELECT primary_container_pid FROM db_info"), id != 0,
              try unique("SELECT pid FROM container WHERE pid=?",[.integer(id)]) == id else { throw invalid }
        return id
    }

    func musicBase() throws -> Int64 {
        guard let id = try unique("SELECT id FROM loc.base_location WHERE lower(trim(path,'/'))='ipod_control/music'") else {
            throw invalid
        }
        return id
    }

    func relative(_ track:Track) throws -> String {
        let path = track.ipodPath.split(separator:":").map(String.init)
        guard path.count == 4, path[0].lowercased() == "ipod_control", path[1].lowercased() == "music",
              path.suffix(2).allSatisfy({ $0 != ".." && $0 != "." && !$0.contains("/") && !$0.contains("\\") }) else { throw invalid }
        return path.suffix(2).joined(separator:"/")
    }

    func verify(_ database:ITunesDB) throws {
        for (schema,_) in Self.files {
            try checkPodCancellation()
            var healthy = false
            try run("PRAGMA \(schema).quick_check(1)") { healthy = string($0) == "ok" }
            guard healthy else { throw invalid }
        }
        let source = database.tracks
        let expected = Set(source.map { Int64(bitPattern:$0.dbid) })
        guard expected.count == source.count, !expected.contains(0), Set(source.map(\.id)).count == source.count else { throw invalid }
        let primary = try master()
        let root = try musicBase()
        for (sql,arguments) in [
            ("SELECT pid FROM item",[Field]()),
            ("SELECT item_pid FROM dyn.item_stats",[]),
            ("SELECT item_pid FROM loc.location WHERE sub_id=0",[]),
            ("SELECT item_pid FROM item_to_container WHERE container_pid=?",[.integer(primary)])
        ] {
            var unseen = expected
            try run(sql,arguments) { row in
                guard unseen.remove(sqlite3_column_int64(row,0)) != nil else { throw self.invalid }
            }
            guard unseen.isEmpty else { throw invalid }
        }
        var songs = Dictionary(uniqueKeysWithValues:source.filter(\.isSong).map { (Int64(bitPattern:$0.dbid),$0) })
        try run("""
            SELECT l.item_pid,l.base_location_id,l.location,l.file_size FROM loc.location l
            JOIN avformat_info a ON l.item_pid=a.item_pid AND l.sub_id=a.sub_id WHERE l.sub_id=0
            """) { row in
            guard let track = songs.removeValue(forKey:sqlite3_column_int64(row,0)) else { return }
            let actual = string(row,2).trimmingCharacters(in:CharacterSet(charactersIn:"/"))
            guard sqlite3_column_int64(row,1) == root, try self.relative(track).lowercased() == actual.lowercased(),
                  sqlite3_column_int64(row,3) == Int64(track.sizeBytes) else { throw self.invalid }
        }
        guard songs.isEmpty, try unique("""
            SELECT 1 FROM item_to_container m LEFT JOIN item i ON i.pid=m.item_pid
            LEFT JOIN container c ON c.pid=m.container_pid WHERE i.pid IS NULL OR c.pid IS NULL LIMIT 1
            """) == nil else { throw invalid }
    }

    func apply(_ original:ITunesDB, _ edited:ITunesDB) throws {
        let old = Dictionary(uniqueKeysWithValues:original.tracks.map { ($0.dbid,$0) })
        let tracks = edited.tracks
        let retained = Set(tracks.map(\.dbid))
        guard retained.count == tracks.count, !retained.contains(0) else { throw invalid }
        let primary = try master()
        let root = try musicBase()
        var groups = ChangedGroups()
        for track in old.values where !retained.contains(track.dbid) {
            guard track.isSong else { throw invalid }
            try checkPodCancellation()
            let pid = Int64(bitPattern:track.dbid)
            try groups.include(self,pid:pid)
            for table in ["avformat_info","item_to_container","item_to_album","item_to_artist","item_to_composer",
                          "video_info","video_characteristics","store_info","podcast_info","container_seed",
                          "dyn.item_stats","dyn.rental_info","extra.chapter","extra.lyrics","loc.location"]
                where fields[table] != nil {
                try run("DELETE FROM \(table) WHERE item_pid=?",[.integer(pid)])
            }
            try run("DELETE FROM item WHERE pid=?",[.integer(pid)])
        }
        var position = try unique("SELECT coalesce(max(physical_order),-1) FROM item_to_container WHERE container_pid=?",[.integer(primary)]) ?? -1
        var itemOrder = has("item","physical_order") ? try unique("SELECT coalesce(max(physical_order),-1) FROM item") ?? -1 : -1
        guard position < Int64.max-Int64(tracks.count), itemOrder < Int64.max-Int64(tracks.count) else { throw invalid }
        var imported = false
        for (track,chunk) in zip(tracks,edited.trackChunks) {
            let pid = Int64(bitPattern:track.dbid)
            if let previous = old[track.dbid] {
                guard previous.ipodPath == track.ipodPath, previous.title == track.title,
                      previous.artist == track.artist, previous.album == track.album,
                      previous.albumArtist == track.albumArtist, previous.genre == track.genre,
                      previous.mediaType == track.mediaType, previous.sizeBytes == track.sizeBytes else { throw invalid }
                if previous.artworkID != track.artworkID {
                    try update("item",pid,["artwork_status":track.artworkID == 0 ? 0 : 1, "artwork_cache_id":.number(track.artworkID)])
                    try groups.include(self,pid:pid)
                }
                if previous.playCount != track.playCount || previous.rating != track.rating {
                    try update("dyn.item_stats",pid,["play_count_user":.number(track.playCount),
                        "has_been_played":track.playCount > 0 ? 1 : 0,"user_rating":.number(track.rating*20)],key:"item_pid")
                }
                continue
            }
            try checkPodCancellation()
            guard track.isSong else { throw invalid }
            imported = true
            itemOrder += 1
            position += 1
            try add(track,chunk,base:root,order:itemOrder)
            try groups.include(self,pid:pid)
            try insert("item_to_container",["container_pid":.integer(primary),"item_pid":.integer(pid),"physical_order":.integer(position)])
        }
        if imported, has("container","media_kinds") {
            try run("UPDATE container SET media_kinds=coalesce(media_kinds,0)|1 WHERE pid=?",[.integer(primary)])
        }
        try groups.refresh(self)
        if imported { try refreshOrders() }
        if has("track_size_calc","size") {
            let audioSize = tracks.reduce(Int64(0)) { $0 + (($1.mediaType & (2|32|64)) == 0 ? Int64($1.sizeBytes) : 0) }
            try run("UPDATE track_size_calc SET size=? WHERE kind='audio'",[.integer(audioSize)])
        }
    }

    func entity(_ table:String, name:String, artist:Int64? = nil) throws -> Int64 {
        if name.isEmpty && table != "album" { return 0 }
        let genre = table == "genre_map"
        let primary = genre ? "id" : "pid"
        let column = genre ? "genre" : "name"
        let predicate = artist != nil ? " AND coalesce(artist_pid,0)=?" : ""
        var args:[Field] = [.text(name)]
        if let artist { args.append(.integer(artist)) }
        if let existing = try unique("SELECT \(primary) FROM \(table) WHERE coalesce(\(column),'')=?\(predicate) LIMIT 1",args) {
            return existing
        }
        let next = try unique("SELECT coalesce(max(\(primary)),0) FROM \(table)") ?? 0
        guard next < Int64.max else { throw invalid }
        let pid = max(next,0)+1
        var values:Values = [primary:.integer(pid),column:.text(name),"sort_name":.text(name),
            "is_unknown":name.isEmpty ? 1 : 0,"kind":2,"has_songs":1,"has_music_videos":0,
            "has_music":1,"has_movies":0,"all_compilations":0,"artwork_status":0,"artwork_item_pid":0,
            "artwork_album_pid":0,"has_non_compilation_tracks":1,"user_rating":0,"season_number":0]
        if let artist { values["artist_pid"] = .integer(artist) }
        try insert(table,values)
        return pid
    }

    func add(_ song:Track, _ chunk:Chunk, base:Int64, order:Int64) throws {
        let pid = Int64(bitPattern:song.dbid)
        let albumArtist = song.albumArtist.isEmpty ? song.artist : song.albumArtist
        let artist = try entity("artist",name:albumArtist)
        let album = try entity("album",name:song.album,artist:artist)
        let genre = try entity("genre_map",name:song.genre)
        let performer = fields["track_artist"] != nil ? try entity("track_artist",name:song.artist) : 0
        let path = try relative(song)
        // mhit uses the 1904 epoch, SQLite uses Apple's 2001 epoch.
        let date = max(0,Int64(chunk.u32(at:0x20))-3_061_152_000)
        try insert("item",[
            "pid":.integer(pid),"media_kind":1,"is_song":1,"date_modified":.integer(date),
            "year":.number(song.year),"is_compilation":.number(chunk.u8(at:0x1e)),
            "is_user_disabled":0,"remember_bookmark":0,"exclude_from_shuffle":0,
            "part_of_gapless_album":.number(chunk.u16(at:0x102)),"artwork_status":song.artworkID == 0 ? 0 : 1,
            "artwork_cache_id":.number(song.artworkID),"start_time_ms":0,"stop_time_ms":0,
            "total_time_ms":.number(song.lengthMS),"track_number":.number(song.trackNumber),
            "track_count":.number(chunk.u32(at:0x30)),"disc_number":.number(chunk.u32(at:0x5C)),
            "disc_count":.number(chunk.u32(at:0x60)),"bpm":0,"relative_volume":0,"category_id":0,
            "genre_id":.integer(genre),"album_pid":.integer(album),"artist_pid":.integer(artist),
            "track_artist_pid":.integer(performer),"composer_pid":0,"title":.text(song.title),
            "artist":.text(song.artist),"album":.text(song.album),"album_artist":.text(song.albumArtist),
            "sort_title":.text(song.title),"sort_artist":.text(song.artist),"sort_album":.text(song.album),
            "sort_album_artist":.text(albumArtist),"series_name_order":100,"composer_order":100,
            "physical_order":.integer(order),"has_lyrics":0])
        for (name,id) in [("artist",artist),("album",album)] where id != 0 && fields["item_to_"+name] != nil {
            try insert("item_to_"+name,["item_pid":.integer(pid),name+"_pid":.integer(id)])
        }
        let ext = (path as NSString).pathExtension.lowercased()
        let isM4A = ["aac","alac","m4a","m4b"].contains(ext)
        let title = chunk.children.first { $0.magic == "mhod" && $0.u32(at:12) == 6 }?.trailing.dropFirst(16)
        let lossless = ext == "alac" || (title.flatMap { String(bytes:$0,encoding:.utf16LittleEndian) }?.contains("Lossless") == true)
        let format = isM4A ? (lossless ? 503 : 502) : ext == "mp3" ? 301 : ext == "wav" ? 110 : 111
        let marker = isM4A ? 0x4D344120 : ext == "mp3" ? 0x4D503320 : ext == "wav" ? 0x57415620 : 0x41494646
        let kind = isM4A ? 3 : 1
        if try unique("SELECT id FROM location_kind_map WHERE id=?",[.number(kind)]) == nil {
            try insert("location_kind_map",["id":.number(kind),"kind":.text(isM4A ? "AAC audio file" : "MPEG audio file")])
        }
        try insert("loc.location",["item_pid":.integer(pid),"sub_id":0,"base_location_id":.integer(base),
            "location_type":0x46494c45,"location":.text(path),"extension":.number(marker),
            "kind_id":.number(kind),"date_created":.integer(date),"file_size":.number(song.sizeBytes)])
        try insert("avformat_info",["item_pid":.integer(pid),"sub_id":0,"audio_format":.number(format),
            "sample_rate":.number(chunk.u32(at:0x3c)>>16),"duration":.number(chunk.u64(at:0xbc)),
            "bit_rate":.number(chunk.u32(at:0x38)),"channels":0,
            "gapless_heuristic_info":.number(chunk.u16(at:0x100)),"gapless_encoding_delay":.number(chunk.u32(at:0xb8)),
            "gapless_encoding_drain":.number(chunk.u32(at:0xc8)),"gapless_last_frame_resynch":.number(chunk.u32(at:0xf8)),
            "analysis_inhibit_flags":0,"audio_fingerprint":0,"volume_normalization_energy":.number(chunk.u32(at:0x4c))])
        try insert("dyn.item_stats",["item_pid":.integer(pid),"has_been_played":song.playCount == 0 ? 0 : 1,
            "play_count_user":.number(song.playCount),"play_count_user_original":.number(song.playCount),
            "user_rating":.number(song.rating*20),"user_rating_common":.number(song.rating*20),
            "bookmark_time_ms":0,"bookmark_time_ms_common":0,"play_count_recent":0,"skip_count_recent":0])
    }
}


private struct ChangedGroups {
    var albums = Set<Int64>(), artists = Set<Int64>(), performers = Set<Int64>(), genres = Set<Int64>()
    mutating func include(_ s:Store,pid:Int64) throws {
        let performer = s.has("item","track_artist_pid") ? "track_artist_pid" : "0"
        var fields:[Int64] = []
        try s.run("SELECT album_pid,artist_pid,\(performer),genre_id FROM item WHERE pid=?",[.integer(pid)]) { row in
            fields = (0..<4).map { sqlite3_column_int64(row,Int32($0)) }
        }
        guard fields.count == 4 else { throw s.invalid }
        if fields[0] != 0 { albums.insert(fields[0]) }
        if fields[1] != 0 { artists.insert(fields[1]) }
        if fields[2] != 0 { performers.insert(fields[2]) }
        if fields[3] != 0 { genres.insert(fields[3]) }
    }

    /// Keep affected projection rows in sync without dropping album ratings,
    /// curated artist IDs, unrelated video rows or smart playlist definitions.
    func refresh(_ s:Store) throws {
        let art = s.has("item","artwork_cache_id") ? "artwork_cache_id" : "0"
        let performer = s.has("item","track_artist_pid") ? "track_artist_pid" : "artist_pid"
        let compilation = s.has("item","is_compilation") ? "is_compilation" : "0"
        for (table,key,ref,modified) in [("album","pid","album_pid",albums),("artist","pid","artist_pid",artists),
                                       ("track_artist","pid","track_artist_pid",performers),("genre_map","id","genre_id",genres)] {
            if modified.isEmpty { continue }
            var entries = [Int64:Values]()
            try s.run("""
              SELECT \(ref),count(*),count(DISTINCT \(performer)),count(DISTINCT album_pid),
              max((media_kind & 1)!=0),max((media_kind & 32)!=0),max((media_kind & 2)!=0),
              min(CASE WHEN \(art)<>0 THEN pid END),min(CASE WHEN \(art)<>0 THEN album_pid END),
              max(coalesce(\(compilation),0)),min(coalesce(\(compilation),0)),
              count(DISTINCT CASE WHEN \(compilation)<>0 THEN album_pid END)
              FROM item GROUP BY \(ref)
              """) { row in
                func n(_ column:Int32) -> Int64 { sqlite3_column_int64(row,column) }
                guard modified.contains(n(0)) else { return }
                let cover = table == "album" ? n(7) : n(8)
                entries[n(0)] = [
                    "item_count": .integer(n(1)), "artist_count_calc": .integer(n(2)),
                    "album_count":.integer(n(3)), "album_count_calc": .integer(n(3)),
                    "has_songs":.integer(n(4)), "has_music":.integer(n(4)|n(5)),
                    "has_music_videos":.integer(n(5)), "has_movies":.integer(n(6)),
                    "artwork_item_pid":.integer(n(7)), "artwork_album_pid":.integer(n(8)),
                    "artwork_status":cover == 0 ? 0 : 1,
                    "has_any_compilations":.integer(n(9)), "all_compilations":.integer(n(10)),
                    "has_non_compilation_tracks":n(10) == 0 ? 1 : 0,
                    "compilation_count_calc":.integer(n(11))]
            }
            for id in modified {
                if let values = entries[id] {
                    try s.update(table,id,values,key:key)
                } else {
                    if table == "artist", try s.unique("SELECT 1 FROM album WHERE artist_pid=? LIMIT 1",[.integer(id)]) != nil { continue }
                    try s.run("DELETE FROM \(table) WHERE \(key)=?",[.integer(id)])
                }
            }
        }
    }
}

private extension Store {
    func refreshOrders() throws {
        let sources = [
            ("item","title_order","sort_title","title"), ("item","artist_order","sort_artist","artist"),
            ("item","album_order","sort_album","album"), ("item","album_artist_order","sort_album_artist","album_artist"),
            ("artist","name_order","sort_name","name"), ("track_artist","name_order","sort_name","name"),
            ("album","name_order","name","name"), ("album","sort_order","sort_name","name"),
            ("genre_map","genre_order","genre","genre")
        ]
        for (table,rank,preferred,fallback) in sources where has(table,rank) && has(table,fallback) {
            try checkPodCancellation()
            let key = table == "genre_map" ? "id" : "pid"
            let name = has(table,preferred) ? "coalesce(nullif(\(preferred),''),\(fallback))" : fallback
            var rows = [(Int64,String,Int64)]()
            try run("SELECT \(key),\(name),\(rank) FROM \(table)") { row in
                rows.append((sqlite3_column_int64(row,0),string(row,1).lowercased(),sqlite3_column_int64(row,2)))
            }
            let sorted = Set(rows.map { $0.1 }).sorted { a,b in
                func group(_ s:String) -> Int { s.isEmpty ? 2 : s.first?.isNumber == true ? 1 : 0 }
                return group(a) == group(b) ? a.localizedStandardCompare(b) == .orderedAscending : group(a) < group(b)
            }
            var order = [String:Int64]()
            for (index,name) in sorted.enumerated() { order[name] = Int64(index+1)*100 }
            for (id,name,old) in rows {
                guard let next = order[name], next != old else { continue }
                try run("UPDATE \(table) SET \(rank)=? WHERE \(key)=?",[.integer(next),.integer(id)])
            }
        }
        if has("item","genre_order") && has("genre_map","genre_order") {
            try run("UPDATE item SET genre_order=coalesce((SELECT genre_order FROM genre_map WHERE id=item.genre_id),100)")
        }
        if has("item","album_by_artist_order") && has("item","album_artist_order") {
            try run("UPDATE item SET album_by_artist_order=album_artist_order")
        }
        if has("album","artist_order") && has("artist","name_order") {
            try run("UPDATE album SET artist_order=coalesce((SELECT name_order FROM artist WHERE pid=album.artist_pid),100)")
        }
    }

    // Some original firmware indexes invoke these deterministic collation
    // helpers. The key is a primary sort stream followed by word lengths.
    func registerSortFunctions() throws {
        let flags = SQLITE_UTF8 | SQLITE_DETERMINISTIC | 0x200000 // SQLITE_INNOCUOUS (3.31+)
        guard sqlite3_create_function_v2(db,"iPhoneSortKey",1,flags,nil,{ context,_,values in
            var data:[UInt8] = [0x31,1,1,0]
            if let raw = sqlite3_value_text(values?[0]), sqlite3_value_bytes(values?[0]) < 65536 {
                let text = String(cString:raw).uppercased()
                if !text.isEmpty {
                    var primary:[UInt8] = [0x30], suffix = [UInt8]()
                    var count = 0
                    for byte in text.utf8 {
                        switch byte {
                        case 32:
                            primary.append(6)
                            suffix += [143,UInt8(truncatingIfNeeded:134-count)]
                            count = 0
                            continue
                        case 65...90,48...57: primary.append((byte &* 2) &- 85)
                        case 58: primary += [7,216]
                        case 44: primary += [7,178]
                        case 46: primary += [8,81]
                        case 39: primary += [7,49]
                        default: primary += [7,144]
                        }
                        count += 1
                    }
                    primary += [1,UInt8(truncatingIfNeeded:text.utf8.count+4),1]
                    suffix += [143,UInt8(truncatingIfNeeded:3+count),0]
                    data = primary + suffix
                }
            }
            data.withUnsafeBytes { sqlite3_result_blob(context,$0.baseAddress,Int32($0.count),transfer) }
        },nil,nil,nil) == SQLITE_OK, sqlite3_create_function_v2(db,"iPhoneSortSection",1,flags,nil,{ context,_,values in
            if let raw = sqlite3_value_blob(values?[0]), sqlite3_value_bytes(values?[0]) >= 2 {
                let bytes = raw.assumingMemoryBound(to:UInt8.self)
                if bytes[0] == 48 && (45...95).contains(bytes[1]) {
                    sqlite3_result_int(context,Int32(bytes[1]-45)/2)
                    return
                }
            }
            sqlite3_result_int(context,26)
        },nil,nil,nil) == SQLITE_OK else { throw invalid }
    }
}
