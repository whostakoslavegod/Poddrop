import AppKit

extension LegacyApp {
    /// Exercise the actual AppKit table and delegate paths without installing
    /// mount observers, polling USB, loading a user's library or using the web.
    func runPreview(in folder:URL) {
        DispatchQueue.main.async {
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                try self.capture("welcome",in:folder)
                self.pane.sections[Section.lastFM.rawValue].performClick(nil)
                try self.capture("lastfm-empty",in:folder)
                guard self.pane.section == .lastFM, !self.pane.fmHeader.isHidden,
                      self.pane.fmFooter.isHidden, self.pane.intro.isHidden,
                      self.pane.fmConnect.isEnabled, !self.pane.table.canDrop else { throw PodError.invalid }
                self.pane.back.performClick(nil)
                guard self.pane.section == .folders else { throw PodError.invalid }
                let demo = try DemoDisk()
                let current = try LegacySession(store:demo.store,demo:demo)
                self.display(current)
                self.pane.sections[Section.albums.rawValue].performClick(nil)
                self.pane.layoutSubtreeIfNeeded()
                let table = self.pane.table
                guard self.pane.section == .albums, table.numberOfRows == 2, self.editable,
                      self.pane.table.canDrop, !self.pane.undo.isEnabled else { throw PodError.invalid }
                table.selectRowIndexes(IndexSet(integersIn:0..<2),byExtendingSelection:false)
                guard self.selected.count == 2, self.pane.remove.isEnabled else { throw PodError.invalid }
                guard let index = self.rows.firstIndex(where:{ $0.songs.count == 2 }) else { throw PodError.invalid }
                table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
                self.openRow()
                guard table.numberOfRows == 2, self.history.count == 1 else { throw PodError.invalid }
                self.back()
                guard self.selected == [index], self.history.isEmpty else { throw PodError.invalid }
                table.deselectAll(nil)
                self.pane.layoutSubtreeIfNeeded()
                for row in 0..<table.numberOfRows {
                    guard table.view(atColumn:0,row:row,makeIfNecessary:true) is LegacyCell else { throw PodError.invalid }
                }
                self.fetchThumbnails()
                self.finishPreview(folder,attempts:60)
            } catch { self.endPreview(error) }
        }
    }

    private func finishPreview(_ folder:URL,attempts:Int) {
        guard attempts > 0 else { endPreview(PodError.file); return }
        if fetching || !thumbnailBatch.isEmpty {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.05) { self.finishPreview(folder,attempts:attempts-1) }
            return
        }
        do {
            for row in 0..<2 {
                guard let cell = pane.table.view(atColumn:0,row:row,makeIfNecessary:false) as? LegacyCell,
                      !cell.name.stringValue.isEmpty, let image = cell.picture.image,
                      image !== defaultMusic, image.size.width == 38 else { throw PodError.invalid }
            }
            try capture("albums",in:folder)
            try previewPlays(in:folder)
            print("PASS  AppKit welcome, demo, selection, album navigation, cached thumbnails, Last.fm and play selection")
            endPreview(nil)
        } catch { endPreview(error) }
    }

    private func previewPlays(in folder:URL) throws {
        guard let library = session?.library else { throw PodError.invalid }
        let now = Int(Date().timeIntervalSince1970)
        let entries = library.songs.enumerated().map { index,song in
            ListeningEntry(dbid:song.dbid,artist:song.artist,title:song.title,album:song.album,
                           duration:180,count:1,playedAt:now - 300 * index,pendingCount:1)
        }
        try fm.load(ListeningSnapshot(deviceKey:"Preview",entries:entries,source:"PlayCounts.plist"))
        pane.sections[Section.lastFM.rawValue].performClick(nil)
        window.setContentSize(NSSize(width:842,height:560))
        try capture("lastfm",in:folder)
        guard pane.section == .lastFM, selected.count == entries.count, !fmRows.isEmpty,
              !pane.table.canDrop, !pane.remove.isEnabled, !pane.undo.isEnabled,
              pane.fmExport.isEnabled, pane.fmSend.isHidden, !pane.fmSelect.isHidden,
              pane.fmSelect.state == .on, !pane.fmFooter.isHidden else { throw PodError.invalid }
        pane.fmSelect.performClick(nil)
        guard selected.isEmpty, !pane.fmExport.isEnabled else { throw PodError.invalid }
        pane.fmSelect.performClick(nil)
        guard selected.count == entries.count else { throw PodError.invalid }
        try fm.load(ListeningSnapshot(deviceKey:"Preview",entries:entries,source:"iTunesDB"))
        refreshFMRows()
        guard selected.isEmpty, pane.hasNotice, pane.fmAuto.isHidden else { throw PodError.invalid }
        try capture("lastfm-review",in:folder)
        pane.sections[Section.albums.rawValue].performClick(nil)
        pane.layoutSubtreeIfNeeded()
        guard pane.fmHeader.isHidden, pane.fmFooter.isHidden, pane.table.canDrop,
              pane.table.numberOfRows == 2 else { throw PodError.invalid }
    }

    private func capture(_ name:String,in directory:URL) throws {
        pane.layoutSubtreeIfNeeded()
        pane.displayIfNeeded()
        guard let rep = pane.bitmapImageRepForCachingDisplay(in:pane.bounds) else { throw PodError.file }
        pane.cacheDisplay(in:pane.bounds,to:rep)
        guard rep.pixelsWide >= 842, rep.pixelsHigh >= 560,
              let data = rep.representation(using:.png,properties:[:]), data.count > 3000 else { throw PodError.invalid }
        try data.write(to:directory.appendingPathComponent(name+".png"),options:.atomic)
    }

    private func endPreview(_ failure:Error?) {
        if let failure {
            testFailed = true
            fputs("FAIL  AppKit  \(failure.localizedDescription)\n",stderr)
        }
        session = nil
        NSApp.stop(nil)
        if let event = NSEvent.otherEvent(with:.applicationDefined,location:.zero,modifierFlags:[],timestamp:0,
                                          windowNumber:0,context:nil,subtype:0,data1:0,data2:0) {
            NSApp.postEvent(event,atStart:true)
        }
    }
}

