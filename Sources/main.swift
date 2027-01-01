import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement
import Carbon
import CoreGraphics

// Language preference is independent from layout and legacy option identifiers.
func L(_ key: String) -> String {
    let preference = UserDefaults.standard.string(forKey:"LaunchPackLanguage") ?? "auto"
    let system = Locale.preferredLanguages.first ?? "en"
    let language = preference == "auto" ? (system.lowercased().hasPrefix("ru") ? "ru" : "en") : (preference == "ru" ? "ru" : "en")
    guard language != "ru", let path = Bundle.main.path(forResource:language,ofType:"lproj"), let bundle = Bundle(path:path) else { return key }
    return bundle.localizedString(forKey:key,value:key,table:nil)
}

struct Tile: Codable, Identifiable, Equatable {
    var id = UUID(); var path: String?; var name: String; var children: [Tile]? = nil
    var isFolder: Bool { children != nil }
}
struct Config: Codable {
    var columns = 7, rows = 5, iconSize = 110, blur = 25
    var full = true, labels = true, gesture = false, reverse = false, closeOnBlur = true, closeOnBackground = true, rememberPage = true
    var panel = "Избранные и недавние", side = "Снизу", background = "Размытые обои"
    var gestureSensitivity: Double? = nil
    var allowGaps: Bool? = nil
    var hideDock: Bool? = nil
}
struct DataFile: Codable {
    var config = Config(); var pages: [[Int:Tile]] = [[:]]; var hidden: [String] = []; var favorites: [String] = []; var recents: [String] = []; var page = 0
    var hiddenFolders: [Tile]? = nil
    var windowOrder: [String]? = nil
    var categoryOrder: [UUID]? = nil
    var windowFrame: [Double]? = nil
    var migratedV2: Bool? = nil
}
final class Model: ObservableObject {
    @Published var language = UserDefaults.standard.string(forKey:"LaunchPackLanguage") ?? "auto" {
        didSet { UserDefaults.standard.set(language,forKey:"LaunchPackLanguage"); languageChanged() }
    }
    var languageChanged: () -> Void = {}
    @Published var data = DataFile() { didSet { save() } }
    @Published var apps: [String:Tile] = [:]
    @Published var pageOffset: CGFloat = 0
    @Published var query = ""; @Published var folder: UUID?; @Published var editing = false
    @Published var wallpaper: NSImage?
    @Published var backdropSize = CGSize.zero
    @Published var backdropOffset = CGPoint.zero
    @Published var category: UUID?
    @Published var status = ""; @Published var settings = false
    var close: () -> Void = {}; var refreshWindow: () -> Void = {}
    private let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/LaunchPack/layout.json")
    private var icons: [String:NSImage] = [:]
    private var layoutUndo: [DataFile] = []
    func rememberLayout() { layoutUndo.append(data); if layoutUndo.count > 40 { layoutUndo.removeFirst() } }
    func undoLayout() {
        guard let old = layoutUndo.popLast() else { return }
        var d = data
        guard old.config.columns == d.config.columns, old.config.rows == d.config.rows, old.config.allowGaps == d.config.allowGaps else { layoutUndo.removeAll(); return }
        d.pages = old.pages; d.categoryOrder = old.categoryOrder; d.windowOrder = old.windowOrder
        d.hidden = old.hidden; d.hiddenFolders = old.hiddenFolders; d.favorites = old.favorites
        d.page = min(max(0,old.page),d.pages.count-1)
        folder = nil; category = nil; pageOffset = 0
        withAnimation(.easeInOut(duration:0.25)) { data = d }
    }
    func cleanSelection() {
        if let id=folder, !folders.contains(where:{$0.id==id}) { folder=nil }
        if let id=category, !folders.contains(where:{$0.id==id}) { category=nil }
    }
    // Insert into the selected cell, carrying displaced tiles across page boundaries.
    func insertAt(_ tile:Tile, page:Int, slot:Int, into d:inout DataFile) {
        let cap=d.config.columns*d.config.rows
        var index=page*cap+slot; var carry:Tile?=tile
        while let item=carry {
            let p=index/cap, k=index%cap
            while d.pages.count<=p { d.pages.append([:]) }
            carry=d.pages[p].updateValue(item,forKey:k); index += 1
        }
    }
    var capacity: Int { data.config.columns * data.config.rows }
    init() {
        if let bytes = try? Data(contentsOf: file), let old = try? JSONDecoder().decode(DataFile.self, from: bytes), Self.valid(old) { data = old }
        if data.migratedV2 != true { var d=data; if d.config.iconSize == 76 {d.config.iconSize=110}; if d.config.blur == 65 {d.config.blur=25}; d.migratedV2=true; data=d }
        scan()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication, let path = app.bundleURL?.path { self?.recent(path) }
        }
    }
    static func valid(_ d: DataFile) -> Bool { (4...10).contains(d.config.columns) && (3...7).contains(d.config.rows) && !d.pages.isEmpty && d.pages.count < 1000 && d.pages.allSatisfy { $0.keys.allSatisfy { $0 >= 0 && $0 < d.config.columns*d.config.rows } } }
    var hiddenFolders: [Tile] { data.hiddenFolders ?? [] }
    var hiddenPaths: Set<String> { Set(data.hidden + hiddenFolders.flatMap { ($0.children ?? []).compactMap(\.path) }) }
    func tileAt(_ page:Int,_ slot:Int) -> Tile? { guard data.pages.indices.contains(page) else { return nil }; return data.pages[page][slot] }
    var gapsAllowed: Bool { data.config.allowGaps ?? true }
    func pack(_ d: inout DataFile) {
        guard d.config.allowGaps == false else { return }
        let ordered = d.pages.flatMap { $0.sorted { $0.key < $1.key }.map { $0.value } }
        let cap = d.config.columns * d.config.rows
        d.pages = []
        for (i,tile) in ordered.enumerated() {
            if i % cap == 0 { d.pages.append([:]) }
            d.pages[i / cap][i % cap] = tile
        }
        if d.pages.isEmpty { d.pages = [[:]] }
        d.page = min(max(0,d.page),d.pages.count-1)
    }
    func setGaps(_ allowed: Bool) { layoutUndo.removeAll(); var d = data; d.config.allowGaps = allowed; pack(&d); withAnimation(.easeInOut(duration:0.25)) { data = d } }
    func save() { do { try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true); try JSONEncoder().encode(data).write(to: file, options: .atomic) } catch { print("LaunchPack: \(error)") } }
    func icon(_ path: String) -> NSImage { if let i = icons[path] { return i }; let i = NSWorkspace.shared.icon(forFile: path); icons[path] = i; return i }
    func scan() {
        var found: [String:Tile] = [:]
        let fm = FileManager.default
        for root in ["/Applications", "/System/Applications", "/System/Library/CoreServices/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in e {
                if url.pathExtension.lowercased() != "app" { continue }; e.skipDescendants()
                guard let bundle = Bundle(url: url), bundle.bundleIdentifier != "local.launchpack.app" else { continue }
                let n = (bundle.localizedInfoDictionary?["CFBundleDisplayName"] ?? bundle.localizedInfoDictionary?["CFBundleName"] ?? bundle.infoDictionary?["CFBundleDisplayName"] ?? bundle.infoDictionary?["CFBundleName"]) as? String ?? fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                found[url.path] = Tile(path: url.path, name: n)
            }
        }
        var d = data
        var placed = Set<String>()
        for p in d.pages.indices { for (k,t) in d.pages[p] {
            if let path = t.path { if found[path] == nil { d.pages[p].removeValue(forKey:k) } else { placed.insert(path); found[path] = t } }
            else if var c = t.children { c = c.filter { $0.path.map { found[$0] != nil } ?? false }; placed.formUnion(c.compactMap(\.path)); for child in c { if let path = child.path { found[path] = child } }; var f = t; f.children = c; d.pages[p][k] = f }
        } }
        d.hiddenFolders = (d.hiddenFolders ?? []).map { folder in
            var f = folder; f.children = (f.children ?? []).filter { $0.path.map { found[$0] != nil } ?? false }; for child in f.children ?? [] { if let path = child.path { placed.insert(path); found[path] = child } }; return f
        }
        let initial = placed.isEmpty && d.pages.allSatisfy { $0.isEmpty }
        var newPage: Int? = nil
        for t in found.values.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) where !placed.contains(t.path!) && !d.hidden.contains(t.path!) { if initial { insert(t, into: &d) } else { if newPage == nil || d.pages[newPage!].count >= capacity { d.pages.append([:]); newPage = d.pages.count-1 }; let p = newPage!; d.pages[p][d.pages[p].count] = t } }
        apps = found
        // Clean up legacy one-item folders; keep explicitly created empty categories until populated.
        for p in d.pages.indices { for (k,t) in d.pages[p] { if let c=t.children, c.count==1, let child=c.first { d.pages[p][k]=child; d.categoryOrder?.removeAll{$0==t.id} } } }
        if d.pages != data.pages { layoutUndo.removeAll() }
        d.page = min(max(0,d.page),d.pages.count-1); pack(&d); data = d
    }
    func insert(_ tile: Tile, into d: inout DataFile) {
        let cap = d.config.rows*d.config.columns
        for p in d.pages.indices { if let s = (0..<cap).first(where: { d.pages[p][$0] == nil }) { d.pages[p][s] = tile; return } }
        d.pages.append([0:tile])
    }
    func locate(_ id: UUID) -> (Int,Int)? { for p in data.pages.indices { if let k = data.pages[p].first(where: {$0.value.id == id})?.key { return (p,k) } }; return nil }
    func take(_ id: UUID, from d: inout DataFile) -> Tile? {
        for p in d.pages.indices { for (k,t) in d.pages[p] {
            if t.id == id { return d.pages[p].removeValue(forKey:k) }
            if var c = t.children, let i = c.firstIndex(where: {$0.id == id}) { let result = c.remove(at:i); if c.count < 2 { if let child=c.first { d.pages[p][k]=child } else { d.pages[p].removeValue(forKey:k) }; d.categoryOrder?.removeAll{$0==t.id} } else { var f=t; f.children=c; d.pages[p][k]=f }; return result }
        } }; return nil
    }
    func move(_ id: UUID, page: Int, slot: Int, group: Bool) {
        guard data.pages.indices.contains(page), (0..<capacity).contains(slot), data.pages[page][slot]?.id != id else { return }
        if group, data.pages[page][slot]?.children?.contains(where:{$0.id==id}) == true {return}
        var d = data; let origin = locate(id); guard let t = take(id, from:&d) else { return }
        if let dest = d.pages[page][slot] {
            if group && !t.isFolder { var f = dest; if f.isFolder { f.children?.append(t) } else { f = Tile(path:nil,name:L("Новая папка"),children:[dest,t]) }; d.pages[page][slot] = f }
            else if let (p,k)=origin { d.pages[page][slot]=t; d.pages[p][k]=dest }
            else { insertAt(t,page:page,slot:slot,into:&d) }
        } else { d.pages[page][slot] = t }
        rememberLayout(); pack(&d); withAnimation(.easeInOut(duration:0.28)) { data = d }; cleanSelection()
    }
    // Insertion boundary in the original grid; move intervening tiles rather than swap.
    func moveInsert(_ id:UUID, page:Int, boundary:Int) {
        guard data.pages.indices.contains(page), (0...capacity).contains(boundary), let (op,os)=locate(id) else{return}
        let cap=capacity, origin=op*cap+os, end=page*cap+boundary
        if end==origin || end==origin+1 {return}
        var d=data; guard let item=take(id,from:&d) else{return}
        let target=end > origin ? end-1:end
        if end>origin {
            for i in origin..<target {d.pages[i/cap][i%cap]=d.pages[(i+1)/cap][(i+1)%cap]}
            d.pages[target/cap][target%cap]=item
        } else {insertAt(item,page:target/cap,slot:target%cap,into:&d)}
        rememberLayout();pack(&d);withAnimation(.easeInOut(duration:0.28)){data=d};cleanSelection()
    }
    func folderTile() -> Tile? { guard let id = folder, let (p,s) = locate(id) else { return nil }; return data.pages[p][s] }
    func rename(_ id:UUID, _ name:String) { guard let (p,s) = locate(id), !name.trimmingCharacters(in:.whitespaces).isEmpty else { return }; if data.pages[p][s]?.name != name { rememberLayout(); data.pages[p][s]?.name = name } }
    func dissolve(_ t:Tile) { var d = data; guard let f = take(t.id,from:&d) else {return}; rememberLayout(); for c in f.children ?? [] { insert(c,into:&d) }; folder = nil; if category == t.id { category = nil }; pack(&d); data = d }
    func hide(_ t:Tile) { guard let path = t.path else {return}; var d = data; guard take(t.id,from:&d) != nil else{return}; rememberLayout(); if !d.hidden.contains(path) {d.hidden.append(path)}; d.favorites.removeAll{$0==path}; d.recents.removeAll{$0==path}; pack(&d); data = d; cleanSelection() }
    func hideFolder(_ t:Tile) { guard t.isFolder else {return}; var d=data; guard let f=take(t.id,from:&d) else{return}; rememberLayout(); var hidden=d.hiddenFolders ?? []; hidden.append(f); d.hiddenFolders=hidden; pack(&d); if folder==t.id {folder=nil}; if category==t.id {category=nil}; data=d }
    func unhideFolder(_ id:UUID) { var d=data; var hidden=d.hiddenFolders ?? []; guard let i=hidden.firstIndex(where:{$0.id==id}) else {return}; rememberLayout(); let f=hidden.remove(at:i); d.hiddenFolders=hidden; insert(f,into:&d); pack(&d); data=d }
    func unhide(_ path:String) { guard data.hidden.contains(path) else {return}; rememberLayout(); var d = data; d.hidden.removeAll{$0==path}; if let t = apps[path] { insert(t,into:&d) }; pack(&d); data = d }
    func favorite(_ path:String) { rememberLayout(); if data.favorites.contains(path) { data.favorites.removeAll{$0==path} } else { data.favorites.append(path) } }
    func recent(_ path:String) { guard apps[path] != nil, !hiddenPaths.contains(path) else{return}; var d = data; d.recents.removeAll{$0==path}; d.recents.insert(path,at:0); d.recents = Array(d.recents.prefix(30)); data = d }
    func open(_ t:Tile) { if t.isFolder { folder = t.id; return }; guard let path = t.path else {return}; recent(path); close(); NSWorkspace.shared.openApplication(at: URL(fileURLWithPath:path), configuration:NSWorkspace.OpenConfiguration()) { _,error in if let error = error { DispatchQueue.main.async { let a = NSAlert(); a.messageText = L("Не удалось открыть приложение"); a.informativeText = error.localizedDescription; a.runModal() } } } }
    func selectPage(_ p:Int) { folder = nil; let next=min(max(0,p),data.pages.count-1); guard next != data.page else{return}; withAnimation(.easeOut(duration:0.28)){data.page=next;pageOffset=0} }
    func turn(_ n:Int) { selectPage(data.page+n) }
    func addPage() { rememberLayout(); data.pages.append([:]); data.page = data.pages.count-1 }
    func removePage() { guard data.pages.count>1, data.pages.indices.contains(data.page), data.pages[data.page].isEmpty else {return}; rememberLayout(); data.pages.remove(at:data.page); data.page = min(data.page,data.pages.count-1) }
    func resizeGrid(_ columns:Int,_ rows:Int) { layoutUndo.removeAll(); var d = data; let old = d.config.columns; let cap = columns*rows; var overflow:[Tile] = []; d.config.columns = columns; d.config.rows = rows
        for p in d.pages.indices { let previous = d.pages[p]; d.pages[p] = [:]; for (k,t) in previous.sorted(by:{$0.key<$1.key}) { let r=k/old, c=k%old; if r<rows && c<columns && r*columns+c<cap {d.pages[p][r*columns+c]=t} else {overflow.append(t)} } }; for t in overflow {insert(t,into:&d)}; pack(&d); d.page=min(max(0,d.page),d.pages.count-1); pageOffset=0; var transaction=Transaction(); transaction.disablesAnimations=true; withTransaction(transaction){data=d}
    }
    var folders: [Tile] { let base=data.pages.flatMap { $0.sorted{$0.key<$1.key}.map{$0.value} }.filter{$0.isFolder}; var seen=Set<UUID>(); return ((data.categoryOrder ?? []) + base.map(\.id)).filter{seen.insert($0).inserted}.compactMap{id in base.first{$0.id==id}} }
    func dropOnCategory(_ id:UUID,_ target:UUID,after:Bool=false,animated:Bool=true) {
        if folders.contains(where:{$0.id==id}) {
            guard id != target else{return}
            let original=folders.map(\.id)
            var order=original; order.removeAll{$0==id}
            guard let i=order.firstIndex(of:target) else{return}
            order.insert(id,at:i+(after ? 1:0))
            guard order != original else{return}
            rememberLayout()
            if animated {withAnimation(.easeInOut(duration:0.22)){data.categoryOrder=order}} else {data.categoryOrder=order}
        } else {putInFolder(id,target)}
    }
    var orderedApps: [Tile] {
        let base = data.pages.flatMap { $0.sorted{$0.key<$1.key}.map{$0.value} }.flatMap { $0.children ?? [$0] }
        let paths = (data.windowOrder ?? []) + base.compactMap(\.path)
        var seen=Set<String>(); return paths.filter{seen.insert($0).inserted && !hiddenPaths.contains($0)}.compactMap{apps[$0]}
    }
    func reorderWindow(_ id:UUID, before target:Tile, after:Bool=false, animated:Bool=true) {
        guard let source=orderedApps.first(where:{$0.id==id})?.path, let dest=target.path, source != dest else{return}
        let original=orderedApps.compactMap(\.path)
        var paths=original; paths.removeAll{$0==source}
        guard let i=paths.firstIndex(of:dest) else{return}
        paths.insert(source,at:i+(after ? 1:0))
        guard paths != original else{return}
        rememberLayout();if animated {withAnimation(.easeInOut(duration:0.22)){data.windowOrder=paths}} else {data.windowOrder=paths}
    }
    func reorderFavorite(_ id:UUID, before target:String?, animated:Bool = true) {
        guard let path=orderedApps.first(where:{$0.id==id})?.path, path != target else{return}
        var f=data.favorites; f.removeAll{$0==path}; if let target=target,let i=f.firstIndex(of:target){f.insert(path,at:i)}else{f.append(path)}; guard f != data.favorites else{return}; rememberLayout(); if animated { withAnimation(.easeInOut(duration:0.28)) { data.favorites=f } } else { data.favorites=f }
    }
    func makeFolder() {
        let a=NSAlert(); a.messageText=L("Новая папка"); let f=NSTextField(string:""); f.frame=NSRect(x:0,y:0,width:240,height:24); a.accessoryView=f; a.addButton(withTitle:L("Создать")); a.addButton(withTitle:L("Отмена")); guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{return}; rememberLayout(); var d=data; let t=Tile(path:nil,name:f.stringValue,children:[]); insert(t,into:&d); pack(&d); data=d; category=t.id
    }
    func putInFolder(_ id:UUID, _ folderID:UUID) { guard let f = folders.first(where:{$0.id==folderID}), f.children?.contains(where:{$0.id==id}) != true else{return}; if let (p,k)=locate(folderID) {move(id,page:p,slot:k,group:true)} }
    func removeFromFolder(_ t:Tile, page:Int?=nil, slot:Int?=nil, appendAtEnd:Bool=false) {
        guard let parent=folders.first(where:{$0.children?.contains(where:{$0.id==t.id}) == true}), let (p,k)=locate(parent.id) else{return}
        var d=data; guard let item=take(t.id,from:&d) else{return}
        let index: Int
        if appendAtEnd {
            index = d.pages.enumerated().compactMap { entry in entry.element.keys.max().map { entry.offset*capacity+$0+1 } }.max() ?? 0
        } else {
            index = page.flatMap { pp in slot.map { pp*capacity+$0 } } ?? (p*capacity+k+1)
        }
        insertAt(item,page:index/capacity,slot:index%capacity,into:&d)
        rememberLayout(); pack(&d); withAnimation(.easeInOut(duration:0.28)){data=d}; cleanSelection()
    }
    func backup() { let p=NSSavePanel(); p.nameFieldStringValue="LaunchPack.json"; p.allowedContentTypes=[.json]; if p.runModal() == .OK, let u=p.url { do {try JSONEncoder().encode(data).write(to:u,options:.atomic); status=L("Копия сохранена")} catch {status=error.localizedDescription} } }
    func restore() { let p=NSOpenPanel(); p.allowedContentTypes=[.json]; if p.runModal() == .OK, let u=p.url { do {let d=try JSONDecoder().decode(DataFile.self,from:Data(contentsOf:u)); guard Self.valid(d) else {status=L("Некорректная сетка");return}; layoutUndo.removeAll(); data=d; scan(); refreshWindow(); status=L("Расстановка восстановлена")} catch {status=error.localizedDescription} } }
}

