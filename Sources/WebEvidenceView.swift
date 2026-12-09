import AppKit
import SwiftUI
import WebKit

// MARK: - Janela de login (sessão guardada no próprio app; nada é lido do Chrome)

@MainActor
final class WebLoginWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, NSTextFieldDelegate {
    private let window: NSWindow
    private let web: WKWebView
    private let field = NSTextField()

    init(url: URL?) {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = WKWebsiteDataStore.default()       // a mesma sessão usada pela captura
        cfg.applicationNameForUserAgent = "Version/17.5 Safari/605.1.15"   // identifica-se como Safari (o Google aceita melhor)
        web = WKWebView(frame: .zero, configuration: cfg)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = L10n.t("Login para Evidência Web — a sessão fica guardada neste app",
                              en: "Login for Web Evidence — the session is stored in this app",
                              es: "Login para Evidencia Web — la sesión se guarda en esta app")
        window.isReleasedWhenClosed = false
        window.delegate = self
        field.placeholderString = "https://"
        field.delegate = self
        field.target = self; field.action = #selector(go)
        web.navigationDelegate = self
        let hint = NSTextField(labelWithString: L10n.t(
            "Google pede «chave de acesso»/Bluetooth? Clique em «Experimentar outra forma» e entre com a senha (ou código no telemóvel). A sessão fica guardada só neste app.",
            en: "Google asks for a passkey/Bluetooth? Click “Try another way” and sign in with your password (or phone prompt). The session is stored only in this app.",
            es: "¿Google pide llave de acceso/Bluetooth? Pulse «Probar otra forma» e inicie sesión con contraseña. La sesión se guarda solo en esta app."))
        hint.font = .systemFont(ofSize: 11); hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [field, hint, web])
        stack.orientation = .vertical; stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 0, right: 6)
        field.translatesAutoresizingMaskIntoConstraints = false
        field.heightAnchor.constraint(equalToConstant: 24).isActive = true
        window.contentView = stack
        window.center()
        if let url { field.stringValue = url.absoluteString; web.load(URLRequest(url: url)) }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func go() {
        var t = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return }
        if !t.contains("://") { t = "https://" + t }
        if let u = URL(string: t) { web.load(URLRequest(url: u)) }
    }

    nonisolated func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        Task { @MainActor in if let u = webView.url { self.field.stringValue = u.absoluteString } }
    }
}

// MARK: - Cartão na página inicial (meia largura, ao lado do cartão de PDF)

struct WebEvidenceCardButton: View {
    let action: () -> Void
    private let tint = Color(red: 0.01, green: 0.09, blue: 0.34)

