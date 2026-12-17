import AppKit

enum Section: Int, CaseIterable {
    case folders, artists, albums, songs, artwork, layout, groups, lastFM
    var mode: Mode? { Section.allCases.prefix(4).contains(self) ? Mode.allCases[rawValue] : nil }
    var name: String {
        switch self {
        case .artwork: return tr("Обложки","Artwork")
        case .layout: return "Cover Flow"
        case .groups: return tr("Дубли альбомов","Split Albums")
        case .lastFM: return "Last.fm"
        default: return mode!.label
        }
    }
}

final class LegacyPane: Flipped {
    let backdrop = NSVisualEffectView()
    let side = Flipped()
    let deviceImage = NSImageView()
    let device = textLabel(15,.semibold)
    let deviceInfo = textLabel(12,secondary:true)
    let capacity = textLabel(11,secondary:true)
    let space = NSProgressIndicator()
    let libraryTitle = textLabel(12,.semibold,secondary:true)
    let toolsTitle = textLabel(12,.semibold,secondary:true)
    let sections = Section.allCases.map { SectionButton(.section($0)) }
    let backups = SectionButton(.backups)
    let open:NSButton = SectionButton(.open)
    let demo:NSButton = SectionButton(.demo)
    let eject = SectionButton(.eject)
    let prefs:NSButton = SectionButton(.settings)
    let title = textLabel(24,.bold)
    let back = control("‹")
    let search = NSSearchField()
    let refresh = control("↻")
    let sort = NSPopUpButton()
    let size = control("")
    let add = control("")
    let remove = control("")
    let undo = control("")
    let tools = control("")
    let manual = control("")
    let notice = textLabel(12,.medium,secondary:true)
    let scroll = NSScrollView()
    let table = MusicTable()
    let empty = textLabel(16,.medium,secondary:true)
    let topRule = NSBox(), bottomRule = NSBox(), divider = NSBox()
    let status = textLabel(12,secondary:true)
    let activity = NSProgressIndicator()
    let cancel = control("")
    let info = control("")
    let check = control("")
    let fmHeader = Flipped()
    let fmRemember = NSButton(checkboxWithTitle:"",target:nil,action:nil)
    let fmConnect = control("")
    let fmKey = control("")
    let fmPeriod = textLabel(13,.semibold)
    let fmSelect = NSButton(checkboxWithTitle:"",target:nil,action:nil)
    let fmFilter = NSSegmentedControl(labels:["",""],trackingMode:.selectOne,target:nil,action:nil)
    let fmFooter = Flipped()
    let fmAuto = NSButton(checkboxWithTitle:"",target:nil,action:nil)
    let fmExport = control("")
    let fmSend = control("")
    private let fmRule = NSBox()
    let intro = Flipped()
    let logo = NSImageView()
    let welcome = textLabel(26,.bold)
    let explanation = textLabel(14,.regular,secondary:true)
    let tryDemo = control("")
    let tryOpen = control("")
    let tryCheck = control("")
    let checkHint = textLabel(12,secondary:true)
    var online = false
    var connected = false { didSet { needsLayout = true } }
    var section:Section = .folders { didSet { needsLayout = true } }
    var canGoBack = false { didSet { needsLayout = true } }
    var busy = false { didSet { needsLayout = true } }
    var hasNotice = false { didSet { needsLayout = true } }