struct VisualBlur: NSViewRepresentable {
    func makeNSView(context:Context)->NSVisualEffectView { let v=NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active; return v }
    func updateNSView(_ v:NSVisualEffectView,context:Context) {}
}
struct TileView: View {
    @ObservedObject var m:Model; var tile:Tile; var size:CGFloat; var small = false; var nativeDrag = true
    var body: some View {
        VStack(spacing:5) {
            if let children=tile.children {
                ZStack(alignment:.topLeading) {
                    RoundedRectangle(cornerRadius:size*0.22).fill(Color.white.opacity(0.19))
                    let mini=(size*0.76-4)/3
                    VStack(alignment:.leading,spacing:2) {
                        ForEach(0..<3,id:\.self) { row in
                            HStack(spacing:2) {
                                ForEach(0..<3,id:\.self) { col in
                                    let i=row*3+col
                                    Group { if i<children.count { Image(nsImage:m.icon(children[i].path ?? "")).resizable().aspectRatio(contentMode:.fit) } else { Color.clear } }.frame(width:mini,height:mini)
                                }
                            }
                        }
                    }.padding(size*0.12)
                }.frame(width:size,height:size)
            }
            else { Image(nsImage:m.icon(tile.path ?? "")).resizable().aspectRatio(contentMode:.fit).frame(width:size,height:size) }
            if m.data.config.labels && !small { Text(tile.name).font(.system(size:12)).lineLimit(2).multilineTextAlignment(.center).foregroundStyle(m.data.config.full ? Color.white : Color.primary).shadow(radius:m.data.config.full ? 2:0).frame(height: m.data.config.full && !nativeDrag ? 30 : nil, alignment:.top) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity).contentShape(Rectangle())
        .onTapGesture { m.open(tile) }
        .modifier(OptionalNativeDrag(enabled:nativeDrag,id:tile.id))
        .contextMenu {
            if let p=tile.path { Button(m.data.favorites.contains(p) ? L("Убрать из избранного"):L("В избранное")) {m.favorite(p)}; Button(L("Показать в Finder")) {NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:p)])}; Button(L("Скрыть из LaunchPack")) {m.hide(tile)} }
            else { Button(L("Переименовать")) { let a=NSAlert(); a.messageText=L("Название папки"); let f=NSTextField(string:tile.name); f.frame=NSRect(x:0,y:0,width:240,height:24); a.accessoryView=f; a.addButton(withTitle:L("Сохранить")); a.addButton(withTitle:L("Отмена")); if a.runModal() == .alertFirstButtonReturn {m.rename(tile.id,f.stringValue)} }; Button(L("Расформировать папку")) {m.dissolve(tile)}; Button(L("Скрыть папку из LaunchPack")){m.hideFolder(tile)} }
            if !tile.isFolder {
                Menu(L("Переместить в папку")) { ForEach(m.folders){f in Button(f.name){m.putInFolder(tile.id,f.id)}} }
                if m.folders.contains(where:{$0.children?.contains(where:{$0.id==tile.id}) == true}) {Button(L("На главную")){m.removeFromFolder(tile)}}
            }
            if m.data.config.full && m.folder == nil { Button(L("На следующую страницу")) { if m.data.page==m.data.pages.count-1 {m.addPage()} else {m.turn(1)}; if let s=(0..<m.capacity).first(where:{m.data.pages[m.data.page][$0]==nil}) {m.move(tile.id,page:m.data.page,slot:s,group:false)} } }
        }
    }
}
struct OptionalNativeDrag: ViewModifier {
    let enabled: Bool; let id: UUID
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.onDrag { NSItemProvider(object:id.uuidString as NSString) } } else { content }
    }
}
struct GridDrag {
    var tile: Tile; var point: CGPoint; var size: CGFloat; var page: Int; var origin: Int; var settling = false; var scale: CGFloat = 1
    var hoverSlot: Int? = nil
    var hoverSince: Date = Date()
    var boundary: Int? = nil
}
struct Slot: View {
    @ObservedObject var m:Model; let page:Int; let index:Int; let size:CGFloat; let motion: Namespace.ID
    @State private var target=false
    var dragging: UUID? = nil
    var pulseSlot: Int? = nil
    var pulseScale: CGFloat = 1
    var dragChanged: (Tile,DragGesture.Value)->Void = {_,_ in}
    var dragEnded: (Tile,DragGesture.Value)->Void = {_,_ in}
    var pageDragChanged: (DragGesture.Value)->Void = {_ in}
    var pageDragEnded: (DragGesture.Value)->Void = {_ in}
    var body: some View {
        ZStack { RoundedRectangle(cornerRadius:12).fill(target ? Color.white.opacity(0.20):Color.clear)
            if let t=m.tileAt(page,index) {TileView(m:m,tile:t,size:size,nativeDrag:false).matchedGeometryEffect(id:t.id,in:motion).id(t.id).scaleEffect(pulseSlot == index ? pulseScale : 1).opacity(dragging == t.id ? 0 : 1).gesture(DragGesture(minimumDistance:7,coordinateSpace:.named("LPGrid")).onChanged{dragChanged(t,$0)}.onEnded{dragEnded(t,$0)})} else if m.editing {RoundedRectangle(cornerRadius:12).strokeBorder(Color.white.opacity(0.15),style:StrokeStyle(lineWidth:1,dash:[4]))} else {Color.clear.contentShape(Rectangle()).onTapGesture{if m.data.config.closeOnBackground {m.close()}}.gesture(DragGesture(minimumDistance:12,coordinateSpace:.named("LPGrid")).onChanged(pageDragChanged).onEnded(pageDragEnded))}
        }.onDrop(of:[UTType.text],isTargeted:$target) { providers in guard let provider=providers.first else{return false}; let group = !NSEvent.modifierFlags.contains(.option); _=provider.loadObject(ofClass:NSString.self) { value,_ in if let s=value as? String, let id=UUID(uuidString:s) {DispatchQueue.main.async{m.move(id,page:page,slot:index,group:group)}} };return true }
    }
}
struct DropTile: ViewModifier {
    var action: (UUID)->Void
    @State private var targeted=false
    func body(content:Content)->some View {content.background(targeted ? Color.primary.opacity(0.15):Color.clear,in:RoundedRectangle(cornerRadius:10)).contentShape(Rectangle()).onDrop(of:[UTType.text],isTargeted:$targeted){providers in
        guard let p=providers.first else{return false}; _=p.loadObject(ofClass:NSString.self){v,_ in if let str=v as? String,let id=UUID(uuidString:str){DispatchQueue.main.async{action(id)}}};return true
    }}
}
// Only this explicit handle moves the compact window; icons never do.
// Drop on either half of an item to insert before or after it.
struct CompactInsertionDrop: DropDelegate {
    let width: CGFloat
    @Binding var edge: Int?
    let action: (UUID,Bool)->Void
    func dropEntered(info:DropInfo) { update(info) }
    func dropUpdated(info:DropInfo)->DropProposal? { update(info); return DropProposal(operation:.move) }
    func dropExited(info:DropInfo) { edge=nil }
    private func update(_ info:DropInfo) { edge=info.location.x < width/2 ? 0:1 }
    func performDrop(info:DropInfo)->Bool {
        let after=info.location.x >= width/2
        edge=nil
        guard let provider=info.itemProviders(for:[UTType.text]).first else{return false}
        _=provider.loadObject(ofClass:NSString.self){value,_ in
            guard let str=value as? String,let id=UUID(uuidString:str) else{return}
            DispatchQueue.main.async {action(id,after)}
        }
        return true
    }
}
struct CompactInsertionTarget: ViewModifier {
    let action: (UUID,Bool)->Void
    @State private var edge:Int?=nil
    func body(content:Content)->some View {
        content.overlay {
            GeometryReader { g in
                Color.clear
                    .allowsHitTesting(false)
                    .overlay(alignment:edge == 1 ? .trailing:.leading) {
                        if edge != nil {Capsule().fill(Color.accentColor).frame(width:3).padding(.vertical,4).allowsHitTesting(false)}
                    }
            }.allowsHitTesting(false)
        }
        .background(GeometryReader { g in
            Color.clear.preference(key:CompactDropWidth.self,value:g.size.width)
        })
        .onPreferenceChange(CompactDropWidth.self){width=$0}
        .contentShape(Rectangle())
        .onDrop(of:[UTType.text],delegate:CompactInsertionDrop(width:width,edge:$edge,action:action))
    }
    @State private var width:CGFloat=1
}
struct CompactDropWidth:PreferenceKey {
    static var defaultValue:CGFloat=1
    static func reduce(value:inout CGFloat,nextValue:()->CGFloat){value=nextValue()}
}
struct WindowDragHandle: NSViewRepresentable {
    final class Handle: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with:event) }
        override func resetCursorRects() { addCursorRect(bounds,cursor:.openHand) }
    }
    func makeNSView(context:Context)->Handle { Handle() }
    func updateNSView(_ view:Handle,context:Context) {}
}
// One drop surface keeps hit testing continuous across icons and gaps.
struct PinnedDropDelegate: DropDelegate {
    let tiles: [Tile]
    @Binding var boundary: Int?
    let action: (UUID, String?) -> Void
    private func insertion(_ x: CGFloat) -> Int {
        // Each tile is 95 points wide with an 8-point inter-item gap.
        let index = Int(floor((max(0,x) + 55.5) / 103))
        return min(tiles.count, max(0,index))
    }
    func dropEntered(info: DropInfo) { update(info) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .move)
    }
    private func update(_ info: DropInfo) {
        let next = insertion(info.location.x)
        if boundary != next { withAnimation(.easeInOut(duration:0.18)) { boundary = next } }
    }
    func dropExited(info: DropInfo) { withAnimation(.easeInOut(duration:0.18)) { boundary = nil } }
    func performDrop(info: DropInfo) -> Bool {
        let index = insertion(info.location.x)
        let target = index < tiles.count ? tiles[index].path : nil
        withAnimation(.easeInOut(duration:0.28)) { boundary = nil }
        guard let provider = info.itemProviders(for:[UTType.text]).first else { return false }
        _ = provider.loadObject(ofClass:NSString.self) { value,_ in
            guard let str = value as? String, let id = UUID(uuidString:str) else { return }
            DispatchQueue.main.async { action(id,target) }
        }
        return true
    }
}
struct PinnedStrip: View {
    @ObservedObject var m: Model
    let tiles: [Tile]
    @State private var boundary: Int? = nil
    @State private var moving: Tile? = nil
    @State private var movingPoint: CGPoint = .zero
    @State private var destination: Int = 0
    @State private var settling = false
    private let stride: CGFloat = 103
    private let tileWidth: CGFloat = 95
    private let tileHeight: CGFloat = 83
    private var remaining: [Tile] { tiles.filter { $0.id != moving?.id } }
    private func insertion(_ x: CGFloat) -> Int {
        min(remaining.count,max(0,Int(((x-tileWidth/2)/stride).rounded())))
    }
    private func offset(_ index: Int, _ tile: Tile) -> CGFloat {
        if let moving = moving {
            guard tile.id != moving.id, let compact = remaining.firstIndex(where:{$0.id == tile.id}) else {return 0}
            let position = compact + (compact >= destination ? 1 : 0)
            return CGFloat(position-index)*stride
        }
        guard let b = boundary else { return 0 }
        if index == b { return 6 }
        if index == b-1 { return -6 }
        return 0
    }
    private func dragChanged(_ tile: Tile, _ value: DragGesture.Value) {
        guard !settling else {return}
        if moving == nil {
            moving = tile
            destination = tiles.firstIndex(where:{$0.id == tile.id}) ?? 0
            boundary = nil
        }
        guard moving?.id == tile.id else {return}
        movingPoint = value.location
        let next = insertion(value.location.x)
        if next != destination {withAnimation(.easeInOut(duration:0.18)){destination = next}}
    }
    private func dragEnded(_ tile: Tile, _ value: DragGesture.Value) {
        guard moving?.id == tile.id, !settling else {return}
        settling = true
        let next = insertion(value.location.x)
        let others = remaining
        let target = next < others.count ? others[next].path : nil
        withAnimation(.easeInOut(duration:0.24)) {
            destination = next
            movingPoint = CGPoint(x:CGFloat(next)*stride+tileWidth/2,y:tileHeight/2)
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.25) {
            var transaction = Transaction(animation:nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                m.reorderFavorite(tile.id,before:target,animated:false)
                moving = nil
                settling = false
                boundary = nil
            }
        }
    }
    var body: some View {
        GeometryReader { g in
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:8) {
                    ForEach(Array(tiles.enumerated()),id: \.element.id) { index,t in
                        TileView(m:m,tile:t,size:56,nativeDrag:false).frame(width:tileWidth,height:tileHeight)
                            .modifier(CompactMeasure(key:"pin-"+t.id.uuidString))
                            .opacity(moving?.id == t.id ? 0 : 1)
                            .offset(x:offset(index,t))
                            .gesture(DragGesture(minimumDistance:6,coordinateSpace:.named("LPPinnedStrip"))
                                .onChanged{dragChanged(t,$0)}.onEnded{dragEnded(t,$0)})
                    }
                    HStack(spacing:10) {
                        Image(systemName:"plus.circle").foregroundStyle(.secondary)
                        if tiles.isEmpty { Text(L("Перетащите сюда приложения")).font(.caption).foregroundStyle(.secondary) }
                        Spacer(minLength:0)
                    }.padding(.horizontal,12)
                        .frame(minWidth:max(48,g.size.width-CGFloat(tiles.count)*stride),maxHeight:.infinity,alignment:.leading)
                }.frame(minWidth:g.size.width,minHeight:tileHeight)
                    .contentShape(Rectangle())
                    .overlay(alignment:.leading) {
                        if moving != nil && !settling {
                            Capsule().fill(Color.primary.opacity(0.9)).frame(width:3,height:60)
                                .offset(x:max(0,CGFloat(destination)*stride-5.5))
                                .allowsHitTesting(false)
                        } else if let b = boundary, moving == nil {
                            Capsule().fill(Color.primary.opacity(0.9)).frame(width:3,height:60)
                                .offset(x:max(0,CGFloat(b)*stride-5.5))
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment:.topLeading) {
                        if let tile = moving {
                            TileView(m:m,tile:tile,size:56,nativeDrag:false)
                                .frame(width:tileWidth,height:tileHeight)
                                .position(movingPoint)
                                .allowsHitTesting(false)
                        }
                    }
                    .coordinateSpace(name:"LPPinnedStrip")
                    .onDrop(of:[UTType.text],delegate:PinnedDropDelegate(tiles:tiles,boundary:$boundary,action:{id,target in m.reorderFavorite(id,before:target)}))
            }
        }.frame(height:tileHeight)
    }
}
private enum CompactMoveKind {case tab,app}
private struct CompactMoving {
    let tile:Tile
    let kind:CompactMoveKind
    let items:[Tile]
    let origin:Int
    let size:CGSize
}
private struct CompactFrames:PreferenceKey {
    static var defaultValue:[String:CGRect]=[:]
    static func reduce(value:inout [String:CGRect],nextValue:()->[String:CGRect]){value.merge(nextValue(),uniquingKeysWith:{_,new in new})}
}
private struct CompactMeasure:ViewModifier {
    let key:String
    func body(content:Content)->some View {
        content.background(GeometryReader { g in Color.clear.preference(key:CompactFrames.self,value:[key:g.frame(in:.named("LPCompactDrag"))]) })
    }
}
// Keep a mouse sequence alive at the scroll viewport level. A lazy grid can
// discard the original tile as soon as it scrolls offscreen.
private struct CompactMouseTracker: NSViewRepresentable {
    var hit: (CGPoint) -> UUID?
    var changed: (UUID,CGPoint) -> Void
    var ended: (UUID,CGPoint) -> Void
    var clicked: (UUID) -> Void
    var tick: (() -> Void)? = nil
    var cancelled: () -> Void = {}

