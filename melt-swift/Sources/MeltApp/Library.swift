// Ready-made models: found on disk, searched, and shown with small pictures.
import SwiftUI
import MeltCore

struct LibraryItem: Identifiable {
    let id: Int
    let category: String
    let name: String
    let tags: [String]
    let group: MeltCore.Group

    /// The library is Japanese; elsewhere a model goes by its first English tag.
    var title: String {
        if Str.japanese { return name }
        guard let tag = tags.first(where: { $0.allSatisfy { $0.isASCII } && $0.contains { $0.isLetter } }) else { return name }
        return tag.prefix(1).uppercased() + tag.dropFirst()
    }
    /// The model as it is added. Its parts have Japanese names only; elsewhere they go by what they are, which every language has a word for.
    var placed: MeltCore.Group {
        var g = group
        g.name = title
        if !Str.japanese { for i in g.shapes.indices where !g.shapes[i].name.allSatisfy(\.isASCII) { g.shapes[i].name = g.shapes[i].kind.label } }
        return g
    }
    func matches(_ text: String) -> Bool {
        let q = text.lowercased()
        return q.isEmpty || ([name, category, Str.category(category)] + tags).contains { $0.lowercased().contains(q) }
    }
}

enum Library {
    /// The app bundle first, then an environment override, then the repository the program was built in.
    static func folder() -> URL? {
        var places: [URL] = []
        if let r = Bundle.main.resourceURL { places.append(r.appendingPathComponent("library")) }
        if let e = ProcessInfo.processInfo.environment["MELT_LIBRARY"] { places.append(URL(fileURLWithPath: e)) }
        var up = Bundle.main.executableURL?.resolvingSymlinksInPath()
        for _ in 0..<8 {
            up = up?.deletingLastPathComponent()
            if let up { places.append(up.appendingPathComponent("apps/meltcad/library")) }
        }
        return places.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Unreadable files and items are skipped, so one bad entry cannot empty the library.
    static func load(_ folder: URL) -> [LibraryItem] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var items: [LibraryItem] = []
        for f in files {
            guard let data = try? Data(contentsOf: f), let top = try? JSONValue.parse(data), let list = top["items"]?.array else { continue }
            let category = top["category"]?.string ?? f.deletingPathExtension().lastPathComponent
            for v in list {
                guard let name = v["name"]?.string, let g = v["group"], let group = try? MeltCore.Group(json: g) else { continue }
                items.append(LibraryItem(id: items.count, category: category, name: name,
                                         tags: v["tags"]?.array?.compactMap(\.string) ?? [], group: group))
            }
        }
        return items
    }

    static func thumbnail(_ item: LibraryItem, renderer: Renderer) -> CGImage? {
        var scene = Editor.emptyScene()
        scene.env.grid = false
        scene.groups = [item.group]
        guard let mesh = PreviewMesh.build(scene, cells: Engine.isOn ? 170 : 90, threads: 4) else { return nil }
        renderer.setMesh(mesh)
        let size = CGSize(width: 150, height: 126)
        // the soft shadow needs room too, or its edge is cut off
        let points = mesh.points
        let way = Renderer.shadowWay(scene.env), soft = Renderer.shadowSoftness * len(mesh.box.size)
        let shadow = stride(from: 0, to: points.count, by: 7).flatMap { i in
            let p = points[i], q = p - way * (p.z / way.z)
            return [V3(q.x - soft, q.y, 0), V3(q.x + soft, q.y, 0), V3(q.x, q.y - soft, 0), V3(q.x, q.y + soft, 0)]
        }
        let camera = Camera(yaw: 0.5, pitch: 0.32).framing(mesh.box, size: size).fitted(to: points + shadow, size: size, margin: 0.03)
        return renderer.image(Frame(camera: camera, size: size, env: scene.env, clear: true), width: 300, height: 252)
    }
}

/// Renders pictures one at a time in the background, only for the items that are on screen.
final class Thumbnails: ObservableObject {
    @Published private(set) var images: [Int: PlatformImage] = [:]
    private let queue = DispatchQueue(label: "melt.thumbnails", qos: .userInitiated)
    private var asked: Set<Int> = []
    private var wanted: Set<Int> = []
    private let lock = NSLock()
    private lazy var renderer = Renderer()

    func show(_ item: LibraryItem) {
        lock.withLock { _ = wanted.insert(item.id) }
        if !asked.insert(item.id).inserted { return }
        queue.async { [weak self] in
            guard let self else { return }
            // scrolled away before its turn: ask again next time
            if !self.lock.withLock({ self.wanted.contains(item.id) }) {
                DispatchQueue.main.async { self.asked.remove(item.id) }
                return
            }
            guard let r = self.renderer, let cg = Library.thumbnail(item, renderer: r) else { return }
            let image = platformImage(cg, points: CGSize(width: 150, height: 126))
            DispatchQueue.main.async { self.images[item.id] = image }
        }
    }
    func hide(_ item: LibraryItem) { lock.withLock { _ = wanted.remove(item.id) } }
}

