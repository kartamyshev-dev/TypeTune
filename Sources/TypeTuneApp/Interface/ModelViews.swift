import Decisions
import SwiftUI
import UniformTypeIdentifiers
import Workbench

/// The chosen model, a download in progress and the menu to change it.
struct ModelSection: View {
    @ObservedObject var session: WorkbenchSession

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                Text("Раскладка: \(name)").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Menu("Сменить") {
                    ModelMenuItems(session: session)
                    Divider()
                    Button("Установить из файла…", action: installModelFile).disabled(session.store == nil || session.isImporting)
                    Button("Другой файл…", action: chooseModel)
                }
                .menuStyle(.button).buttonStyle(ChipStyle()).menuIndicator(.hidden).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Правка фразы: \(phrase.id)")
                Text(session.phraseModel == nil ? "Не установлена. Без неё слова исправляются по одному."
                     : session.phraseFailed ? "Не работает. Слова исправляются по одному, раз в полминуты TypeTune пробует снова."
                                                : "Установлена. Исправляет фразу, пока вы печатаете, а последние слова — когда вы поставите точку, «?» или «!».")
                    .font(Look.small).foregroundStyle(Look.soft).fixedSize(horizontal: false, vertical: true)
                if session.phraseFailed {
                    Button("Проверить файл") { session.checkPhraseFile() }.buttonStyle(ChipStyle()).disabled(session.isImporting).padding(.top, 5)
                }
                if session.phraseModel == nil, !isDownloading {
                    Button("Загрузить (3,1 ГБ)") { session.download(phrase) }.buttonStyle(ChipStyle()).disabled(session.store == nil).padding(.top, 5)
                }
            }
            ForEach(ModelCatalog.all + [phrase], id: \.id) { spec in
                switch session.downloads[spec.id] {
                case .running(let received, let total):
                    HStack {
                        ProgressView("Загружается \(spec.id)", value: Double(received), total: Double(max(total, 1)))
                        Button("Отменить") { session.cancelDownload(spec) }.buttonStyle(ChipStyle()).accessibilityLabel("Отменить загрузку \(spec.id)")
                    }
                case .verifying: Text("\(spec.id): проверяется файл")
                case .failed(let message): Text(message).foregroundStyle(Look.warning)
                case nil: EmptyView()
                }
            }
            if let note = session.modelNote { Text(note) }
            Text("Текст не уходит с этого Mac: модель работает без интернета.").font(Look.small).foregroundStyle(Look.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private let phrase = ModelCatalog.phrase

    private var isDownloading: Bool {
        switch session.downloads[phrase.id] {
        case .running, .verifying: true
        default: false
        }
    }

    private var name: String {
        guard let model = session.model else { return "не выбрана" }
        let known = ModelCatalog.all.first { session.url(of: $0) == model }
        return known.map { "Qwen \($0.id)" } ?? model.lastPathComponent
    }

    private func chooseModel() {
        let panel = Self.panel(title: "Выберите локальную модель", prompt: "Выбрать")
        if let model = session.model {
            panel.directoryURL = model.deletingLastPathComponent()
        } else if let root = session.store?.root, FileManager.default.fileExists(atPath: root.path) {
            panel.directoryURL = root
        }
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            session.choose(url)
        }
    }

    private func installModelFile() {
        let panel = Self.panel(title: "Выберите файл модели из каталога TypeTune", prompt: "Установить")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            session.installFile(url)
        }
    }

    private static func panel(title: String, prompt: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = prompt
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "gguf") ?? .data]
        return panel
    }
}

/// T9.1: the models of the catalog: choose one that is there (remembered), download one that is not, cancel a download.
struct ModelMenuItems: View {
    @ObservedObject var session: WorkbenchSession

    var body: some View {
        ForEach(ModelCatalog.all, id: \.id) { spec in
            if let url = session.url(of: spec) {
                Toggle(spec.id, isOn: Binding(get: { session.model == url }, set: { _ in session.choose(url) }))
            }
            switch session.downloads[spec.id] {
            case .running(let received, let total):
                Text("\(spec.id): загрузка \(total > 0 ? Int(received * 100 / total) : 0) %")
                Button("Отменить загрузку \(spec.id)") { session.cancelDownload(spec) }
            case .verifying:
                Text("\(spec.id): проверка SHA-256")
            case .failed(let message):
                Text(message)
                Button("Повторить загрузку \(spec.id)") { session.download(spec) }
            case nil:
                if session.url(of: spec) == nil {
                    Button("Загрузить \(spec.id) (\(ByteCountFormatter.string(fromByteCount: spec.size, countStyle: .file)))") {
                        session.download(spec)
                    }
                    .disabled(session.store == nil)
                }
            }
        }
        if let note = session.modelNote { Text(note) }
    }
}