    final class Tracker: NSView {
        var hit: (CGPoint) -> UUID? = {_ in nil}
        var changed: (UUID,CGPoint) -> Void = {_,_ in}
        var ended: (UUID,CGPoint) -> Void = {_,_ in}
        var clicked: (UUID) -> Void = {_ in}
        var tick: (() -> Void)?
        var cancelled: () -> Void = {}
        private var timer: Timer?
        private var releasedAt: Date?
        private var monitor: Any?
        private var activeID: UUID?
        private var start: CGPoint = .zero
        private var dragging = false

        override func hitTest(_ point: NSPoint) -> NSView? {nil}
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else{return}
            monitor=NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.leftMouseDragged,.leftMouseUp]) { [weak self] event in
                guard let self=self else{return event}
                return self.handle(event)
            }
        }
        private func endTicks() {
            timer?.invalidate();timer=nil;releasedAt=nil
        }
        private func startTicks() {
            guard tick != nil,timer == nil else{return}
            let timer=Timer(timeInterval:1.0/60.0,repeats:true) { [weak self] _ in
                guard let self=self else{return}
                guard self.window?.isVisible == true else {
                    self.abort();return
                }
                // Allow a pending mouse-up event to arrive before treating a
                // release outside the application as a cancelled drag.
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    if let released=self.releasedAt,Date().timeIntervalSince(released)>0.15 {self.abort()}
                    else if self.releasedAt == nil {self.releasedAt=Date()}
                    return
                }
                self.releasedAt=nil
                self.tick?()
            }
            self.timer=timer
            RunLoop.main.add(timer,forMode:.common)
        }
        private func abort() {
            let wasDragging=dragging
            endTicks();activeID=nil;dragging=false
            if wasDragging {cancelled()}
        }
        func stop() {
            if let monitor=monitor {NSEvent.removeMonitor(monitor)}
            monitor=nil;endTicks();activeID=nil;dragging=false
        }
        deinit {timer?.invalidate();if let monitor=monitor {NSEvent.removeMonitor(monitor)}}
        private func handle(_ event:NSEvent)->NSEvent? {
            guard let w=window,w.isVisible,event.window === w,let root=w.contentView else{return event}
            let p=root.convert(event.locationInWindow,from:nil)
            let point=CGPoint(x:p.x-root.bounds.minX,y:root.isFlipped ? p.y-root.bounds.minY:root.bounds.maxY-p.y)
            switch event.type {
            case .leftMouseDown:
                if activeID != nil {abort()}
                guard !isHiddenOrHasHiddenAncestor,
                      !event.modifierFlags.contains(.control),
                      visibleRect.contains(convert(event.locationInWindow,from:nil)),
                      let id=hit(point) else{return event}
                activeID=id;start=point
                return nil
            case .leftMouseDragged:
                guard let id=activeID else{return event}
                if !dragging && hypot(point.x-start.x,point.y-start.y)>=7 {dragging=true;startTicks()}
                if dragging {changed(id,point)}
                return nil
            case .leftMouseUp:
                guard let id=activeID else{return event}
                let wasDragging=dragging
                endTicks();activeID=nil;dragging=false
                if wasDragging {ended(id,point)}
                else if hit(point)==id {
                    let action=clicked
                    DispatchQueue.main.async {action(id)}
                }
                return nil
            default:return event
            }
        }
    }
    func makeNSView(context:Context)->Tracker {Tracker()}
    func updateNSView(_ view:Tracker,context:Context) {
        view.hit=hit;view.changed=changed;view.ended=ended;view.clicked=clicked
        view.tick=tick;view.cancelled=cancelled
    }
    static func dismantleNSView(_ view:Tracker,coordinator:()) {view.stop()}
}

