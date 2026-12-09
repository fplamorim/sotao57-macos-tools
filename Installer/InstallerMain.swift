import AppKit
import Foundation
import SwiftUI

// MARK: - Localization

enum IL10n {
    enum Lang { case pt, en, es }

    static let current: Lang = {
        let code = (Locale.preferredLanguages.first ?? "pt").lowercased()
        if code.hasPrefix("es") { return .es }
        if code.hasPrefix("en") { return .en }
        return .pt
    }()

    static func t(_ pt: String, en: String, es: String) -> String {
        switch current {
        case .pt: return pt
        case .en: return en
        case .es: return es
        }
    }
}

// MARK: - Models

enum InstallerStep: Int, CaseIterable {
    case welcomeCheck = 0
    case license = 1
    case installApp = 2
    case dependencies = 3
    case summary = 4

    var title: String {
        switch self {
        case .welcomeCheck: return IL10n.t("1. Verificação", en: "1. System Check", es: "1. Verificación")
        case .license: return IL10n.t("2. Licença", en: "2. License", es: "2. Licencia")
        case .installApp: return IL10n.t("3. Instalar App", en: "3. Install App", es: "3. Instalar App")
        case .dependencies: return IL10n.t("4. Motores", en: "4. Engines", es: "4. Motores")
        case .summary: return IL10n.t("5. Concluir", en: "5. Finish", es: "5. Finalizar")
        }
    }
}

struct CheckItem: Identifiable {
    let id = UUID()
    let name: String
    let detail: String
    let ok: Bool
}

struct DepStatus: Identifiable {
    let id: String
    let name: String
    let purpose: String
    let installed: Bool
    let isCask: Bool
}

struct DMGInfo {
    let mountPoint: String
    let imagePath: String?
}

// MARK: - ViewModel

final class InstallerViewModel: ObservableObject {
    static let shared = InstallerViewModel()
    @Published var step: InstallerStep = .welcomeCheck
    @Published var systemChecks: [CheckItem] = []
    @Published var canInstallFromChecks = false

    @Published var licenseText: String = ""
    @Published var licenseAccepted = false

    @Published var isInstallingApp = false
    @Published var appInstalled = false
    @Published var installLogs: [String] = []
    @Published var installError: String?

    @Published var hasBrew = false
    @Published var deps: [DepStatus] = []
    @Published var isInstallingDeps = false
    @Published var depLogs: [String] = []
    @Published var depError: String?

    @Published var launchAfterFinish = true
    @Published var dmgInfo: DMGInfo?

    let targetAppPath = "/Applications/SOTAO57 macOS Tools.app"
    let brandBlue = Color(red: 0.12, green: 0.34, blue: 0.72)

    init() {
        loadLicense()
        detectDMG()
        runSystemChecks()
        refreshDeps()
    }