    private var badges: [String] {
        [
            L10n.t("PDF A4 + rodapé APA", en: "A4 PDF + APA footer", es: "PDF A4 + pie APA"),
            L10n.t("TXT + hash", en: "TXT + hash", es: "TXT + hash"),
            L10n.t("Lista · Spider", en: "List · Spider", es: "Lista · Spider"),
        ]
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.12)).frame(width: 48, height: 48)
                    Image(systemName: "globe").font(.system(size: 22, weight: .semibold)).foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.t("Evidência Web", en: "Web Evidence", es: "Evidencia Web"))
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(Color(red: 0.10, green: 0.12, blue: 0.18))
                    HStack(spacing: 5) {
                        ForEach(badges, id: \.self) { label in
                            Text(label).font(.system(size: 10, weight: .medium)).lineLimit(1)
                                .padding(.horizontal, 6).padding(.vertical, 2.5)
                                .background(tint.opacity(0.10)).foregroundStyle(tint).clipShape(Capsule())
                        }
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.right.circle.fill").font(.system(size: 20)).foregroundStyle(tint.opacity(0.85))
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white).shadow(color: .black.opacity(0.04), radius: 5, y: 2))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(tint.opacity(0.32), lineWidth: 1.2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Página (mesma janela, como as outras ferramentas)

struct WebEvidencePage: View {
    @ObservedObject private var model = WebEvidenceModel.shared

    // (sem @State: o compilador de linha de comandos não tem o plugin de macros do SwiftUI — o estado vive no modelo)
    @AppStorage("webev.depth") private var depth = 1
    @AppStorage("webev.maxPages") private var maxPages = 25
    @AppStorage("webev.stayUnderPath") private var stayUnderPath = true
    @AppStorage("webev.respectRobots") private var respectRobots = true
    @AppStorage("webev.delayMin") private var delayMin = 4.0
    @AppStorage("webev.delayMax") private var delayMax = 9.0
    @AppStorage("webev.lang") private var langCode = ""
    @AppStorage("webev.langCustom") private var langCustom = ""
    @AppStorage("webev.translate") private var translateCode = ""
    @AppStorage("webev.dest") private var destPath = ""

    private let tint = Color(red: 0.01, green: 0.09, blue: 0.34)

    private var destURL: URL {
        destPath.isEmpty ? (FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())) : URL(fileURLWithPath: destPath)
    }

    private var currentStartURL: String {
        switch model.mode {
        case .single: return model.singleURL
        case .spider: return model.spiderURL
        case .batch:
            return model.listText.split(separator: "\n").first.flatMap { $0.split(separator: "|", maxSplits: 1).last.map(String.init) } ?? ""
        }
    }

    private var translationAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            // barra superior igual à das outras ferramentas
            HStack(spacing: 12) {
                Button { model.showingPage = false } label: {
                    Label(L10n.t("Início", en: "Home", es: "Inicio"), systemImage: "chevron.left")
                }
                .buttonStyle(.bordered).disabled(model.running)
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.12)).frame(width: 30, height: 30)
                    Image(systemName: "globe").font(.system(size: 14, weight: .semibold)).foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.t("Evidência Web · Página → PDF + TXT", en: "Web Evidence · Page → PDF + TXT", es: "Evidencia Web · Página → PDF + TXT"))
                        .font(.headline).foregroundStyle(Color(red: 0.10, green: 0.12, blue: 0.18))
                    Text("SOTAO57 macOS Tools").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20).padding(.vertical, 10).background(Color.white)
            Divider()

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    // coluna esquerda: o que capturar
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("", selection: $model.mode) { ForEach(WebEvidenceMode.allCases) { Text($0.title).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().disabled(model.running)
                        inputs.textFieldStyle(.roundedBorder).disabled(model.running)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                    // coluna direita: opções
                    GroupBox { options.padding(4) }
                        .frame(width: 400).disabled(model.running)
                }

                HStack {
                    Button { startRun() } label: {
                        Label(model.mode == .spider ? L10n.t("Iniciar spider", en: "Start spider", es: "Iniciar spider") : L10n.t("Capturar → PDF + TXT", en: "Capture → PDF + TXT", es: "Capturar → PDF + TXT"), systemImage: "play.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent).disabled(model.running)
                    Button(L10n.t("Parar", en: "Stop", es: "Parar")) { model.stop() }.disabled(!model.running)
                    Text(model.progress).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }

                logView
            }
            .padding(16)
        }
        .onChange(of: delayMin) { v in if delayMax < v { delayMax = v } }
    }

    @ViewBuilder private var inputs: some View {
        switch model.mode {
        case .single:
            VStack(alignment: .leading, spacing: 8) {
                TextField(L10n.t("ID do registo (ex.: F1-004; vazio = AVULSO)", en: "Record ID (e.g. F1-004; empty = AVULSO)", es: "ID del registro (ej.: F1-004; vacío = AVULSO)"), text: $model.singleID)
                TextField("https://…", text: $model.singleURL)
            }
        case .batch:
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.t("Uma linha por item: ID | URL", en: "One line per item: ID | URL", es: "Una línea por ítem: ID | URL")).font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $model.listText)
                    .font(.system(size: 12, design: .monospaced)).frame(height: 118)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.gray.opacity(0.35)))
            }
        case .spider:
            VStack(alignment: .leading, spacing: 8) {
                TextField(L10n.t("https://site/secção (página inicial)", en: "https://site/section (start page)", es: "https://sitio/sección (página inicial)"), text: $model.spiderURL)
                TextField(L10n.t("Prefixo dos IDs (vazio = nome do site)", en: "ID prefix (empty = site name)", es: "Prefijo de IDs (vacío = nombre del sitio)"), text: $model.prefix)
                HStack(spacing: 16) {
                    Stepper(L10n.t("Níveis abaixo: ", en: "Levels deep: ", es: "Niveles: ") + "\(depth)", value: $depth, in: 0...5)
                    Stepper(L10n.t("Máx. páginas: ", en: "Max pages: ", es: "Máx. páginas: ") + "\(maxPages)", value: $maxPages, in: 1...500, step: 5)
                }
                Toggle(L10n.t("Ficar só debaixo da secção inicial", en: "Stay under the starting section", es: "Quedarse bajo la sección inicial"), isOn: $stayUnderPath)
            }
        }
    }

    @ViewBuilder private var options: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(L10n.t("Idioma pedido ao site:", en: "Language asked of the site:", es: "Idioma pedido al sitio:")).font(.callout)
                Picker("", selection: $langCode) { ForEach(WebLanguageOption.all) { Text($0.label).tag($0.code) } }.labelsHidden()
            }
            HStack {
                Text(L10n.t("ou código:", en: "or code:", es: "o código:")).font(.callout)
                TextField("pt-AO", text: $langCustom).textFieldStyle(.roundedBorder).frame(width: 90)
                Text(L10n.t("(só vale se o site tiver essa versão)", en: "(only if the site offers it)", es: "(solo si el sitio la ofrece)")).font(.caption2).foregroundStyle(.secondary)
            }
            if translationAvailable {
                HStack {
                    Text(L10n.t("Traduzir texto para:", en: "Translate text to:", es: "Traducir texto a:")).font(.callout)
                    Picker("", selection: $translateCode) {
                        Text(L10n.t("Não traduzir (original)", en: "Don't translate (original)", es: "No traducir (original)")).tag("")
                        ForEach(WebLanguageOption.all.filter { !$0.code.isEmpty }) { Text($0.label).tag($0.code) }
                    }.labelsHidden()
                }
                Text(L10n.t("Tradução automática no próprio Mac (Apple). O TXT guarda o original e a tradução; o rodapé do PDF indica «Machine translation».",
                            en: "On-device machine translation (Apple). The TXT keeps original and translation; the PDF footer says “Machine translation”.",
                            es: "Traducción automática en el propio Mac (Apple). El TXT guarda original y traducción; el pie del PDF indica «Machine translation»."))
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.mode != .single {
                HStack(spacing: 10) {
                    Text(L10n.t("Pausa (s):", en: "Pause (s):", es: "Pausa (s):")).font(.callout)
                    Stepper("min \(Int(delayMin))", value: $delayMin, in: 1...120)
                    Stepper("max \(Int(delayMax))", value: $delayMax, in: 1...300)
                }
                Toggle(L10n.t("Respeitar robots.txt", en: "Respect robots.txt", es: "Respetar robots.txt"), isOn: $respectRobots).font(.callout)
            }
            HStack {
                Text(L10n.t("Guardar em:", en: "Save to:", es: "Guardar en:")).font(.callout)
                Text(destURL.path).font(.caption).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(L10n.t("Pasta…", en: "Folder…", es: "Carpeta…")) { chooseFolder() }
            }
            HStack {
                Button(L10n.t("Fazer login no site…", en: "Log in to the site…", es: "Iniciar sesión en el sitio…")) { model.openLoginWindow(startURL: currentStartURL) }
                Button(L10n.t("Apagar sessões", en: "Clear sessions", es: "Borrar sesiones")) { Task { await model.clearSession() } }
            }
            Text(L10n.t("O login é feito por ti, uma vez, numa janela do app, e fica guardado. Não lê o Chrome.",
                        en: "You log in once, in an app window, and it stays saved. Chrome is not read.",
                        es: "Haces el login una vez, en una ventana de la app, y queda guardado. No lee Chrome."))
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if model.log.isEmpty {
                        Text(L10n.t("Mesmo formato da extensão Censo · Evidência: PDF A4 (texto selecionável) com rodapé «Retrieved · Record · Page n of N · from URL», TXT com metadados, texto, ligações e SHA-256, e manifesto CSV. Lista e spider criam uma pasta própria, esperam um tempo aleatório entre páginas, respeitam o robots.txt e param se o site começar a recusar pedidos. Respeita os termos de uso de cada site.",
                                    en: "Same format as the Censo · Evidência extension: A4 PDF (selectable text) with “Retrieved · Record · Page n of N · from URL” footer, TXT with metadata, text, links and SHA-256, plus a CSV manifest. List and spider runs create their own folder, wait a random time between pages, honor robots.txt and stop if the site starts refusing requests. Respect each site's terms of use.",
                                    es: "Mismo formato que la extensión Censo · Evidência: PDF A4 (texto seleccionable) con pie «Retrieved · Record · Page n of N · from URL», TXT con metadatos, texto, enlaces y SHA-256, y manifiesto CSV. Lista y spider crean su propia carpeta, esperan un tiempo aleatorio entre páginas, respetan robots.txt y paran si el sitio empieza a rechazar. Respeta los términos de uso de cada sitio."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(model.log) { line in
                        Text(line.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(line.kind == .ok ? Color(red: 0.10, green: 0.48, blue: 0.18) : (line.kind == .err ? Color(red: 0.55, green: 0, blue: 0) : Color.primary))
                            .textSelection(.enabled).id(line.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .background(Color.white).overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.gray.opacity(0.3)))
            .onChange(of: model.log.count) { _ in if let last = model.log.last { proxy.scrollTo(last.id, anchor: .bottom) } }
        }
        .frame(maxWidth: .infinity, minHeight: 90, maxHeight: .infinity)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = L10n.t("Escolher", en: "Choose", es: "Elegir")
        if p.runModal() == .OK, let u = p.url { destPath = u.path }
    }

    private func startRun() {
        var cfg = WebEvidenceConfig(destination: destURL)
        cfg.mode = model.mode
        switch model.mode {
        case .single: cfg.singleID = model.singleID; cfg.urlText = model.singleURL
        case .batch: cfg.urlText = model.listText
        case .spider: cfg.urlText = model.spiderURL; cfg.prefix = model.prefix
        }
        cfg.depth = depth; cfg.maxPages = maxPages; cfg.stayUnderPath = stayUnderPath; cfg.respectRobots = respectRobots
        cfg.delayMin = delayMin; cfg.delayMax = max(delayMin, delayMax)
        let custom = langCustom.trimmingCharacters(in: .whitespaces)
        cfg.languageCode = custom.isEmpty ? langCode : custom
        cfg.translateTo = translationAvailable ? translateCode : ""
        model.start(cfg)
    }
}