// Access the native clip view without replacing SwiftUI's grid or scroller.
// The probe lives in the scroll content, so it finds only the app grid's scroll view.
private final class CompactScrollHandle:ObservableObject {
    weak var scrollView:NSScrollView?
    func scrollVertically(_ delta:CGFloat) {
        guard let scroll=scrollView,scroll.documentView != nil else{return}
        let clip=scroll.contentView
        let current=clip.bounds
        var proposed=current
        proposed.origin.y += clip.isFlipped ? delta : -delta
        let next=clip.constrainBoundsRect(proposed).origin
        guard abs(next.y-current.origin.y)>0.01 else{return}
        clip.scroll(to:NSPoint(x:current.origin.x,y:next.y))
        scroll.reflectScrolledClipView(clip)
    }
}
private struct CompactScrollProbe:NSViewRepresentable {
    let handle:CompactScrollHandle
    final class Probe:NSView {
        weak var handle:CompactScrollHandle?
        override func hitTest(_ point:NSPoint)->NSView? {nil}
        override func viewDidMoveToSuperview(){super.viewDidMoveToSuperview();resolve()}
        override func viewDidMoveToWindow(){super.viewDidMoveToWindow();resolve()}
        func resolve() {
            if let scroll=enclosingScrollView {handle?.scrollView=scroll}
        }
    }
    func makeNSView(context:Context)->Probe {let view=Probe();view.handle=handle;return view}
    func updateNSView(_ view:Probe,context:Context) {
        view.handle=handle
        view.resolve()
        DispatchQueue.main.async { [weak view] in view?.resolve() }
    }
}
struct CompactLauncher: View {
    @ObservedObject var m:Model
    @State private var frames:[String:CGRect]=[:]
    @State private var tabDragFrames:[String:CGRect]=[:]
    @State private var drag:CompactMoving?=nil
    @State private var destination:Int=0
    @State private var point:CGPoint = .zero
    @State private var settling=false
    @State private var external:String?=nil
    @StateObject private var appScroll=CompactScrollHandle()
    private func key(_ tile:Tile,_ kind:CompactMoveKind)->String { (kind == .tab ? "tab-":"app-")+tile.id.uuidString }
    private func slotFrame(_ tile:Tile,_ kind:CompactMoveKind)->CGRect? {
        let k=key(tile,kind)
        if kind == .tab, let f=tabDragFrames[k] {return f}
        return frames[k]
    }
    private func items(_ kind:CompactMoveKind)->[Tile] {kind == .tab ? m.folders:visible}
    private func region(_ kind:CompactMoveKind)->CGRect {frames[kind == .tab ? "tabs":"grid"] ?? .zero}
    private func planned(_ d:CompactMoving)->[Tile] {
        var list=d.items.filter{$0.id != d.tile.id}
        list.insert(d.tile,at:min(destination,list.count))
        return list
    }
    private func position(_ tile:Tile,_ d:CompactMoving)->CGRect? {
        guard let i=planned(d).firstIndex(where:{$0.id==tile.id}) else{return nil}
        if d.kind == .app {return frames[key(d.items[i],.app)]}
        guard let first=d.items.first, let origin=slotFrame(first,.tab) else{return nil}
        var x=origin.minX
        for t in planned(d).prefix(i) {x += (slotFrame(t,.tab)?.width ?? 0)+7}
        guard let f=slotFrame(tile,.tab) else{return nil}
        return CGRect(x:x,y:f.minY,width:f.width,height:f.height)
    }
    private func displacement(_ tile:Tile,kind:CompactMoveKind)->CGSize {
        guard let d=drag,d.kind==kind,d.tile.id != tile.id,
              let original=slotFrame(tile,kind),let next=position(tile,d) else{return .zero}
        return CGSize(width:next.midX-original.midX,height:next.midY-original.midY)
    }
    // Tabs stay on their horizontal rail. Only cross a neighbour once the
    // cursor reaches its midpoint; nearest-centre selection opens gaps too soon.
    private func tabDestination(_ x:CGFloat,_ d:CompactMoving)->Int {
        guard let origin=slotFrame(d.tile,.tab) else{return d.origin}
        var next=d.origin
        let margin:CGFloat=3
        if x >= origin.midX {
            for i in (d.origin+1)..<d.items.count {
                guard let f=slotFrame(d.items[i],.tab), f.intersects(region(.tab)) else{break}
                let threshold=f.midX+(destination >= i ? -margin:margin)
                guard x >= threshold else{break}
                next=i
            }
        } else if d.origin>0 {
            for i in stride(from:d.origin-1,through:0,by:-1) {
                guard let f=slotFrame(d.items[i],.tab), f.intersects(region(.tab)) else{break}
                let threshold=f.midX+(destination <= i ? margin:-margin)
                guard x <= threshold else{break}
                next=i
            }
        }
        return next
    }
    private func targetIndex(_ p:CGPoint,_ d:CompactMoving)->Int {
        if d.kind == .tab {return tabDestination(p.x,d)}
        let candidates=d.items.enumerated().compactMap { i,t -> (Int,CGRect)? in
            guard let f=slotFrame(t,d.kind),f.intersects(region(d.kind)) else{return nil};return (i,f)
        }
        return candidates.min{hypot($0.1.midX-p.x,$0.1.midY-p.y)<hypot($1.1.midX-p.x,$1.1.midY-p.y)}?.0 ?? destination
    }
    private func externalTarget(_ p:CGPoint,_ d:CompactMoving)->String? {
        guard d.kind == .app else{return nil}
        if let tab=m.folders.first(where:{frames[key($0,.tab)]?.contains(p)==true && region(.tab).contains(p)}) {return key(tab,.tab)}
        if frames["pinned"]?.contains(p)==true {return "pinned"}
        return nil
    }
    // A small vertical tolerance lets the cursor reach the viewport edge
    // without snapping back to the original position in the adjacent divider.
    private var appDropRegion:CGRect {region(.app).insetBy(dx:0,dy:-18)}
    private func refreshAppTarget() {
        guard let d=drag,d.kind == .app,!settling else{return}
        let cross=externalTarget(point,d)
        let next=cross == nil && appDropRegion.contains(point) ? targetIndex(point,d):d.origin
        if next != destination || cross != external {withAnimation(.easeInOut(duration:0.18)){destination=next;external=cross}}
    }
    private func autoScrollApps() {
        guard let d=drag,d.kind == .app,!settling,external==nil,
              appDropRegion.contains(point) else{return}
        let viewport=region(.app)
        guard viewport.height>0,viewport.width>0 else{return}
        let edge=min(52,viewport.height/3)
        guard edge>0 else{return}
        let up=max(0,min(1,(viewport.minY+edge-point.y)/edge))
        let down=max(0,min(1,(point.y-viewport.maxY+edge)/edge))
        let strength=down-up
        guard strength != 0 else{return}
        // 60 Hz; gentle near the activation line, faster near the edge.
        appScroll.scrollVertically(strength*(1+13*abs(strength)))
    }
    private func changed(_ tile:Tile,kind:CompactMoveKind,location:CGPoint) {
        guard !settling else{return}
        if drag == nil {
            let list=items(kind)
            guard let i=list.firstIndex(where:{$0.id==tile.id}),let f=frames[key(tile,kind)] else{return}
            if kind == .tab {tabDragFrames=frames; NSLog("LaunchPack compact tab drag: began")}
            drag=CompactMoving(tile:tile,kind:kind,items:list,origin:i,size:f.size)
            destination=i
        }
        guard let d=drag,d.tile.id==tile.id,d.kind==kind else{return}
        if kind == .tab {
            // Use the same centre for the floating chip and for insertion.
            // Moving slightly above or below the row must not reset to the old gap.
            let rail=region(.tab)
            point=CGPoint(x:location.x,y:slotFrame(tile,.tab)?.midY ?? rail.midY)
            let next=rail.insetBy(dx:-8,dy:-36).contains(location) ? targetIndex(point,d):destination
            if next != destination {withAnimation(.easeInOut(duration:0.18)){destination=next}}
            return
        }
        point=location
        refreshAppTarget()
    }
    private func ended(_ tile:Tile,kind:CompactMoveKind,location:CGPoint) {
        guard let d=drag,d.tile.id==tile.id,d.kind==kind,!settling else{return}
        let cross=externalTarget(location,d)
        if let cross=cross {
            var transaction=Transaction(animation:nil);transaction.disablesAnimations=true
            withTransaction(transaction){drag=nil;external=nil}
            if cross == "pinned" {
                let target=favorites.first(where:{f in frames["pin-"+f.id.uuidString].map{location.x < $0.midX} ?? false})
                m.reorderFavorite(tile.id,before:target?.path)
            } else if let folder=m.folders.first(where:{key($0,.tab)==cross}) {m.putInFolder(tile.id,folder.id)}
            return
        }
        let dropRegion=kind == .tab ? region(kind).insetBy(dx:-8,dy:-36):appDropRegion
        let next=dropRegion.contains(location) ? targetIndex(location,d):d.origin
        if kind == .tab {NSLog("LaunchPack compact tab drag: %d -> %d",d.origin,next)}
        settling=true
        withAnimation(.easeInOut(duration:0.24)){destination=next;external=nil
            if let f=position(tile,d){point=CGPoint(x:f.midX,y:f.midY)}
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.25) {
            guard drag?.tile.id==tile.id,settling else{return}
            var transaction=Transaction(animation:nil);transaction.disablesAnimations=true
            withTransaction(transaction){
                if next != d.origin {
                    let target=d.items[next]
                    if kind == .tab {m.dropOnCategory(tile.id,target.id,after:next>d.origin,animated:false)}
                    else {m.reorderWindow(tile.id,before:target,after:next>d.origin,animated:false)}
                }
                drag=nil;settling=false;external=nil;tabDragFrames=[:]
            }
        }
    }
    private func cancelDrag(){drag=nil;settling=false;external=nil;tabDragFrames=[:]}
    var visible:[Tile] {
        if !m.query.isEmpty {return m.orderedApps.filter{$0.name.localizedCaseInsensitiveContains(m.query)}}
        if let id=m.category,let f=m.folders.first(where:{$0.id==id}) {let ids=Set((f.children ?? []).map(\.id));return m.orderedApps.filter{ids.contains($0.id)}}
        return m.orderedApps
    }
    var favorites:[Tile] {m.data.favorites.filter{!m.hiddenPaths.contains($0)}.compactMap{m.apps[$0]}}
    var recents:[Tile] {Array(m.data.recents.filter{!m.hiddenPaths.contains($0) && !m.data.favorites.contains($0)}.compactMap{m.apps[$0]}.prefix(7))}
    var body:some View {
        VStack(spacing:10) {
            Capsule().fill(Color.secondary.opacity(0.45)).frame(width:44,height:4).frame(maxWidth:.infinity).frame(height:14).overlay(WindowDragHandle()).help(L("Переместить окно"))
            HStack(spacing:12){Image(systemName:"magnifyingglass").foregroundStyle(.secondary);TextField(L("Поиск приложений"),text:$m.query).textFieldStyle(.plain).font(.title2); Button{m.settings=true}label:{Image(systemName:"gearshape").font(.system(size:17)).padding(4)}.buttonStyle(.plain).focusable(false).help(L("Настройки")).contextMenu{Menu(L("Вернуть скрытое")){ForEach(m.hiddenFolders){f in Button(f.name){m.unhideFolder(f.id)}};ForEach(m.data.hidden,id:\.self){p in Button(m.apps[p]?.name ?? URL(fileURLWithPath:p).lastPathComponent){m.unhide(p)}};if m.hiddenFolders.isEmpty && m.data.hidden.isEmpty {Text(L("Нет скрытых элементов"))}}};Button{m.data.config.full=true;m.refreshWindow()}label:{Image(systemName:"arrow.up.left.and.arrow.down.right")}.help(L("На весь экран"));Button{m.close()}label:{Image(systemName:"xmark.circle")}.help(L("Закрыть"))}.buttonStyle(.borderless).padding(8)
            Divider()
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:7) {
                    chip(L("Все"),nil)
                    ForEach(m.folders){f in
                        chip(f.name,f.id)
                            .opacity(drag?.tile.id == f.id ? 0:1)
                            .offset(displacement(f,kind:.tab))
                            .modifier(CompactMeasure(key:"tab-"+f.id.uuidString))
                            .modifier(CompactInsertionTarget(action:{id,after in m.dropOnCategory(id,f.id,after:after)}))
                            .contextMenu{Button(L("Переименовать")){let a=NSAlert();a.messageText=L("Название папки");let t=NSTextField(string:f.name);t.frame=NSRect(x:0,y:0,width:240,height:24);a.accessoryView=t;a.addButton(withTitle:L("Сохранить"));a.addButton(withTitle:L("Отмена"));if a.runModal() == .alertFirstButtonReturn{m.rename(f.id,t.stringValue)}};Button(L("Расформировать папку")){m.dissolve(f);m.category=nil};Button(L("Скрыть папку из LaunchPack")){m.hideFolder(f)}}
                    }
                    Button{m.makeFolder()}label:{Image(systemName:"plus")}.buttonStyle(.borderless)
                }
            }.modifier(CompactMeasure(key:"tabs"))
            .background(CompactMouseTracker(
                hit:{p in
                    guard !settling,drag==nil,!m.settings,region(.tab).contains(p) else{return nil}
                    return m.folders.first(where:{frames[key($0,.tab)]?.contains(p)==true})?.id
                },
                changed:{id,p in if let f=m.folders.first(where:{$0.id==id}){changed(f,kind:.tab,location:p)}},
                ended:{id,p in if let f=m.folders.first(where:{$0.id==id}){ended(f,kind:.tab,location:p)}},
                clicked:{id in
                    guard m.folders.contains(where:{$0.id==id}) else{return}
                    m.query="";m.category=id
                    NSLog("LaunchPack compact tab click: %@",id.uuidString)
                }
            ))
            Divider()
            if m.query.isEmpty && m.data.config.panel.contains("Избранные") { strip(L("Закреплённые"),favorites,pinned:true) }
            if m.query.isEmpty && m.data.config.panel.lowercased().contains("недавние") && !recents.isEmpty {strip(L("Недавние"),recents,pinned:false)}
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:105,maximum:150),spacing:10)],spacing:10) {
                    ForEach(visible){t in
                        TileView(m:m,tile:t,size:78,nativeDrag:!m.query.isEmpty).frame(height:110)
                            .opacity(drag?.tile.id == t.id ? 0:1)
                            .offset(displacement(t,kind:.app))
                            .modifier(CompactMeasure(key:"app-"+t.id.uuidString))
                            .modifier(CompactInsertionTarget(action:{id,after in if m.query.isEmpty {m.reorderWindow(id,before:t,after:after)}}))
                    }
                }.padding(.vertical,8)
                    .background(CompactScrollProbe(handle:appScroll))
            }.modifier(CompactMeasure(key:"grid"))
            .background(CompactMouseTracker(
                hit:{p in
                    guard m.query.isEmpty,!settling,drag==nil,!m.settings,region(.app).contains(p) else{return nil}
                    return visible.first(where:{frames[key($0,.app)]?.contains(p)==true})?.id
                },
                changed:{id,p in
                    guard m.query.isEmpty,!m.settings else{return}
                    if let t=drag?.tile ?? visible.first(where:{$0.id==id}),t.id==id {changed(t,kind:.app,location:p)}
                },
                ended:{id,p in
                    if let t=drag?.tile,t.id==id {ended(t,kind:.app,location:p)}
                },
                clicked:{id in
                    guard m.query.isEmpty,!m.settings,let t=visible.first(where:{$0.id==id}) else{return}
                    m.open(t)
                },
                tick:{autoScrollApps()},
                cancelled:{if drag?.kind == .app {cancelDrag()}}
            ))
        }.padding(18).frame(maxWidth:.infinity,maxHeight:.infinity).background(VisualBlur())
        .overlay(alignment:.topLeading) {
            if let d=drag {
                if !settling,external==nil,let f=position(d.tile,d) {
                    if d.kind == .tab {
                        Capsule().fill(Color.accentColor).frame(width:3,height:f.height).position(x:f.minX-3,y:f.midY).allowsHitTesting(false)
                    } else {
                        let marker=CGRect(x:f.minX-4.5,y:f.midY-32.5,width:3,height:65).intersection(region(.app).insetBy(dx:-6,dy:0))
                        if !marker.isNull,marker.height>0,marker.width>0 {
                            Capsule().fill(Color.accentColor).frame(width:marker.width,height:marker.height).position(x:marker.midX,y:marker.midY).allowsHitTesting(false)
                        }
                    }
                }
                if let cross=external,let f=frames[cross] {
                    RoundedRectangle(cornerRadius:8).strokeBorder(Color.accentColor,lineWidth:2).frame(width:f.width,height:f.height).position(x:f.midX,y:f.midY).allowsHitTesting(false)
                }
                Group {
                    if d.kind == .tab {chip(d.tile.name,d.tile.id)}
                    else {TileView(m:m,tile:d.tile,size:78,nativeDrag:false)}
                }.frame(width:d.size.width,height:d.size.height).position(point).allowsHitTesting(false)
            }
        }
        .coordinateSpace(name:"LPCompactDrag")
        .onPreferenceChange(CompactFrames.self){newFrames in
            frames=newFrames
            // Scrolling moves cells even when the cursor is completely still.
            refreshAppTarget()
        }
        .onChange(of:m.category){_ in cancelDrag()}
        .onChange(of:m.query){_ in cancelDrag()}
        .onChange(of:m.settings){if $0 {cancelDrag()}}
        .onDisappear{cancelDrag()}
        .clipShape(RoundedRectangle(cornerRadius:20))
    }
    func chip(_ name:String,_ id:UUID?)->some View {Button{m.category=id;m.query=""}label:{Text(name).padding(.horizontal,12).padding(.vertical,7).background(Color.primary.opacity(m.category==id ? 0.22:0.08),in:RoundedRectangle(cornerRadius:8))}.buttonStyle(.plain)}
    func strip(_ title:String,_ tiles:[Tile],pinned:Bool)->some View {
        VStack(alignment:.leading,spacing:5) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).modifier(DropTile{if pinned{m.reorderFavorite($0,before:nil)}})
            if pinned {
                PinnedStrip(m:m,tiles:tiles).modifier(CompactMeasure(key:"pinned"))
            } else {
                ScrollView(.horizontal,showsIndicators:false) { HStack(spacing:8) { ForEach(tiles) { t in TileView(m:m,tile:t,size:56).frame(width:95,height:83) } } }
            }
            Divider()
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
struct LPBackdrop: View {
    @ObservedObject var m: Model
    var cropped = false
    var explicitOffset: CGPoint? = nil
    var body: some View {
        GeometryReader { g in
            let w = m.backdropSize.width > 0 ? m.backdropSize.width : g.size.width
            let h = m.backdropSize.height > 0 ? m.backdropSize.height : g.size.height
            ZStack {
                Color(red:0.16,green:0.18,blue:0.22)
                if m.data.config.background != "Однотонный" {
                    if let image = m.wallpaper {
                        Image(nsImage:image).resizable().scaledToFill().frame(width:w+80,height:h+80).blur(radius:24).frame(width:w,height:h).clipped()
                    } else { VisualBlur() }
                    Color.black.opacity(Double(m.data.config.blur)/100)
                }
            }.frame(width:w,height:h).clipped()
                .offset(x:explicitOffset?.x ?? (cropped ? m.backdropOffset.x : 0),y:explicitOffset?.y ?? (cropped ? m.backdropOffset.y : 0))
                .frame(width:g.size.width,height:g.size.height,alignment:.topLeading).clipped()
        }
    }
}
// Observe the complete mouse sequence in AppKit, independently of ScrollView gestures.
struct FolderMouseTracker: NSViewRepresentable {
    var changed: (CGPoint) -> Void
    var ended: (CGPoint) -> Void
    var clicked: () -> Void
    final class Tracker: NSView {
        var changed: (CGPoint) -> Void = {_ in}
        var ended: (CGPoint) -> Void = {_ in}
        var clicked: () -> Void = {}
        private var monitor: Any?
        private var start: CGPoint?
        private var dragging = false
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown,.leftMouseDragged,.leftMouseUp]) { [weak self] event in
                guard let self = self else { return event }
                return self.handle(event)
            }
        }
        func stop() {
            if let monitor = monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil; start = nil; dragging = false
        }
        deinit { if let monitor = monitor { NSEvent.removeMonitor(monitor) } }
        private func rootPoint(_ event: NSEvent, _ w: NSWindow) -> CGPoint {
            guard let root = w.contentView else { return .zero }
            let p = root.convert(event.locationInWindow, from:nil)
            return CGPoint(x:p.x-root.bounds.minX, y:root.isFlipped ? p.y-root.bounds.minY : root.bounds.maxY-p.y)
        }
        private func handle(_ event: NSEvent) -> NSEvent? {
            guard let w=window, event.window === w else { return event }
            let point=rootPoint(event,w)
            switch event.type {
            case .leftMouseDown:
                let local=convert(event.locationInWindow,from:nil)
                guard visibleRect.contains(local), !isHiddenOrHasHiddenAncestor else { return event }
                start=point; dragging=false
                return nil
            case .leftMouseDragged:
                guard let origin=start else { return event }
                if !dragging && hypot(point.x-origin.x,point.y-origin.y)>=7 {
                    dragging=true; NSLog("LaunchPack folder drag: began")
                }
                if dragging { changed(point) }
                return nil
            case .leftMouseUp:
                guard start != nil else { return event }
                let wasDragging=dragging
                start=nil; dragging=false
                if wasDragging {
                    NSLog("LaunchPack folder drag: mouseUp %@",NSStringFromPoint(point))
                    ended(point)
                } else { clicked() }
                return nil
            default: return event
            }
        }
    }
    func makeNSView(context:Context) -> Tracker { Tracker() }
    func updateNSView(_ view:Tracker,context:Context) {
        view.changed=changed; view.ended=ended; view.clicked=clicked
    }
    static func dismantleNSView(_ view:Tracker, coordinator:()) { view.stop() }
}
struct FolderPanel: View {
    @ObservedObject var m: Model
    var folder: Tile
    var draggedID: UUID? = nil
    var dragChanged: (Tile, CGPoint) -> Void = {_,_ in}
    var dragEnded: (Tile, CGPoint) -> Void = {_,_ in}
    @State private var name: String = ""
    @FocusState private var editingName: Bool
    private let columns = Array(repeating: GridItem(.flexible(), spacing:12), count:5)
    var body: some View {
        VStack(spacing:18) {
            TextField(L("Название папки"), text:$name)
                .textFieldStyle(.plain).font(.system(size:23,weight:.medium))
                .multilineTextAlignment(.center).focused($editingName)
                .frame(maxWidth:400).onSubmit { saveName(); editingName=false }
                .onChange(of:editingName) { focused in if !focused {saveName()} }
            ScrollView {
                LazyVGrid(columns:columns,spacing:14) {
                    ForEach(folder.children ?? []) { t in
                        TileView(m:m,tile:t,size:72,nativeDrag:false).frame(height:112)
                            .opacity(draggedID == t.id ? 0.01 : 1)
                            .background(FolderMouseTracker(changed:{dragChanged(t,$0)},ended:{dragEnded(t,$0)},clicked:{m.open(t)}))
                    }
                }.padding(.vertical,4)
            }.frame(height: min(360,CGFloat(max(1, min(3, ((folder.children ?? []).count+4)/5)))*126+8))
        }.padding(24).frame(width:660)
            .foregroundStyle(.white)
            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:28))
            .overlay(RoundedRectangle(cornerRadius:28).strokeBorder(Color.white.opacity(0.13),lineWidth:1))
            .shadow(color:.black.opacity(0.22),radius:24,y:8)
            .onAppear {name=folder.name}
            .onDisappear {saveName()}
    }
    private func saveName() {
        let trimmed=name.trimmingCharacters(in:.whitespacesAndNewlines)
        if !trimmed.isEmpty && trimmed != folder.name {m.rename(folder.id,trimmed)}
    }
}
struct LPGridFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let next=nextValue(); if !next.isEmpty { value=next } }
}
struct LPFolderFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { let next=nextValue(); if !next.isEmpty { value=next } }
}
struct Launcher: View {
    @ObservedObject var m:Model
    var panelOn:Bool {m.data.config.panel != "Выключена"}
    var vertical:Bool {["Слева","Справа"].contains(m.data.config.side)}
    var panelApps:[Tile] {let c=m.data.config; let f=c.panel.contains("Избранные") ? m.data.favorites:[]; let r=c.panel.lowercased().contains("недавние") ? m.data.recents:[]; var seen=Set<String>(); return (f+r).filter{seen.insert($0).inserted && !m.hiddenPaths.contains($0)}.compactMap{m.apps[$0]}.prefix(vertical ? 5:9).map{$0} }
    @Namespace private var tileMotion
    @State private var gridDrag: GridDrag?
    @State private var gridFrame: CGRect = .zero
    @State private var folderFrame: CGRect = .zero
    @State private var folderDragTile: Tile?
    @State private var folderDragPoint: CGPoint = .zero
    var folderDragOutside: Bool { folderDragTile != nil && !folderFrame.contains(folderDragPoint) }
    func finishFolderDrag(_ tile:Tile,_ point:CGPoint) {
        defer {folderDragTile=nil}
        NSLog("LaunchPack folder drop: point %@ folder %@ grid %@",NSStringFromPoint(point),NSStringFromRect(folderFrame),NSStringFromRect(gridFrame))
        guard !folderFrame.contains(point), point.x.isFinite, point.y.isFinite else { NSLog("LaunchPack folder drop: cancelled inside folder"); return }
        guard gridFrame.width>0, gridFrame.height>0 else {
            NSLog("LaunchPack folder drop: missing grid frame; fallback")
            m.removeFromFolder(tile,page:m.data.page,slot:0,appendAtEnd:!m.gapsAllowed)
            m.folder=nil; return
        }
        let columns=m.data.config.columns, rows=m.data.config.rows
        let page=m.data.page
        guard m.data.pages.indices.contains(page) else{return}
        let cellWidth=gridFrame.width/CGFloat(columns), cellHeight=gridFrame.height/CGFloat(rows)
        let x=max(0,min(CGFloat(columns-1),floor((point.x-gridFrame.minX)/cellWidth)))
        let y=max(0,min(CGFloat(rows-1),floor((point.y-gridFrame.minY)/cellHeight)))
        var slot=Int(y)*columns+Int(x)
        let outside = !gridFrame.contains(point)
        let appendAtEnd = !m.gapsAllowed && (outside || m.tileAt(page,slot)==nil)
        if m.gapsAllowed && outside && m.tileAt(page,slot) != nil {
            let empty=(0..<(columns*rows)).filter { m.tileAt(page,$0)==nil }
            func distance(_ index:Int)->CGFloat {
                let cx=gridFrame.minX+(CGFloat(index%columns)+0.5)*cellWidth
                let cy=gridFrame.minY+(CGFloat(index/columns)+0.5)*cellHeight
                let dx=point.x-cx, dy=point.y-cy
                return dx*dx+dy*dy
            }
            if let nearest=empty.min(by:{ a,b in
                let da=distance(a), db=distance(b)
                return da==db ? a<b : da<db
            }) {slot=nearest}
        }
        withAnimation(.easeInOut(duration:0.28)) {
            m.removeFromFolder(tile,page:page,slot:slot,appendAtEnd:appendAtEnd)
            NSLog("LaunchPack folder drop: destination page %d slot %d append %d",page,slot,appendAtEnd ? 1:0)
            m.folder=nil
        }
    }
    @State private var pulsePage: Int?
    @State private var pulseSlot: Int?
    @State private var pulseScale: CGFloat = 1
    func dropIntent(_ p:CGPoint,_ drag:GridDrag,_ w:CGFloat,_ h:CGFloat,_ c:Int,_ r:Int) -> (slot:Int, center:Bool, boundary:Int)? {
        guard p.x>=0,p.y>=0,p.x<w*CGFloat(c),p.y<h*CGFloat(r),m.data.pages.indices.contains(drag.page) else{return nil}
        let x=Int(p.x/w), y=Int(p.y/h), slot=y*c+x
        let dx=p.x-(CGFloat(x)+0.5)*w, dy=p.y-((CGFloat(y)+0.5)*h-(m.data.config.labels ? 17.5:0))
        let occupied=m.tileAt(drag.page,slot) != nil && slot != drag.origin
        let center=occupied && !drag.tile.isFolder && abs(dx)<drag.size*0.31 && abs(dy)<drag.size*0.34 && !NSEvent.modifierFlags.contains(.option)
        return (slot,center,slot+(dx>0 ? 1:0))
    }
    func updateDrag(_ tile:Tile,_ value:DragGesture.Value,_ page:Int,_ slot:Int,_ size:CGFloat,_ w:CGFloat,_ h:CGFloat,_ c:Int,_ r:Int) {
        if gridDrag == nil {gridDrag=GridDrag(tile:tile,point:value.location,size:size,page:page,origin:slot)}
        guard var drag=gridDrag,drag.tile.id == tile.id,!drag.settling else{return}
        drag.point=value.location
        let intent=dropIntent(value.location,drag,w,h,c,r)
        let hover=intent.flatMap{$0.center ? $0.slot:nil}
        if hover != drag.hoverSlot {drag.hoverSlot=hover;drag.hoverSince=Date()}
        drag.boundary=intent.flatMap { i in m.tileAt(page,i.slot) != nil && i.slot != drag.origin ? i.boundary:nil }
        gridDrag=drag
    }
    func finishDrag(_ tile:Tile,_ value:DragGesture.Value,_ w:CGFloat,_ h:CGFloat,_ c:Int,_ r:Int) {
        guard let drag=gridDrag,drag.tile.id==tile.id,!drag.settling else{return}
        let intent=dropIntent(value.location,drag,w,h,c,r)
        let slot=intent?.slot ?? drag.origin
        let occupied=m.tileAt(drag.page,slot) != nil && slot != drag.origin
        let swap=NSEvent.modifierFlags.contains(.option)
        let group=intent?.center == true && drag.hoverSlot == slot && Date().timeIntervalSince(drag.hoverSince)>=0.35 && !swap
        let insertion=occupied && !group && !swap
        let boundary=intent?.boundary ?? slot
        let center=CGPoint(x:(CGFloat(slot%c)+0.5)*w,y:(CGFloat(slot/c)+0.5)*h-(m.data.config.labels ? 17.5:0))
        if group && occupied {
            pulsePage=drag.page; pulseSlot=slot
            withAnimation(.easeOut(duration:0.18)){pulseScale=1.13}
            withAnimation(.easeInOut(duration:0.24)) {
                gridDrag?.settling=true; gridDrag?.point=center; gridDrag?.scale=0.15
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.24) {
                guard gridDrag?.tile.id==tile.id else{return}
                withAnimation(.easeInOut(duration:0.20)) {
                    m.move(tile.id,page:drag.page,slot:slot,group:true)
                    gridDrag=nil; pulseScale=1
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.22){pulsePage=nil;pulseSlot=nil}
            }
            return
        }
        // Keep the dragged tile in the overlay while neighbours move into their new cells.
        // Resolve the actual destination AFTER packing, rather than flying to the old occupant.
        gridDrag?.settling=true
        pulsePage=nil; pulseSlot=nil; pulseScale=1
        withAnimation(.easeInOut(duration:0.32)) {
            if intent != nil && m.data.pages.indices.contains(drag.page) {
                if insertion {m.moveInsert(tile.id,page:drag.page,boundary:boundary)}
                else {m.move(tile.id,page:drag.page,slot:slot,group:false)}
            }
            let destination=m.locate(tile.id) ?? (drag.page,drag.origin)
            let column=destination.1 % c
            let row=destination.1 / c
            let pageDelta=CGFloat(destination.0-m.data.page)*w*CGFloat(c)
            gridDrag?.point=CGPoint(x:(CGFloat(column)+0.5)*w+pageDelta,y:(CGFloat(row)+0.5)*h-(m.data.config.labels ? 17.5:0))
            gridDrag?.scale=1
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.34) {
            guard gridDrag?.tile.id==tile.id,gridDrag?.settling==true else{return}
            var transaction=Transaction(); transaction.disablesAnimations=true
            withTransaction(transaction){gridDrag=nil}
        }
    }
    var body: some View {
        Group { if !m.data.config.full {CompactLauncher(m:m)} else {fullBody} }.preferredColorScheme(m.data.config.full ? ColorScheme.dark : nil).sheet(isPresented:$m.settings){SettingsView(m:m)}
    }
    var fullBody:some View {
        ZStack {
            if m.data.config.hideDock == true { LPBackdrop(m:m) } else { Color.clear }
            VStack(spacing:10) {
                ZStack {
                    TextField(L("Поиск приложений"),text:$m.query).textFieldStyle(.plain).padding(6).frame(width:260).background(Color.white.opacity(0.09),in:RoundedRectangle(cornerRadius:5)).overlay(RoundedRectangle(cornerRadius:5).strokeBorder(Color.white.opacity(0.20),lineWidth:1))
                    HStack { Button {m.settings=true} label:{Image(systemName:"gearshape").font(.system(size:17)).padding(6).contentShape(Rectangle())}.buttonStyle(.plain).focusable(false).help(L("Настройки")).contextMenu { Button(m.editing ? L("Закончить расстановку") : L("Режим расстановки")){m.editing.toggle()}; Menu(L("Вернуть скрытое")){ ForEach(m.hiddenFolders){f in Button(f.name){m.unhideFolder(f.id)}}; ForEach(m.data.hidden,id:\.self){p in Button(m.apps[p]?.name ?? URL(fileURLWithPath:p).lastPathComponent){m.unhide(p)}}; if m.hiddenFolders.isEmpty && m.data.hidden.isEmpty {Text(L("Нет скрытых элементов"))} } }; Spacer(); Button {m.data.config.full=false;m.refreshWindow()} label:{Image(systemName:"arrow.down.right.and.arrow.up.left")}.help(L("Оконный режим")) }.buttonStyle(.borderless)
                }.padding(.horizontal,20).padding(.top,12)
                if panelOn && !vertical && m.data.config.side=="Сверху" {panel}
                HStack(spacing:12) {if panelOn && vertical && m.data.config.side=="Слева" {panel}; grid.background(GeometryReader { proxy in Color.clear.preference(key:LPGridFrameKey.self,value:proxy.frame(in:.named("LPFull"))) }); if panelOn && vertical && m.data.config.side=="Справа" {panel}}
                if panelOn && !vertical && m.data.config.side=="Снизу" {panel}
                HStack(spacing:4) { ForEach(m.data.pages.indices,id:\.self) {i in Button{m.selectPage(i)} label:{Circle().fill(Color.white.opacity(i==m.data.page ? 1:0.35)).frame(width:5,height:5).frame(width:14,height:16).contentShape(Rectangle())}.buttonStyle(.plain)}; if m.editing {Button{m.addPage()} label:{Image(systemName:"plus.circle")}; Button{m.removePage()} label:{Image(systemName:"minus.circle")}.disabled(m.data.pages.count==1 || !m.data.pages.indices.contains(m.data.page) || !m.data.pages[m.data.page].isEmpty)} }.padding(.bottom,8)
            }.padding(.horizontal, max(24, m.backdropSize.width * 0.035)).padding(.top,8).padding(.bottom,12).foregroundStyle(.white)
            if let f=m.folderTile() {
                Color.black.opacity(folderDragOutside ? 0.04 : 0.38).contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration:0.18)){m.folder=nil} }
                FolderPanel(m:m,folder:f,draggedID:folderDragTile?.id,dragChanged:{tile,value in
                    folderDragTile=tile; folderDragPoint=value
                },dragEnded:{tile,value in finishFolderDrag(tile,value)})
                    .background(GeometryReader { proxy in Color.clear.preference(key:LPFolderFrameKey.self,value:proxy.frame(in:.named("LPFull"))) })
                    .opacity(folderDragOutside ? 0.12 : 1)
                    .transition(.scale(scale:0.94).combined(with:.opacity))
                if let tile=folderDragTile {
                    Image(nsImage:m.icon(tile.path ?? "")).resizable().aspectRatio(contentMode:.fit)
                        .frame(width:72,height:72).position(folderDragPoint).allowsHitTesting(false)
                }
            }
        }.coordinateSpace(name:"LPFull").onPreferenceChange(LPGridFrameKey.self){gridFrame=$0}.onPreferenceChange(LPFolderFrameKey.self){folderFrame=$0}.onChange(of:m.folder){_ in folderDragTile=nil}
    }
    var grid:some View { GeometryReader {g in
        let c=m.data.config.columns, r=m.data.config.rows; let w=g.size.width/CGFloat(c), h=g.size.height/CGFloat(r); let size=max(20,min(CGFloat(m.data.config.iconSize),min(w-12,h-30)))
        if !m.query.isEmpty {ScrollView {LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:c)) {ForEach(m.apps.values.filter{!m.hiddenPaths.contains($0.path ?? "") && $0.name.localizedCaseInsensitiveContains(m.query)}.sorted{$0.name<$1.name}){t in TileView(m:m,tile:t,size:size).frame(height:max(70,h))}}}} else {
            HStack(spacing:0) {
                ForEach(m.data.pages.indices,id:\.self) { page in
                    VStack(spacing:0) { ForEach(0..<r,id:\.self) { y in
                        HStack(spacing:0) { ForEach(0..<c,id:\.self) { x in
                            Slot(m:m,page:page,index:y*c+x,size:size,motion:tileMotion,dragging:gridDrag?.tile.id,pulseSlot:pulsePage == page ? pulseSlot:nil,pulseScale:pulseScale,dragChanged:{updateDrag($0,$1,page,y*c+x,size,w,h,c,r)},dragEnded:{finishDrag($0,$1,w,h,c,r)},pageDragChanged:{v in
                                guard gridDrag==nil,abs(v.translation.width)>abs(v.translation.height) else{return}
                                let dx=v.translation.width
                                let currentPage: Int = m.data.page
                                let lastPage: Int = m.data.pages.count - 1
                                let atStart: Bool = currentPage == 0 && dx > 0
                                let atEnd: Bool = currentPage == lastPage && dx < 0
                                let limit: CGFloat = (atStart || atEnd) ? 80 : g.size.width
                                let displacement: CGFloat = (atStart || atEnd) ? dx * 0.22 : dx
                                m.pageOffset = max(-limit, min(limit, displacement))
                            },pageDragEnded:{v in
                                let dx=v.translation.width
                                let advance=abs(dx)>min(120,g.size.width*0.17) && abs(dx)>abs(v.translation.height)
                                let next=min(max(0,m.data.page+(advance ? (dx>0 ? -1:1):0)),m.data.pages.count-1)
                                withAnimation(.easeOut(duration:0.28)){m.data.page=next;m.pageOffset=0}
                            }).frame(width:w,height:h)
                        } }
                    } }.frame(width:g.size.width,height:g.size.height)
                    .allowsHitTesting(page == m.data.page).accessibilityHidden(page != m.data.page)
                }
            }
            .fixedSize(horizontal:true,vertical:false)
            .offset(x:-CGFloat(m.data.page)*g.size.width + m.pageOffset)
            .frame(width:g.size.width,height:g.size.height,alignment:.leading).clipped()
            .overlay { if let drag=gridDrag, !drag.settling, let boundary=drag.boundary, !NSEvent.modifierFlags.contains(.option) {
                let cell=min(c*r-1,max(0,Int(drag.point.y/h)*c+Int(drag.point.x/w)))
                let x=CGFloat(cell%c+(boundary>cell ? 1:0))*w
                let y=(CGFloat(cell/c)+0.5)*h
                TimelineView(.periodic(from:.now,by:0.08)) { context in
                    if drag.hoverSlot != nil && context.date.timeIntervalSince(drag.hoverSince)>=0.35 {
                        RoundedRectangle(cornerRadius:12).strokeBorder(Color.white.opacity(0.85),lineWidth:2).frame(width:size+8,height:size+8).position(x:(CGFloat(cell%c)+0.5)*w,y:y-8)
                    } else { Capsule().fill(Color.white.opacity(0.9)).frame(width:3,height:size*0.85).position(x:max(2,min(g.size.width-2,x)),y:y-8) }
                }.allowsHitTesting(false)
            } }
            .overlay { if let drag=gridDrag {TileView(m:m,tile:drag.tile,size:drag.size,nativeDrag:false).frame(width:w,height:h).scaleEffect(drag.scale).position(x:drag.point.x,y:drag.point.y+(m.data.config.labels ? 17.5*drag.scale:0)).allowsHitTesting(false)} }.coordinateSpace(name:"LPGrid").id("grid-\(c)-\(r)").onChange(of:c){_ in gridDrag=nil;pulsePage=nil;pulseSlot=nil;pulseScale=1}.onChange(of:r){_ in gridDrag=nil;pulsePage=nil;pulseSlot=nil;pulseScale=1}
        }
    }}
    var panel:some View { Group {if vertical {VStack(spacing:8){ForEach(panelApps){t in TileView(m:m,tile:t,size:44,small:true).frame(width:52,height:48)}}} else {HStack(spacing:12){ForEach(panelApps){t in TileView(m:m,tile:t,size:44,small:true).frame(width:52,height:48)}}}}.padding(8).background(Color.white.opacity(0.12),in:RoundedRectangle(cornerRadius:16)) }
}
struct SettingsView:View {
    @ObservedObject var m:Model
    @State private var hiddenQuery = ""
    var body:some View { VStack(alignment:.leading,spacing:12){Text(L("Настройки LaunchPack")).font(.title2).bold(); ScrollView{Form{
        Picker(L("Язык интерфейса"), selection:$m.language) { Text(verbatim: L("Как в системе")).tag("auto"); Text(verbatim: "Русский").tag("ru"); Text(verbatim: "English").tag("en") }.id("language-"+m.language)
        Section(L("Внешний вид")) {Toggle(L("Полноэкранный режим"),isOn:$m.data.config.full); Stepper(String(format: L("Столбцов: %d"), m.data.config.columns),value:Binding(get:{m.data.config.columns},set:{m.resizeGrid($0,m.data.config.rows)}),in:4...10); Stepper(String(format: L("Строк: %d"), m.data.config.rows),value:Binding(get:{m.data.config.rows},set:{m.resizeGrid(m.data.config.columns,$0)}),in:3...7); Slider(value:Binding(get:{Double(m.data.config.iconSize)},set:{m.data.config.iconSize=Int($0)}),in:40...160,step:5){Text(L("Размер иконок"))}; Toggle(L("Скрывать Dock в полноэкранном режиме"),isOn:Binding(get:{m.data.config.hideDock ?? false},set:{m.data.config.hideDock=$0})); Toggle(L("Названия приложений"),isOn:$m.data.config.labels); Toggle(L("Разрешать пустые ячейки"),isOn:Binding(get:{m.gapsAllowed},set:{m.setGaps($0)})); Text(L("При отключении приложения подтягиваются со следующих страниц. Прежние позиции не восстанавливаются автоматически.")).font(.caption).foregroundStyle(.secondary); Picker(L("Фон"),selection:$m.data.config.background){Text(verbatim: L("Размытые обои")).tag("Размытые обои");Text(verbatim: L("Однотонный")).tag("Однотонный")}.id("background-"+m.language); Slider(value:Binding(get:{Double(m.data.config.blur)},set:{m.data.config.blur=Int($0)}),in:0...100){Text(L("Затемнение фона"))} }
        Section(L("Панель")) {Picker(L("Содержимое"),selection:$m.data.config.panel){Text(verbatim: L("Выключена")).tag("Выключена");Text(verbatim: L("Недавние")).tag("Недавние");Text(verbatim: L("Избранные")).tag("Избранные");Text(verbatim: L("Избранные и недавние")).tag("Избранные и недавние")}.id("panel-"+m.language); Picker(L("Расположение"),selection:$m.data.config.side){Text(verbatim: L("Слева")).tag("Слева");Text(verbatim: L("Сверху")).tag("Сверху");Text(verbatim: L("Справа")).tag("Справа");Text(verbatim: L("Снизу")).tag("Снизу")}.id("position-"+m.language)}
        Section(L("Управление")) {Toggle(L("Закрывать при потере фокуса"),isOn:$m.data.config.closeOnBlur); Toggle(L("Закрывать при клике по фону"),isOn:$m.data.config.closeOnBackground); Toggle(L("Запоминать страницу"),isOn:$m.data.config.rememberPage); Button(L("Включить автозапуск")) {do {try SMAppService.mainApp.register();m.status=L("Автозапуск запрошен")}catch{m.status=error.localizedDescription}}; Button(L("Выключить автозапуск")){do{try SMAppService.mainApp.unregister();m.status=L("Автозапуск выключен")}catch{m.status=error.localizedDescription}}; Text(L("Горячая клавиша: ⌥Пробел. Для папки задержите значок над центром другого на 0,35 с. Между значками — вставка. Option — обмен местами.")).font(.caption)}
        Section(L("Данные")) {Button(L("Обновить список приложений")){m.scan()}; Button(L("Экспорт расстановки")){m.backup()}; Button(L("Импорт расстановки LaunchPack")){m.restore()}; Text(m.status).font(.caption)}
        Section(String(format: L("Скрытые приложения (%d)"), m.data.hidden.count)) { if m.data.hidden.isEmpty {Text(L("Нет скрытых приложений")).foregroundStyle(.secondary)} else {TextField(L("Поиск скрытых"),text:$hiddenQuery); ForEach(m.data.hidden.filter{hiddenQuery.isEmpty || (m.apps[$0]?.name ?? URL(fileURLWithPath:$0).lastPathComponent).localizedCaseInsensitiveContains(hiddenQuery)},id:\.self){p in HStack{Image(nsImage:m.icon(p)).resizable().frame(width:24,height:24);Text(m.apps[p]?.name ?? URL(fileURLWithPath:p).lastPathComponent);Spacer();Button(L("Вернуть")){m.unhide(p)}}};Button(L("Вернуть все")){for p in m.data.hidden {m.unhide(p)}}} }
        Section(String(format: L("Скрытые папки (%d)"), m.hiddenFolders.count)) { if m.hiddenFolders.isEmpty {Text(L("Нет скрытых папок")).foregroundStyle(.secondary)}; ForEach(m.hiddenFolders){f in HStack{Image(systemName:"folder.fill"); VStack(alignment:.leading){Text(f.name);Text(String(format: L("Приложений: %d"), (f.children ?? []).count)).font(.caption).foregroundStyle(.secondary)};Spacer();Button(L("Вернуть")){m.unhideFolder(f.id)}}}; if !m.hiddenFolders.isEmpty {Button(L("Вернуть все папки")){for f in m.hiddenFolders {m.unhideFolder(f.id)}}} }
    }.formStyle(.grouped)}; HStack{Spacer();Button(L("Готово")){m.settings=false;m.refreshWindow()}.keyboardShortcut(.defaultAction)}}.padding(20).frame(width:530,height:620) }
}