    override init(frame:NSRect) {
        super.init(frame:frame)
        backdrop.material = .sidebar
        backdrop.blendingMode = .behindWindow
        backdrop.state = .active
        for v in [backdrop,side,divider,fmHeader,fmFooter,title,back,search,refresh,sort,size,add,remove,undo,tools,manual,
                  notice,topRule,scroll,empty,intro,bottomRule,status,activity,cancel,info,check] as [NSView] { addSubview(v) }
        for v in [deviceImage,device,deviceInfo,capacity,space,libraryTitle,toolsTitle,backups,open,demo,eject,prefs] as [NSView] { side.addSubview(v) }
        sections.forEach(side.addSubview)
        for v in [logo,welcome,explanation,tryOpen,tryDemo,tryCheck,checkHint] as [NSView] { intro.addSubview(v) }
        for v in [fmRemember,fmConnect,fmKey,fmPeriod,fmSelect,fmFilter] as [NSView] { fmHeader.addSubview(v) }
        for v in [fmRule,fmAuto,fmExport,fmSend] as [NSView] { fmFooter.addSubview(v) }
        fmRemember.state = .on
        fmSelect.allowsMixedState = true
        fmFilter.selectedSegment = 0
        fmFilter.segmentStyle = .rounded
        for v in [topRule,bottomRule,divider,fmRule] { v.boxType = .separator }
        for label in [empty,welcome,explanation,checkHint] { label.alignment = .center }
        for label in [explanation,notice,empty,checkHint] {
            label.maximumNumberOfLines = 3
            label.lineBreakMode = .byWordWrapping
        }
        deviceImage.imageScaling = .scaleProportionallyUpOrDown
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.image = NSApp.applicationIconImage
        space.style = .bar
        space.isIndeterminate = false
        space.minValue = 0; space.maxValue = 1
        space.controlSize = .small
        activity.style = .spinning
        activity.controlSize = .small
        activity.isDisplayedWhenStopped = false
        back.bezelStyle = .texturedRounded
        back.font = .systemFont(ofSize:23,weight:.medium)
        refresh.font = .systemFont(ofSize:18)
        refresh.bezelStyle = .texturedRounded
        sort.font = .systemFont(ofSize:12)
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        let col = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("rows"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        if #available(macOS 11.0, *) { table.style = .plain }
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.intercellSpacing = .zero
        table.rowHeight = 56
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = false
        table.backgroundColor = .textBackgroundColor
        table.registerForDraggedTypes([.fileURL])
        scroll.documentView = table
        localize()
    }
    required init?(coder:NSCoder) { nil }

    func localize() {
        libraryTitle.stringValue = tr("Медиатека","Library")
        toolsTitle.stringValue = tr("Инструменты","Tools")
        for (i,s) in sections.enumerated() {
            s.title = Section.allCases[i].name
            s.setAccessibilityLabel(s.title)
            s.needsDisplay = true
        }
        device.stringValue = "Poddrop Legacy"
        deviceInfo.stringValue = tr("Нет плеера","No iPod connected")
        search.placeholderString = tr("Поиск","Search library")
        search.setAccessibilityLabel(search.placeholderString)
        refresh.toolTip = tr("Обновить (⌘R)","Reload (⌘R)")
        back.toolTip = tr("Назад (⌘[)","Back (⌘[)")
        refresh.setAccessibilityLabel(refresh.toolTip)
        back.setAccessibilityLabel(back.toolTip)
        let order=max(0,sort.indexOfSelectedItem)
        sort.removeAllItems()
        sort.addItems(withTitles:RowOrder.allCases.map(\.title))
        sort.selectItem(at:order)
        size.title = tr("Размер…","Size…")
        add.title = tr("Добавить…","Add Music…")
        remove.title = tr("Удалить…","Remove…")
        undo.title = tr("Отменить","Undo")
        cancel.title = tr("Прервать","Cancel")
        info.title = tr("Подробнее","Details")
        backups.title = tr("Открыть резервные копии","Show Backups")
        open.title = tr("Открыть диск…","Open iPod Disk…")
        demo.title = tr("Деморежим","Try Demo")
        prefs.title = tr("Настройки…","Preferences…")
        welcome.stringValue = "Poddrop Legacy"
        explanation.stringValue = tr("Подключите iPod по USB или откройте папку с медиатекой.",
                                     "Connect your iPod over USB or open a library folder.")
        tryDemo.title = tr("Открыть демо","Try Demo")
        tryOpen.title = open.title
        tryCheck.title = tr("Проверить Poddrop","Run Self-Check")
        check.title = tr("Самопроверка","Self-Check")
        checkHint.stringValue = tr("Проверка работает без iPod.","No iPod needed for the self-check.")
        manual.title = tr("Выбрать файл…","Choose Image…")
        fmRemember.title = tr("Запомнить на этом Mac","Remember on this Mac")
        fmRemember.toolTip = tr("Сохранить сеанс в Связке ключей без логина и пароля",
                                "Save the session in Keychain without your username or password")
        fmConnect.title = tr("Подключить","Connect")
        fmKey.title = tr("Свой ключ…","My Key…")
        fmPeriod.stringValue = tr("Последние 14 дней","Last 14 days")
        fmSelect.title = tr("Выбрать все","Select All")
        fmFilter.setAccessibilityLabel(tr("Прослушивания","Plays"))
        fmFilter.setLabel(tr("Новые","New"),forSegment:0)
        fmFilter.setLabel(tr("Нет ответа","Unconfirmed"),forSegment:1)
        fmAuto.title = tr("Автоотправка до выхода","Auto-scrobble until you quit")
        fmAuto.toolTip = tr("Отправлять новые прослушивания при подключении этого iPod, пока открыт Poddrop",
                            "Submit new plays when this iPod reconnects while Poddrop is open")
        fmExport.title = tr("Экспорт…","Export…")
        fmSend.title = tr("Отправить","Scrobble")
    }

    override func draw(_ dirtyRect:NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, rail:CGFloat = 209, x=rail+21
        func place(_ v:NSView,_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat) {
            v.frame = NSRect(x:x,y:y,width:max(0,width),height:max(0,height))
        }
        place(backdrop,0,0,rail,h);place(side,0,0,rail,h);place(divider,rail,0,1,h)
        place(deviceImage,15,19,40,52);place(device,64,24,136,21);place(deviceInfo,64,46,136,18)
        place(space,17,75,175,10);place(capacity,17,88,179,17)
        place(libraryTitle,19,111,178,16)
        place(toolsTitle,19,278,178,16)
        for (i,item) in sections.enumerated() {
            place(item,9,i<4 ? 131+CGFloat(i)*35 : 298+CGFloat(i-4)*35,191,35)
        }
        // Keep the four actions aligned with the status bar across all library states.
        for (i,item) in [backups,open,eject,prefs].enumerated() {
            place(item,17+CGFloat(i)*47,h-40,34,34)
        }
        demo.frame = eject.frame
        let lastFM = section == .lastFM
        let showLibrary = connected && !lastFM
        let showContent = connected || lastFM
        intro.isHidden = showContent
        eject.isHidden = !connected
        demo.isHidden = connected
        fmHeader.isHidden = !lastFM
        fmFooter.isHidden = !lastFM || (fmAuto.isHidden && fmExport.isHidden && fmSend.isHidden)
        let showList = connected && section.mode != nil
        let showIssues = connected && section == .artwork
        for v in [sort,size,add,remove] as [NSView] { v.isHidden = !showList }
        for v in [title,refresh,topRule,scroll] as [NSView] { v.isHidden = !showContent }
        undo.isHidden = !showLibrary
        info.isHidden = busy || !showLibrary
        check.isHidden = busy || !showLibrary
        cancel.isHidden = !busy
        manual.isHidden = !showIssues
        tools.isHidden = !showLibrary || showList
        back.isHidden = !(canGoBack && showLibrary || lastFM && !connected)
        notice.isHidden = !showContent || !hasNotice
        search.isHidden = !showLibrary || section == .layout
        let dx:CGFloat = back.isHidden ? 0 : 43
        place(back,x,17,33,26)
        place(title,x+dx,14,lastFM ? 101 : w-x-dx-283,34)
        place(search,w-267,19,202,25)
        place(refresh,w-54,lastFM ? 57 : 17,34,26)
        place(sort,x-4,56,157,31);place(size,x+155,56,96,31)
        place(undo,w-322,56,90,31);place(remove,w-230,56,100,31);place(add,w-128,56,114,31)
        place(tools,x-6,56,163,31)
        place(manual,x+159,56,147,31)
        if !showList { place(undo,w-109,56,95,31) }
        let contentWidth = w-rail-1
        let bottom = h-46
        let listEnd = bottom - (fmFooter.isHidden ? 0 : 48)
        if lastFM {
            place(fmHeader,rail+1,0,contentWidth,90)
            var trailing = contentWidth-14
            for button in [fmConnect,fmKey,fmRemember] where !button.isHidden {
                let width = min(button === fmRemember ? 184 : button === fmKey ? 128 : 170,
                                ceil(button.intrinsicContentSize.width)+6)
                trailing -= width
                place(button,trailing,15,width,31)
                trailing -= 4
            }
            place(fmPeriod,20,61,148,20)
            place(fmSelect,173,57,112,26)
            let filterWidth = max(20,min(320,contentWidth-354))
            place(fmFilter,contentWidth-filterWidth-63,56,filterWidth,28)
            fmFilter.setWidth(floor(filterWidth*0.4),forSegment:0)
            fmFilter.setWidth(floor(filterWidth*0.6)-4,forSegment:1)
            place(fmFooter,rail+1,listEnd,contentWidth,48)
            place(fmRule,0,0,contentWidth,1)
            place(fmAuto,19,11,contentWidth-337,26)
            place(fmExport,contentWidth-(fmSend.isHidden ? 133 : 314),9,119,31)
            place(fmSend,contentWidth-193,9,179,31)
        }
        let noticeHeight:CGFloat = lastFM ? 50 : 38
        let start:CGFloat = notice.isHidden ? 97 : 99+noticeHeight
        place(notice,x,91,w-x-18,noticeHeight)
        place(topRule,rail+1,start-1,contentWidth,1)
        place(scroll,rail+1,start,contentWidth,listEnd-start)
        if let col = table.tableColumns.first { col.width = scroll.contentSize.width }
        place(empty,x,start+max(0,(listEnd-start-64)/2),w-x-20,64)
        place(bottomRule,rail+1,h-46,w-rail-1,1)
        place(activity,x,h-32,16,16)
        let checkWidth = max(104,ceil(check.intrinsicContentSize.width) + 10)
        let infoWidth = max(82,ceil(info.intrinsicContentSize.width) + 10)
        let infoX = w-15-checkWidth-infoWidth
        let statusEnd = busy ? w-127 : (showLibrary ? infoX-9 : w-20)
        let statusX = x+(busy ? 23:0)
        place(status,statusX,h-32,statusEnd-statusX,19)
        place(info,infoX,h-38,infoWidth,31)
        place(check,w-13-checkWidth,h-38,checkWidth,31)
        place(cancel,w-118,h-38,105,31)
        place(intro,rail+1,0,w-rail-1,h-46)
        let width=intro.bounds.width, mid=(width/2).rounded(), y=((intro.bounds.height-304)/2).rounded()
        place(logo,mid-48,y,96,96)
        place(welcome,20,y+105,width-40,38)
        place(explanation,20,y+148,width-40,38)
        place(tryOpen,mid-151,y+186,156,34);place(tryDemo,mid+4,y+186,147,34)
        place(tryCheck,mid-100,y+247,200,34);place(checkHint,mid-251,y+285,502,20)
    }
}
