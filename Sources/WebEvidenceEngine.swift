import AppKit
import CryptoKit
import Foundation
import NaturalLanguage
import WebKit
#if canImport(Translation)
import Translation
#endif

// Evidência Web — página(s) → PDF A4 (texto vetorial, rodapé APA) + TXT (metadados, texto, ligações) + manifesto CSV.
// Mesmo formato da extensão «Censo · Evidência». Tudo corre localmente (WKWebView); só comunica com os sites pedidos.

// MARK: - Configuração

enum WebEvidenceMode: String, CaseIterable, Identifiable {
    case single, batch, spider
    var id: String { rawValue }
    var title: String {
        switch self {
        case .single: return L10n.t("Um URL", en: "One URL", es: "Una URL")
        case .batch: return L10n.t("Lista (ID | URL)", en: "List (ID | URL)", es: "Lista (ID | URL)")
        case .spider: return L10n.t("Site (spider)", en: "Site (spider)", es: "Sitio (spider)")
        }
    }
}

struct WebLanguageOption: Identifiable, Hashable {
    let code: String   // "" = automático (idiomas do sistema)
    let label: String
    var id: String { code }

    static var all: [WebLanguageOption] {
        [
            WebLanguageOption(code: "", label: L10n.t("Automático (idioma do sistema)", en: "Automatic (system language)", es: "Automático (idioma del sistema)")),
            WebLanguageOption(code: "pt-PT", label: "Português (Portugal)"),
            WebLanguageOption(code: "pt-BR", label: "Português (Brasil)"),
            WebLanguageOption(code: "en-US", label: "English"),
            WebLanguageOption(code: "es-ES", label: "Español"),
            WebLanguageOption(code: "fr-FR", label: "Français"),
            WebLanguageOption(code: "de-DE", label: "Deutsch"),
            WebLanguageOption(code: "it-IT", label: "Italiano"),
            WebLanguageOption(code: "zh-CN", label: "中文 (简体)"),
            WebLanguageOption(code: "ru-RU", label: "Русский"),
            WebLanguageOption(code: "ar", label: "العربية"),
        ]
    }
}

struct WebEvidenceConfig {
    var mode: WebEvidenceMode = .single
    var singleID: String = ""
    var urlText: String = ""            // single: um URL; batch: linhas «ID | URL»
    var prefix: String = ""             // spider: prefixo dos IDs
    var depth: Int = 1                  // spider: níveis abaixo da página inicial
    var maxPages: Int = 25
    var stayUnderPath: Bool = true
    var respectRobots: Bool = true
    var delayMin: Double = 4
    var delayMax: Double = 9
    var languageCode: String = ""       // "" = automático
    var translateTo: String = ""        // "" = não traduzir; senão código de idioma (tradução local da Apple, macOS 26+)
    var destination: URL
}

// MARK: - Modelos de dados

struct WebEvidenceRow {
    var recordID = "", url = "", canonical = "", title = "", ogTitle = "", site = "", published = ""
    var author = "", lang = "", retrievedISO = "", retrievedHuman = "", pages = 0
    var pdfFile = "", txtFile = "", shaPDF = "", shaTXT = "", status = "OK", error = ""
    var depth: Int? = nil, parent = ""

    static let columns = ["record_id", "url", "canonical_url", "title", "og_title", "site", "published", "author", "lang",
                          "retrieved_iso", "retrieved_human", "pages", "pdf_file", "txt_file", "sha256_pdf", "sha256_txt",
                          "status", "error", "depth", "parent_url"]
    var values: [String] {
        [recordID, url, canonical, title, ogTitle, site, published, author, lang, retrievedISO, retrievedHuman,
         pages == 0 ? "" : String(pages), pdfFile, txtFile, shaPDF, shaTXT, status, error,
         depth.map(String.init) ?? "", parent]
    }
}

private struct PageDump: Decodable {
    struct Link: Decodable { let t: String; let h: String }
    let meta: [String: String]
    let main: String
    let txt: String
    let links: [Link]
}

private struct NavResult {
    var ok: Bool
    var status: Int
    var error: String
}

struct RobotsRules {
    var rules: [(allow: Bool, pattern: String)] = []
    var crawlDelay: Double? = nil

    static func parse(_ text: String) -> RobotsRules {
        var out = RobotsRules()
        var groupAgents: [String] = []
        var inAgentsBlock = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { if line.trimmingCharacters(in: .whitespaces).isEmpty { inAgentsBlock = false }; continue }
            let key = parts[0].lowercased(), val = parts[1]
            if key == "user-agent" {
                if !inAgentsBlock { groupAgents = [] }
                groupAgents.append(val.lowercased()); inAgentsBlock = true
                continue
            }
            inAgentsBlock = false
            guard groupAgents.contains("*") else { continue }
            if key == "disallow" { if !val.isEmpty { out.rules.append((false, val)) } }
            else if key == "allow" { if !val.isEmpty { out.rules.append((true, val)) } }
            else if key == "crawl-delay", let d = Double(val) { out.crawlDelay = d }
        }
        return out
    }

    func allowed(_ pathAndQuery: String) -> Bool {
        var best: (len: Int, allow: Bool)? = nil
        for r in rules where Self.matches(r.pattern, pathAndQuery) {
            let len = r.pattern.count
            if best == nil || len > best!.len || (len == best!.len && r.allow) { best = (len, r.allow) }
        }
        return best?.allow ?? true
    }

    private static func matches(_ pattern: String, _ path: String) -> Bool {
        var re = "^"
        for ch in pattern {
            if ch == "*" { re += ".*" } else if ch == "$" { re += "$" } else { re += NSRegularExpression.escapedPattern(for: String(ch)) }
        }
        return path.range(of: re, options: .regularExpression) != nil
    }
}

// MARK: - Controlador

@MainActor
final class WebEvidenceModel: NSObject, ObservableObject, WKNavigationDelegate {
    static let shared = WebEvidenceModel()
    static let viewW: CGFloat = 1280
    static let viewH: CGFloat = 900
    static let maxHeight: CGFloat = 30000