final class LPHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}
final class LPWindow:NSWindow {
    override var canBecomeKey:Bool{true}
    override var canBecomeMain:Bool{true}
    override func swipe(with event:NSEvent){ (NSApp.delegate as? Delegate)?.handleSwipe(event) }
}
final class Delegate:NSObject,NSApplicationDelegate,NSWindowDelegate {
    let model=Model(); var window:LPWindow!; var backdropWindow:NSWindow?; var menuCover:NSWindow?; var hotkey:EventHotKeyRef?; var handler:EventHandlerRef?; var menu:NSStatusItem!; var previous:NSRunningApplication?; var lastScroll=Date.distantPast; var scrollSum:CGFloat=0; var scrollFired=false; var scrollActive=false; var lastPageTurn=Date.distantPast; var lastScan=Date.distantPast
    func applicationDidFinishLaunching(_ notification:Notification){
        NSApp.setActivationPolicy(.regular)
        let w=LPWindow(contentRect:NSRect(x:0,y:0,width:900,height:600),styleMask:[.borderless],backing:.buffered,defer:false); window=w; w.isOpaque=false;w.backgroundColor = .clear;w.hasShadow=true;w.isReleasedWhenClosed=false;w.delegate=self;w.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary];w.contentView=LPHostingView(rootView:Launcher(m:model)); w.hidesOnDeactivate=false; w.ignoresMouseEvents=false;
        model.close={[weak self] in self?.hide()};model.refreshWindow={[weak self] in self?.configure()}
        rebuildMenu()
        model.languageChanged = { [weak self] in self?.rebuildMenu() }
        menu=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength);menu.button?.image=NSImage(systemSymbolName:"square.grid.3x3.fill",accessibilityDescription:"LaunchPack");menu.button?.target=self;menu.button?.action=#selector(toggle)
        var spec=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed)); InstallEventHandler(GetApplicationEventTarget(),{_,_,_ in DispatchQueue.main.async{(NSApp.delegate as? Delegate)?.toggle()};return noErr},1,&spec,nil,&handler);let id=EventHotKeyID(signature:0x4C504143,id:1);let result=RegisterEventHotKey(UInt32(kVK_Space),UInt32(optionKey),id,GetApplicationEventTarget(),0,&hotkey);if result != noErr {model.status=String(format: L("⌥Пробел недоступна (код %d). Проверьте другие приложения и сочетания клавиш."), Int(result))}
        NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.scrollWheel]){[weak self] e in guard let self=self,self.window.isVisible,!self.model.settings else{return e};if e.type == .keyDown && e.keyCode==6 && e.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) && !e.modifierFlags.contains(.shift) && !e.modifierFlags.contains(.option) { if let editor=self.window.firstResponder as? NSTextView, editor.isFieldEditor {return e}; self.model.undoLayout();return nil };if e.type == .keyDown && e.keyCode==53 {if self.model.folder != nil {self.model.folder=nil}else if !self.model.query.isEmpty{self.model.query=""}else{self.hide()};return nil};if e.type == .scrollWheel && self.handleScroll(e) {return nil};return e}
        if !CommandLine.arguments.contains("--background") {show()}
    }
    func rebuildMenu() {
        let appMenu=NSMenu();let root=NSMenuItem();appMenu.addItem(root);let submenu=NSMenu();root.submenu=submenu;submenu.addItem(withTitle:L("Открыть / закрыть"),action:#selector(toggle),keyEquivalent:"");submenu.addItem(withTitle:L("Настройки…"),action:#selector(openSettings),keyEquivalent:",");submenu.addItem(.separator());submenu.addItem(withTitle:L("Завершить LaunchPack"),action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q");NSApp.mainMenu=appMenu
    }
    var canPage:Bool { window.isVisible && model.data.config.full && model.folder==nil && model.query.isEmpty && !model.settings }
    func pageOnce(_ direction:Int) {
        let now=Date(); guard now.timeIntervalSince(lastPageTurn)>0.30 else{return}
        lastPageTurn=now; model.turn(direction)
    }
    func handleSwipe(_ e:NSEvent) {
        guard canPage, !scrollActive, Date().timeIntervalSince(lastScroll)>0.35, abs(e.deltaX)>abs(e.deltaY) else{return}
        if Date().timeIntervalSince(lastScroll)>0.35 {scrollFired=false}
        guard !scrollFired else{return}
        scrollFired=true; lastScroll=Date(); pageOnce(e.deltaX>0 ? -1:1)
    }
    func settleScroll(cancel:Bool=false) {
        let width=max(1,window.frame.width*0.93)
        let delta=scrollSum
        let next=min(max(0,model.data.page + (abs(delta)>min(120,width*0.17) && !cancel ? (delta>0 ? -1:1):0)),model.data.pages.count-1)
        withAnimation(.easeOut(duration:0.28)){model.data.page=next;model.pageOffset=0}
        scrollActive=false;scrollSum=0;scrollFired=true;lastPageTurn=Date()
    }
    func handleScroll(_ e:NSEvent)->Bool {
        guard canPage, e.window == window || (e.window == nil && window.isKeyWindow) else {if scrollActive {settleScroll(cancel:true)};return false}
        let x=e.scrollingDeltaX,y=e.scrollingDeltaY
        let horizontal=abs(x)>abs(y)
        if !e.momentumPhase.isEmpty {if scrollActive {settleScroll()};return horizontal || scrollFired}
        let now=Date()
        if e.phase.isEmpty {if horizontal && abs(x)>2 {pageOnce(x>0 ? -1:1);return true};return false}
        if e.phase.contains(.began) || e.phase.contains(.mayBegin) {scrollSum=0;scrollFired=false;scrollActive=false;model.pageOffset=0}
        lastScroll=now
        if e.phase.contains(.cancelled) || e.phase.contains(.ended) {let handled=scrollActive || horizontal;if scrollActive {settleScroll(cancel:e.phase.contains(.cancelled))};return handled}
        guard horizontal || scrollActive else{return false}
        scrollActive=true;scrollSum += x
        let width=max(1,window.frame.width*0.93)
        let edge=(model.data.page==0 && scrollSum>0) || (model.data.page==model.data.pages.count-1 && scrollSum<0)
        model.pageOffset=edge ? max(-80,min(80,scrollSum*0.22)) : max(-width,min(width,scrollSum))
        return true
    }
    var launcherLevel:NSWindow.Level { NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.dockWindow))-1) }
    var configuring=false
    func configure(){
        guard Thread.isMainThread else {DispatchQueue.main.async{[weak self] in self?.configure()};return}; guard !configuring, let w=window else{return}; configuring=true; defer{configuring=false}
        let s=NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)} ?? NSScreen.main ?? NSScreen.screens[0]
        if model.data.config.full {
            if let url=NSWorkspace.shared.desktopImageURL(for:s){model.wallpaper=NSImage(contentsOf:url)}else{model.wallpaper=nil}
            let screen = s.frame
            let visible = s.visibleFrame
            let hideDock = model.data.config.hideDock == true
            let rect = hideDock ? screen : NSRect(x:visible.minX,y:visible.minY,width:visible.width,height:screen.maxY-visible.minY)
            model.backdropSize=screen.size
            model.backdropOffset=CGPoint(x:screen.minX-rect.minX,y:rect.maxY-screen.maxY)
            w.styleMask=[.borderless]; w.isMovableByWindowBackground=false; w.isMovable=false; w.level=launcherLevel; w.hasShadow=false; w.setFrame(rect,display:true)
            if !hideDock {
                let bg = backdropWindow ?? NSWindow(contentRect:screen,styleMask:[.borderless],backing:.buffered,defer:false)
                bg.isReleasedWhenClosed=false; bg.isOpaque=true; bg.backgroundColor = .black; bg.hasShadow=false; bg.ignoresMouseEvents=true; bg.level = NSWindow.Level(rawValue:launcherLevel.rawValue-1); bg.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary,.ignoresCycle]; let bitmap = MainActor.assumeIsolated {
                    let renderer=ImageRenderer(content:LPBackdrop(m:model).frame(width:screen.width,height:screen.height))
                    renderer.scale=s.backingScaleFactor
                    return renderer.cgImage
                }
                let imageView=NSImageView(frame:NSRect(origin:.zero,size:screen.size));imageView.imageScaling = .scaleAxesIndependently
                if let bitmap=bitmap {imageView.image=NSImage(cgImage:bitmap,size:screen.size)}
                bg.contentView=imageView; bg.setFrame(screen,display:true); backdropWindow=bg
                bg.orderFront(nil)
                // Keep the real Dock above both launcher windows. Mask only the menu-bar strip.
                let barHeight = max(0,screen.maxY-visible.maxY)
                if barHeight > 0 {
                    let strip = NSRect(x:screen.minX,y:visible.maxY,width:screen.width,height:barHeight)
                    let cover = menuCover ?? NSWindow(contentRect:strip,styleMask:[.borderless],backing:.buffered,defer:false)
                    cover.isReleasedWhenClosed=false; cover.isOpaque=true; cover.backgroundColor = .black; cover.hasShadow=false; cover.ignoresMouseEvents=true
                    cover.level = .screenSaver; cover.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary,.ignoresCycle]
                    let stripView=NSImageView(frame:NSRect(origin:.zero,size:strip.size));stripView.imageScaling = .scaleAxesIndependently
                    if let bitmap=bitmap, let crop=bitmap.cropping(to:CGRect(x:0,y:0,width:CGFloat(bitmap.width),height:min(CGFloat(bitmap.height),round(barHeight*s.backingScaleFactor)))) {stripView.image=NSImage(cgImage:crop,size:strip.size)}
                    cover.contentView=stripView; cover.setFrame(strip,display:true); menuCover=cover; cover.orderFrontRegardless()
                } else {menuCover?.orderOut(nil)}
            } else {backdropWindow?.orderOut(nil); menuCover?.orderOut(nil)}
            if NSApp.isActive { applyPresentation() }
        } else {
            backdropWindow?.orderOut(nil); menuCover?.orderOut(nil); NSApp.presentationOptions=[]; w.level = .normal; w.styleMask=[.borderless,.resizable];w.hasShadow=true;w.minSize=NSSize(width:520,height:400);w.isMovableByWindowBackground=false; w.isMovable=true
            let f=s.visibleFrame;let width=min(1000,f.width*0.85),height=min(700,f.height*0.85)
            var rect=NSRect(x:f.midX-width/2,y:f.midY-height/2,width:width,height:height)
            if let v=model.data.windowFrame,v.count==4 {let r=NSRect(x:v[0],y:v[1],width:v[2],height:v[3]);if f.contains(r){rect=r}}
            w.setFrame(rect,display:true)
        }
    }
    func storeFrame(){guard !configuring,!model.data.config.full,window.isVisible else{return};let f=window.frame;model.data.windowFrame=[Double(f.minX),Double(f.minY),Double(f.width),Double(f.height)]}
    func windowDidMove(_ notification:Notification){storeFrame()}
    func windowDidEndLiveResize(_ notification:Notification){storeFrame()}
    private var opening = false
    private var activationToken = UUID()
    func applyPresentation() {
        NSApp.presentationOptions = model.data.config.full && model.data.config.hideDock == true ? [.autoHideDock,.autoHideMenuBar] : []
    }
    func focusWindow() {
        guard window.isVisible else{return}
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps:true) }
        _ = NSRunningApplication.current.activate(options:[.activateAllWindows])
        window.makeKeyAndOrderFront(nil)
        window.makeMain()
        if NSApp.isActive {applyPresentation()}
    }
    func show(){
        if window.isVisible { if !NSApp.isActive || !window.isKeyWindow {focusWindow()}; return }
        opening=true; activationToken=UUID(); let token=activationToken
        model.pageOffset=0;scrollSum=0;scrollFired=false;scrollActive=false;lastScroll=Date.distantPast;lastPageTurn=Date.distantPast
        previous=NSWorkspace.shared.frontmostApplication
        if Date().timeIntervalSince(lastScan)>15 {model.scan();lastScan=Date()}
        if !model.data.config.rememberPage {model.data.page=0}
        model.query="";model.folder=nil
        configure();window.orderFront(nil);focusWindow()
        // Activation and Space changes can complete after the initial show call.
        DispatchQueue.main.async { [weak self] in guard let self=self,self.activationToken==token,self.window.isVisible else{return}; if !NSApp.isActive || !self.window.isKeyWindow {self.focusWindow()} }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.65) { [weak self] in guard let self=self,self.activationToken==token,self.window.isVisible else{return}; if !NSApp.isActive || !self.window.isKeyWindow {self.focusWindow()}; self.opening=false }
    }
    func applicationDidBecomeActive(_ notification:Notification) {
        guard window != nil, window.isVisible else{return}
        if model.data.config.full { window.level=launcherLevel; if model.data.config.hideDock != true {backdropWindow?.orderFront(nil); menuCover?.orderFrontRegardless()} }; window.makeKeyAndOrderFront(nil)
        applyPresentation()
    }
    func hide(){guard window.isVisible else{return};if model.settings{return};opening=false;activationToken=UUID();model.pageOffset=0;scrollActive=false;window.orderOut(nil);backdropWindow?.orderOut(nil);menuCover?.orderOut(nil);NSApp.presentationOptions=[];model.folder=nil;model.query="";model.editing=false;if NSApp.isActive {previous?.activate(options:[])}}
    @objc func toggle(){if window.isVisible {if model.settings {model.settings=false; DispatchQueue.main.asyncAfter(deadline:.now()+0.25){[weak self] in self?.hide()}}else{hide()}}else{show()}}
    @objc func openSettings(){show();model.settings=true}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool{toggle();return false}
    // A click on another app deactivates us before mouse-up. Do not
    // require pressedMouseButtons == 0 for the compact launcher.
    func closeCompactOnBlur() {
        guard let w=window, w.isVisible, !model.data.config.full,
              model.data.config.closeOnBlur, !model.settings,
              NSApp.modalWindow == nil, w.attachedSheet == nil,
              !NSApp.isActive else {return}
        hide()
    }
    func windowDidResignKey(_ notification:Notification){
        if !model.data.config.full {
            let token=activationToken
            DispatchQueue.main.async { [weak self] in
                guard let self=self,self.activationToken==token else{return}
                self.closeCompactOnBlur()
            }
            return
        }
        if !opening && model.data.config.closeOnBlur && !model.settings && NSApp.modalWindow==nil {DispatchQueue.main.async{if !self.opening && !NSApp.isActive && NSEvent.pressedMouseButtons == 0 {self.hide()}}}
    }
    func applicationDidResignActive(_ notification:Notification){
        NSApp.presentationOptions=[]
        if !model.data.config.full {
            closeCompactOnBlur()
            return
        }
        window.level = .floating; backdropWindow?.orderOut(nil); menuCover?.orderOut(nil)
        if !opening && model.data.config.closeOnBlur && !model.settings && NSApp.modalWindow==nil && NSEvent.pressedMouseButtons == 0 {hide()}
    }
    func applicationWillTerminate(_ notification:Notification){if let h=hotkey{UnregisterEventHotKey(h)}}
}
let app=NSApplication.shared;let delegate=Delegate();app.delegate=delegate;app.run()