struct LibraryView: View {
    let model: AppModel
    @State private var items: [LibraryItem] = []
    @State private var loaded = false
    @State private var search = ""
    @State private var category: String?
    @StateObject private var thumbnails = Thumbnails()
    @SwiftUI.Environment(\.dismiss) private var dismiss
    /// Too narrow for the list of categories beside the pictures: then it is one line above them.
    @State private var slim = false

    private var categories: [String] { items.reduce(into: []) { if $0.last != $1.category { $0.append($1.category) } } }
    private var shown: [LibraryItem] { items.filter { (category == nil || !search.isEmpty || $0.category == category) && $0.matches(search) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(Str.library).font(Theme.title(19)).foregroundStyle(Theme.ink)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(Theme.symbol(11.5, .semibold)).foregroundStyle(Theme.soft)
                    // its own prompt would look like something typed
                    ZStack(alignment: .leading) {
                        if search.isEmpty { Text(Str.search).foregroundStyle(Theme.soft.opacity(0.7)).allowsHitTesting(false).accessibilityHidden(true) }
                        TextField("", text: $search).textFieldStyle(.plain).foregroundStyle(Theme.ink).accessibilityLabel(Str.search)
                    }
                    .font(Theme.symbol(13, .medium))
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.soft) }
                            .buttonStyle(.plain).accessibilityLabel(Str.clearSearch)
                    }
                }
                .padding(.horizontal, 10).frame(maxWidth: pt(210)).frame(height: Device.touch ? 40 : 30)
                .background(Theme.well, in: Capsule())
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(Theme.symbol(11, .bold)).foregroundStyle(Theme.soft).frame(width: Device.touch ? 40 : 30, height: Device.touch ? 40 : 30).background(Theme.well, in: Circle())
                }
                .buttonStyle(.plain).keyboardShortcut(.cancelAction).help(Str.close).accessibilityLabel(Str.close)
            }
            .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)
            let around = slim ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 0))
            around {
                ScrollView(slim ? .horizontal : .vertical) {
                    let line = slim ? AnyLayout(HStackLayout(spacing: 1)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 1))
                    line {
                        chip(Str.all, nil)
                        ForEach(categories, id: \.self) { chip(Str.category($0), $0) }
                    }
                    .padding(.horizontal, 12).padding(.bottom, slim ? 0 : 16)
                }
                .scrollIndicators(slim ? .hidden : .automatic)
                .frame(width: slim ? nil : pt(184), height: slim ? 44 : nil)
                if loaded && shown.isEmpty {
                    Text(items.isEmpty ? Str.noLibrary : Str.nothingFound).font(Theme.text(13)).foregroundStyle(Theme.soft)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: pt(136)), spacing: 6)], spacing: 6) {
                            ForEach(shown) { item in
                                LibraryTile(item: item, image: thumbnails.images[item.id]) {
                                    model.insert(item.placed); dismiss()
                                }
                                    .onAppear { thumbnails.show(item) }
                                    .onDisappear { thumbnails.hide(item) }
                            }
                        }
                        .padding(.leading, slim ? 12 : 0).padding(.trailing, slim ? 12 : 18).padding(.bottom, 18)
                    }
                    .id(category)
                }
            }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 600 } action: { slim = $0 }
        .frame(width: Device.touch ? nil : 880, height: Device.touch ? nil : 620)
        .background(Theme.sheet)
        .task {
            if let folder = Library.folder() { items = await Task.detached { Library.load(folder) }.value }
            loaded = true
        }
    }

    private func chip(_ title: String, _ value: String?) -> some View {
        Button { category = value; search = "" } label: {
            Text(title).font(Theme.text(12.5)).foregroundStyle(category == value ? Theme.ink : Theme.soft).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: slim ? nil : .infinity, alignment: .leading).padding(.horizontal, 10).frame(height: Device.touch ? 40 : 30)
        }
        .buttonStyle(SoftButton(radius: 9, on: category == value))
    }
}

private struct LibraryTile: View {
    let item: LibraryItem
    let image: PlatformImage?
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                ZStack {
                    if let image { Image(platform: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).transition(.opacity) }
                }
                .frame(maxWidth: .infinity).frame(height: pt(112))
                .scaleEffect(over ? 1.06 : 1)
                Text(item.title).font(Theme.text(12)).foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 6).padding(.top, 6).padding(.bottom, 9)
        }
        .buttonStyle(SoftButton(radius: 16))
        .animation(.spring(response: 0.28, dampingFraction: 0.65), value: over)
        .animation(.easeOut(duration: 0.2), value: image == nil)
        .onHover { over = $0 }
    }
}