    struct LogLine: Identifiable { let id = UUID(); let text: String; let kind: Kind; enum Kind { case info, ok, err } }

    @Published var log: [LogLine] = []
    @Published var progress: String = ""
    @Published var running = false
    @Published var showingPage = false
    // estado do formulário
    @Published var mode: WebEvidenceMode = .single
    @Published var singleID = ""
    @Published var singleURL = ""
    @Published var listText = ""
    @Published var spiderURL = ""
    @Published var prefix = ""

    private var web: WKWebView!
    private var hiddenWindow: NSWindow!
    private var navCont: CheckedContinuation<NavResult, Never>?
    private var navTimeout: Task<Void, Never>?
    private var lastStatus = 0
    private var lastMime = ""
    private var task: Task<Void, Never>?
    private var stopRequested = false
    private var acceptLanguage = ""
    private var loginWC: WebLoginWindowController?

    // MARK: setup

    private func ensureWebView() {
        if web != nil { return }
        let cfg = WKWebViewConfiguration()
        cfg.applicationNameForUserAgent = "Version/17.5 Safari/605.1.15"
        cfg.websiteDataStore = WKWebsiteDataStore.default()       // sessão persistente (partilhada com a janela de login)
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: Self.viewW, height: Self.viewH), configuration: cfg)
        web.navigationDelegate = self
        hiddenWindow = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: Self.viewW, height: Self.viewH),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        hiddenWindow.contentView = web
        hiddenWindow.orderBack(nil)
    }

    private func applyLanguage(_ code: String) {
        // cabeçalho Accept-Language + navigator.language(s) coerentes
        var langs: [String] = []
        if code.isEmpty {
            langs = Array(Locale.preferredLanguages.prefix(3))
            if langs.isEmpty { langs = ["en-US"] }
        } else {
            langs = [code]
            if let base = code.split(separator: "-").first, String(base) != code { langs.append(String(base)) }
            if !langs.contains(where: { $0.hasPrefix("en") }) { langs.append("en") }
        }
        acceptLanguage = langs.enumerated().map { i, l in i == 0 ? l : "\(l);q=\(String(format: "%.1f", max(0.3, 1.0 - 0.1 * Double(i))))" }.joined(separator: ",")
        let arr = "[" + langs.map { "\"\($0.split(separator: ";").first.map(String.init) ?? $0)\"" }.joined(separator: ",") + "]"
        let js = "Object.defineProperty(navigator,'languages',{get:()=>\(arr)});Object.defineProperty(navigator,'language',{get:()=>\(arr)[0]});"
        let ucc = web.configuration.userContentController
        ucc.removeAllUserScripts()
        ucc.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }

    // MARK: login

    func openLoginWindow(startURL: String) {
        let trimmed = startURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: trimmed.contains("://") ? trimmed : (trimmed.isEmpty ? "https://www.google.com" : "https://" + trimmed))
        let wc = WebLoginWindowController(url: url)
        loginWC = wc
        wc.show()
    }

    func clearSession() async {
        let store = WKWebsiteDataStore.default()
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        add(L10n.t("Sessões de login apagadas.", en: "Login sessions cleared.", es: "Sesiones de login borradas."), .ok)
    }

    // MARK: log / controlo

    private func add(_ s: String, _ k: LogLine.Kind = .info) {
        log.append(LogLine(text: s, kind: k))
        if log.count > 600 { log.removeFirst(100) }
    }

    func stop() {
        stopRequested = true
        add(L10n.t("Paragem pedida: termina a página atual e para.", en: "Stop requested: finishing current page.", es: "Parada solicitada: termina la página actual."))
    }

    func start(_ config: WebEvidenceConfig) {
        guard !running else { return }
        running = true; stopRequested = false; log = []
        task = Task { [weak self] in
            guard let self else { return }
            await self.runAll(config)
            self.running = false
        }
    }

    /// Execução síncrona para a CLI (--web-evidence): bloqueia até terminar.
    func runBlocking(_ config: WebEvidenceConfig) async {
        running = true; stopRequested = false; log = []
        await runAll(config)
        running = false
    }

    private func sleepCancellable(_ seconds: Double) async {
        var left = seconds
        while left > 0 && !stopRequested {
            let step = min(0.5, left)
            try? await Task.sleep(nanoseconds: UInt64(step * 1_000_000_000))
            left -= step
        }
    }

    // MARK: pipeline

    private struct QueueItem { let id: String; let url: URL; let depth: Int; let parent: String }

    private func runAll(_ cfg: WebEvidenceConfig) async {
        ensureWebView()
        applyLanguage(cfg.languageCode)
        let fm = FileManager.default
        let stamp = Self.timestamp()
        var rows: [WebEvidenceRow] = []
        var skipped: [String] = []
        var outDir = cfg.destination

        // montar fila inicial
        var queue: [QueueItem] = []
        var spiderHost = "", spiderBasePath = "/"
        var prefix = cfg.prefix.trimmingCharacters(in: .whitespaces)
        switch cfg.mode {
        case .single:
            guard let u = Self.parseHTTP(cfg.urlText) else { add(L10n.t("URL inválido.", en: "Invalid URL.", es: "URL inválida."), .err); return }
            queue = [QueueItem(id: Self.safeID(cfg.singleID), url: u, depth: 0, parent: "")]
        case .batch:
            for line in cfg.urlText.split(separator: "\n") where line.contains("|") {
                let parts = line.split(separator: "|", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let u = Self.parseHTTP(parts[1]) { queue.append(QueueItem(id: Self.safeID(parts[0]), url: u, depth: 0, parent: "")) }
            }
            if queue.isEmpty { add(L10n.t("Cola linhas no formato «ID | URL».", en: "Paste lines as “ID | URL”.", es: "Pega líneas con formato «ID | URL»."), .err); return }
            outDir = cfg.destination.appendingPathComponent("evidencia_web_\(stamp.file)", isDirectory: true)
        case .spider:
            guard let u = Self.parseHTTP(cfg.urlText) else { add(L10n.t("URL inicial inválido.", en: "Invalid start URL.", es: "URL inicial inválida."), .err); return }
            spiderHost = Self.bareHost(u)
            spiderBasePath = u.path.isEmpty ? "/" : (u.path.hasSuffix("/") ? u.path : (u.path as NSString).deletingLastPathComponent + "/")
            if prefix.isEmpty { prefix = spiderHost.replacingOccurrences(of: ".", with: "-") }
            prefix = Self.safeID(prefix)
            queue = [QueueItem(id: "\(prefix)-001", url: u, depth: 0, parent: "")]
            outDir = cfg.destination.appendingPathComponent("\(spiderHost)_\(stamp.file)", isDirectory: true)
        }
        do { try fm.createDirectory(at: outDir, withIntermediateDirectories: true) }
        catch { add("Erro ao criar a pasta: \(error.localizedDescription)", .err); return }
        add(L10n.t("Pasta de saída: ", en: "Output folder: ", es: "Carpeta de salida: ") + outDir.path)

        // robots.txt (só no spider/lista com vários sítios; pedido ao próprio site)
        var robotsByHost: [String: RobotsRules] = [:]
        func robots(for u: URL) async -> RobotsRules {
            let key = (u.scheme ?? "https") + "://" + (u.host ?? "")
            if let r = robotsByHost[key] { return r }
            var r = RobotsRules()
            if cfg.respectRobots, let ru = URL(string: key + "/robots.txt") {
                var req = URLRequest(url: ru, timeoutInterval: 10)
                req.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let text = String(data: data, encoding: .utf8) { r = RobotsRules.parse(text) }
            }
            robotsByHost[key] = r
            return r
        }

        var visited = Set<String>([Self.normalize(queue[0].url)])
        var index = 0, captured = 0, consecutiveBlocks = 0
        var seq = 1
        let maxPages = cfg.mode == .spider ? max(1, min(cfg.maxPages, 500)) : queue.count

        while index < queue.count && !stopRequested {
            if cfg.mode == .spider && captured >= maxPages { add(L10n.t("Limite de páginas atingido.", en: "Page limit reached.", es: "Límite de páginas alcanzado.")); break }
            let item = queue[index]; index += 1
            let rb = await robots(for: item.url)
            let pathq = item.url.path.isEmpty ? "/" : item.url.path + (item.url.query.map { "?" + $0 } ?? "")
            if cfg.respectRobots && !rb.allowed(pathq) {
                skipped.append("robots.txt: \(item.url.absoluteString)")
                add("robots.txt \(L10n.t("não permite", en: "disallows", es: "no permite")): \(item.url.absoluteString)")
                continue
            }
            // limitador de velocidade (a partir do 2.º pedido)
            if captured > 0 || index > 1 {
                let lo = max(cfg.delayMin, rb.crawlDelay ?? 0), hi = max(lo, cfg.delayMax)
                var wait = Double.random(in: lo...hi)
                if captured > 0 && captured % 10 == 0 { wait += Double.random(in: 20...45); add(L10n.t("Pausa longa de cortesia…", en: "Longer courtesy pause…", es: "Pausa larga de cortesía…")) }
                progress = L10n.t("A aguardar ", en: "Waiting ", es: "Esperando ") + String(format: "%.0f s", wait) + " · " + item.url.absoluteString
                await sleepCancellable(wait)
                if stopRequested { break }
            }
            progress = "(\(captured + 1)/\(cfg.mode == .spider ? maxPages : queue.count)) \(item.id) · \(item.url.absoluteString)"
            do {
                let result = try await capture(item: item, outDir: outDir, config: cfg)
                consecutiveBlocks = 0
                rows.append(result.row); captured += 1
                add("OK    \(item.id) (\(result.row.pages) pág.) \(item.url.absoluteString)", .ok)
                try? writeManifest(rows, outDir: outDir, stamp: stamp.file)       // gravado a cada página (resistente a interrupções)
                if cfg.mode == .spider && item.depth < cfg.depth {
                    var added = 0
                    for l in result.links {
                        guard let u = URL(string: l), let n = Self.crawlable(u) else { continue }
                        if Self.bareHost(u) != spiderHost { continue }
                        if cfg.stayUnderPath && !(u.path.isEmpty ? "/" : u.path).hasPrefix(spiderBasePath) { continue }
                        if Self.isFileLink(u) { let s = "ficheiro: \(u.absoluteString)"; if !skipped.contains(s) { skipped.append(s) }; continue }
                        if visited.insert(n).inserted {
                            seq += 1
                            queue.append(QueueItem(id: "\(prefix)-\(String(format: "%03d", seq))", url: u, depth: item.depth + 1, parent: item.url.absoluteString))
                            added += 1
                        }
                    }
                    if added > 0 { add("      +\(added) \(L10n.t("ligações novas (nível", en: "new links (level", es: "enlaces nuevos (nivel")) \(item.depth + 1))") }
                }
            } catch let e as CaptureError {
                var r = WebEvidenceRow(); r.recordID = item.id; r.url = item.url.absoluteString; r.status = "ERRO"; r.error = e.message
                let t = Self.timestamp(); r.retrievedISO = t.iso; r.retrievedHuman = t.human
                r.depth = cfg.mode == .spider ? item.depth : nil; r.parent = item.parent
                rows.append(r)
                add("ERRO  \(item.id) :: \(e.message)", .err)
                try? writeManifest(rows, outDir: outDir, stamp: stamp.file)
                if e.blocked {
                    consecutiveBlocks += 1
                    if consecutiveBlocks >= 2 {
                        add(L10n.t("O site parece estar a bloquear pedidos automáticos. A parar. Aumenta as pausas, ou abre o site na janela de login para resolver a verificação manualmente e tenta de novo.",
                                   en: "The site seems to be blocking automated requests. Stopping. Increase the delays, or open the site in the login window to pass the check manually and retry.",
                                   es: "El sitio parece bloquear solicitudes automáticas. Deteniendo. Aumenta las pausas o abre el sitio en la ventana de login para resolver la verificación manualmente."), .err)
                        break
                    }
                    await sleepCancellable(60)
                } else { consecutiveBlocks = 0 }
            } catch {
                add("ERRO  \(item.id) :: \(error.localizedDescription)", .err)
            }
        }

        // relatório
        let nOK = rows.filter { $0.status == "OK" }.count
        let report = "EVIDÊNCIA WEB · \(stamp.human)\nModo: \(cfg.mode.rawValue) · Itens com PDF+TXT: \(nOK) · Erros: \(rows.count - nOK)" +
            (stopRequested ? " · INTERROMPIDO" : "") +
            (cfg.mode == .spider ? "\nSite: \(spiderHost) · Profundidade: \(cfg.depth) · Máx. páginas: \(maxPages) · Pausas: \(Int(cfg.delayMin))–\(Int(cfg.delayMax)) s · robots.txt: \(cfg.respectRobots ? "respeitado" : "ignorado pelo utilizador")" : "") +
            "\nIdioma pedido: \(acceptLanguage)\n\n" +
            rows.map { $0.status == "OK" ? "OK    \($0.recordID) (\($0.pages) pág.) \($0.url)" : "ERRO  \($0.recordID) :: \($0.error) :: \($0.url)" }.joined(separator: "\n") +
            (skipped.isEmpty ? "" : "\n\nIGNORADOS (\(skipped.count)):\n" + skipped.joined(separator: "\n")) + "\n"
        try? report.write(to: outDir.appendingPathComponent("RELATORIO_\(stamp.file).txt"), atomically: true, encoding: .utf8)
        progress = L10n.t("Concluído: ", en: "Done: ", es: "Terminado: ") + "\(nOK) PDF+TXT · \(rows.count - nOK) " + L10n.t("erros", en: "errors", es: "errores")
        add(progress, nOK > 0 ? .ok : .err)
        NSWorkspace.shared.activateFileViewerSelecting([outDir])
    }

    // MARK: captura de uma página

    private struct CaptureError: Error { let message: String; var blocked = false }

    private func capture(item: QueueItem, outDir: URL, config: WebEvidenceConfig) async throws -> (row: WebEvidenceRow, links: [String]) {
        // 1) carregar (com recuo se 429/503)
        var nav = await load(item.url)
        if nav.status == 429 || nav.status == 503 {
            add(L10n.t("Servidor pediu abrandamento (HTTP \(nav.status)). Espera 60 s e tenta de novo…", en: "Server asked to slow down (HTTP \(nav.status)). Waiting 60 s and retrying…", es: "El servidor pidió reducir la velocidad (HTTP \(nav.status)). Esperando 60 s…"))
            await sleepCancellable(60)
            nav = await load(item.url)
        }
        if nav.status == 429 || nav.status == 503 || nav.status == 403 { throw CaptureError(message: "HTTP \(nav.status)", blocked: true) }
        if !nav.ok { throw CaptureError(message: nav.error.isEmpty ? "falha ao carregar" : nav.error) }
        if nav.status >= 400 { throw CaptureError(message: "HTTP \(nav.status)") }
        await sleepCancellable(1.5)
        let title = (try? await web.evaluateJavaScript("document.title")) as? String ?? ""
        if ["just a moment", "attention required", "access denied", "verify you are human", "are you a robot"].contains(where: { title.lowercased().contains($0) }) {
            throw CaptureError(message: "verificação anti-robô na página («\(title)»)", blocked: true)
        }

        // 2) aquecimento: percorre a página (imagens «lazy»), espera imagens, mede a altura final
        var h = await warmUp()

        // 3) texto original → (tradução local opcional) → PDF vetorial de página única → paginação A4 com rodapé
        let dump = await pageDump()                       // texto ORIGINAL (antes de qualquer tradução)
        var translationNote = ""
        var dumpTranslated: PageDump? = nil
        if !config.translateTo.isEmpty {
            if #available(macOS 26.0, *) {
                if let note = await translatePage(to: config.translateTo) {
                    translationNote = note
                    dumpTranslated = await pageDump()
                    h = await warmUp()                // o texto mudou de tamanho: voltar a percorrer a página (repinta imagens)
                }
            } else {
                add(L10n.t("Tradução local requer macOS 26 ou superior — a capturar no idioma original.", en: "Local translation needs macOS 26 or later — capturing in the original language.", es: "La traducción local requiere macOS 26 o superior — se captura en el idioma original."))
            }
        }
        web.frame = NSRect(x: 0, y: 0, width: Self.viewW, height: h)
        await sleepCancellable(0.6)
        let pcfg = WKPDFConfiguration(); pcfg.rect = CGRect(x: 0, y: 0, width: Self.viewW, height: h)
        let tall: Data
        do { tall = try await web.pdf(configuration: pcfg) } catch { web.frame = NSRect(x: 0, y: 0, width: Self.viewW, height: Self.viewH); throw CaptureError(message: "PDF: \(error.localizedDescription)") }
        web.frame = NSRect(x: 0, y: 0, width: Self.viewW, height: Self.viewH)

        let t = Self.timestamp()
        let finalURL = web.url?.absoluteString ?? item.url.absoluteString
        guard let (pdfData, nPages) = Self.paginate(tall: tall, rid: item.id, url: item.url.absoluteString, human: t.human, note: translationNote.isEmpty ? "" : "Machine translation \(translationNote)") else {
            throw CaptureError(message: "não foi possível paginar o PDF")
        }
        let sha = Self.sha256(pdfData)
        var base = "\(item.id)_\(t.file)"
        var k = 2
        while FileManager.default.fileExists(atPath: outDir.appendingPathComponent(base + ".pdf").path) { base = "\(item.id)_\(t.file)_\(k)"; k += 1 }
        let pdfFile = base + ".pdf", txtFile = base + ".txt"
        let mt = dump?.meta ?? [:]
        let sidecar = Self.sidecar(rid: item.id, url: item.url.absoluteString, finalURL: finalURL, t: t, dump: dump, pdfFile: pdfFile, pdfSha: sha, pages: nPages, acceptLanguage: acceptLanguage, translationNote: translationNote, translated: dumpTranslated)
        let txtData = Data(sidecar.utf8)
        do {
            try txtData.write(to: outDir.appendingPathComponent(txtFile))
            try pdfData.write(to: outDir.appendingPathComponent(pdfFile))
        } catch { throw CaptureError(message: "gravar: \(error.localizedDescription)") }

        var row = WebEvidenceRow()
        row.recordID = item.id; row.url = item.url.absoluteString; row.canonical = mt["canonical"] ?? ""
        row.title = mt["title"] ?? ""; row.ogTitle = mt["og_title"] ?? ""; row.site = mt["site"] ?? ""
        row.published = mt["published"] ?? ""; row.author = mt["author"] ?? ""; row.lang = mt["lang"] ?? ""
        row.retrievedISO = t.iso; row.retrievedHuman = t.human; row.pages = nPages
        row.pdfFile = pdfFile; row.txtFile = txtFile; row.shaPDF = sha; row.shaTXT = Self.sha256(txtData)
        row.depth = config.mode == .spider ? item.depth : nil; row.parent = item.parent
        return (row, (dump?.links ?? []).map { $0.h })
    }

    /// Percorre a página de cima a baixo (imagens «lazy», animações de entrada), espera pelas imagens e devolve a altura final.
    private func warmUp() async -> CGFloat {
        var h = await pageHeight()
        var y: CGFloat = 0
        while y < min(h, Self.maxHeight) && !stopRequested {
            _ = try? await web.evaluateJavaScript("window.scrollTo({top:\(Int(y)),left:0,behavior:'instant'})")
            await sleepCancellable(0.25)
            h = await pageHeight()
            y += Self.viewH * 0.8
        }
        _ = try? await web.evaluateJavaScript("window.scrollTo({top:0,left:0,behavior:'instant'})")
        for _ in 0..<10 {
            let ready = (try? await web.evaluateJavaScript("Array.from(document.images).every(i=>i.complete)")) as? Bool ?? true
            if ready { break }
            await sleepCancellable(0.5)
        }
        await sleepCancellable(0.5)
        return min(await pageHeight(), Self.maxHeight)
    }

    private func pageHeight() async -> CGFloat {
        let v = try? await web.evaluateJavaScript("Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)")
        if let d = v as? Double { return CGFloat(d) }
        if let i = v as? Int { return CGFloat(i) }
        return Self.viewH
    }

    // MARK: tradução local (Apple Translation, macOS 26+)

    @available(macOS 26.0, *)
    private func translatePage(to code: String) async -> String? {
        let collectJS = #"""
        (() => { const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, { acceptNode: n => {
            const p = n.parentElement; if (!p) return NodeFilter.FILTER_REJECT;
            if (['SCRIPT','STYLE','NOSCRIPT','TEXTAREA','CODE'].includes(p.tagName)) return NodeFilter.FILTER_REJECT;
            return /\p{L}/u.test(n.nodeValue) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_REJECT; } });
          window.__censoNodes = []; const out = []; let n;
          while ((n = w.nextNode())) { window.__censoNodes.push(n); out.push(n.nodeValue); }
          out.push(document.title || ''); return JSON.stringify(out); })()
        """#
        guard let raw = try? await web.evaluateJavaScript(collectJS) as? String,
              let data = raw.data(using: .utf8), let texts = try? JSONDecoder().decode([String].self, from: data), texts.count > 1 else {
            add(L10n.t("Tradução: sem texto para traduzir.", en: "Translation: no text to translate.", es: "Traducción: sin texto para traducir."))
            return nil
        }
        let sample = String(texts.joined(separator: " ").prefix(6000))
        let rec = NLLanguageRecognizer(); rec.processString(sample)
        guard let dom = rec.dominantLanguage else { return nil }
        let src = Locale.Language(identifier: dom.rawValue)
        let tgt = Locale.Language(identifier: code)
        if src.languageCode == tgt.languageCode && (tgt.region == nil || src.region == tgt.region) {
            add(L10n.t("Tradução: a página já está em \(dom.rawValue); não foi necessário traduzir.", en: "Translation: page is already in \(dom.rawValue); nothing to translate.", es: "Traducción: la página ya está en \(dom.rawValue)."))
            return nil
        }
        let status = await LanguageAvailability().status(from: src, to: tgt)
        guard status == .installed else {
            add(L10n.t("Tradução \(dom.rawValue)→\(code) indisponível (\(status == .supported ? "pacote de idioma não instalado" : "par não suportado")). Instala em Ajustes do Sistema → Geral → Idioma e região → Idiomas de tradução. A capturar no idioma original.",
                       en: "Translation \(dom.rawValue)→\(code) unavailable (\(status == .supported ? "language pack not installed" : "pair not supported")). Install it in System Settings → General → Language & Region → Translation Languages. Capturing original language.",
                       es: "Traducción \(dom.rawValue)→\(code) no disponible. Instálala en Ajustes del Sistema → General → Idioma y región → Idiomas de traducción."), .err)
            return nil
        }
        add(L10n.t("A traduzir \(texts.count) blocos de texto (\(dom.rawValue) → \(code)), no próprio Mac…", en: "Translating \(texts.count) text blocks (\(dom.rawValue) → \(code)) on this Mac…", es: "Traduciendo \(texts.count) bloques de texto (\(dom.rawValue) → \(code)) en este Mac…"))
        let session = TranslationSession(installedSource: src, target: tgt)
        var results = [String](repeating: "", count: texts.count)
        var done = 0
        while done < texts.count && !stopRequested {
            let end = min(done + 80, texts.count)
            var reqs: [TranslationSession.Request] = []
            for i in done..<end {
                let core = texts[i].trimmingCharacters(in: .whitespacesAndNewlines)
                reqs.append(TranslationSession.Request(sourceText: core.isEmpty ? " " : core, clientIdentifier: String(i)))
            }
            do {
                for r in try await session.translations(from: reqs) {
                    if let id = r.clientIdentifier, let i = Int(id) {
                        let orig = texts[i]
                        let lead = String(orig.prefix(while: { $0.isWhitespace })), trail = String(orig.reversed().prefix(while: { $0.isWhitespace }).reversed())
                        results[i] = lead + r.targetText + trail
                    }
                }
            } catch {
                add("Tradução: \(error.localizedDescription)", .err)
                return nil
            }
            done = end
        }
        let payload = results.enumerated().map { [$0.offset, $0.element] as [Any] }
        guard let pd = try? JSONSerialization.data(withJSONObject: payload), let pj = String(data: pd, encoding: .utf8) else { return nil }
        let applyJS = "(() => { const a = \(pj); const nodes = window.__censoNodes || []; a.forEach(([i, t]) => { if (i < nodes.length) nodes[i].nodeValue = t; else document.title = t; }); return nodes.length; })()"
        _ = try? await web.evaluateJavaScript(applyJS)
        await sleepCancellable(0.8)
        return "\(dom.rawValue)→\(code)"
    }

    // MARK: navegação

    private func load(_ url: URL) async -> NavResult {
        lastStatus = 0; lastMime = ""
        var req = URLRequest(url: url, timeoutInterval: 40)
        req.setValue(acceptLanguage, forHTTPHeaderField: "Accept-Language")
        return await withCheckedContinuation { cont in
            navCont = cont
            navTimeout?.cancel()
            navTimeout = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if !Task.isCancelled { self?.finishNav(NavResult(ok: false, status: self?.lastStatus ?? 0, error: "tempo esgotado ao carregar")) }
            }
            web.load(req)
        }
    }

    private func finishNav(_ r: NavResult) {
        navTimeout?.cancel()
        guard let c = navCont else { return }
        navCont = nil
        c.resume(returning: r)
    }

    nonisolated func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let isMain = navigationResponse.isForMainFrame
        let status = (navigationResponse.response as? HTTPURLResponse)?.statusCode ?? 0
        let mime = navigationResponse.response.mimeType ?? ""
        Task { @MainActor in if isMain { self.lastStatus = status; self.lastMime = mime } }
        decisionHandler(.allow)
    }
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.finishNav(NavResult(ok: true, status: self.lastStatus, error: "")) }
    }
    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finishNav(NavResult(ok: false, status: self.lastStatus, error: error.localizedDescription)) }
    }
    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.finishNav(NavResult(ok: false, status: self.lastStatus, error: error.localizedDescription)) }
    }

    // MARK: texto + metadados

    private func pageDump() async -> PageDump? {
        guard let s = try? await web.evaluateJavaScript(Self.dumpJS) as? String, let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PageDump.self, from: d)
    }

    private static let dumpJS = #"""
    JSON.stringify((() => {
      const q = s => document.querySelector(s);
      const m = sel => { const el = q(sel); return el ? (el.getAttribute('content') || '').trim() : ''; };
      const meta = {
        title: document.title || '',
        og_title: m('meta[property="og:title"]') || m('meta[name="title"]') || m('meta[name="twitter:title"]'),
        site: m('meta[property="og:site_name"]') || m('meta[name="application-name"]'),
        description: m('meta[property="og:description"]') || m('meta[name="description"]'),
        published: m('meta[property="article:published_time"]') || m('meta[name="pubdate"]') || m('meta[name="publishdate"]') ||
                   m('meta[name="date"]') || m('meta[name="dc.date"]') || m('meta[name="DC.date.issued"]') ||
                   m('meta[itemprop="datePublished"]') || m('meta[name="parsely-pub-date"]') ||
                   (q('time[datetime]') ? (q('time[datetime]').getAttribute('datetime') || '') : ''),
        modified: m('meta[property="article:modified_time"]') || m('meta[itemprop="dateModified"]'),
        author: m('meta[name="author"]') || m('meta[property="article:author"]') || m('meta[name="dc.creator"]') || m('meta[name="parsely-author"]'),
        canonical: q('link[rel="canonical"]') ? q('link[rel="canonical"]').href : '',
        lang: document.documentElement.lang || m('meta[http-equiv="content-language"]') || ''
      };
      try {
        document.querySelectorAll('script[type="application/ld+json"]').forEach(s => {
          let j; try { j = JSON.parse(s.textContent); } catch (e) { return; }
          const arr = Array.isArray(j) ? j : (j && j['@graph'] ? j['@graph'] : [j]);
          arr.forEach(o => {
            if (!o || typeof o !== 'object') return;
            if (!meta.published && o.datePublished) meta.published = String(o.datePublished);
            if (!meta.modified && o.dateModified) meta.modified = String(o.dateModified);
            if (!meta.author && o.author) { const a = Array.isArray(o.author) ? o.author[0] : o.author; meta.author = typeof a === 'string' ? a : ((a && a.name) || ''); }
            if (!meta.og_title && o.headline) meta.og_title = String(o.headline);
            if (!meta.site && o.publisher && o.publisher.name) meta.site = String(o.publisher.name);
          });
        });
      } catch (e) {}
      Object.keys(meta).forEach(k => { meta[k] = String(meta[k] || '').replace(/\s+/g, ' ').trim(); });
      let main = '';
      try {
        const pref = Array.from(document.querySelectorAll('article, main, [role="main"], [itemprop="articleBody"]'));
        let best = null, bestLen = 0;
        if (pref.length) { pref.forEach(el => { const l = (el.innerText || '').trim().length; if (l > bestLen) { bestLen = l; best = el; } }); }
        else {
          const scores = new Map();
          document.querySelectorAll('p').forEach(p => { const len = (p.innerText || '').trim().length; if (len < 40) return; const par = p.parentElement; if (!par) return; scores.set(par, (scores.get(par) || 0) + len); });
          scores.forEach((len, el) => { if (len > bestLen) { bestLen = len; best = el; } });
        }
        if (best && bestLen > 300) main = best.innerText || '';
      } catch (e) {}
      return { meta, main, txt: document.body ? document.body.innerText : '',
        links: Array.from(document.querySelectorAll('a[href]')).map(a => ({ t: (a.textContent || '').trim().replace(/\s+/g, ' '), h: a.href })).filter(x => x.t && x.h.startsWith('http')) };
    })())
    """#

    // MARK: sidecar / manifesto

    private static func sidecar(rid: String, url: String, finalURL: String, t: (human: String, iso: String, file: String), dump: PageDump?, pdfFile: String, pdfSha: String, pages: Int, acceptLanguage: String, translationNote: String, translated: PageDump?) -> String {
        let mt = dump?.meta ?? [:]
        let head = [
            "RECORD: \(rid)",
            "RETRIEVED: \(t.human)",
            "RETRIEVED_ISO: \(t.iso)",
            "URL: \(url)",
            "CANONICAL: \(mt["canonical"] ?? "")",
            "TITLE: \(mt["title"] ?? "")",
            "OG_TITLE: \(mt["og_title"] ?? "")",
            "SITE: \(mt["site"] ?? "")",
            "PUBLISHED: \(mt["published"] ?? "")",
            "MODIFIED: \(mt["modified"] ?? "")",
            "AUTHOR: \(mt["author"] ?? "")",
            "LANG: \(mt["lang"] ?? "")",
            "ACCEPT_LANGUAGE: \(acceptLanguage)",
            "TRANSLATION: " + (translationNote.isEmpty ? "none (original language)" : "\(translationNote) — Apple Translation, on-device machine translation; PDF shows the translated text, MAIN TEXT / PAGE TEXT below are the ORIGINAL"),
            "DESCRIPTION: \(mt["description"] ?? "")",
            "PDF_FILE: \(pdfFile)",
            "PDF_SHA256: \(pdfSha)",
            "PDF_PAGES: \(pages)",
            "TOOL: Evidência Web — SOTAO57 macOS Tools v\(L10n.appVersion) (WKWebView, local; formato Censo · Evidência)",
            "AUTHOR_TOOL: Fernando Paulo Lopes Amorim (ORCID 0000-0003-1646-5366), CICANT / MeLCi Lab, Universidade Lusófona",
            "SOURCE: https://github.com/fplamorim/sotao57-macos-tools",
        ].joined(separator: "\n")
        let main = (dump?.main ?? "").isEmpty ? "(não identificado — usar PAGE TEXT)" : dump!.main
        let links = (dump?.links ?? []).map { "\($0.t) | \($0.h)" }.joined(separator: "\n")
        var extra = ""
        if let tr = translated {
            let tmain = tr.main.isEmpty ? "(não identificado — usar PAGE TEXT TRANSLATED)" : tr.main
            extra = "\n===== MAIN TEXT TRANSLATED (\(translationNote)) =====\n\(tmain)\n\n===== PAGE TEXT TRANSLATED (\(translationNote)) =====\n\(tr.txt)\n"
        }
        return "\(head)\n\n===== MAIN TEXT =====\n\(main)\n\n===== PAGE TEXT =====\n\(dump?.txt ?? "")\n\(extra)\n===== LINKS =====\n\(links)\n"
    }

    private func writeManifest(_ rows: [WebEvidenceRow], outDir: URL, stamp: String) throws {
        func esc(_ s: String) -> String { s.contains(where: { "\",\r\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        let csv = "\u{FEFF}" + WebEvidenceRow.columns.joined(separator: ",") + "\r\n" +
            rows.map { $0.values.map(esc).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        try csv.write(to: outDir.appendingPathComponent("MANIFESTO_evidencia_web_\(stamp).csv"), atomically: true, encoding: .utf8)
    }

    // MARK: utilitários

    static func sha256(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    static func timestamp(_ d: Date = Date()) -> (human: String, iso: String, file: String) {
        let cal = Calendar.current
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        let off = TimeZone.current.secondsFromGMT(for: d) / 60
        let sign = off >= 0 ? "+" : "-", a = abs(off), oh = a / 60, om = a % 60
        let utc = "UTC\(sign)\(oh)" + (om != 0 ? ":" + String(format: "%02d", om) : "")
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMMM"
        let p = { (n: Int?) in String(format: "%02d", n ?? 0) }
        let day = "\(c.year ?? 0)-\(p(c.month))-\(p(c.day))"
        return ("\(f.string(from: d)) \(c.day ?? 0), \(c.year ?? 0), \(p(c.hour)):\(p(c.minute)):\(p(c.second)) (\(utc))",
                "\(day)T\(p(c.hour)):\(p(c.minute)):\(p(c.second))\(sign)\(p(oh)):\(p(om))",
                "\(day)_\(p(c.hour))h\(p(c.minute))")
    }

    static func safeID(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = String(t.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" ? $0 : "_" })
        return cleaned.isEmpty ? "AVULSO" : cleaned
    }

    static func parseHTTP(_ s: String) -> URL? {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return nil }
        if !t.contains("://") { t = "https://" + t }
        guard let u = URL(string: t), let sc = u.scheme?.lowercased(), sc == "http" || sc == "https", let h = u.host, !h.isEmpty else { return nil }
        return u
    }

    static func bareHost(_ u: URL) -> String {
        let h = (u.host ?? "").lowercased()
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// chave de deduplicação: sem fragmento, host em minúsculas, sem «/» final
    static func normalize(_ u: URL) -> String {
        var c = URLComponents(url: u, resolvingAgainstBaseURL: false)
        c?.fragment = nil
        let sc = c?.scheme?.lowercased(), ho = c?.host?.lowercased()
        c?.scheme = sc; c?.host = ho
        var s = c?.string ?? u.absoluteString
        if s.hasSuffix("/") { s.removeLast() }
        return s
    }

    static func crawlable(_ u: URL) -> String? {
        guard let sc = u.scheme?.lowercased(), sc == "http" || sc == "https" else { return nil }
        return normalize(u)
    }

    static func isFileLink(_ u: URL) -> Bool {
        let ext = u.pathExtension.lowercased()
        return ["pdf", "jpg", "jpeg", "png", "gif", "webp", "svg", "zip", "rar", "7z", "mp3", "mp4", "mov", "avi", "mkv", "doc", "docx",
                "xls", "xlsx", "ppt", "pptx", "css", "js", "xml", "json", "ico", "rss", "dmg", "exe"].contains(ext)
    }

    // MARK: PDF A4 com rodapé e quebras que não cortam linhas

    static func paginate(tall: Data, rid: String, url: String, human: String, note: String = "") -> (Data, Int)? {
        guard let prov = CGDataProvider(data: tall as CFData), let src = CGPDFDocument(prov), let page = src.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let W = box.width, H = box.height
        guard W > 0, H > 0 else { return nil }

        // A4 em pontos; margens e rodapé como na extensão (8 mm / 12 mm)
        let mm: CGFloat = 72.0 / 25.4
        let pageW: CGFloat = 210 * mm, pageH: CGFloat = 297 * mm, margin: CGFloat = 8 * mm, footerH: CGFloat = 12 * mm
        let usableW = pageW - 2 * margin, usableH = pageH - margin - footerH
        let scale = usableW / W
        let slicePts = usableH / scale

        // raster em cinzento para procurar faixas em branco
        let rs: CGFloat = min(1.0, 1280.0 / W)
        let rw = max(1, Int(W * rs)), rh = max(1, Int(H * rs))
        var gray = [UInt8](repeating: 255, count: rw * rh)
        gray.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(data: ptr.baseAddress, width: rw, height: rh, bitsPerComponent: 8, bytesPerRow: rw,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: rw, height: rh))
            ctx.scaleBy(x: rs, y: rs); ctx.translateBy(x: -box.minX, y: -box.minY)
            ctx.drawPDFPage(page)
        }
        let slicePx = max(50, Int(slicePts * rs))

        var segs: [(Int, Int)] = []
        var pos = 0
        while pos < rh {
            let end = max(pos + 1, findBreak(gray: gray, w: rw, h: rh, pos: pos, slicePx: slicePx))
            segs.append((pos, end)); pos = end
        }
        if segs.isEmpty { segs = [(0, rh)] }

        let out = NSMutableData()
        guard let consumer = CGDataConsumer(data: out) else { return nil }
        var mediaBox = CGRect(x: 0, y: 0, width: pageW, height: pageH)
        let aux: [CFString: Any] = [kCGPDFContextTitle: "Evidence \(rid)", kCGPDFContextAuthor: "SOTAO57 macOS Tools — Evidência Web", kCGPDFContextCreator: "SOTAO57 macOS Tools"]
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, aux as CFDictionary) else { return nil }
        let u = url.count > 150 ? String(url.prefix(147)) + "…" : url
        let n = segs.count
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 7.5), .foregroundColor: NSColor(white: 0.24, alpha: 1)]
        let para = NSMutableParagraphStyle(); para.lineBreakMode = .byTruncatingTail
        var attrsURL = attrs; attrsURL[.paragraphStyle] = para

        for (i, seg) in segs.enumerated() {
            ctx.beginPDFPage(nil)
            ctx.setFillColor(gray: 1, alpha: 1); ctx.fill(mediaBox)
            let y0 = CGFloat(seg.0) / rs, y1 = min(H, CGFloat(seg.1) / rs)
            let segH = (y1 - y0) * scale
            let dstTop = pageH - margin
            ctx.saveGState()
            ctx.clip(to: CGRect(x: margin, y: dstTop - segH, width: usableW, height: segH))
            ctx.translateBy(x: margin - box.minX * scale, y: dstTop - (H - y0) * scale - box.minY * scale)
            ctx.scaleBy(x: scale, y: scale)
            ctx.drawPDFPage(page)
            ctx.restoreGState()

            ctx.setStrokeColor(CGColor(red: 1.0 / 255, green: 22.0 / 255, blue: 87.0 / 255, alpha: 1)); ctx.setLineWidth(0.85)
            ctx.move(to: CGPoint(x: margin, y: footerH)); ctx.addLine(to: CGPoint(x: pageW - margin, y: footerH)); ctx.strokePath()
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            ("Retrieved \(human)  ·  Record \(rid)  ·  Page \(i + 1) of \(n)" + (note.isEmpty ? "" : "  ·  \(note)") as NSString).draw(at: NSPoint(x: margin, y: footerH - 4 * mm - 6), withAttributes: attrs)
            ("from \(u)" as NSString).draw(in: NSRect(x: margin, y: footerH - 8 * mm - 6, width: usableW, height: 10), withAttributes: attrsURL)
            NSGraphicsContext.restoreGraphicsState()
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return (out as Data, n)
    }

    /// Procura, na zona final da página, a faixa de linhas «em branco» (≤4 transições de cor) mais próxima do fundo e corta a meio.
    /// Sem faixa em branco (texto muito apertado, fotos), corta na linha menos «ocupada» da zona, em vez de a meio de uma linha de texto.
    private static func findBreak(gray: [UInt8], w: Int, h: Int, pos: Int, slicePx: Int) -> Int {
        if h - pos <= slicePx { return h }
        let ideal = pos + slicePx
        let win = min(Int(Double(slicePx) * 0.35), ideal - pos - 1)
        if win < 4 { return ideal }
        let y0 = ideal - win
        let minRun = 2
        var run = 0
        var bestRow = win - 1, bestTrans = Int.max
        for r in stride(from: win - 1, through: 0, by: -1) {
            let o = (y0 + r) * w
            var trans = 0
            var prev = Int(gray[o])
            for x in 1..<w {
                let c = Int(gray[o + x])
                if abs(c - prev) > 24 { trans += 1 }
                prev = c
            }
            if trans < bestTrans { bestTrans = trans; bestRow = r }
            if trans <= 4 {
                run += 1
                if run >= minRun { return y0 + r + run / 2 + 1 }
            } else { run = 0 }
        }
        return y0 + bestRow + 1
    }
}