    private func payloadAppURL() -> URL? {
        let dmgDir = Bundle.main.bundleURL.deletingLastPathComponent()
        let hiddenPayload = dmgDir.appendingPathComponent(".payload/SOTAO57 macOS Tools.app")
        if FileManager.default.fileExists(atPath: hiddenPayload.path) {
            return hiddenPayload
        }
        let sibling = dmgDir.appendingPathComponent("SOTAO57 macOS Tools.app")
        if FileManager.default.fileExists(atPath: sibling.path) {
            return sibling
        }
        if let res = Bundle.main.resourceURL?.appendingPathComponent("SOTAO57 macOS Tools.app"),
           FileManager.default.fileExists(atPath: res.path) {
            return res
        }
        // O macOS pode correr o instalador «translocado» (AppTranslocation), fora do volume do DMG:
        // nesse caso procura o pacote nos volumes montados.
        let vols = (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []
        for v in vols.sorted() where v.hasPrefix("SOTAO57") {
            for rel in [".payload/SOTAO57 macOS Tools.app", "SOTAO57 macOS Tools.app"] {
                let path = "/Volumes/\(v)/\(rel)"
                if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
            }
        }
        return nil
    }

    private func loadLicense() {
        let dmgDir = Bundle.main.bundleURL.deletingLastPathComponent()
        let volLic = ((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? []).sorted()
            .filter { $0.hasPrefix("SOTAO57") }.map { URL(fileURLWithPath: "/Volumes/\($0)/LICENSE.txt") }
        for candidate in volLic + [
            dmgDir.appendingPathComponent("LICENSE.txt"),
            dmgDir.appendingPathComponent("LICENSE"),
            Bundle.main.resourceURL?.appendingPathComponent("LICENSE.txt"),
        ].compactMap({ $0 }) {
            if let text = try? String(contentsOf: candidate, encoding: .utf8) {
                licenseText = text
                return
            }
        }
        licenseText = """
        MIT License

        Copyright (c) 2026 Fernando Amorim (SOTAO57)

        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.
        """
    }

    private func findPreviousInstallations() -> [String] {
        let fm = FileManager.default
        let targetIDs: Set<String> = ["com.sotao57.macostools", "com.sotao57.basicmactools"]
        let searchDirs = [
            "/Applications",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
        ]
        var found: [String] = []
        for dir in searchDirs {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let fullPath = (dir as NSString).appendingPathComponent(entry)
                if let bundle = Bundle(path: fullPath),
                   let bid = bundle.bundleIdentifier,
                   targetIDs.contains(bid) {
                    found.append(fullPath)
                } else if entry == "SOTAO57 macOS Tools.app" || entry == "SOTAO57 Basic Mac Tools.app" {
                    found.append(fullPath)
                }
            }
        }
        return Array(Set(found)).sorted()
    }

    func runSystemChecks() {
        var items: [CheckItem] = []
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osOK = os.majorVersion >= 13
        items.append(
            CheckItem(
                name: "macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
                detail: osOK
                    ? IL10n.t("Compatível (requer macOS 13.0+)", en: "Compatible (requires macOS 13.0+)", es: "Compatible (requiere macOS 13.0+)")
                    : IL10n.t("Requer macOS 13.0 ou superior", en: "Requires macOS 13.0 or later", es: "Requiere macOS 13.0 o superior"),
                ok: osOK
            )
        )

        #if arch(arm64)
        let archLabel = "Apple Silicon (arm64)"
        #else
        let archLabel = "Intel (x86_64)"
        #endif
        items.append(
            CheckItem(
                name: IL10n.t("Arquitetura: \(archLabel)", en: "Architecture: \(archLabel)", es: "Arquitectura: \(archLabel)"),
                detail: IL10n.t("Binário Universal suportado", en: "Universal binary supported", es: "Binario Universal compatible"),
                ok: true
            )
        )

        let freeMB = availableDiskMB(at: "/Applications")
        let spaceOK = freeMB >= 100
        items.append(
            CheckItem(
                name: IL10n.t("Espaço livre em /Applications", en: "Free space in /Applications", es: "Espacio libre en /Applications"),
                detail: "\(freeMB) MB " + IL10n.t("disponíveis (mínimo 100 MB)", en: "available (minimum 100 MB)", es: "disponibles (mínimo 100 MB)"),
                ok: spaceOK
            )
        )

        let payloadOK = payloadAppURL() != nil
        items.append(
            CheckItem(
                name: IL10n.t("Pacote do aplicativo no instalador", en: "Application bundle in installer", es: "Paquete de la aplicación en el instalador"),
                detail: payloadOK
                    ? IL10n.t("SOTAO57 macOS Tools.app pronto para instalar", en: "SOTAO57 macOS Tools.app ready to install", es: "SOTAO57 macOS Tools.app listo para instalar")
                    : IL10n.t("Pacote .app não encontrado no volume", en: ".app bundle not found on volume", es: "Paquete .app no encontrado en el volumen"),
                ok: payloadOK
            )
        )

        let previousInstalls = findPreviousInstallations()
        items.append(
            CheckItem(
                name: IL10n.t("Instalação anterior", en: "Existing installation", es: "Instalación previa"),
                detail: previousInstalls.isEmpty
                    ? IL10n.t("Instalação limpa em /Applications", en: "Clean install in /Applications", es: "Instalación limpia en /Applications")
                    : IL10n.t(
                        "Encontrada(s) \(previousInstalls.count) versão(ões) anterior(es) — será(ão) removida(s) antes da instalação",
                        en: "Found \(previousInstalls.count) previous version(s) — will be removed before installing",
                        es: "Se encontró \(previousInstalls.count) versión(es) previa(s) — se eliminará(n) antes de instalar"
                    ),
                ok: true
            )
        )

        systemChecks = items
        canInstallFromChecks = osOK && spaceOK && payloadOK
    }

    private func availableDiskMB(at path: String) -> Int {
        guard let attrs = try? FileManager.default.attributesOfFileSystem(forPath: path),
              let free = attrs[.systemFreeSize] as? NSNumber else {
            return 0
        }
        return Int(free.int64Value / (1024 * 1024))
    }

    func approveAndInstallApp() {
        guard let sourceURL = payloadAppURL() else {
            installError = IL10n.t("Pacote do aplicativo não encontrado.", en: "Application bundle not found.", es: "Paquete de aplicación no encontrado.")
            return
        }
        isInstallingApp = true
        installError = nil
        installLogs = []

        DispatchQueue.global(qos: .userInitiated).async {
            func log(_ msg: String) {
                DispatchQueue.main.async { self.installLogs.append(msg) }
            }

            log(IL10n.t("1. Encerrando instâncias abertas do app…", en: "1. Closing running app instances…", es: "1. Cerrando instancias abiertas…"))
            _ = Self.runShell("/usr/bin/pkill", ["-x", "SOTAO57macOSTools"])
            _ = Self.runShell("/usr/bin/pkill", ["-x", "SOTAO57BasicMacTools"])
            Thread.sleep(forTimeInterval: 0.3)

            let fm = FileManager.default
            let targetURL = URL(fileURLWithPath: self.targetAppPath)
            let previousPaths = self.findPreviousInstallations()
            if !previousPaths.isEmpty {
                log(IL10n.t("2. Removendo \(previousPaths.count) versão(ões) anterior(es)…", en: "2. Removing \(previousPaths.count) previous version(s)…", es: "2. Eliminando \(previousPaths.count) versión(es) previa(s)…"))
            } else {
                log(IL10n.t("2. Preparando /Applications…", en: "2. Preparing /Applications…", es: "2. Preparando /Applications…"))
            }

            log(IL10n.t("3. Copiando para /Applications/SOTAO57 macOS Tools.app…", en: "3. Copying to /Applications/SOTAO57 macOS Tools.app…", es: "3. Copiando a /Applications/SOTAO57 macOS Tools.app…"))

            var copied = false
            var removedAllPrevious = true
            for oldPath in previousPaths {
                do {
                    try fm.removeItem(atPath: oldPath)
                } catch {
                    removedAllPrevious = false
                }
            }

            if removedAllPrevious && fm.isWritableFile(atPath: "/Applications") {
                do {
                    if fm.fileExists(atPath: targetURL.path) {
                        try fm.removeItem(at: targetURL)
                    }
                    try fm.copyItem(at: sourceURL, to: targetURL)
                    copied = true
                } catch {
                    copied = false
                }
            }

            if !copied {
                log(IL10n.t("   Solicitando autorização do macOS para atualizar /Applications…", en: "   Requesting macOS authorization to update /Applications…", es: "   Solicitando autorización de macOS para /Applications…"))
                let escSrc = sourceURL.path.replacingOccurrences(of: "'", with: "'\\''")
                let escDst = self.targetAppPath.replacingOccurrences(of: "'", with: "'\\''")
                let rmOldCmds = (previousPaths + [self.targetAppPath])
                    .map { "rm -rf '\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }
                    .joined(separator: " && ")
                let cmd = "\(rmOldCmds) && /usr/bin/ditto '\(escSrc)' '\(escDst)' && /usr/bin/xattr -dr com.apple.quarantine '\(escDst)' 2>/dev/null || true"
                let escCmd = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let appleScript = "do shell script \"\(escCmd)\" with administrator privileges"
                let res = Self.runShell("/usr/bin/osascript", ["-e", appleScript])
                copied = (res.status == 0)
                if !copied {
                    DispatchQueue.main.async {
                        self.isInstallingApp = false
                        self.installError = res.stderr.isEmpty
                            ? IL10n.t("Autorização cancelada ou falha ao copiar para /Applications.", en: "Authorization cancelled or failed to copy to /Applications.", es: "Autorización cancelada o error al copiar a /Applications.")
                            : res.stderr
                    }
                    return
                }
            } else {
                log(IL10n.t("4. Removendo atributo de quarentena e verificando assinatura…", en: "4. Clearing quarantine attribute and verifying signature…", es: "4. Limpiando cuarentena y verificando firma…"))
                _ = Self.runShell("/usr/bin/xattr", ["-dr", "com.apple.quarantine", self.targetAppPath])
            }

            let verify = Self.runShell("/usr/bin/codesign", ["--verify", "--deep", "--strict", self.targetAppPath])
            if verify.status == 0 {
                log(IL10n.t("✓ Aplicativo instalado e verificado em /Applications.", en: "✓ Application installed and verified in /Applications.", es: "✓ Aplicación instalada y verificada en /Applications."))
            } else {
                log(IL10n.t("✓ Aplicativo copiado para /Applications.", en: "✓ Application copied to /Applications.", es: "✓ Aplicación copiada a /Applications."))
            }

            DispatchQueue.main.async {
                self.isInstallingApp = false
                self.appInstalled = true
            }
        }
    }

    func refreshDeps() {
        let brewPath = findExecutable(["brew"])
        hasBrew = brewPath != nil
        deps = [
            DepStatus(id: "qpdf", name: "qpdf", purpose: IL10n.t("Desbloquear PDFs (sem senha de restrição ou com senha)", en: "Unlock PDFs (restrictions without password or with password)", es: "Desbloquear PDFs"), installed: findExecutable(["qpdf"]) != nil, isCask: false),
            DepStatus(id: "ghostscript", name: "Ghostscript (gs)", purpose: IL10n.t("Comprimir PDFs e remover restrições", en: "Compress PDFs & strip restrictions", es: "Comprimir PDFs"), installed: findExecutable(["gs"]) != nil, isCask: false),
            DepStatus(id: "ffmpeg", name: "FFmpeg", purpose: IL10n.t("Conversão de Áudio e Vídeo", en: "Audio & Video conversion", es: "Conversión de Audio y Video"), installed: findExecutable(["ffmpeg"]) != nil, isCask: false),
            DepStatus(id: "yt-dlp", name: "yt-dlp", purpose: IL10n.t("Download de vídeos/áudios da Web", en: "Web media downloads", es: "Descargas Web"), installed: findExecutable(["yt-dlp"]) != nil, isCask: false),
            DepStatus(id: "pandoc", name: "Pandoc", purpose: IL10n.t("Conversão de Texto & Documentos", en: "Text & Document conversion", es: "Conversión de Documentos"), installed: findExecutable(["pandoc"]) != nil, isCask: false),
            DepStatus(id: "webp", name: "WebP (cwebp)", purpose: IL10n.t("Conversão de imagens WebP", en: "WebP image conversion", es: "Conversión WebP"), installed: findExecutable(["cwebp"]) != nil, isCask: false),
        ]
    }

    var missingFormulae: [String] {
        deps.filter { !$0.installed && !$0.isCask }.map(\.id)
    }

    func installMissingDeps() {
        guard let brew = findExecutable(["brew"]) else {
            depError = IL10n.t(
                "Homebrew não encontrado. Você pode instalá-lo depois pelo Assistente dentro do próprio app.",
                en: "Homebrew not found. You can install it later from the Wizard inside the app.",
                es: "Homebrew no encontrado. Puedes instalarlo luego desde el Asistente dentro de la app."
            )
            return
        }
        let targets = missingFormulae
        guard !targets.isEmpty else { return }

        isInstallingDeps = true
        depError = nil
        depLogs = [IL10n.t("Instalando: \(targets.joined(separator: ", "))…", en: "Installing: \(targets.joined(separator: ", "))…", es: "Instalando: \(targets.joined(separator: ", "))…")]

        DispatchQueue.global(qos: .userInitiated).async {
            let res = Self.runShell(brew, ["install"] + targets, env: ["NONINTERACTIVE": "1", "HOMEBREW_NO_AUTO_UPDATE": "1"])
            DispatchQueue.main.async {
                self.isInstallingDeps = false
                if res.status == 0 {
                    self.depLogs.append(IL10n.t("✓ Motores instalados com sucesso.", en: "✓ Engines installed successfully.", es: "✓ Motores instalados correctamente."))
                } else {
                    self.depError = res.stderr.isEmpty ? IL10n.t("Alguns pacotes falharam; você pode tentar pelo app.", en: "Some packages failed; you can retry inside the app.", es: "Algunos paquetes fallaron; puedes reintentar dentro de la app.") : res.stderr
                }
                self.refreshDeps()
            }
        }
    }

    private func findExecutable(_ names: [String]) -> String? {
        let dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        for name in names {
            for dir in dirs {
                let p = "\(dir)/\(name)"
                if FileManager.default.isExecutableFile(atPath: p) { return p }
            }
        }
        return nil
    }

    private func detectDMG() {
        let bundlePath = Bundle.main.bundlePath
        guard bundlePath.hasPrefix("/Volumes/") else {
            dmgInfo = nil
            return
        }
        let res = Self.runShell("/usr/bin/hdiutil", ["info", "-plist"])
        guard res.status == 0,
              let data = res.stdout.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let images = plist["images"] as? [[String: Any]] else {
            return
        }
        for img in images {
            let imgPath = img["image-path"] as? String
            if let entities = img["system-entities"] as? [[String: Any]] {
                for ent in entities {
                    if let mp = ent["mount-point"] as? String, bundlePath.hasPrefix(mp + "/") || bundlePath == mp {
                        dmgInfo = DMGInfo(mountPoint: mp, imagePath: imgPath)
                        return
                    }
                }
            }
        }
    }

    func finishWithOptionalUnmountAndTrash() {
        if let info = dmgInfo {
            let alert = NSAlert()
            alert.messageText = IL10n.t(
                "Desmontar instalador e mover para a Lixeira?",
                en: "Unmount installer and move .dmg to Trash?",
                es: "¿Desmontar el instalador y mover el .dmg a la Papelera?"
            )
            alert.informativeText = IL10n.t(
                "A instalação foi concluída em /Applications. Deseja desmontar o volume '\(URL(fileURLWithPath: info.mountPoint).lastPathComponent)' e mover o arquivo .dmg para a Lixeira?",
                en: "Installation is complete in /Applications. Do you want to unmount '\(URL(fileURLWithPath: info.mountPoint).lastPathComponent)' and move the .dmg file to the Trash?",
                es: "La instalación se completó en /Applications. ¿Deseas desmontar '\(URL(fileURLWithPath: info.mountPoint).lastPathComponent)' y mover el archivo .dmg a la Papelera?"
            )
            alert.addButton(withTitle: IL10n.t("Desmontar e Mover para Lixeira", en: "Unmount & Move to Trash", es: "Desmontar y Mover a Papelera"))
            alert.addButton(withTitle: IL10n.t("Apenas Desmontar", en: "Unmount Only", es: "Solo Desmontar"))
            alert.addButton(withTitle: IL10n.t("Manter Tudo", en: "Keep Everything", es: "Mantener Todo"))

            let response = alert.runModal()
            let shouldUnmount = (response == .alertFirstButtonReturn || response == .alertSecondButtonReturn)
            let shouldTrash = (response == .alertFirstButtonReturn)
            spawnPostExitCleanup(mountPoint: shouldUnmount ? info.mountPoint : nil, dmgPath: shouldTrash ? info.imagePath : nil)
        } else if launchAfterFinish {
            NSWorkspace.shared.open(URL(fileURLWithPath: targetAppPath))
        }
        NSApp.terminate(nil)
    }

    private func spawnPostExitCleanup(mountPoint: String?, dmgPath: String?) {
        var cmds: [String] = ["sleep 0.7"]
        if let mp = mountPoint {
            let escMP = mp.replacingOccurrences(of: "'", with: "'\\''")
            cmds.append("/usr/bin/hdiutil detach '\(escMP)' -force >/dev/null 2>&1 || true")
        }
        if let dmg = dmgPath, FileManager.default.fileExists(atPath: dmg) {
            let escDMG = dmg.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            cmds.append("/usr/bin/osascript -e 'tell application \"Finder\" to delete POSIX file \"\(escDMG)\"' >/dev/null 2>&1 || true")
        }
        if launchAfterFinish {
            let escApp = targetAppPath.replacingOccurrences(of: "'", with: "'\\''")
            cmds.append("/usr/bin/open '\(escApp)'")
        }
        let script = cmds.joined(separator: "; ")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", script]
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
    }

    private static func runShell(_ path: String, _ args: [String], env: [String: String] = [:]) -> (status: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = args
        if !env.isEmpty {
            var merged = ProcessInfo.processInfo.environment
            for (k, v) in env { merged[k] = v }
            proc.environment = merged
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let out = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (proc.terminationStatus, out, err)
        } catch {
            return (1, "", error.localizedDescription)
        }
    }
}

// MARK: - Office-Style Wizard View

struct InstallerWizardView: View {
    @ObservedObject private var vm = InstallerViewModel.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar
                Divider()
                contentPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footerBar
        }
        .frame(width: 720, height: 480)
        .background(Color.white)
        .preferredColorScheme(.light)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(vm.brandBlue.opacity(0.14))
                        .frame(width: 38, height: 38)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(vm.brandBlue)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("SOTAO57")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(vm.brandBlue)
                    Text("macOS Tools")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .padding(.bottom, 6)

            ForEach(InstallerStep.allCases, id: \.rawValue) { s in
                let isCurrent = vm.step == s
                let isDone = vm.step.rawValue > s.rawValue
                HStack(spacing: 10) {
                    Image(systemName: isDone ? "checkmark.circle.fill" : (isCurrent ? "arrow.right.circle.fill" : "circle"))
                        .foregroundStyle(isDone ? Color.green : (isCurrent ? vm.brandBlue : Color.secondary.opacity(0.45)))
                    Text(s.title)
                        .font(.subheadline.weight(isCurrent ? .semibold : .regular))
                        .foregroundStyle(isCurrent || isDone ? Color.primary : Color.secondary)
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(width: 215)
        .background(Color(red: 0.955, green: 0.965, blue: 0.985))
    }

    @ViewBuilder
    private var contentPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                switch vm.step {
                case .welcomeCheck:
                    Text(IL10n.t("Bem-vindo ao Instalador do SOTAO57 macOS Tools", en: "Welcome to SOTAO57 macOS Tools Installer", es: "Bienvenido al Instalador de SOTAO57 macOS Tools"))
                        .font(.title3.weight(.bold))
                    Text(IL10n.t("Antes de instalar, verificamos automaticamente se o seu Mac atende aos requisitos:", en: "Before installing, we automatically verify that your Mac meets the requirements:", es: "Antes de instalar, verificamos automáticamente los requisitos de tu Mac:"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ForEach(vm.systemChecks) { item in
                        HStack(spacing: 10) {
                            Image(systemName: item.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(item.ok ? Color.green : Color.red)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.subheadline.weight(.medium))
                                Text(item.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.97, green: 0.975, blue: 0.985)))
                    }

                case .license:
                    Text(IL10n.t("Contrato de Licença (MIT)", en: "License Agreement (MIT)", es: "Acuerdo de Licencia (MIT)"))
                        .font(.title3.weight(.bold))
                    Text(IL10n.t("Leia os termos da licença MIT e clique em Aceitar para prosseguir com a instalação.", en: "Read the MIT license terms and click Accept to proceed.", es: "Lee los términos de la licencia MIT y haz clic en Aceptar para continuar."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    ScrollView {
                        Text(vm.licenseText)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                    }
                    .frame(height: 210)
                    .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
                    Toggle(IL10n.t("Concordo com os termos da licença MIT", en: "I agree to the MIT license terms", es: "Acepto los términos de la licencia MIT"), isOn: $vm.licenseAccepted)
                        .toggleStyle(.checkbox)

                case .installApp:
                    Text(IL10n.t("Instalar em /Applications", en: "Install to /Applications", es: "Instalar en /Applications"))
                        .font(.title3.weight(.bold))
                    Text(IL10n.t("Clique em «Aprovar e Instalar» para copiar o SOTAO57 macOS Tools.app para a pasta Aplicações, limpar a quarentena do macOS e validar a assinatura.", en: "Click «Approve & Install» to copy SOTAO57 macOS Tools.app to Applications, clear macOS quarantine, and verify signature.", es: "Haz clic en «Aprobar e Instalar» para copiar la app a Aplicaciones."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if !vm.appInstalled && !vm.isInstallingApp {
                        Button(action: vm.approveAndInstallApp) {
                            Label(IL10n.t("Aprovar e Instalar em /Applications", en: "Approve & Install to /Applications", es: "Aprobar e Instalar en /Applications"), systemImage: "checkmark.shield.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(vm.brandBlue)
                    }

                    if vm.isInstallingApp {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(IL10n.t("Instalando aplicativo…", en: "Installing application…", es: "Instalando aplicación…"))
                                .font(.subheadline.weight(.medium))
                        }
                    }

                    if !vm.installLogs.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(vm.installLogs, id: \.self) { line in
                                Text(line).font(.caption).foregroundStyle(.primary)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.97, blue: 0.985)))
                    }

                    if let err = vm.installError {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }

                case .dependencies:
                    Text(IL10n.t("Motores Opcionais (Mídia, Web e PDF)", en: "Optional Engines (Media, Web & PDF)", es: "Motores Opcionales"))
                        .font(.title3.weight(.bold))
                    Text(IL10n.t("Testamos os utilitários de linha de comando instalados no seu Mac. Você pode aprovar a instalação dos faltantes agora ou pular e fazer depois dentro do app.", en: "We checked the CLI engines on your Mac. You can approve installing missing ones now or skip and do it later inside the app.", es: "Verificamos los motores en tu Mac. Puedes aprobar instalar los faltantes ahora o saltar."))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    ForEach(vm.deps) { d in
                        HStack(spacing: 10) {
                            Image(systemName: d.installed ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(d.installed ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(d.name).font(.subheadline.weight(.medium))
                                Text(d.purpose).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(d.installed ? IL10n.t("Instalado", en: "Installed", es: "Instalado") : IL10n.t("Opcional", en: "Optional", es: "Opcional"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(d.installed ? Color.green : Color.orange)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.97, green: 0.975, blue: 0.985)))
                    }

                    if !vm.missingFormulae.isEmpty {
                        HStack(spacing: 10) {
                            Button(action: vm.installMissingDeps) {
                                Label(IL10n.t("Aprovar e Instalar Faltantes", en: "Approve & Install Missing", es: "Aprobar e Instalar Faltantes"), systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(vm.brandBlue)
                            .disabled(vm.isInstallingDeps || !vm.hasBrew)

                            if vm.isInstallingDeps {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }

                    if let err = vm.depError {
                        Text(err).font(.caption).foregroundStyle(.orange)
                    }

                case .summary:
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(IL10n.t("Instalação Concluída!", en: "Installation Complete!", es: "¡Instalación Completada!"))
                                .font(.title3.weight(.bold))
                            Text(IL10n.t("SOTAO57 macOS Tools está pronto em /Applications.", en: "SOTAO57 macOS Tools is ready in /Applications.", es: "SOTAO57 macOS Tools está listo en /Applications."))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(IL10n.t("Abrir SOTAO57 macOS Tools ao concluir", en: "Open SOTAO57 macOS Tools when finished", es: "Abrir SOTAO57 macOS Tools al finalizar"), isOn: $vm.launchAfterFinish)
                        .toggleStyle(.checkbox)

                    if let dmg = vm.dmgInfo {
                        Text(
                            IL10n.t(
                                "Ao clicar em «Concluir», perguntaremos se deseja desmontar '\(URL(fileURLWithPath: dmg.mountPoint).lastPathComponent)' e mover o arquivo .dmg para a Lixeira.",
                                en: "When you click «Finish», we will ask whether to unmount '\(URL(fileURLWithPath: dmg.mountPoint).lastPathComponent)' and move the .dmg to Trash.",
                                es: "Al hacer clic en «Finalizar», te preguntaremos si deseas desmontar y mover el .dmg a la Papelera."
                            )
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.97, blue: 0.985)))
                    }
                }
            }
            .padding(24)
        }
    }

    private var footerBar: some View {
        HStack {
            if vm.step != .welcomeCheck && vm.step != .summary {
                Button(IL10n.t("← Voltar", en: "← Back", es: "← Atrás")) {
                    if let prev = InstallerStep(rawValue: vm.step.rawValue - 1) {
                        vm.step = prev
                    }
                }
                .disabled(vm.isInstallingApp || vm.isInstallingDeps)
            }
            Spacer()
            switch vm.step {
            case .welcomeCheck:
                Button(IL10n.t("Aprovar e Continuar →", en: "Approve & Continue →", es: "Aprobar y Continuar →")) {
                    vm.step = .license
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.brandBlue)
                .disabled(!vm.canInstallFromChecks)
            case .license:
                Button(IL10n.t("Aceitar e Continuar →", en: "Accept & Continue →", es: "Aceptar y Continuar →")) {
                    vm.licenseAccepted = true
                    vm.step = .installApp
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.brandBlue)
                .disabled(!vm.licenseAccepted)
            case .installApp:
                Button(IL10n.t("Continuar →", en: "Continue →", es: "Continuar →")) {
                    vm.refreshDeps()
                    vm.step = .dependencies
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.brandBlue)
                .disabled(!vm.appInstalled || vm.isInstallingApp)
            case .dependencies:
                Button(vm.missingFormulae.isEmpty
                    ? IL10n.t("Continuar →", en: "Continue →", es: "Continuar →")
                    : IL10n.t("Pular / Continuar →", en: "Skip / Continue →", es: "Saltar / Continuar →")
                ) {
                    vm.step = .summary
                }
                .buttonStyle(.borderedProminent)
                .tint(vm.brandBlue)
                .disabled(vm.isInstallingDeps)
            case .summary:
                Button(IL10n.t("Concluir", en: "Finish", es: "Finalizar")) {
                    vm.finishWithOptionalUnmountAndTrash()
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color(red: 0.97, green: 0.975, blue: 0.985))
    }
}

// MARK: - App Entrypoint

final class InstallerAppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

struct Sotao57InstallerApp: App {
    @NSApplicationDelegateAdaptor(InstallerAppDelegate.self) var appDelegate

    var body: some Scene {
        Window(
            IL10n.t("Instalador · SOTAO57 macOS Tools", en: "Installer · SOTAO57 macOS Tools", es: "Instalador · SOTAO57 macOS Tools"),
            id: "installer"
        ) {
            InstallerWizardView()
        }
        .windowResizability(.contentSize)
    }
}

Sotao57InstallerApp.main()
