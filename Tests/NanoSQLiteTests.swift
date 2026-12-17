import Foundation
import MinpodKit
import SQLite3

enum NanoSQLiteTests {
    private static let fm = FileManager.default
    private static func check(_ condition:Bool,line:Int = #line) throws {
        if !condition { throw PodError("NanoSQLiteTests.swift \(line)") }
    }

    private static func execute(_ path:URL,_ sql:String,create:Bool = false) throws -> Int64 {
        var db:OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | (create ? SQLITE_OPEN_CREATE : 0)
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path.path,&db,flags,nil) == SQLITE_OK else { throw PodError("Cannot open fixture") }
        if sql.hasPrefix("SELECT ") {
            var query:OpaquePointer?
            defer { sqlite3_finalize(query) }
            guard sqlite3_prepare_v2(db,sql,-1,&query,nil) == SQLITE_OK, sqlite3_step(query) == SQLITE_ROW else {
                throw PodError("Cannot inspect fixture")
            }
            return sqlite3_column_int64(query,0)
        }
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw PodError(String(cString:sqlite3_errmsg(db))) }
        return 0
    }

    /// Build a five-file fixture from a synthetic CDB, with both pre- and
    /// post-processing columns and one device-owned extension table and trigger.
    /// The caller can subsequently construct the CBK from Locations.itdb.
    static func make(directory:URL, db:ITunesDB) throws {
        try fm.createDirectory(at:directory,withIntermediateDirectories:true)
        func create(_ name:String,_ sql:String) throws {
            let path = directory.appendingPathComponent(name+".itdb")
            try check(!fm.fileExists(atPath:path.path))
            _ = try execute(path,"BEGIN;\n"+sql+"\nCOMMIT;",create:true)
        }
        guard let master = db.masterPlaylist else { throw PodError("Missing test playlist") }
        let container = Int64(bitPattern:master.u64(at:0x1C))
        let libraryID = Int64(bitPattern:db.root.u64(at:24))
        try create("Library","""
            CREATE TABLE db_info(pid INTEGER PRIMARY KEY, primary_container_pid INTEGER);
            INSERT INTO db_info VALUES(\(libraryID),\(container));
            CREATE TABLE version_info(id INTEGER PRIMARY KEY, major INTEGER,minor INTEGER);
            INSERT INTO version_info VALUES(1,2,40);
            CREATE TABLE container(pid INTEGER PRIMARY KEY,name TEXT,media_kinds INTEGER,is_hidden INTEGER,smart_criteria BLOB);
            INSERT INTO container VALUES(\(container),'iPod',1,1,NULL);
            CREATE TABLE item(pid INTEGER PRIMARY KEY,media_kind INTEGER,is_song INTEGER,date_modified INTEGER,
              year INTEGER,is_compilation INTEGER,is_user_disabled INTEGER,remember_bookmark INTEGER,exclude_from_shuffle INTEGER,
              part_of_gapless_album INTEGER,artwork_status INTEGER,artwork_cache_id INTEGER,start_time_ms REAL,stop_time_ms REAL,
              total_time_ms REAL,track_number INTEGER,track_count INTEGER,disc_number INTEGER,disc_count INTEGER,bpm INTEGER,
              relative_volume INTEGER,genre_id INTEGER,category_id INTEGER,album_pid INTEGER,artist_pid INTEGER,track_artist_pid INTEGER,
              composer_pid INTEGER,title TEXT,artist TEXT,album TEXT,album_artist TEXT,composer TEXT,sort_title TEXT,
              sort_artist TEXT,sort_album TEXT,sort_album_artist TEXT,sort_composer TEXT,title_order INTEGER,artist_order INTEGER,
              album_order INTEGER,genre_order INTEGER,composer_order INTEGER,album_artist_order INTEGER,album_by_artist_order INTEGER,
              series_name_order INTEGER,physical_order INTEGER,has_lyrics INTEGER,comment TEXT);
            CREATE INDEX item_album ON item(album_pid);
            CREATE TABLE item_to_container(item_pid INTEGER,container_pid INTEGER,physical_order INTEGER,shuffle_order INTEGER);
            CREATE TABLE container_seed(container_pid INTEGER,item_pid INTEGER,seed_order INTEGER);
            CREATE TABLE location_kind_map(id INTEGER PRIMARY KEY,kind TEXT UNIQUE);
            CREATE TABLE avformat_info(item_pid INTEGER,sub_id INTEGER,audio_format INTEGER,bit_rate INTEGER,channels INTEGER,
              sample_rate REAL,duration INTEGER,gapless_heuristic_info INTEGER,gapless_encoding_delay INTEGER,
              gapless_encoding_drain INTEGER,gapless_last_frame_resynch INTEGER,analysis_inhibit_flags INTEGER,
              audio_fingerprint INTEGER,volume_normalization_energy INTEGER,PRIMARY KEY(item_pid,sub_id));
            CREATE TABLE album(pid INTEGER PRIMARY KEY,kind INTEGER,artwork_status INTEGER,artwork_item_pid INTEGER,artist_pid INTEGER,
              user_rating INTEGER,name TEXT,name_order INTEGER,all_compilations INTEGER,feed_url TEXT,season_number INTEGER,is_unknown INTEGER,
              has_songs INTEGER,has_music_videos INTEGER,sort_order INTEGER,artist_order INTEGER,has_any_compilations INTEGER,
              sort_name TEXT,artist_count_calc INTEGER NOT NULL DEFAULT 0,has_movies INTEGER,item_count INTEGER);
            CREATE TABLE artist(pid INTEGER PRIMARY KEY,kind INTEGER,artwork_status INTEGER,artwork_album_pid INTEGER,
              name TEXT,name_order INTEGER,sort_name TEXT,is_unknown INTEGER,has_songs INTEGER,has_music_videos INTEGER);
            CREATE TABLE track_artist(pid INTEGER PRIMARY KEY,name TEXT,name_order INTEGER,sort_name TEXT,
              has_songs INTEGER,has_music_videos INTEGER,has_non_compilation_tracks INTEGER,is_unknown INTEGER,album_count INTEGER);
            CREATE TABLE track_size_calc(pid INTEGER PRIMARY KEY,kind TEXT NOT NULL,size INTEGER NOT NULL);
            INSERT INTO track_size_calc VALUES(1,'audio',0);
            CREATE TABLE composer(pid INTEGER PRIMARY KEY,name TEXT,name_order INTEGER,sort_name TEXT);
            CREATE TABLE genre_map(id INTEGER PRIMARY KEY,genre TEXT UNIQUE,genre_order INTEGER,is_unknown INTEGER,has_music INTEGER,
              artist_count_calc INTEGER NOT NULL DEFAULT 0,album_count_calc INTEGER NOT NULL DEFAULT 0,compilation_count_calc INTEGER NOT NULL DEFAULT 0);
            CREATE TABLE store_info(item_pid INTEGER PRIMARY KEY,store_kind INTEGER);
            CREATE TABLE podcast_info(item_pid INTEGER PRIMARY KEY,external_guid TEXT);
            CREATE TABLE video_info(item_pid INTEGER PRIMARY KEY,series_name TEXT);
            CREATE TABLE video_characteristics(item_pid INTEGER,sub_id INTEGER);
            CREATE TABLE ext_sort(item_pid INTEGER PRIMARY KEY,sort_key BLOB);
            CREATE TRIGGER device_sort AFTER INSERT ON item BEGIN INSERT INTO ext_sort VALUES(new.pid,iPhoneSortKey(new.title)); END;
            CREATE TRIGGER device_remove AFTER DELETE ON item BEGIN DELETE FROM ext_sort WHERE item_pid=old.pid; END;
            """)
        try create("Locations","""
            CREATE TABLE base_location(id INTEGER PRIMARY KEY,path TEXT);
            INSERT INTO base_location VALUES(1,'iPod_Control/Music');
            CREATE TABLE location(item_pid INTEGER,sub_id INTEGER,base_location_id INTEGER,location_type INTEGER,
              location TEXT,extension INTEGER,kind_id INTEGER,date_created INTEGER,file_size INTEGER,PRIMARY KEY(item_pid,sub_id));
            """)
        try create("Dynamic","""
            CREATE TABLE item_stats(item_pid INTEGER PRIMARY KEY,has_been_played INTEGER,date_played INTEGER DEFAULT 0,
              play_count_user INTEGER,play_count_recent INTEGER,date_skipped INTEGER DEFAULT 0,skip_count_user INTEGER DEFAULT 0,
              skip_count_recent INTEGER,bookmark_time_ms REAL,bookmark_time_ms_common REAL,user_rating INTEGER,
              user_rating_common INTEGER,play_count_user_original INTEGER,skip_count_user_original INTEGER DEFAULT 0);
            CREATE TABLE container_ui(container_pid INTEGER PRIMARY KEY,play_order INTEGER);
            INSERT INTO container_ui VALUES(\(container),7);
            CREATE TABLE rental_info(item_pid INTEGER PRIMARY KEY,rental_date_started INTEGER);
            """)
        try create("Extras","""
            CREATE TABLE chapter(item_pid INTEGER PRIMARY KEY,data BLOB);
            CREATE TABLE lyrics(item_pid INTEGER PRIMARY KEY,checksum INTEGER,lyrics TEXT);
            """)
        try create("Genius","""
            CREATE TABLE genius_metadata(genius_id INTEGER PRIMARY KEY,version INTEGER,data BLOB);
            INSERT INTO genius_metadata VALUES(23,7,x'fedc');
            CREATE TABLE genius_config(id INTEGER PRIMARY KEY,version INTEGER);
            CREATE TABLE genius_similarities(genius_id INTEGER PRIMARY KEY,version INTEGER,data BLOB);
            """)
        let empty = ITunesDB(root:db.root.deepCopy(),sourceBytes:[])
        empty.removeMusic(ids:Set(db.tracks.map(\.id)))
        try NanoSQLite.update(directory:directory,original:empty,edited:db)
        let persistent = Dictionary(uniqueKeysWithValues:db.tracks.map { ($0.id,Int64(bitPattern:$0.dbid)) })
        let lib = directory.appendingPathComponent("Library.itdb")
        for playlist in db.userPlaylists {
            let id = Int64(bitPattern:playlist.id)
            _ = try execute(lib,"INSERT INTO container VALUES(\(id),'Favorites',1,0,x'0123');")
            for (position,track) in playlist.trackIds.enumerated() {
                guard let pid = persistent[track] else { throw PodError("Test playlist member") }
                _ = try execute(lib,"INSERT INTO item_to_container VALUES(\(pid),\(id),\(position),NULL);")
            }
        }
        try NanoSQLite.validate(directory:directory,db:db)
    }

    static func run() async throws {
        let temp = fm.temporaryDirectory.appendingPathComponent("NanoSQLite-"+UUID().uuidString)
        defer { try? fm.removeItem(at:temp) }
        let library = temp.appendingPathComponent("iTunes Library.itlp")
        let device = try Fixture.make(at:temp.appendingPathComponent("Fixture"))
        let before = try ITunesDB.read(from:device)
        try make(directory:library,db:before)
        func query(_ name:String,_ sql:String) throws -> Int64 {
            try execute(library.appendingPathComponent(name+".itdb"),sql)
        }
        let kept = before.tracks[0].dbid, removed = before.tracks[2].dbid
        _ = try query("Dynamic","UPDATE item_stats SET user_rating=80,play_count_recent=5 WHERE item_pid=\(kept)")
        _ = try query("Extras","INSERT INTO lyrics VALUES(\(removed),7,'temporary')")
        let after = ITunesDB(root:before.root.deepCopy(),sourceBytes:[])
        after.removeMusic(ids:[103])
        let high = UInt64.max-101
        var sample = await AudioMetadata.read(url:device.mountPoint.appendingPathComponent("iPod_Control/Music/F00/ABCD.mp3"))
        sample.title = "Artist's Test 日"; sample.artist = "Guest"; sample.albumArtist = "Main"
        sample.album = "New album"; sample.genre = "Pop"; sample.fileSize = 5120
        sample.durationMS = 150_000; sample.fileExtension = "mp3"; sample.sampleRate = 44_100
        try after.insertTrack(id:104,dbid:high,meta:sample,ipodPath:":iPod_Control:Music:F02:ZYXW.mp3")
        try NanoSQLite.update(directory:library,original:before,edited:after)
        try check(try query("Dynamic","SELECT user_rating+play_count_recent FROM item_stats WHERE item_pid=\(kept)") == 85)
        try check(try query("Library","SELECT count(*) FROM item_to_container WHERE container_pid=502") == 1)
        try check(try query("Library","SELECT count(*) FROM ext_sort WHERE length(sort_key)>0") == 3)
        try check(try query("Library","SELECT count(*) FROM item WHERE title='Artist''s Test 日' AND pid=-102") == 1)
        try check(try query("Library","SELECT count(*) FROM artist WHERE name='Main'") == 1)
        try check(try query("Library","SELECT count(*) FROM track_artist WHERE name='Guest'") == 1)
        try check(try query("Library","SELECT count(*) FROM avformat_info WHERE item_pid=-102 AND audio_format=301") == 1)
        try check(try query("Locations","SELECT file_size FROM location WHERE item_pid=-102 AND location='F02/ZYXW.mp3'") == 5120)
        try check(try query("Extras","SELECT count(*) FROM lyrics") == 0)
        try check(try query("Genius","SELECT version FROM genius_metadata") == 7)
        do {
            try NanoSQLite.validate(directory:library,db:before)
            throw PodError("Stale database accepted")
        } catch let error as PodError where error.message != "Stale database accepted" {}
        let failed = ITunesDB(root:after.root.deepCopy(),sourceBytes:[])
        failed.removeMusic(ids:[101])
        _ = try query("Library","CREATE TRIGGER reject_delete BEFORE DELETE ON item BEGIN SELECT raise(ABORT,'test'); END;")
        var rejected = false
        do { try NanoSQLite.update(directory:library,original:after,edited:failed) } catch { rejected = true }
        try check(rejected)
        try NanoSQLite.validate(directory:library,db:after)
        try check(try query("Dynamic","SELECT user_rating FROM item_stats WHERE item_pid=\(kept)") == 80)
        print("PASS nano SQLite import, removal, high IDs, playlist and statistics retention, rollback and stale copy")
    }
}
